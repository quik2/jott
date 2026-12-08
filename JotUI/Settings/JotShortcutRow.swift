import AppKit
import SwiftUI

/// Settings > General > Shortcuts. Shows a shortcut as keycaps (the
/// dictation key's visibly press when the user holds it) and records a new
/// one on "Change". The same row serves the hands-free shortcut and "Paste
/// last dictation", which may be off: then it reads "None" and offers "Set",
/// and a context menu removes it.
struct JotShortcutRow: View {
    enum Role { case dictation, handsFree, pasteLast }
    var role: Role = .dictation

    @Environment(JotServices.self) private var services
    @Environment(\.jotPageShown) private var pageShown
    @State private var recording = false
    @State private var liveKeys: [String] = []
    @State private var error: String?
    @State private var monitor: Any?

    /// The shortcut as stored; nil only for an unset "Paste last dictation".
    private var current: DictationShortcut? {
        switch role {
        case .dictation: return services.settings.shortcut
        case .handsFree: return services.settings.handsFreeShortcut
        case .pasteLast: return services.settings.pasteLastShortcut
        }
    }

    /// The hands-free shortcut and "Paste last" may be turned off.
    private var canRemove: Bool { role != .dictation && current != nil && !recording }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(JotFont.rowEmphasis).foregroundStyle(JotColor.primary)
                    Text(recording ? "Press the keys you want to use. Esc cancels." : subtitle)
                        .font(JotFont.meta)
                        .foregroundStyle(recording ? JotColor.ink : JotColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                keycaps
                Button(recording ? "Cancel" : (current == nil ? "Set" : "Change")) { recording ? stop() : start() }
                    .jotSecondaryButton()
                    .accessibilityHint(recording ? "Stops recording a new shortcut" : recordHint)
            }
            .padding(.horizontal, JotMetric.cardPaddingH)
            .padding(.vertical, JotSettingsRow<EmptyView>.verticalPadding)
            .frame(minHeight: 60)

