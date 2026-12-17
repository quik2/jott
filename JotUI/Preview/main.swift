import AppKit
import SwiftUI

// Standalone preview app for JotUI, running on mock data.
// Not part of the integration; see build-preview.sh for flags.

struct PreviewOptions {
    var screen = "home"
    var state: JotMockState = .typical
    var appearance: String?
    var step = 0
    var period: StatsPeriod = .week
    var size: CGSize?
    var search: String?
    var dictionarySearch: String?
    var expandFirst = false
    var selectFirst = false
    var reduceMotion = false
    var mic: PermissionState = .notDetermined
    var ax: PermissionState = .notDetermined
    var level: Double?
    var demo: String?
    var styleDemo = false
    var demoDelay = 1.5
    var winIDFile: String?
    var pressed = false
    var hour: Int?
    var tried = false
    var font: JotFontFamily = .figtree
    var backdrop: String?
    var reduceTransparency = false
    var playful = false
    var material: String?
    var pasteLast = false
    var expandOriginal = false
    var accent: String?
    var windowAppearance: String?
    var background = false
    var updates = "up-to-date"
    var polish = "needs-download"
    var personalStyle = "not-learned"
    var scrollEnd = false
    var bench = false
    var section = "general"
    var micTest = false
    var expandScreen = false
    var fromDiskImage = false
    var island = "recent"
    var islandAll: String?
    var shot: String?
    var islandPerf = false
    var islandHit = false
    var islandFrames: String?

    static func parse() -> PreviewOptions {
        var o = PreviewOptions()
        var it = CommandLine.arguments.dropFirst().makeIterator()
        func perm(_ s: String?) -> PermissionState {
            switch s { case "granted": .granted; case "denied": .denied; default: .notDetermined }
        }
        while let arg = it.next() {
            switch arg {
            case "--screen": o.screen = it.next() ?? o.screen
            case "--state": o.state = JotMockState(rawValue: it.next() ?? "") ?? .typical
            case "--appearance": o.appearance = it.next()
            case "--step": o.step = Int(it.next() ?? "0") ?? 0
            case "--period": o.period = StatsPeriod(rawValue: it.next() ?? "") ?? .week
            case "--size":
                let parts = (it.next() ?? "").split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 { o.size = CGSize(width: parts[0], height: parts[1]) }
            case "--search": o.search = it.next()
            case "--dict-search": o.dictionarySearch = it.next()
            case "--expand-first": o.expandFirst = true
            case "--select-first": o.selectFirst = true
            case "--reduce-motion": o.reduceMotion = true
            case "--mic": o.mic = perm(it.next())
            case "--ax": o.ax = perm(it.next())
            case "--level": o.level = Double(it.next() ?? "")
            case "--demo": o.demo = it.next()
            case "--demo-delay": o.demoDelay = Double(it.next() ?? "") ?? 1.5
            case "--winid-file": o.winIDFile = it.next()
            case "--pressed": o.pressed = true
            case "--hour": o.hour = Int(it.next() ?? "")
            case "--tried": o.tried = true
            case "--font": o.font = JotFontFamily(rawValue: it.next() ?? "") ?? .figtree
            case "--backdrop": o.backdrop = it.next()
            case "--reduce-transparency": o.reduceTransparency = true
            case "--playful": o.playful = true
            case "--style-demo": o.styleDemo = true
            case "--material": o.material = it.next()
            case "--paste-last": o.pasteLast = true
            case "--expand-original": o.expandOriginal = true
            case "--accent": o.accent = it.next()
            case "--window-appearance": o.windowAppearance = it.next()
            case "--background": o.background = true
            case "--updates": o.updates = it.next() ?? o.updates
            case "--polish": o.polish = it.next() ?? o.polish
            case "--personal-style": o.personalStyle = it.next() ?? o.personalStyle
            case "--scroll-end": o.scrollEnd = true
            case "--bench": o.bench = true
            case "--section": o.section = it.next() ?? o.section
            case "--mic-test": o.micTest = true
            case "--expand-screen": o.expandScreen = true
            case "--from-dmg": o.fromDiskImage = true
            case "--island": o.island = it.next() ?? o.island; o.screen = "island"
            case "--island-all": o.islandAll = it.next(); o.screen = "island"
            case "--shot": o.shot = it.next()
            case "--island-states": IslandPreview.only = (it.next() ?? "").split(separator: ",").map(String.init)
            case "--island-perf": o.islandPerf = true; o.screen = "island"
            case "--island-hit": o.islandHit = true; o.screen = "island"
            case "--island-frames": o.islandFrames = it.next(); o.screen = "island"
            default: break
            }
        }
        return o
    }
}

