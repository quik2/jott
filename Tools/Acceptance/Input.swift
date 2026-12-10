import AppKit
import CoreGraphics

/// Synthetic key presses and clicks, posted at the HID tap so Jott's session
/// event tap sees them exactly as it sees a keyboard. Only fn, Space, Esc,
/// Command (for the fn + Command toggle shortcut), Control + Option + V (the
/// paste-last shortcut) and clicks are ever posted.
///
/// Every modifier that goes down is remembered, and `releaseAll()` (called on
/// every exit path, signals included) lets go of all of them, so the keyboard
/// is never left with fn held.
final class Input: @unchecked Sendable {
    static let shared = Input()

    enum Key: CGKeyCode {
        case fn = 63
        case command = 55
        case control = 59
        case option = 58
        case rightOption = 61
        case space = 49
        case escape = 53
        case v = 9
    }

    private let lock = NSLock()
    private var held: Set<Key> = []
    private let source = CGEventSource(stateID: .hidSystemState)

    /// The flags a real keyboard reports with these modifiers down: the
    /// generic mask plus the left-hand device bit (what Jott reads to tell the
    /// left and right keys apart).
    private func flags(for keys: Set<Key>) -> CGEventFlags {
        var raw: UInt64 = 0
        for key in keys {
            switch key {
            case .fn: raw |= CGEventFlags.maskSecondaryFn.rawValue
            case .command: raw |= CGEventFlags.maskCommand.rawValue | 0x08
            case .control: raw |= CGEventFlags.maskControl.rawValue | 0x01
            case .option: raw |= CGEventFlags.maskAlternate.rawValue | 0x20
            case .rightOption: raw |= CGEventFlags.maskAlternate.rawValue | 0x40
            default: break
            }
        }
        return CGEventFlags(rawValue: raw)
    }

    /// A modifier key changes state (a `flagsChanged` event).
    func modifier(_ key: Key, down: Bool) {
        lock.lock()
        if down { held.insert(key) } else { held.remove(key) }
        let flags = flags(for: held)
        lock.unlock()
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key.rawValue, keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    /// An ordinary key goes down or up, with whatever modifiers are held.
    func key(_ key: Key, down: Bool) {
        lock.lock()
        let flags = flags(for: held)
        lock.unlock()
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key.rawValue, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    func fnDown() { modifier(.fn, down: true) }
    func fnUp() { modifier(.fn, down: false) }

    func tap(_ key: Key, hold: TimeInterval = 0.04) {
        self.key(key, down: true)
        Thread.sleep(forTimeInterval: hold)
        self.key(key, down: false)
    }

    /// Lets go of every modifier this process pressed, then posts fn up once
    /// more whatever the bookkeeping says.
    func releaseAll() {
        lock.lock()
        let keys = held
        lock.unlock()
        for key in keys where key != .fn { modifier(key, down: false) }
        modifier(.fn, down: false)
    }

    // MARK: Mouse

    /// AppKit screen point (origin bottom-left of the primary display) to a
    /// Core Graphics one (origin top-left).
    static func cgPoint(_ p: CGPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    func move(to appKitPoint: CGPoint) {
        let p = Self.cgPoint(appKitPoint)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    /// Moves the pointer there, lets the app notice (`settle`), then clicks,
    /// holding the button for `press` seconds.
    func click(at appKitPoint: CGPoint, settle: TimeInterval = 0.2, press: TimeInterval = 0.08) {
        move(to: appKitPoint)
        Thread.sleep(forTimeInterval: settle)
        let p = Self.cgPoint(appKitPoint)
        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)
        down?.setIntegerValueField(.mouseEventClickState, value: 1)
        down?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: press)
        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
        up?.setIntegerValueField(.mouseEventClickState, value: 1)
        up?.post(tap: .cghidEventTap)
    }
}
