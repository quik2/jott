import AppKit
import SwiftUI

// `--screen island`: the island on sample data, over a stand-in app.
//   --island STATE         one state (see IslandPreview.states)
//   --island-all DIR       render every state into DIR and quit (--backdrop image:PATH for the prototype's)
//   --shot PATH            render the one state into PATH and quit
// Renders in an off-screen window of this process (Liquid Glass needs the
// window server); captures only that window, never the screen.

@MainActor
enum IslandPreview {
    /// The prototype's states (build-v5/proto-<state>.png pairs with each),
    /// then a few it has no shot of.
    static let states = [
        "rest", "hover", "hover-hint", "listening", "polishing", "open", "mic", "polish",
        "polish-download", "here", "here-other", "here-kind", "all", "all-shortcut", "all-words", "search-setting",
        "search-toggle", "search-history", "search-more", "search-teach", "search-tell", "search-cant", "search-add",
        "search-nothing", "toast", "chips-focus", "claude",
        "hands-free", "peek-copied", "peek-not-caught", "blocker", "secure-lock", "search-unavailable",
        "open-listening", "reduce-transparency", "top",
        "all-dictation", "all-shortcut-recording", "all-macros", "all-hands-free", "search-enter", "search-macro",
        "search-hands-free", "search-paste-last", "search-quit", "search-reading", "search-timeout",
    ]
    /// `--island-states a,b`: only these (with `--island-all`).
    nonisolated(unsafe) static var only: [String]?

    /// The prototype's crop: 600×520, the baseline 30 pt above the bottom.
    static let windowSize = CGSize(width: 600, height: 520)
    static let baseline: CGFloat = 30
    /// New sample data for each capture (some states change it).
    static var freshServices: () -> JotServices = { fatalError("set by the preview") }

    /// `--island-hit`: the closed pill's click target, as the app sizes its
    /// window at rest (`IslandGeometry.restHitTarget`), off screen. Asks the
    /// hosting view what a click hits on a grid over the whole window and
    /// exits 1 unless every point lands on the island (a point that hits
    /// nothing is a click the island drops).
    static func runHitTest(services: JotServices) {
        let size = IslandGeometry.restHitTarget
        let model = IslandModel(services: services)
        model.windowSize = size
        model.anchorX = size.width / 2
        model.bottomPad = 1
        model.fixedTime = 0
        let w = NSWindow(contentRect: CGRect(x: -30_000, y: -30_000, width: size.width, height: size.height),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: IslandRootView(model: model))
        w.contentView = host
        w.orderFrontRegardless()
        Task { @MainActor in
            var failed = false
            for (name, set) in [("rest", { model.pill = .rest }), ("hover", { model.hovering = true }),
                                ("listening", { model.hovering = false; model.pill = .listening(handsFree: false, micReady: true) }),
                                ("peek", { model.pill = .rest; model.peek = .copied })] as [(String, () -> Void)] {
                set()
                try? await Task.sleep(for: .seconds(0.6))
                host.layoutSubtreeIfNeeded()
                var hits = 0, total = 0
                for ix in 0..<24 {
                    for iy in 0..<6 {
                        let p = CGPoint(x: (CGFloat(ix) + 0.5) * size.width / 24, y: (CGFloat(iy) + 0.5) * size.height / 6)
                        total += 1
                        if host.hitTest(p) != nil { hits += 1 }
                    }
                }
                print("\(name): \(hits)/\(total) points of the \(Int(size.width))×\(Int(size.height)) target take the click")
                failed = failed || hits < total
            }
            print(failed ? "FAIL: clicks in the pill's target would be dropped" : "ok")
            exit(failed ? 1 : 0)
        }
    }