@MainActor
final class PreviewAppDelegate: NSObject, NSApplicationDelegate {
    let options = PreviewOptions.parse()
    var services: JotServices!
    var history: MockHistory!
    var activity: MockActivity!
    var level: MockInputLevel!
    var permissions: MockPermissions!
    var mainController: JotMainWindowController?
    var backdropWindow: NSWindow?
    var setupController: JotSetupWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let a = options.appearance { NSApp.appearance = NSAppearance(named: a == "dark" ? .darkAqua : .aqua) }
        JotMotionOverride.forceReduceMotion = options.reduceMotion
        JotMotionOverride.forceReduceTransparency = options.reduceTransparency
        JotPlayful.enabled = options.playful
        JotWindowHooks.activatesOnShow = !options.background
        switch options.material {
        case "popover": JotVisualEffect.material = .popover
        case "menu": JotVisualEffect.material = .menu
        case "sidebar": JotVisualEffect.material = .sidebar
        case "under": JotVisualEffect.material = .underWindowBackground
        case "headerView": JotVisualEffect.material = .headerView
        default: break
        }
        FigtreeRegistrar.register(from: Bundle.main.resourceURL?.appendingPathComponent("Fonts"))
        JotFont.family = options.font
        if let b = options.backdrop { PreviewBackdrop.current = b; JotWindowHooks.backdropUnderlay = PreviewBackdrop.view }
        buildMenu()
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), let icon = NSImage(contentsOf: url) {
            NSApp.applicationIconImage = icon
        }
        makeServices()
        JotPersonalStyleHooks.service = MockPersonalStyle.make(state: options.personalStyle)

        if options.styleDemo {
            services.settings.setStyle(.veryCasual, for: .personal)
            services.settings.setStyle(.casual, for: .work)
        }

        if options.screen == "island" {
            IslandPreview.freshServices = { [unowned self] in
                self.makeServices()
                return self.services
            }
            if options.islandHit {
                IslandPreview.runHitTest(services: services)
                return
            }
            if options.islandPerf || options.islandFrames != nil {
                IslandPreview.runPerf(services: services, frames: options.islandFrames)
                return
            }
            IslandPreview.run(services: services, state: options.island,
                              backdrop: options.backdrop, shot: options.shot, all: options.islandAll,
                              background: options.background)
            return
        }
        if options.screen == "access-helper" {
            // The Full Disk Access drag panel alone, for captures.
            JotAccessHelperPanel.shared.show { NSApp.terminate(nil) }
            report(window: JotAccessHelperPanel.shared.window)
        } else if options.screen == "setup" {
            let c = JotSetupWindowController(services: services) { _ in NSApp.terminate(nil) }
            c.state.step = JotSetupState.Step(rawValue: options.step) ?? .welcome
            setupController = c
            c.show()
            report(window: c.window)
        } else {
            // `--screen settings`: Home with the Settings modal up.
            // `--screen style` was the old Style page, now Writing.
            let c = JotMainWindowController(services: services)
            let screen = options.screen == "style" ? JotSection.writing.rawValue : options.screen
            c.state.section = JotSection(rawValue: screen) ?? .home
            c.state.period = options.period
            if let q = options.search { c.state.historyQuery = q }
            if let q = options.dictionarySearch { c.state.dictionaryQuery = q }
            if let first = history.entries.first {
                if options.expandFirst { c.state.expanded.insert(longestRecent()?.id ?? first.id) }
                if options.selectFirst { c.state.selectedEntry = first.id }
                if options.expandOriginal, let e = history.entries.first(where: { $0.originalToShow != nil }) {
                    c.state.expanded.insert(e.id)
                }
                if options.expandScreen { c.state.expanded.formUnion(history.screenWords.keys) }
            }
            if let size = options.size { c.window?.setContentSize(size); c.window?.center() }
            mainController = c
            c.show()
            if options.screen == "settings" {
                JotSettingsHooks.startsMicrophoneTest = options.micTest
                c.showSettings(section: JotSettingsSection(rawValue: options.section) ?? .general)
            }
            if options.scrollEnd, let content = c.window?.contentView { scrollToEnd(content) }
            report(window: c.window)
        }
        if let demo = options.demo { runDemo(demo) }
        if options.bench, let c = mainController { Task { await PreviewBench.run(c) } }
        // A real, separate window behind ours, so captures show true behind-window translucency.
        if let view = PreviewBackdrop.view,
           let front = mainController?.window ?? setupController?.window {
            let backdrop = NSWindow(contentRect: front.frame.insetBy(dx: -70, dy: -70), styleMask: [.borderless],
                                    backing: .buffered, defer: false)
            backdrop.isReleasedWhenClosed = false
            backdrop.contentView = NSHostingView(rootView: view.ignoresSafeArea())
            backdrop.order(.below, relativeTo: front.windowNumber)
            backdropWindow = backdrop
            backdrop.level = .floating
            front.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        }
        if !options.background { NSApp.activate(ignoringOtherApps: true) }
    }

    /// When the preview is brought forward (capture scripts activate it), make
    /// its window key so it renders with active chrome.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard !options.background else { return }
        let w = mainController?.window ?? setupController?.window
        w?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Services

    private func makeServices() {
        var cal = Calendar.current
        cal.timeZone = .current
        let realNow = Date()
        var now = realNow
        if let hour = options.hour {
            now = cal.date(bySettingHour: hour, minute: 12, second: 0, of: realNow) ?? realNow
        }
        let fixedNow = now
        let entries = JotMockData.entries(for: options.state, now: fixedNow)
        history = MockHistory(entries)
        let words: [String] = switch options.state {
        case .new: []
        case .typical: JotMockData.words
        case .heavy, .huge: JotMockData.heavyWords
        }
        let dictionary = MockDictionary(words, replacements: options.state == .new ? [] : JotMockData.replacements)
        let settings = MockSettings()
        if let a = options.accent { settings.accentColor = JotAccentChoice(storageValue: a) }
        settings.windowAppearance = JotWindowAppearance(storageValue: options.windowAppearance)
        if options.pasteLast { settings.presetPasteLast(DictationShortcut(keys: ["⌃", "⌥", "V"], isHold: false)) }
        permissions = MockPermissions(microphone: options.mic, accessibility: options.ax)
        activity = MockActivity()
        activity.startMonitoringFnKey()
        level = MockInputLevel()
        level.activity = activity
        activity.onRecording = { [weak level] recording in level?.recordingChanged(recording) }
        if options.screen == "setup" && options.step == 3 { level.simulatesSpeech = false }
        if options.screen != "setup" { level.simulatesSpeech = true }
        if options.tried { activity.simulateTranscript(JotMockData.tryItSentence) }
        if options.pressed { activity.setPressed(true) }
        if let l = options.level { level.freeze(at: l) }

        activity.onTranscript = { [weak self] text in
            guard let self, self.options.screen != "setup" else { return }
            withJotAnimation(JotMotion.gentle) {
                self.history.insert(DictationEntry(date: Date(), text: text, appName: "Notes",
                                                   appBundleID: "com.apple.Notes",
                                                   audioSeconds: Double(DictationEntry.countWords(text)) / 2.5))
            }
        }

        services = JotServices(history: history, dictionary: dictionary, settings: settings,
                                 permissions: permissions, activity: activity, inputLevel: level,
                                 firstName: "Alex",
                                 now: { options_hour_now(fixedNow, realNow) },
                                 openURL: { NSWorkspace.shared.open($0) },
                                 updates: MockUpdates(state: options.updates),
                                 polish: MockPolish.make(state: options.polish),
                                 runsFromDiskImage: options.fromDiskImage)
    }

    /// The newest entry long enough to be cut off at two lines. (The longest of
    /// the twelve newest could be a two-line one, which looks the same expanded,
    /// or sit below the fold; use --size 1040x1100 to see it.)
    private func longestRecent() -> DictationEntry? {
        history.entries.first { $0.words > 40 } ?? history.entries.prefix(12).max { $0.words < $1.words }
    }

    /// `--scroll-end`: the page scrolled to its bottom (e.g. Style's texting-style section).
    private func scrollToEnd(_ root: NSView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            func scrollViews(_ view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
            }
            for scroll in scrollViews(root) {
                guard let document = scroll.documentView else { continue }
                let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
    }

    private func report(window: NSWindow?) {
        guard let path = options.winIDFile, let window else { return }
        // Give the window a beat to appear before the capture script reads this.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            try? "\(window.windowNumber)".write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Demos (scripted interactions for motion captures)

    private func runDemo(_ name: String) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(options.demoDelay))
            guard let main = mainController?.state else { return await runSetupDemo(name) }
            switch name {
            case "sidebar":
                withJotAnimation(JotMotion.snappy) { main.section = .dictionary }
                try? await Task.sleep(for: .seconds(1.2))
                withJotAnimation(JotMotion.snappy) { main.section = .home }
            case "period":
                withJotAnimation(JotMotion.snappy) { main.period = .all }
                try? await Task.sleep(for: .seconds(1.2))
                withJotAnimation(JotMotion.snappy) { main.period = .today }
            case "expand":
                if let e = longestRecent() { main.selectedEntry = e.id; main.toggleExpanded(e.id) }
            case "copy":
                if let e = history.entries.first { main.copy(e) }
            case "delete":
                if let e = history.entries.first {
                    main.selectedEntry = e.id
                    main.delete([e.id], visibleOrder: history.entries.map(\.id))
                }
            case "search":
                for ch in "garlic" {
                    main.historyQuery.append(ch)
                    try? await Task.sleep(for: .milliseconds(140))
                }
            case "add-word":
                _ = withJotAnimation(JotMotion.gentle) { services.dictionary.add("Montréal") }
            case "dictate":
                activity.setPressed(true)
                try? await Task.sleep(for: .seconds(1.4))
                activity.setPressed(false)
            case "settings":
                main.openSettings()
                try? await Task.sleep(for: .seconds(1.2))
                main.closeSettings()
            default: break
            }
        }
    }

    private func runSetupDemo(_ name: String) async {
        guard let setup = setupController?.state else { return }
        switch name {
        case "next":
            setup.forward()
            try? await Task.sleep(for: .seconds(1.0))
            setup.back()
        case "grant-ax":
            permissions.accessibilityGrantDelay = 0
            permissions.openAccessibilitySettings()
        case "grant-mic":
            permissions.requestMicrophone()
        case "dictate":
            activity.setPressed(true)
            try? await Task.sleep(for: .seconds(1.6))
            activity.setPressed(false)
        default: break
        }
    }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Jott Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = main
    }
}

