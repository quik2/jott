import AppKit
import SwiftUI

// `make island-click`: the real island window (IslandController, its panel
// and hosting view) placed on a stand-in work area off screen, clicked with
// mouse events delivered the way the window server delivers them (posted to
// the app's event queue, naming the window), while Jott is a
// background app and the panel is not key. The closed capsule must open on
// a click at rest, after hovering and just beside it, and on this Mac's
// screen it must sit above a visible Dock. Exits 1 otherwise.

/// The app's helpers the controller asks, without Accessibility.
@MainActor final class ScreenContextReader {
    static let shared = ScreenContextReader()
    enum FieldKind { case text, none, unknown }
    func focusedFieldKind(pid: pid_t, bundleIdentifier: String?, _ done: @escaping (FieldKind) -> Void) { done(.unknown) }
}

enum AppKindTable {
    static func kind(forBundleIdentifier id: String?) -> AppKind { .work }
}

extension UserDefaults {
    @objc dynamic var pill_position: String? { string(forKey: FlowPillPosition.defaultsKey) }
}

@main
struct IslandClickCheck {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let services = JotServices(history: MockHistory([]), dictionary: MockDictionary([]), settings: MockSettings(),
                                   permissions: MockPermissions(microphone: .granted, accessibility: .granted),
                                   activity: MockActivity(), inputLevel: MockInputLevel(), openURL: { _ in })
        let model = IslandModel(services: services)
        let controller = IslandController(model: model)
        controller.workArea = { _ in CGRect(x: -30_000, y: -30_000 + 80, width: 1728, height: 1000) }
        controller.loadPosition = { .bottomCenter }
        controller.show()
        Task { @MainActor in
            var failed = false
            @MainActor func check(_ name: String, _ ok: Bool) { print("\(ok ? "ok  " : "FAIL") \(name)"); failed = failed || !ok }
            guard let panel = NSApp.windows.first(where: { $0 is IslandPanel }) else { print("no island window"); exit(1) }
            try? await Task.sleep(for: .seconds(1))
            /// The capsule's centre on the global display grid (top-left origin).
            @MainActor func capsule() -> CGPoint {
                let f = panel.frame
                let primary = NSScreen.screens.first?.frame.height ?? 0
                return CGPoint(x: f.midX, y: primary - (f.minY + model.bottomPad + model.shapeSize.height / 2))
            }
            /// A click as AppKit receives one from the window server: the
            /// event names the window and carries the point in it; AppKit
            /// then does everything a real click does (first mouse in an
            /// inactive app, hit-testing, the view's mouseDown and mouseUp).
            /// Off screen, the window server itself cannot route a CGEvent here.
            @MainActor func click(at p: CGPoint) async {
                let primary = NSScreen.screens.first?.frame.height ?? 0
                let inWindow = CGPoint(x: p.x - panel.frame.minX, y: primary - p.y - panel.frame.minY)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let e = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    NSApp.postEvent(e, atStart: false)
                    try? await Task.sleep(for: .milliseconds(60))
                }
                try? await Task.sleep(for: .seconds(0.8))
            }
            check("the panel is not key at rest", !panel.isKeyWindow)
            await click(at: capsule())
            check("a click on the resting capsule opens the island", model.isOpen)
            controller.close()
            try? await Task.sleep(for: .seconds(1))
            model.hovering = true
            try? await Task.sleep(for: .seconds(0.5))
            await click(at: capsule())
            check("a click on the hovered capsule opens the island", model.isOpen)
            controller.close()
            try? await Task.sleep(for: .seconds(1))
            // Just off the capsule, still inside its 120×36 target.
            var near = capsule(); near.x += 40
            await click(at: near)
            check("a click beside the capsule (inside its target) opens the island", model.isOpen)
            // Where it sits on this Mac's real screen: above a visible Dock,
            // which is a level up and would take every click.
            if let screen = NSScreen.main {
                let work = FlowPillController.effectiveWorkArea(for: screen)
                check("on this screen the capsule sits above the Dock (work area from \(Int(work.minY)), Dock up to \(Int(screen.visibleFrame.minY)))",
                      work.minY >= screen.visibleFrame.minY)
            }
            print(failed ? "FAIL: a real click does not open the island" : "ok")
            exit(failed ? 1 : 0)
        }
        app.run()
    }
}
