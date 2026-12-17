import AppKit

/// The names of pressed keys, as key caps show them (Settings and the island).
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