            if let error {
                Text(error)
                    .font(JotFont.meta)
                    .foregroundStyle(JotColor.destructive)
                    .padding(.horizontal, JotMetric.cardPaddingH)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if canRemove {
                Button("Remove", role: .destructive, action: remove)
            }
        }
        .modifier(RemoveAction(enabled: canRemove, remove: remove))
        .jotAnimation(JotMotion.snappy, value: recording)
        .jotAnimation(JotMotion.snappy, value: error)
        .onDisappear { if recording { stop() } }
        .onChange(of: pageShown) { _, shown in if !shown, recording { stop() } }
    }

    private var title: String {
        switch role {
        case .dictation: return "Dictation key"
        case .handsFree: return "Hands-free"
        case .pasteLast: return "Paste last dictation"
        }
    }

    private var subtitle: String {
        switch role {
        case .dictation: return dictationSubtitle
        case .handsFree: return "Press to start, press again to finish."
        case .pasteLast: return "Types your last dictation again."
        }
    }

    private var recordHint: String {
        switch role {
        case .dictation: return "Records a new dictation shortcut"
        case .handsFree: return "Records a shortcut for hands-free dictation"
        case .pasteLast: return "Records a shortcut to paste the last dictation"
        }
    }

    /// Space while holding latches hands-free; the key again finishes. Not
    /// offered when the key is off or itself uses Space (no latch then).
    private var dictationSubtitle: String {
        let key = services.settings.shortcut
        if key.keys == ["Off"] || key.keys.contains("Space") || !key.isHold { return "Hold to talk, let go to type." }
        return "Hold to talk. Add Space to go hands-free."
    }

    @ViewBuilder private var keycaps: some View {
        if !recording, current == nil {
            // Sized by a hidden keycap, so setting a shortcut does not move the row.
            ZStack(alignment: .trailing) {
                JotKeycapRow(keys: ["V"], size: .medium, isPressed: false, isHighlighted: false)
                    .frame(minHeight: 50)
                    .hidden()
                    .accessibilityHidden(true)
                Text("None")
                    .font(JotFont.make(.body))
                    .foregroundStyle(JotColor.tertiary)
                    .accessibilityLabel("No shortcut set")
            }
        } else {
            let keys = recording ? (liveKeys.isEmpty ? ["\u{2026}"] : liveKeys) : (current?.keys ?? [])
            let pressed = role == .dictation && services.activity.isShortcutPressed
            JotKeycapRow(keys: keys, size: .medium,
                           isPressed: recording ? !liveKeys.isEmpty : pressed,
                           isHighlighted: recording)
                .frame(minHeight: 50)
                .accessibilityLabel(recording ? "Recording shortcut" : "Current shortcut: \(keys.joined(separator: " "))")
        }
    }

    // MARK: Recording

    private func start() {
        error = nil
        liveKeys = []
        recording = true
        services.settings.beginShortcutCapture()
        var peakModifiers: [String] = []
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                if event.type == .keyDown {
                    if event.keyCode == 53 { stop(); return }   // Esc
                    let keys = ShortcutKeyNames.modifiers(event.modifierFlags) + [ShortcutKeyNames.key(event)]
                    commit(DictationShortcut(keys: keys, isHold: false))
                } else {
                    let mods = ShortcutKeyNames.modifiers(event.modifierFlags, keyCode: event.keyCode)
                    if mods.count >= peakModifiers.count { peakModifiers = mods }
                    liveKeys = mods
                    // A modifier pressed and released alone becomes a hold shortcut (fn, right ⌥ ...).
                    if mods.isEmpty, peakModifiers.count == 1 {
                        commit(DictationShortcut(keys: peakModifiers, isHold: true))
                    } else if mods.isEmpty {
                        peakModifiers = []
                    }
                }
            }
            return nil
        }
    }

    private func commit(_ shortcut: DictationShortcut) {
        liveKeys = shortcut.keys
        let message: String? = switch role {
        case .dictation: services.settings.setShortcut(shortcut)
        case .handsFree: services.settings.setHandsFreeShortcut(shortcut)
        case .pasteLast: services.settings.setPasteLastShortcut(shortcut)
        }
        if let message {
            error = message
            liveKeys = []
            return
        }
        error = nil
        JotHaptics.success()
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        liveKeys = []
        services.settings.endShortcutCapture()
    }

    private func remove() {
        error = nil
        if role == .handsFree { services.settings.clearHandsFreeShortcut() } else { services.settings.clearPasteLastShortcut() }
        JotHaptics.tap()
    }

    /// "Remove" for VoiceOver, only while there is something to remove.
    private struct RemoveAction: ViewModifier {
        let enabled: Bool
        let remove: () -> Void

        func body(content: Content) -> some View {
            if enabled {
                content.accessibilityAction(named: "Remove", remove)
            } else {
                content
            }
        }
    }
}

enum ShortcutKeyNames {
    static func modifiers(_ flags: NSEvent.ModifierFlags, keyCode: UInt16? = nil) -> [String] {
        var out: [String] = []
        if flags.contains(.function), keyCode == nil || keyCode == 63 { out.append("fn") }
        if flags.contains(.control) { out.append("⌃") }
        if flags.contains(.option) { out.append(keyCode == 61 ? "Right ⌥" : "⌥") }
        if flags.contains(.shift) { out.append("⇧") }
        if flags.contains(.command) { out.append(keyCode == 54 ? "Right ⌘" : "⌘") }
        return out
    }

    static func key(_ event: NSEvent) -> String {
        switch event.keyCode {
        case 49: return "Space"
        case 36: return "Return"
        case 48: return "Tab"
        case 51: return "Delete"
        case 122: return "F1"; case 120: return "F2"; case 99: return "F3"; case 118: return "F4"
        case 96: return "F5"; case 97: return "F6"; case 98: return "F7"; case 100: return "F8"
        case 101: return "F9"; case 109: return "F10"; case 103: return "F11"; case 111: return "F12"
        default:
            return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }
    }
}
