import CoreGraphics
import Foundation

enum FlowPillCoreTests {
    static func run() {
        stateSizes()
        geometry()
        positions()
        handsFreeButtons()
        beads()
        sweep()
        smoother()
        levelMapping()
        shake()
    }

    private static func stateSizes() {
        TestSupport.expectEqual(FlowPillState.resting.size, CGSize(width: 36, height: 8))
        TestSupport.expectEqual(FlowPillState.ready.size, CGSize(width: 52, height: 22))
        TestSupport.expectEqual(FlowPillState.initializing.size, CGSize(width: 68, height: 26))
        TestSupport.expectEqual(FlowPillState.listening.size, CGSize(width: 68, height: 26))
        TestSupport.expectEqual(FlowPillState.processing.size, FlowPillState.listening.size)
        TestSupport.expectEqual(FlowPillState.handsFree.size, CGSize(width: 112, height: 26))
        TestSupport.expectEqual(FlowPillState.success.size, CGSize(width: 32, height: 26))
        TestSupport.expectEqual(FlowPillState.error.size, CGSize(width: 40, height: 26))
        TestSupport.expectEqual(FlowPillState.resting.cornerRadius, 4)
        TestSupport.expectEqual(FlowPillState.listening.cornerRadius, 13)
        TestSupport.expect(FlowPillState.resting.isIdle && FlowPillState.ready.isIdle, "Pebble and hover bubble are idle")
        TestSupport.expect(!FlowPillState.listening.isIdle, "Listening is not idle")
        // Everything the bead row needs fits inside the recording capsule with room to breathe.
        let row = CGFloat(FlowPillBeadMath.count) * FlowPillBeadMath.width
            + CGFloat(FlowPillBeadMath.count - 1) * FlowPillBeadMath.gap
        TestSupport.expect(row + 20 <= FlowPillState.listening.size.width, "Bead row fits the listening pill")
        TestSupport.expect(FlowPillBeadMath.containerHeight < FlowPillState.listening.size.height, "Beads fit vertically")
    }

    private static func geometry() {
        let workArea = CGRect(x: 0, y: 98, width: 1728, height: 986)
        let window = FlowPillGeometry.windowFrame(workArea: workArea)
        TestSupport.expectEqual(window, CGRect(x: 608, y: 98, width: 512, height: 614))
        let pill = FlowPillGeometry.pillRect(size: FlowPillState.resting.size, window: window)
        TestSupport.expectEqual(pill.minY - workArea.minY, 5)
        TestSupport.expectEqual(pill.midX, workArea.midX)
        let hot = FlowPillGeometry.hotRect(size: FlowPillState.resting.size, window: window, extended: true)
        TestSupport.expectEqual(hot.width, 36 + 20 + 52)
        TestSupport.expectEqual(hot.height, 44)
        TestSupport.expect(hot.contains(CGPoint(x: pill.minX - 30, y: pill.midY)), "Idle hot area reaches well past the pebble")
        // Hover is polled fast only with the pointer near the pill (or its notice card).
        TestSupport.expectEqual(FlowPillGeometry.hoverPollInterval(pointer: CGPoint(x: hot.midX, y: hot.midY), hot: hot, card: nil),
                                FlowPillGeometry.hoverFastInterval)
        TestSupport.expectEqual(FlowPillGeometry.hoverPollInterval(pointer: CGPoint(x: hot.maxX + 150, y: hot.maxY + 150), hot: hot, card: nil),
                                FlowPillGeometry.hoverFastInterval)
        TestSupport.expectEqual(FlowPillGeometry.hoverPollInterval(pointer: CGPoint(x: 100, y: 900), hot: hot, card: nil),
                                FlowPillGeometry.hoverSlowInterval)
        TestSupport.expectEqual(FlowPillGeometry.hoverPollInterval(pointer: CGPoint(x: 100, y: 900), hot: hot,
                                                                   card: CGRect(x: 80, y: 880, width: 40, height: 40)),
                                FlowPillGeometry.hoverFastInterval)
        TestSupport.expect(hot.contains(CGPoint(x: pill.midX, y: workArea.minY + 7)), "Hot area reaches down toward the Dock")
        TestSupport.expect(!hot.contains(CGPoint(x: pill.midX, y: pill.maxY + 40)), "Hot area stays near the pill")
        let busy = FlowPillGeometry.hotRect(size: FlowPillState.listening.size, window: window, extended: false)
        TestSupport.expectEqual(busy.width, 88)
        TestSupport.expectEqual(busy.height, 44)
        TestSupport.expect(FlowPillGeometry.shouldAnimateMove(from: window, to: window.offsetBy(dx: 60, dy: 20)), "Small moves animate")
        TestSupport.expect(!FlowPillGeometry.shouldAnimateMove(from: window, to: window.offsetBy(dx: 1728, dy: 0)), "Display changes jump")
        let menu = FlowPillGeometry.contextMenuOrigin(pill: pill, menuSize: CGSize(width: 200, height: 80),
                                                       visible: workArea)
        TestSupport.expectEqual(menu.x, pill.midX - 100)
        TestSupport.expectEqual(menu.y, pill.maxY + 88)
    }

