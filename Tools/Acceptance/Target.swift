import AppKit

/// The runner's own paste target: a small window with a text view, placed
/// in the top-left corner (away from the pill and from Jott's window). Jott
/// pastes into whatever app is in front, so before each scenario this window
/// is made frontmost and key; nothing is ever pasted into another app.
@MainActor
final class PasteTarget {
    let window: NSWindow
    let textView: NSTextView

    init() {
        let screen = NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: screen.minX + 24, y: screen.maxY - 24 - 280, width: 460, height: 280)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.title = "Jott acceptance: paste target"
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: CGRect(origin: .zero, size: frame.size))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        textView = QuietTextView(frame: scroll.bounds)
        textView.autoresizingMask = [.width]
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        scroll.documentView = textView
        window.contentView = scroll
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        // Every change, with the time, to stderr: when text arrives is evidence.
        NotificationCenter.default.addObserver(forName: NSText.didChangeNotification, object: textView, queue: .main) { [weak textView] _ in
            MainActor.assumeIsolated {
                guard let textView else { return }
                log(String(format: "    [target %.2f] %d chars: %@", ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000),
                           textView.string.count, String(textView.string.suffix(30))))
            }
        }
    }

    var text: String { textView.string }

    func clear() { textView.string = "" }

    var isFrontmostAndKey: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            && window.isKeyWindow && window.firstResponder === textView
    }

    /// The text view's centre in AppKit screen coordinates.
    var clickPoint: CGPoint {
        let f = window.frame
        return CGPoint(x: f.midX, y: f.minY + 60)
    }
}

/// Esc in a text view opens the completion list; the scenarios press Esc
/// while Jott does not take it (a hold dictation), so it must do nothing here.
final class QuietTextView: NSTextView {
    override func complete(_ sender: Any?) {}
    override func cancelOperation(_ sender: Any?) {}
}

/// Thread-safe access to the target from the scenario thread.
enum Target {
    @MainActor static var shared: PasteTarget!

    static func onMain<T: Sendable>(_ body: @MainActor @Sendable () -> T) -> T {
        if Thread.isMainThread { return MainActor.assumeIsolated(body) }
        return DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    static var text: String { onMain { shared.text } }

    static func clear() { onMain { shared.clear() } }

    /// Makes the target frontmost and key. Activation goes through Launch
    /// Services (`open` on this runner's own bundle), never through a click,
    /// so a click can never land in another app's window.
    @discardableResult
    static func focus() -> Bool {
        for _ in 0..<4 {
            if onMain({ shared.isFrontmostAndKey }) { return true }
            onMain {
                NSApp.activate()
                shared.window.makeKeyAndOrderFront(nil)
                shared.window.makeFirstResponder(shared.textView)
            }
            Thread.sleep(forTimeInterval: 0.15)
            if onMain({ shared.isFrontmostAndKey }) { return true }
            do {
                Session.run("/usr/bin/open", ["-a", Bundle.main.bundleURL.path])
                Thread.sleep(forTimeInterval: 0.4)
                onMain {
                    shared.window.makeKeyAndOrderFront(nil)
                    shared.window.makeFirstResponder(shared.textView)
                }
            }
        }
        let ok = onMain { shared.isFrontmostAndKey }
        if !ok {
            let why = onMain { () -> String in
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"
                return "frontmost \(front), key \(shared.window.isKeyWindow)"
            }
            log("  focus failed: \(why)")
        }
        return ok
    }

    /// Waits until the text stops changing and is non-empty, or `timeout`.
    static func waitForText(timeout: TimeInterval, settle: TimeInterval = 0.4) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var last = text
        var stableSince = Date()
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            let now = text
            if now != last { last = now; stableSince = Date() }
            if !now.isEmpty, Date().timeIntervalSince(stableSince) >= settle { return now }
        }
        return text
    }
}