    /// `--island-perf`: open and fold the real card 6 times off screen and
    /// print the main thread's busy time per run-loop pass (budget 8.3 ms at
    /// 120 Hz). `--island-frames DIR`: frame strips of the open and the fold.
    static func runPerf(services: JotServices, frames: String?) {
        let services = islandServices(services)
        let (window, model) = makeWindow(services: services, backdrop: "text", offscreen: true)
        model.fixedTime = nil
        var busy: [Double] = []
        var phase = "idle"
        var slow: [String: [Int]] = [:]
        var recording = false
        var restWakes = 0
        var countingRest = false
        var start: CFTimeInterval = 0
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue,
                                                         true, 0) { _, activity in
            if activity == .afterWaiting {
                start = CACurrentMediaTime()
                if countingRest { restWakes += 1 }
            }
            else if recording, start > 0 {
                let ms = (CACurrentMediaTime() - start) * 1000
                busy.append(ms)
                if ms > 8.33 { slow[phase, default: []].append(Int(ms)) }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            // At rest nothing may schedule frames: count main-thread wakeups
            // over 3 s with the island just shown and untouched (as after launch).
            countingRest = true
            try? await Task.sleep(for: .seconds(3))
            countingRest = false
            if let dir = frames {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                for (name, change) in [("open", { model.open() }), ("panel", { model.show(.mic) }),
                                       ("all", { model.show(.all) }), ("fold", { model.close() })] as [(String, () -> Void)] {
                    change()
                    let t0 = CACurrentMediaTime()
                    var i = 0
                    while CACurrentMediaTime() - t0 < 0.5 {
                        capture(window, to: String(format: "%@/%@-%02d-%03dms.png", dir, name, i, Int((CACurrentMediaTime() - t0) * 1000)))
                        i += 1
                        try? await Task.sleep(for: .milliseconds(25))
                    }
                    try? await Task.sleep(for: .seconds(0.4))
                }
                exit(0)
            }
            for _ in 0..<6 {
                recording = true
                phase = "open"
                model.open()
                try? await Task.sleep(for: .seconds(0.6))
                phase = "panel"
                model.show(.here)
                try? await Task.sleep(for: .seconds(0.6))
                phase = "fold"
                model.close()
                try? await Task.sleep(for: .seconds(0.5))
                recording = false
                try? await Task.sleep(for: .seconds(0.2))
            }
            // Typing in the field: main-thread time per keystroke, from the
            // keystroke to the next idle run loop (search, layout, render).
            model.open()
            try? await Task.sleep(for: .seconds(0.6))
            var keyMs: [Double] = []
            for ch in "saturday morning" {
                let t0 = CACurrentMediaTime()
                model.query.append(ch)
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(1))
                window.displayIfNeeded()
                keyMs.append((CACurrentMediaTime() - t0) * 1000)
                try? await Task.sleep(for: .milliseconds(120))
            }
            keyMs.sort()
            print(String(format: "typing (%d entries): per keystroke ms median %.1f, max %.1f",
                         services.history.entries.count, keyMs[keyMs.count / 2], keyMs.last ?? 0))
            busy.sort()
            func pct(_ p: Double) -> Double { busy.isEmpty ? 0 : busy[min(busy.count - 1, Int(Double(busy.count) * p))] }
            print(String(format: "island main-thread busy per pass ms: median %.2f p95 %.2f p99 %.2f max %.2f (n=%d); over 8.33: %d",
                         pct(0.5), pct(0.95), pct(0.99), busy.last ?? 0, busy.count, busy.filter { $0 > 8.33 }.count))
            print("over budget by phase (ms): \(slow)")
            // The sleeps above wake the run loop a few times themselves.
            print("rest: \(restWakes) main-thread wakeups in 3 s \(restWakes <= 6 ? "(ok)" : "(FAIL: something runs at rest)")")
            _ = window
            exit(restWakes <= 6 ? 0 : 1)
        }
    }

    static func run(services: JotServices, state: String, backdrop: String?, shot: String?, all: String?,
                    background: Bool) {
        if let dir = all {
            Task { @MainActor in
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                for name in only ?? states {
                    let services = islandServices(freshServices(), polish: name == "polish-download" ? "downloading" : "ready")
                    let (window, model) = makeWindow(services: services, backdrop: backdrop ?? "text", offscreen: true)
                    apply(name, to: model, services: services)
                    try? await Task.sleep(for: .seconds(settle(name)))
                    capture(window, to: "\(dir)/\(name).png")
                    model.close()
                    window.orderOut(nil)
                }
                print("wrote island states to \(dir)")
                exit(0)
            }
            return
        }
        let services = islandServices(services, polish: state == "polish-download" ? "downloading" : "ready")
        let (window, model) = makeWindow(services: services, backdrop: backdrop ?? "text", offscreen: shot != nil || background)
        apply(state, to: model, services: services)
        if let shot {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(settle(state)))
                capture(window, to: shot)
                exit(0)
            }
        }
    }

    /// How long a state takes to settle before its capture.
    static func settle(_ name: String) -> Double {
        switch name {
        case "listening", "open-listening": return 1.9
        case "polishing": return 1.6
        case "toast": return 2.2
        case "search-reading": return 1.2
        case "search-timeout": return 5.6
        case "search-more", "here-kind": return 1.6
        default: return name.hasPrefix("search") || name == "claude" ? 1.5 : 1.0
        }
    }

    // MARK: Sample data (the prototype's)

    static let slack = "com.tinyspeck.slackmacgap", messages = "com.apple.MobileSMS", mail = "com.apple.mail"
    static let notes = "com.apple.Notes", claude = "com.anthropic.claudefordesktop", cursor = "com.todesktop.230313mzl4w4u92"

    static func kind(_ id: String?) -> AppKind {
        switch id {
        case slack?: return .work
        case messages?: return .personal
        case mail?: return .email
        case claude?, cursor?: return .aiAndCode
        default: return .other
        }
    }

    /// The prototype's history, words and microphones, on a fixed Wednesday.
    static func islandServices(_ base: JotServices, polish: String = "ready") -> JotServices {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 10, minute: 7))!
        func at(_ daysAgo: Int, _ h: Int = 14, _ m: Int = 0) -> Date {
            cal.date(byAdding: .day, value: -daysAgo, to: cal.date(bySettingHour: h, minute: m, second: 0, of: now)!)!
        }
        let rows: [(Int, Int, Int, String, String, String)] = [
            (0, 9, 42, "Slack", slack, "Yes please, Saturday morning works."),
            (1, 18, 0, "Messages", messages, "Are we still on for Saturday brunch? I can book for 11."),
            (1, 11, 0, "Mail", mail, "Thanks for the note, I\u{2019}ll send the deck over by Friday."),
            (2, 16, 0, "Notes", notes, "Pick up oat milk, coffee filters and batteries."),
            (2, 10, 0, "Claude", claude, "Refactor the settings panel so every row expands in place."),
            (3, 15, 0, "Slack", slack, "Can we push the launch review to Saturday instead?"),
            (4, 12, 0, "Cursor", cursor, "Add a spring to the selection highlight so it slides."),
            (5, 19, 0, "Messages", messages, "Running ten minutes late, save me a seat."),
            (6, 9, 0, "Mail", mail, "Looping in Priya for the pricing question."),
            (7, 20, 0, "Messages", messages, "Saturday works, see you at ten."),
            (8, 8, 0, "Notes", notes, "Book the climbing gym for Saturday afternoon."),
        ]
        let entries = rows.map { r in
            DictationEntry(date: at(r.0, r.1, r.2), text: r.5, appName: r.3, appBundleID: r.4,
                           audioSeconds: Double(DictationEntry.countWords(r.5)) / 2.5)
        }
        let settings = base.settings
        if let s = settings as? MockSettings {
            s.microphones = [MicrophoneDevice(id: "airpods", name: "AirPods Pro", link: .bluetooth),
                             MicrophoneDevice(id: "builtin", name: "MacBook Pro Microphone", link: .builtIn),
                             MicrophoneDevice(id: "studio", name: "Studio Display Microphone", link: .usb)]
            s.selectedMicrophoneID = "builtin"
        }
        settings.setStyle(.veryCasual, for: .personal)
        for k in [AppKind.work, .email, .aiAndCode, .other] { settings.setStyle(.casual, for: k) }
        return JotServices(history: MockHistory(entries),
                           dictionary: MockDictionary(["Tailscale", "Linear", "Mbapp\u{E9}", "TestFlight", "Ana\u{EF}s", "Postgres",
                                                       "Figma", "Okonkwo", "SwiftUI", "Priya Raman"]),
                           settings: settings, permissions: base.permissions, activity: base.activity,
                           inputLevel: base.inputLevel, firstName: "Alex", now: { now }, openURL: { _ in },
                           updates: nil, polish: MockPolish(state: polish))
    }

    // MARK: Window

    static func makeWindow(services: JotServices, backdrop: String, offscreen: Bool) -> (NSWindow, IslandModel) {
        let model = IslandModel(services: services)
        model.windowSize = windowSize
        model.anchorX = windowSize.width / 2
        model.bottomPad = baseline
        model.maxHeight = IslandMetric.maxHeight
        model.fixedTime = 0.35
        model.actions.close = { [weak model] in model?.close() }
        model.actions.copy = { text in NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
        model.actions.kindOf = { kind($0) }
        model.pasteTarget = IslandPasteTarget(appName: "Slack", bundleID: slack, canPaste: true)
        let origin = offscreen ? CGPoint(x: -30_000, y: -30_000)
            : CGPoint(x: (NSScreen.main?.visibleFrame.midX ?? 800) - windowSize.width / 2, y: NSScreen.main?.visibleFrame.minY ?? 80)
        let w = IslandPreviewWindow(contentRect: CGRect(origin: origin, size: windowSize),
                                    styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.hasShadow = false
        w.contentView = NSHostingView(rootView: ZStack(alignment: .bottom) {
            IslandBackdrop(kind: backdrop)
            IslandRootView(model: model)
        }
        .frame(width: windowSize.width, height: windowSize.height))
        w.orderFrontRegardless()
        if !offscreen { w.makeKey() }
        return (w, model)
    }

    /// `CGWindowListCreateImage` is marked unavailable in Swift; it still
    /// works and is used here only on this process's own window.
    private typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let grab: WindowImageFn = unsafeBitCast(
        dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")!, to: WindowImageFn.self)

    static func capture(_ w: NSWindow, to path: String) {
        // Own window only (kCGWindowListOptionIncludingWindow), best resolution, no shadow.
        guard let image = grab(.null, 1 << 3, UInt32(w.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("capture failed: \(path)")
            return
        }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    // MARK: States

    static func apply(_ name: String, to m: IslandModel, services: JotServices) {
        // The prototype's pointer: 300 pt above the baseline, or high above
        // the tall panels.
        let low = CGPoint(x: windowSize.width / 2, y: windowSize.height - baseline - 300)
        let high = CGPoint(x: windowSize.width / 2, y: windowSize.height - baseline - 666)
        m.pointer = ["mic", "here", "here-other", "here-kind", "all", "all-shortcut", "all-words", "search-more", "claude"]
            .contains(name) ? high : low
        func type(_ q: String) { m.open(); Task { @MainActor in try? await Task.sleep(for: .milliseconds(250)); m.query = q } }
        func later(_ s: Double, _ body: @escaping () -> Void) {
            Task { @MainActor in try? await Task.sleep(for: .seconds(s)); body() }
        }
        switch name {
        case "rest": m.pill = .rest
        case "hover": m.hovering = true
        case "hover-hint": m.hovering = true; m.showsHint = true
        case "listening":
            m.voiceLevel = 0.75; m.pill = .listening(handsFree: false, micReady: true)
        case "hands-free":
            m.voiceLevel = 0.6; m.pill = .listening(handsFree: true, micReady: true)
        case "polishing":
            m.pill = .listening(handsFree: false, micReady: true)
            later(1.3) { m.pill = .processing }
        case "open": m.open()
        case "mic": m.open(.mic)
        case "polish": m.open(.polish)
        case "polish-download": services.polish?.mode = .max; m.open(.polish)
        case "here": m.open(.here)
        case "here-other": m.open(.here); m.toggleExpanded("other", depth: 0)
        case "here-kind":
            m.open(.here); m.toggleExpanded("other", depth: 0)
            later(0.5) { m.toggleExpanded("kind-personal", depth: 1) }
        case "all": m.open(.all)
        case "all-shortcut": m.open(.all); m.toggleExpanded("shortcut", depth: 0)
        case "all-words": m.open(.all); m.toggleExpanded("words", depth: 0)
        case "search-setting": type("email")
        case "search-toggle": type("sounds")
        case "search-history": type("saturday")
        case "search-more": type("saturday"); later(0.6) { m.openMore() }
        case "search-teach": type("jott not jot")
        case "search-tell": type("formal in email")
        case "search-cant": type("no exclamation marks")
        case "search-add": type("quokkr")
        case "search-nothing": type("zebra")
        case "search-unavailable": services.polish?.mode = .off; type("jott not jot")
        case "claude": type("claude")
        case "toast": type("formal in email"); later(1.2) { _ = m.runHighlighted() }
        case "chips-focus": m.open(); _ = m.handle(.up)
        case "peek-copied": m.peek = .copied
        case "peek-not-caught": m.peek = .notCaught(retry: true)
        case "blocker": m.blocker = .accessibility; m.hovering = true
        case "secure-lock": m.blocker = .secureInput(appName: "Terminal"); m.hovering = true
        case "open-listening": m.open(); m.voiceLevel = 0.7; m.pill = .listening(handsFree: false, micReady: true)
        case "reduce-transparency": m.reduceTransparencyOverride = true; m.open(.here)
        case "top": m.growsDown = true; m.open(.mic)
        case "all-dictation": m.open(.all); m.highlight = "voiceMacros"
        case "all-shortcut-recording": m.open(.all); m.toggleExpanded("shortcut", depth: 0); m.highlight = "shortcut"
        case "all-macros": m.open(.all); m.toggleExpanded("voiceMacros", depth: 0)
        case "all-hands-free": m.open(.all); m.toggleExpanded("handsFree", depth: 0)
        case "search-enter": type("enter")
        case "search-macro": type("macro")
        case "search-hands-free": type("hands free")
        case "search-paste-last": type("paste last")
        case "search-quit": type("quit")
        case "search-reading", "search-timeout": type(MockPolish.slowLine)
        default: m.open()
        }
    }
}

/// Borderless window that can take keys when shown on screen (interactive
/// preview); the off-screen captures never become key.
final class IslandPreviewWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// A stand-in app behind the island: a document, a dark editor or a photo.
struct IslandBackdrop: View {
    var kind: String

    var body: some View {
        if kind.hasPrefix("image:"), let image = NSImage(contentsOfFile: String(kind.dropFirst(6))) {
            Image(nsImage: image).resizable()
        } else if let view = PreviewBackdrop.viewFor(kind) {
            view
        } else {
            Color.white
        }
    }
}
