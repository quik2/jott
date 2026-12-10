import AppKit

/// A second paste target in a second app (`JotAcceptanceOther.app`, the
/// runner's executable under another bundle ID): a small window whose text
/// is written to a file ten times a second, so the runner can check that
/// nothing was typed into it.
@MainActor
enum OtherWindow {
    static var window: NSWindow?
    static var textView: NSTextView?

    static func run(output: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        RunnerMain.installMenu()
        let screen = NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = CGRect(x: screen.minX + 24, y: screen.maxY - 24 - 280 - 40 - 160, width: 360, height: 160)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Jott acceptance: other app"
        let textView = QuietTextView(frame: CGRect(origin: .zero, size: frame.size))
        textView.isRichText = false
        window.contentView = textView
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(textView)
        self.window = window
        self.textView = textView
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                try? (textView.string).write(to: output, atomically: true, encoding: .utf8)
                // Keep the text view focused whenever this app is in front.
                if window.isKeyWindow, window.firstResponder !== textView { window.makeFirstResponder(textView) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        app.run()
        exit(0)
    }
}
