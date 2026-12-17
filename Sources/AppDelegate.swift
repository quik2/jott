import AppKit
import Combine
import ServiceManagement
import SwiftUI
import os.log

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate {
    /// First, before any property below opens the app's data folder (the
    /// history store, Polish, updates): a copy that was called Jot moves
    /// `Application Support/Jot` to its new name (`AppDataMigration`).
    /// Properties are set in order, so this runs before `appState` exists.
    /// The acceptance build never moves the user's data.
    #if JOT_ACCEPTANCE
    private let dataMigration = AppDataMigration.Outcome.nothingToMove
    #else
    private let dataMigration = AppDelegate.migrateDataFolder()
    #endif
    let appState = AppState()

    // The Jott window and first-run setup (JotUI) talk to the app through
    // these adapters (Sources/JotBridge). One set for the whole app, so every
    // window sees the same live state.
    private lazy var history = JotHistoryAdapter(appState: appState)
    private lazy var dictionary = JotDictionaryAdapter(appState: appState)
    private lazy var settings = JotSettingsAdapter(appState: appState)
    private lazy var permissions = JotPermissionsAdapter(appState: appState)
    private lazy var activity = JotActivityAdapter(appState: appState)
    private lazy var inputLevel = JotInputLevelAdapter(appState: appState)
    private let updateController = UpdateController.shared
    private lazy var updates = JotUpdatesAdapter(controller: updateController)
    private lazy var polish = JotPolishAdapter(controller: PolishController.shared)
    private lazy var services = JotServices(
        history: history, dictionary: dictionary, settings: settings,
        permissions: permissions, activity: activity, inputLevel: inputLevel,
        // About links; only ever called on a click.
        openURL: { url in NSWorkspace.shared.open(url) },
        updates: updates,
        polish: polish,
        runsFromDiskImage: AppDelegate.runsFromDiskImage())

    private var mainWindow: JotMainWindowController?
    private var setupWindow: JotSetupWindowController?
    private var cancellables: [AnyCancellable] = []
    /// With the island on: the menu bar icon is a door to it (a click
    /// opens or closes the island), not a menu of its own.
    private var islandStatusItem: NSStatusItem?

    override init() {
        super.init()
        // The island's card shows the same live state as the window. Set
        // before the first pill is drawn (the pill is made lazily).
        let overlay = appState.overlayManager
        overlay.islandServices = { [weak self] in self?.services }
        overlay.configureIsland = { [weak self] model in self?.configureIsland(model) }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The one font registration: Figtree for the Jott window, the setup
        // and the pill (FlowPillFonts sees it is already there). Before any
        // window exists.
        FigtreeRegistrar.register(from: Bundle.main.resourceURL?.appendingPathComponent("Fonts"))
        // The settings adapter applies the stored accent colour as it is
        // made; make it now, so the pill never draws in a stale colour.
        _ = settings
        // Style > Your texting style. Reads only Jott's own saved style now;
        // Messages is opened only when the user asks Jott to learn.
        JotPersonalStyleHooks.service = PersonalStyleController.shared
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Updates first: tell a waiting updater this version started, and if
        // a verified update is staged, let the updater install it now (it
        // quits this app and opens the new version). Nothing has started
        // yet, so no dictation can be interrupted.
        updateController.writeLaunchMarker()
        if updateController.installAtLaunchIfReady() { return }
        updateController.isBusy = { [weak self] in self?.appState.isBusy ?? false }
        updateController.startChecking()

        // Load the speech model in the background now, so the first dictation
        // does not wait for it (one that does simply waits for the load).
        LocalWhisperEngine.shared.preload()
        // And Polish's model, when Polish is on and its model is installed;
        // again after the Mac wakes, when its memory may have been paged out.
        appState.keepPolishReady()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(handleWake), name: NSWorkspace.didWakeNotification, object: nil)

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleShowSetup), name: .showSetup, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleShowSettings), name: .showSettings, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleShowMainWindow), name: .showMainWindow, object: nil)

        appState.onRecordingWillStart = { [weak self] in
            MainActor.assumeIsolated { self?.inputLevel.recordingWillStart() }
        }
        permissions.onChange = { [weak self] in
            self?.inputLevel.permissionsChanged()
        }
        // Global shortcuts need Accessibility. When it is granted while the app
        // runs (during setup, or later), start them without a relaunch.
        cancellables.append(
            appState.$hasAccessibility.removeDuplicates().dropFirst().sink { [weak self] trusted in
                guard trusted else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.appState.hotkeyMonitoringErrorMessage != nil else { return }
                        self.appState.startHotkeyMonitoring()
                    }
                }
            })

        #if JOT_ACCEPTANCE
        JotAcceptance.attach(JotAcceptanceProbe(host: JotAcceptanceHost(
            appState: appState, history: history, dictionary: dictionary, settings: settings,
            inputLevel: inputLevel,
            showMainWindow: { [weak self] section in self?.showMainWindow(section: section) },
            closeMainWindow: { [weak self] in self?.mainWindow?.close() },
            mainWindowVisible: { [weak self] in self?.mainWindow?.window?.isVisible ?? false },
            showSettings: { [weak self] section in self?.showSettings(section: section) },
            closeSettings: { [weak self] in self?.mainWindow?.state.closeSettings() })))
        #endif

        PersonalStyleController.shared.showStylePage = { [weak self] in self?.showTextingStyle() }
        if appState.overlayManager.islandEnabled {
            installIslandStatusItem()
        }

        if !appState.hasCompletedSetup {
            showSetupWindow()
            // Back from System Settings' "Quit & Reopen" (or "Restart Jott")
            // while allowing Full Disk Access in setup: carry on there.
            PersonalStyleController.shared.resumeAtLaunch()
        } else {
            appState.startHotkeyMonitoring()
            appState.startAccessibilityPolling()

            if !AXIsProcessTrusted() {
                appState.showAccessibilityAlert()
            }
            // Back from "Restart Jott" or System Settings' "Quit & Reopen" while
            // allowing Full Disk Access for the texting style: carry on.
            PersonalStyleController.shared.resumeAtLaunch()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let setupWindow, setupWindow.window?.isVisible == true {
            setupWindow.show()
            return true
        }
        guard appState.hasCompletedSetup else { return true }
        // Opening Jott again while it runs opens the island.
        if appState.overlayManager.islandEnabled {
            if mainWindow?.window?.isVisible != true { appState.overlayManager.openIsland() }
            return true
        }
        if !flag {
            showMainWindow(section: .home)
        }
        return true
    }

    // MARK: - Main window

    /// The menu bar's "Settings…" and "Customize…" and the pill's menu. A
    /// notification may name a section (`userInfo["section"]`, a
    /// `JotSettingsSection` raw value).
    @objc private func handleWake(_ notification: Notification) {
        appState.keepPolishReady()
    }

    @objc private func handleShowSettings(_ notification: Notification) {
        let section = (notification.userInfo?["section"] as? String).flatMap(JotSettingsSection.init(rawValue:))
        showSettings(section: section)
    }

    @objc private func handleShowMainWindow() {
        showMainWindow(section: .home)
    }

    /// One controller for the app's life; `show(section:)` reuses it.
    /// Closing the window only hides it; Jott stays in the Dock.
    func showMainWindow(section: JotSection) {
        mainWindowController().show(section: section)
    }

    /// Settings is a modal over the main window: the window comes forward
    /// (opening if it was closed) with Settings up at `section`.
    func showSettings(section: JotSettingsSection?) {
        mainWindowController().showSettings(section: section)
    }

    private func mainWindowController() -> JotMainWindowController {
        let controller = mainWindow ?? JotMainWindowController(services: services)
        mainWindow = controller
        permissions.refresh()
        return controller
    }

    /// Where the texting style lives: the Writing page, or setup's "Make it
    /// yours" while setup is open (Full Disk Access arrived, or Jott was
    /// reopened for it mid-setup). Setup comes back in front of System
    /// Settings; after a reopen it skips to that step once both permissions
    /// are in place.
    private func showTextingStyle() {
        if let setupWindow, setupWindow.window?.isVisible == true {
            permissions.refresh()
            if setupWindow.state.step < .makeItYours,
               permissions.microphone == .granted, permissions.accessibility == .granted {
                setupWindow.state.step = .makeItYours
            }
            setupWindow.show()
        } else {
            showMainWindow(section: .writing)
        }
    }

    // MARK: - The island

    /// What the island's buttons and keys do in the app.
    private func configureIsland(_ model: IslandModel) {
        let appState = appState
        model.actions.paste = { [weak appState] text in
            guard let appState else { return }
            let bundleID = model.pasteTarget?.bundleID
            appState.overlayManager.closeIsland()
            let process = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }?
                .processIdentifier
            appState.pasteFromIsland(text, process: process, bundleIdentifier: bundleID)
        }
        model.actions.copy = { text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
        }
        model.actions.openAbout = {
            appState.overlayManager.closeIsland()
            NSApp.orderFrontStandardAboutPanel(nil)
            NSApp.activate()
        }
        model.actions.quit = { NSApp.terminate(nil) }
        model.actions.openAccessibilitySettings = { [weak self] in self?.permissions.openAccessibilitySettings() }
        model.actions.openMicrophoneSettings = { [weak self] in self?.permissions.openMicrophoneSettings() }
        model.actions.retryLast = { [weak self] in
            guard let history = self?.history,
                  let failed = history.entries.first(where: { $0.status != .normal && $0.canRetry }) else { return }
            Task { _ = await history.retry(failed.id) }
        }
        model.actions.openShortcutLabel = { [weak self] in
            self?.settings.openShortcut.keys.joined() ?? "\u{2303}\u{2325}J"
        }
    }

    /// The menu bar icon, with the island on: a click opens or closes the
    /// island (the old dropdown is not shown); it shows while listening as
    /// before. `show_menu_bar_icon` still hides it.
    private func installIslandStatusItem() {
        guard UserDefaults.standard.object(forKey: "show_menu_bar_icon") as? Bool ?? true else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = MenuBarIcon.idle
        item.button?.setAccessibilityLabel(AppName.displayName)
        item.button?.target = self
        item.button?.action = #selector(statusItemClicked)
        islandStatusItem = item
        cancellables.append(appState.$isRecording.removeDuplicates().sink { [weak item] recording in
            DispatchQueue.main.async {
                item?.button?.image = recording ? MenuBarIcon.recording : MenuBarIcon.idle
            }
        })
    }

    @objc private func statusItemClicked() {
        appState.overlayManager.toggleIsland()
    }


    // MARK: - Setup

    @objc private func handleShowSetup() {
        showSetupWindow()
    }

    /// First launch (`hasCompletedSetup` is false) and "Re-run Setup...".
    /// The real shortcut and pipeline run during setup, so its "Try it" step
    /// dictates for real; shortcuts start as soon as Accessibility allows.
    func showSetupWindow() {
        if let setupWindow, setupWindow.window?.isVisible == true {
            setupWindow.show()
            return
        }
        activity.resetLastTranscript()
        permissions.refresh()
        appState.startHotkeyMonitoring()
        appState.startAccessibilityPolling()

        let controller = JotSetupWindowController(services: services) { [weak self] openAtLogin in
            MainActor.assumeIsolated { self?.completeSetup(openAtLogin: openAtLogin) }
        }
        setupWindow = controller
        controller.show()
    }

    /// Finish: the same flags the old wizard set.
    private func completeSetup(openAtLogin: Bool) {
        appState.hasCompletedSetup = true
        if appState.launchAtLogin != openAtLogin {
            appState.launchAtLogin = openAtLogin
        }
        // The controller closes its own window after this returns; keep it
        // alive until then (the next "Re-run Setup" makes a fresh one).
        appState.startHotkeyMonitoring()
        appState.startAccessibilityPolling()

        if !AXIsProcessTrusted() {
            appState.showAccessibilityAlert()
        }
    }
}

extension AppDelegate {
    /// Opened straight from the disk image (`JotInstallLocation`).
    nonisolated static func runsFromDiskImage() -> Bool {
        let url = Bundle.main.bundleURL
        let readOnly = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
        return JotInstallLocation.runsFromDiskImage(bundlePath: url.path, volumeIsReadOnly: readOnly)
    }

    /// Moves Jot's data folder to Jott's (see `dataMigration`). After a move,
    /// an "Open at login" that was on is registered again, so the login item
    /// points at this copy rather than the old app.
    nonisolated static func migrateDataFolder() -> AppDataMigration.Outcome {
        let outcome = AppDataMigration.atLaunch()
        os_log(.default, log: OSLog(subsystem: AppName.bundleIdentifier, category: "Launch"),
               "data folder migration: %{public}@", String(describing: outcome))
        if outcome == .moved, SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.register()
        }
        return outcome
    }
}
