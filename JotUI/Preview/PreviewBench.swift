import AppKit
import SwiftUI

// `--bench`: measures how long the main thread is busy after each thing a
// person does in the main window (switch page, scroll History, move the
// pointer), prints the numbers and quits. Pair with `--state huge`.
// A run-loop observer adds up the time between waking and going back to
// sleep, so the number is everything the app does for that one action:
// SwiftUI's update, layout, drawing and anything queued by onAppear.

@MainActor
final class PreviewBusyMeter {
    private var observer: CFRunLoopObserver?
    private var busySince: Double?
    private(set) var busy = 0.0
    /// The first stretch of work: how long until the action's first frame.
    private(set) var first = 0.0

    init() {
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CACurrentMediaTime()
                if activity == .afterWaiting {
                    self.busySince = now
                } else if let since = self.busySince {
                    self.busy += now - since
                    if self.first == 0 { self.first = now - since }
                    self.busySince = nil
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Main-thread CPU milliseconds from now until `settle` has passed
    /// (`first` is the wall time until the run loop first goes idle).
    func measure(settle: Duration = .milliseconds(350), _ action: () -> Void) async -> Double {
        busy = 0
        first = 0
        busySince = CACurrentMediaTime()
        let cpu0 = Self.threadCPU()
        action()
        try? await Task.sleep(for: settle)
        return (Self.threadCPU() - cpu0) * 1000
    }

    /// CPU time of the calling thread (always the main thread here).
    static func threadCPU() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }
}

@MainActor
enum PreviewBench {
    static func run(_ controller: JotMainWindowController) async {
        guard let window = controller.window else { return }
        let state = controller.state
        let meter = PreviewBusyMeter()
        // In front of everything, so other windows never pause its drawing.
        window.level = .floating
        window.orderFrontRegardless()
        try? await Task.sleep(for: .seconds(1.5))
        // BENCH_ONLY=switch|scroll|pointer runs one part (for profiling it alone).
        let only = ProcessInfo.processInfo.environment["BENCH_ONLY"]
        func runs(_ part: String) -> Bool { only == nil || only == part }

        // Page switches: six rounds through the pages. The first round is cold.
        let order: [JotSection] = [.dictionary, .home]
        var results: [JotSection: [(first: Double, total: Double)]] = [:]
        for _ in 0..<(runs("switch") ? 6 : 0) {
            for section in order {
                let ms = await meter.measure { state.section = section }
                results[section, default: []].append((meter.first * 1000, ms))
            }
        }
        if runs("switch") { print("BENCH page switch, ms: until first idle (wall) cold | warm median; main-thread CPU in 350 ms cold | warm median")
        for section in order {
            let all = results[section] ?? []
            let warm = Array(all.dropFirst())
            print(String(format: "  %-10@ %7.1f | %7.1f    %7.1f | %7.1f", section.rawValue as NSString,
                         all.first?.first ?? 0, median(warm.map(\.first)), all.first?.total ?? 0, median(warm.map(\.total))))
        } }

        // Scroll History on Home, 60 pt a step (a brisk trackpad flick).
        state.section = .home
        try? await Task.sleep(for: .milliseconds(600))
        if runs("scroll"), let scroll = scrollView(in: window.contentView) {
            var steps: [Double] = []
            for i in 1...150 {
                let ms = await meter.measure(settle: .milliseconds(20)) {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(i) * 60))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                steps.append(ms)
            }
            report("scroll step", steps)
        }

        // Pointer moving over the page.
        if runs("pointer"), let view = window.contentView {
            var moves: [Double] = []
            for i in 0..<150 {
                let p = NSPoint(x: 300 + Double(i % 50) * 8, y: 200 + Double(i % 30) * 6)
                let ms = await meter.measure(settle: .milliseconds(12)) {
                    if let e = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(p, to: nil),
                                                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: 0, pressure: 0) {
                        window.sendEvent(e)
                    }
                }
                moves.append(ms)
            }
            report("pointer move", moves)
        }
        NSApp.terminate(nil)
    }

    private static func report(_ name: String, _ values: [Double]) {
        let sorted = values.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let over = values.filter { $0 > 8.3 }.count
        print(String(format: "BENCH %@ (main-thread CPU): median %.2f ms, p95 %.2f ms, max %.1f ms, %d of %d over 8.3 ms",
                     name as NSString, median(values), p95, sorted.last ?? 0, over, values.count))
    }

    private static func median(_ v: [Double]) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[s.count / 2]
    }

    private static func scrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let s = view as? NSScrollView, s.documentView != nil { return s }
        for sub in view.subviews { if let s = scrollView(in: sub) { return s } }
        return nil
    }
}