    /// The controller's hover poll finds the hands-free buttons by geometry.
    /// The six spots: each pill edge `pillInset` from its work-area edges,
    /// nearest-spot snapping, and the drop keeping the pill where it is.
    private static func positions() {
        // A display with the Dock at the bottom and the menu bar on top.
        let work = CGRect(x: 0, y: 98, width: 1728, height: 986 - 37)
        let inset = FlowPillGeometry.pillInset
        let wide = FlowPillState.handsFree.size
        for p in FlowPillPosition.allCases {
            let window = FlowPillGeometry.windowFrame(workArea: work, position: p)
            let widest = FlowPillGeometry.pillRect(size: wide, window: window, position: p)
            let resting = FlowPillGeometry.pillRect(size: FlowPillState.resting.size, window: window, position: p)
            // Every state shares one centre line, so shape changes stay anchored.
            TestSupport.expect(resting.midX == widest.midX, "\(p): one centre line")
            if p.isTop {
                TestSupport.expect(widest.maxY == work.maxY - inset, "\(p): under the menu bar")
                TestSupport.expect(resting.maxY == widest.maxY, "\(p): hangs from its top edge")
            } else {
                TestSupport.expect(widest.minY == work.minY + inset, "\(p): above the Dock")
                TestSupport.expect(resting.minY == widest.minY, "\(p): stands on its bottom edge")
            }
            switch p.column {
            case .leading: TestSupport.expect(widest.minX == work.minX + inset, "\(p): left edge")
            case .trailing: TestSupport.expect(widest.maxX == work.maxX - inset, "\(p): right edge")
            case .center: TestSupport.expect(abs(widest.midX - work.midX) <= 0.5, "\(p): centred")
            }
            // Cards and tooltips (the rest of the window) lie toward the screen's middle.
            TestSupport.expect(work.contains(window.insetBy(dx: 0.5, dy: 0.5)) || p.column == .center,
                               "\(p): window inside the work area")
            let hot = FlowPillGeometry.hotRect(size: FlowPillState.resting.size, window: window, extended: true, position: p)
            TestSupport.expect(hot.contains(CGPoint(x: resting.midX, y: resting.midY)), "\(p): hot area covers the pill")
            TestSupport.expect(p.isTop ? hot.minY < resting.minY : hot.maxY > resting.maxY,
                               "\(p): hot area reaches toward the middle")
            // Snapping: a drop right on a spot, or a little off it, picks it.
            TestSupport.expectEqual(FlowPillGeometry.nearestPosition(to: CGPoint(x: resting.midX, y: resting.midY), workArea: work), p)
            TestSupport.expect(FlowPillGeometry.nearestPosition(
                to: CGPoint(x: resting.midX + (p.column == .trailing ? -150 : 150), y: resting.midY + (p.isTop ? -200 : 200)),
                workArea: work) == p, "\(p): a drop near the spot")
            // The drop: the new layout's window keeps a pill exactly where it is.
            let dropped = CGRect(x: 700, y: 400, width: 36, height: 8)
            let keep = FlowPillGeometry.windowFrame(keeping: dropped, position: p)
            TestSupport.expect(FlowPillGeometry.pillRect(size: dropped.size, window: keep, position: p) == dropped,
                                    "\(p): the drop does not move the pill")
        }
        // Drops in the middle of the screen go to the nearer half and side.
        TestSupport.expectEqual(FlowPillGeometry.nearestPosition(to: CGPoint(x: 300, y: 900), workArea: work), .topLeft)
        TestSupport.expectEqual(FlowPillGeometry.nearestPosition(to: CGPoint(x: 864, y: 500), workArea: work), .bottomCenter)
        TestSupport.expectEqual(FlowPillGeometry.nearestPosition(to: CGPoint(x: 1500, y: 300), workArea: work), .bottomRight)
        // Another display to the left of the main one, with negative coordinates.
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1055)
        TestSupport.expectEqual(FlowPillGeometry.nearestPosition(to: CGPoint(x: -1800, y: 1000), workArea: left), .topLeft)
        let topRight = FlowPillGeometry.windowFrame(workArea: left, position: .topRight)
        TestSupport.expectEqual(topRight.maxX, left.maxX - FlowPillGeometry.pillInset)
        TestSupport.expectEqual(topRight.maxY, left.maxY)
        // Stored values.
        TestSupport.expectEqual(FlowPillPosition(storageValue: nil), .bottomCenter)
        TestSupport.expectEqual(FlowPillPosition(storageValue: "sideways"), .bottomCenter)
        TestSupport.expectEqual(FlowPillPosition(storageValue: "top-right"), .topRight)
        TestSupport.expectEqual(FlowPillPosition.defaultsKey, "pill_position")
        // Settings (JotUI) stores the same values the pill reads.
        TestSupport.expectEqual(JotPillPosition.allCases.map(\.rawValue), FlowPillPosition.allCases.map(\.rawValue))
        for p in FlowPillPosition.allCases {
            TestSupport.expectEqual(JotPillPosition(storageValue: p.rawValue).isTop, p.isTop)
        }
        // The menu opens below a pill at the top.
        let pill = CGRect(x: 800, y: 1000, width: 36, height: 8)
        let below = FlowPillGeometry.contextMenuOrigin(pill: pill, menuSize: CGSize(width: 200, height: 80),
                                                       visible: work, below: true)
        TestSupport.expectEqual(below.y, pill.minY - 8)
        // Hands-free buttons follow the pill to a side spot.
        let side = FlowPillGeometry.windowFrame(workArea: work, position: .bottomLeft)
        let hf = FlowPillGeometry.pillRect(size: wide, window: side, position: .bottomLeft)
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: FlowPillGeometry.buttonCenter(.stop, pill: hf),
                                                                 window: side, position: .bottomLeft), .stop)
    }

    private static func handsFreeButtons() {
        let window = FlowPillGeometry.windowFrame(workArea: CGRect(x: 0, y: 98, width: 1728, height: 986))
        let pill = FlowPillGeometry.pillRect(size: FlowPillState.handsFree.size, window: window)
        let cancel = FlowPillGeometry.buttonCenter(.cancel, pill: pill)
        let stop = FlowPillGeometry.buttonCenter(.stop, pill: pill)
        // 4 pt in from each end, 20 pt circles, on the pill's centre line.
        TestSupport.expectEqual(cancel, CGPoint(x: pill.minX + 14, y: pill.midY))
        TestSupport.expectEqual(stop, CGPoint(x: pill.maxX - 14, y: pill.midY))
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: cancel, window: window), .cancel)
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: stop, window: window), .stop)
        // The target reaches 5 pt past the drawn circle, and no further.
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: CGPoint(x: cancel.x - 14.9, y: cancel.y), window: window), .cancel)
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: CGPoint(x: cancel.x - 15.1, y: cancel.y), window: window), nil)
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: CGPoint(x: stop.x + 10, y: stop.y + 10), window: window), .stop)
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: CGPoint(x: stop.x + 11, y: stop.y + 11), window: window), nil)
        // The beads between them are not a button.
        TestSupport.expectEqual(FlowPillGeometry.handsFreeButton(at: CGPoint(x: pill.midX, y: pill.midY), window: window), nil)
        TestSupport.expectEqual(FlowPillButton.cancel.tooltip, "Cancel")
        TestSupport.expectEqual(FlowPillButton.stop.tooltip, "Finish and paste")
    }

    private static func beads() {
        TestSupport.expectApproximatelyEqual(FlowPillBeadMath.envelope(index: 4), 1)
        TestSupport.expectApproximatelyEqual(FlowPillBeadMath.envelope(index: 0), 0.45)
        TestSupport.expectApproximatelyEqual(FlowPillBeadMath.envelope(index: 8), 0.45)
        // Silence: dots, at most the ripple tall.
        for i in 0..<FlowPillBeadMath.count {
            TestSupport.expectEqual(FlowPillBeadMath.height(index: i, level: 0, time: nil), FlowPillBeadMath.minHeight)
            for step in 0..<50 {
                let h = FlowPillBeadMath.height(index: i, level: 0, time: Double(step) / 25)
                TestSupport.expect(h >= 3 && h <= 4.25 + 1e-9, "Quiet bead \(i) stays a dot, got \(h)")
            }
        }
        // Full voice: the centre bead fills the container height, never exceeds it.
        TestSupport.expectEqual(FlowPillBeadMath.height(index: 4, level: 1, time: nil), 14)
        var tallest = 0.0
        for step in 0..<200 {
            for i in 0..<FlowPillBeadMath.count {
                tallest = max(tallest, FlowPillBeadMath.height(index: i, level: 1, time: Double(step) / 60))
            }
        }
        TestSupport.expect(tallest <= FlowPillBeadMath.maxHeight, "Beads never exceed the max height")
        // Louder is taller.
        TestSupport.expect(FlowPillBeadMath.height(index: 3, level: 0.8, time: nil)
                           > FlowPillBeadMath.height(index: 3, level: 0.3, time: nil), "Height follows level")
        TestSupport.expectApproximatelyEqual(FlowPillBeadMath.opacity(level: 0), 0.55)
        TestSupport.expectApproximatelyEqual(FlowPillBeadMath.opacity(level: 2), 1)
    }

    private static func sweep() {
        // The band enters from the left, so early in the cycle the first bead is the brightest.
        let early = FlowPillSweepMath.period * 0.2
        TestSupport.expect(FlowPillSweepMath.bump(index: 0, time: early) > FlowPillSweepMath.bump(index: 8, time: early),
                           "Sweep travels left to right")
        let late = FlowPillSweepMath.period * 0.8
        TestSupport.expect(FlowPillSweepMath.bump(index: 8, time: late) > FlowPillSweepMath.bump(index: 0, time: late),
                           "Sweep ends on the right")
        // At the cycle seam the band is off the row, so the loop restarts invisibly.
        TestSupport.expect(FlowPillSweepMath.bump(index: 0, time: 0) < 0.1, "Band starts beyond the row")
        TestSupport.expectApproximatelyEqual(FlowPillSweepMath.bump(index: 3, time: 0.4),
                                             FlowPillSweepMath.bump(index: 3, time: 0.4 + FlowPillSweepMath.period))
        TestSupport.expect(FlowPillSweepMath.height(index: 4, time: FlowPillSweepMath.period / 2) > 8.4, "Lifted bead")
    }

    private static func smoother() {
        var s = FlowPillLevelSmoother()
        TestSupport.expectApproximatelyEqual(s.step(toward: 1), 0.45)
        for _ in 0..<60 { _ = s.step(toward: 1) }
        TestSupport.expectApproximatelyEqual(s.value, 1, accuracy: 0.001)
        // Falls more slowly than it rises.
        let afterOneFall = s.step(toward: 0)
        TestSupport.expectApproximatelyEqual(afterOneFall, 0.88, accuracy: 0.001)
        for _ in 0..<200 { _ = s.step(toward: 0) }
        TestSupport.expectEqual(s.value, 0)
        TestSupport.expectApproximatelyEqual(s.step(toward: 5), 0.45)
    }

    private static func levelMapping() {
        TestSupport.expectEqual(FlowPillLevelMapping.target(forNormalizedLevel: 0), 0)
        TestSupport.expectEqual(FlowPillLevelMapping.target(forNormalizedLevel: 0.12), 0)
        TestSupport.expect(FlowPillLevelMapping.target(forNormalizedLevel: 0.15) < 0.06, "Quiet-room levels keep the beads as dots")
        TestSupport.expect(FlowPillLevelMapping.target(forNormalizedLevel: 0.65) > 0.85, "Typical speech nearly fills")
        TestSupport.expectEqual(FlowPillLevelMapping.target(forNormalizedLevel: 1), 1)
        TestSupport.expectEqual(FlowPillLevelMapping.target(forNormalizedLevel: .nan), 0)
    }

    private static func shake() {
        TestSupport.expectApproximatelyEqual(FlowPillShakeMath.offset(0), 0)
        TestSupport.expectApproximatelyEqual(FlowPillShakeMath.offset(1), 0)
        var peak = 0.0
        for i in 0...100 { peak = max(peak, abs(FlowPillShakeMath.offset(Double(i) / 100))) }
        TestSupport.expect(peak > 3 && peak <= FlowPillShakeMath.amplitude, "Shake peaks under 6 pt, got \(peak)")
    }
}
