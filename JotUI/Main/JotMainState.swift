import AppKit
import Observation
import SwiftUI

/// UI state for one main window: section, filters, selection, and the short
/// undo window for deletions. Owns no data; data lives behind the protocols.
@MainActor @Observable
final class JotMainState {
    var section: JotSection = .home
    /// False while the window is closed, minimised or fully covered. Nothing
    /// should hold the microphone for a meter nobody can see.
    var isWindowVisible = false
    var period: StatsPeriod = .week
    var historyQuery = ""
    var dictionaryQuery = ""
    var expanded: Set<DictationEntry.ID> = []
    var selectedEntry: DictationEntry.ID?
    var copiedEntry: DictationEntry.ID?
    private(set) var pendingDeletes: Set<DictationEntry.ID> = []
    private(set) var toast: JotToast?
    /// Bumped to ask the active page's search field to take focus (⌘F).
    var searchFocusRequest = 0

    /// Settings, a modal over this window: which section, and whether it is up.
    var settingsSection: JotSettingsSection = .general
    private(set) var showsSettings = false
    /// True from the first time Settings opens: its pages are built then and
    /// kept, like the window's own.
    private(set) var settingsBuilt = false
    /// The window controller fits the window to the modal and back.
    @ObservationIgnored var onSettingsShownChange: ((Bool) -> Void)?

    @ObservationIgnored private var commitTask: Task<Void, Never>?
    @ObservationIgnored private var copyTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private weak var history: (any HistoryStoring)?

    static let undoWindow: Duration = .seconds(5)

    func attach(history: any HistoryStoring) { self.history = history }

    // MARK: Settings

    /// Brings up Settings, at `section` when one is given. The first time, the
    /// modal is built hidden and shown on the next turn, so it animates in
    /// rather than appearing at once.
    func openSettings(_ section: JotSettingsSection? = nil) {
        if let section { settingsSection = section }
        guard !showsSettings else { return }
        onSettingsShownChange?(true)
        guard settingsBuilt else {
            settingsBuilt = true
            DispatchQueue.main.async { [weak self] in self?.showsSettings = true }
            return
        }
        showsSettings = true
    }

    func closeSettings() {
        guard showsSettings else { return }
        showsSettings = false
        onSettingsShownChange?(false)
    }

    // MARK: Delete with undo

    /// Hides entries now and deletes them for real once the undo window passes.
    func delete(_ ids: Set<DictationEntry.ID>, visibleOrder: [DictationEntry.ID]) {
        guard !ids.isEmpty else { return }
        // Move the selection to the neighbour so keyboard users keep their place.
        if let sel = selectedEntry, ids.contains(sel), let idx = visibleOrder.firstIndex(of: sel) {
            let after = visibleOrder[(idx + 1)...].first { !ids.contains($0) }
            let before = visibleOrder[..<idx].last { !ids.contains($0) }
            selectedEntry = after ?? before
        }
        withJotAnimation(JotMotion.gentle) {
            pendingDeletes.formUnion(ids)
            expanded.subtract(ids)
        }
        let n = pendingDeletes.count
        JotHaptics.tap()
        showToast(JotToast(message: n == 1 ? "Dictation deleted" : "\(n) dictations deleted",
                             symbol: "trash", actionTitle: "Undo"),
                  for: Self.undoWindow)
        commitTask?.cancel()
        commitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.undoWindow)
            guard !Task.isCancelled else { return }
            self?.commitPendingDeletes()
        }
    }

    func undoDelete() {
        guard !pendingDeletes.isEmpty else { return }
        commitTask?.cancel()
        withJotAnimation(JotMotion.gentle) { pendingDeletes.removeAll() }
        JotHaptics.snap()
        dismissToast()
    }

    /// Also called when the window closes, so nothing stays half-deleted.
    func commitPendingDeletes() {
        guard !pendingDeletes.isEmpty else { return }
        history?.delete(ids: pendingDeletes)
        pendingDeletes.removeAll()
        if toast?.actionTitle == "Undo" { dismissToast() }
    }

    // MARK: Copy

    func copy(_ entry: DictationEntry) {
        copy(entry.text, of: entry)
    }

    /// What the speech model heard, before cleanup, replacements and style.
    func copyOriginal(_ entry: DictationEntry) {
        guard let original = entry.originalToShow else { return }
        copy(original, of: entry)
    }

    private func copy(_ text: String, of entry: DictationEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        withJotAnimation(JotMotion.pop) { copiedEntry = entry.id }
        JotHaptics.success()
        copyTask?.cancel()
        copyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withJotAnimation(JotMotion.snappy) { self?.copiedEntry = nil }
        }
    }

    // MARK: Toast

    func showToast(_ toast: JotToast, for duration: Duration = .seconds(2.5)) {
        withJotAnimation(JotMotion.snappy) { self.toast = toast }
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withJotAnimation(JotMotion.snappy) { toast = nil }
    }

    func toggleExpanded(_ id: DictationEntry.ID) {
        withJotAnimation(JotMotion.gentle) {
            if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        }
    }
}