/// Keeps the injected clock moving forward from the pinned "now".
private func options_hour_now(_ fixed: Date, _ real: Date) -> Date {
    fixed.addingTimeInterval(Date().timeIntervalSince(real))
}

extension MockActivity {
    func simulateTranscript(_ text: String) { completeImmediately(text) }
}

/// Stand-ins for "the app behind Jott", drawn inside the window for QA captures.
enum PreviewBackdrop {
    nonisolated(unsafe) static var current: String?

    @MainActor static var view: AnyView? { viewFor(current) }

    @MainActor static func viewFor(_ kind: String?) -> AnyView? {
        switch kind {
        case "photo":
            return AnyView(LinearGradient(colors: [Color(red: 0.98, green: 0.78, blue: 0.45), Color(red: 0.93, green: 0.42, blue: 0.38),
                                                   Color(red: 0.36, green: 0.55, blue: 0.86), Color(red: 0.2, green: 0.78, blue: 0.62)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(photoImage))
        case "dark":
            return AnyView(Color(red: 0.11, green: 0.12, blue: 0.14).overlay(alignment: .topLeading) {
                Text(String(repeating: "func render(_ frame: Frame) -> Image { let ctx = Context(frame) ; return ctx.draw() }\n", count: 60))
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(Color(red: 0.55, green: 0.8, blue: 0.6))
                    .padding(20)
            })
        case "text":
            return AnyView(Color.white.overlay(alignment: .topLeading) {
                Text(String(repeating: "The quick brown fox jumps over the lazy dog. Pack my box with five dozen liquor jugs. ", count: 120))
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(.black)
                    .padding(24)
            })
        default: return nil
        }
    }

    @MainActor private static var photoImage: some View {
        let path = "/System/Library/Desktop Pictures/.thumbnails/Big Sur Coastline.heic"
        return Group {
            if let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            }
        }
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { PreviewAppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
