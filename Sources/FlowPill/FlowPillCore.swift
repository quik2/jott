import CoreGraphics
import Foundation

// Pure math for the Jott pill (the floating dictation pebble). No AppKit or
// SwiftUI here, so it compiles into the test runner and the snapshot tool.
//
// The pill is one glass capsule that changes shape: a small pebble with a lit
// accent slot at rest, a swollen bubble on hover, a wider capsule of accent
// beads while listening, a light sweeping through the beads while
// transcribing, and a small bubble with a check when the text lands.

/// Visual state of the pill. Sizes are points; every state is a capsule
/// (corner radius = half the height).
enum FlowPillState: Equatable {
    case hidden, resting, ready, initializing, listening, handsFree, processing, success, error
    /// Idle while the speech model loads, and idle after it failed to load.
    case warmingUp, unavailable

    var size: CGSize {
        switch self {
        case .hidden, .resting, .warmingUp, .unavailable: return CGSize(width: 36, height: 8)
        case .ready: return CGSize(width: 52, height: 22)
        case .initializing, .listening, .processing: return CGSize(width: 68, height: 26)
        case .handsFree: return CGSize(width: 112, height: 26)
        case .success: return CGSize(width: 32, height: 26)
        case .error: return CGSize(width: 40, height: 26)
        }
    }

    var cornerRadius: CGFloat { size.height / 2 }

    /// Idle states (the pebble and its hover bubble) get the extended hot area.
    var isIdle: Bool {
        switch self {
        case .hidden, .resting, .ready, .warmingUp, .unavailable: return true
        default: return false
        }
    }
}

/// Where on the screen the pill lives: one of six spots, chosen by dragging
/// the pill or in Settings. Raw values are what UserDefaults `pill_position`
/// stores (and `JotPillPosition` in JotUI mirrors): never rename them.
enum FlowPillPosition: String, CaseIterable, Sendable {
    case topLeft = "top-left", topCenter = "top-center", topRight = "top-right"
    case bottomLeft = "bottom-left", bottomCenter = "bottom-center", bottomRight = "bottom-right"

    static let defaultsKey = "pill_position"

    /// Anything missing or unreadable is the default, bottom centre.
    init(storageValue: String?) {
        self = storageValue.flatMap(FlowPillPosition.init(rawValue:)) ?? .bottomCenter
    }

    /// Top spots hang the pill under the menu bar; cards and tooltips grow down.
    var isTop: Bool { self == .topLeft || self == .topCenter || self == .topRight }

    enum Column { case leading, center, trailing }

    var column: Column {
        switch self {
        case .topLeft, .bottomLeft: return .leading
        case .topCenter, .bottomCenter: return .center
        case .topRight, .bottomRight: return .trailing
        }
    }
}

/// Window placement and hit testing. All rects are AppKit screen coordinates
/// (origin bottom-left, y up).
///
/// The pill sits in a fixed column (`columnWidth`, the widest pill) at the
/// window's bottom or top edge: centred, or against the window's left or right
/// edge for the side spots. The window itself is flush with that edge of the
/// work area, so the pill's outer edge is `pillInset` from the Dock, the menu
/// bar or the side of the screen, and cards grow toward the middle.
enum FlowPillGeometry {
    /// Where the pill (and the island) may sit: above the Dock, except in a
    /// full-screen Space, where the Dock's reserved strip is empty.
    static func workArea(frame: CGRect, visibleFrame: CGRect, fullScreenSpace: Bool) -> CGRect {
        var area = visibleFrame
        let reserved = area.minY - frame.minY
        guard reserved > 0, fullScreenSpace else { return area }
        area.origin.y = frame.minY
        area.size.height += reserved
        return area
    }

    /// Transparent host window: 512 x 614.
    static let windowSize = CGSize(width: 512, height: 614)
    /// The pill's outer edge from the work area's edge (bottom, top or side).
    static let pillInset: CGFloat = 5
    /// The column the pill grows and shrinks in: as wide as the widest pill.
    static let columnWidth: CGFloat = FlowPillState.handsFree.size.width
    /// How far the pointer must move with the button down before a press on
    /// the pill becomes a drag (and no longer a click).
    static let dragThreshold: CGFloat = 4
    /// Gap between the pill and the tooltip above it.
    static let tooltipGap: CGFloat = 8
    /// Gap between the pill and a notice card above it.
    static let noticeGap: CGFloat = 10
    /// Extra width either side of the idle pebble that still counts as "on the pill".
    static let idleReach: CGFloat = 26

    static func windowFrame(workArea w: CGRect, position p: FlowPillPosition = .bottomCenter) -> CGRect {
        let x: CGFloat
        switch p.column {
        case .leading: x = w.minX + pillInset
        case .center: x = (w.midX - windowSize.width / 2).rounded()
        case .trailing: x = w.maxX - pillInset - windowSize.width
        }
        let y = p.isTop ? w.maxY - windowSize.height : w.minY
        return CGRect(x: x, y: y, width: windowSize.width, height: windowSize.height)
    }

    /// The x of the pill's centre line in a window placed for `p`.
    static func pillCenterX(window f: CGRect, position p: FlowPillPosition) -> CGFloat {
        switch p.column {
        case .leading: return f.minX + columnWidth / 2
        case .center: return f.midX
        case .trailing: return f.maxX - columnWidth / 2
        }
    }

    static func pillRect(size s: CGSize, window f: CGRect, position p: FlowPillPosition = .bottomCenter) -> CGRect {
        let y = p.isTop ? f.maxY - pillInset - s.height : f.minY + pillInset
        return CGRect(x: pillCenterX(window: f, position: p) - s.width / 2, y: y, width: s.width, height: s.height)
    }

    /// The window frame for `p` that puts a pill of `size` exactly at `pill`
    /// (the drop: the layout switches to the new spot without the pill moving,
    /// then the window springs to the spot).
    static func windowFrame(keeping pill: CGRect, position p: FlowPillPosition) -> CGRect {
        let x: CGFloat
        switch p.column {
        case .leading: x = pill.midX - columnWidth / 2
        case .center: x = pill.midX - windowSize.width / 2
        case .trailing: x = pill.midX + columnWidth / 2 - windowSize.width
        }
        let y = p.isTop ? pill.maxY + pillInset - windowSize.height : pill.minY - pillInset
        return CGRect(x: x, y: y, width: windowSize.width, height: windowSize.height)
    }

    /// The spot whose resting pill is nearest to `point` (where a drag let go).
    static func nearestPosition(to point: CGPoint, workArea w: CGRect) -> FlowPillPosition {
        let size = FlowPillState.resting.size
        func distance(_ p: FlowPillPosition) -> CGFloat {
            let r = pillRect(size: size, window: windowFrame(workArea: w, position: p), position: p)
            return hypot(r.midX - point.x, r.midY - point.y)
        }
        return FlowPillPosition.allCases.min { distance($0) < distance($1) } ?? .bottomCenter
    }

    /// The interactive area around the pill: 10 pt either side, from 8 pt
    /// beyond the pill's outer edge to a band at least 44 pt deep toward the
    /// middle of the screen. While idle it reaches a further `idleReach` each
    /// way, so the small pebble is a ~108 x 44 pt target without drawing any bigger.
    /// How often the controller hit-tests the pointer. Fast near the pill,
    /// where hover and clicks need it; slow anywhere else, so an idle Jott is
    /// not woken 30 times a second for a pointer that is nowhere near. The
    /// margin is wide enough that the pointer is seen coming before it lands.
    static let hoverFastInterval: TimeInterval = 1.0 / 30
    static let hoverSlowInterval: TimeInterval = 0.1
    static let hoverNearMargin: CGFloat = 160

    static func hoverPollInterval(pointer: CGPoint, hot: CGRect, card: CGRect?) -> TimeInterval {
        let near = hot.insetBy(dx: -hoverNearMargin, dy: -hoverNearMargin).contains(pointer)
            || (card?.insetBy(dx: -hoverNearMargin, dy: -hoverNearMargin).contains(pointer) ?? false)
        return near ? hoverFastInterval : hoverSlowInterval
    }

    static func hotRect(size: CGSize, window f: CGRect, extended: Bool,
                        position p: FlowPillPosition = .bottomCenter) -> CGRect {
        let width = size.width + 20 + (extended ? idleReach * 2 : 0)
        let height = max(44, size.height + 16)
        let pill = pillRect(size: size, window: f, position: p)
        let y = p.isTop ? pill.maxY + 8 - height : pill.minY - 8
        return CGRect(x: pill.midX - width / 2, y: y, width: width, height: height)
    }

    /// Following the cursor's display: moves under 100 pt on both axes animate, larger ones jump.
    static func shouldAnimateMove(from a: CGRect, to b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 100 && abs(a.minY - b.minY) < 100
    }

    /// Top-left point for a pop-up menu that opens 8 pt above the pill (below
    /// it for a pill at the top), clamped into `visible`.
    static func contextMenuOrigin(pill p: CGRect, menuSize s: CGSize, visible v: CGRect, below: Bool = false) -> CGPoint {
        var x = p.midX - s.width / 2
        var top = below ? p.minY - 8 : p.maxY + 8 + s.height
        x = min(max(x, v.minX + 4), v.maxX - s.width - 4)
        top = min(max(top, v.minY + s.height + 4), v.maxY - 4)
        return CGPoint(x: x, y: top)
    }
}

/// The hands-free pill's two round buttons.
enum FlowPillButton: Equatable {
    case cancel, stop

    var tooltip: String {
        switch self {
        case .cancel: return "Cancel"
        case .stop: return "Finish and paste"
        }
    }
}

/// Where the hands-free buttons are, for the controller's hover poll (SwiftUI
/// hover events never reach the non-activating panel). The views draw the
/// buttons from the same numbers.
extension FlowPillGeometry {
    /// Each button is a circle this wide...
    static let buttonDiameter: CGFloat = 20
    /// ...this far in from the end of the pill...
    static let buttonInset: CGFloat = 4
    /// ...whose target reaches this much past the drawn circle.
    static let buttonHitReach: CGFloat = 5

    static func buttonCenter(_ button: FlowPillButton, pill: CGRect) -> CGPoint {
        let offset = buttonInset + buttonDiameter / 2
        let x = button == .cancel ? pill.minX + offset : pill.maxX - offset
        return CGPoint(x: x, y: pill.midY)
    }

    /// The button under `point` on the hands-free pill in `window`, if any.
    static func handsFreeButton(at point: CGPoint, window: CGRect,
                                position: FlowPillPosition = .bottomCenter) -> FlowPillButton? {
        let pill = pillRect(size: FlowPillState.handsFree.size, window: window, position: position)
        let radius = buttonDiameter / 2 + buttonHitReach
        for button in [FlowPillButton.cancel, .stop] {
            let c = buttonCenter(button, pill: pill)
            let dx = point.x - c.x, dy = point.y - c.y
            if dx * dx + dy * dy <= radius * radius { return button }
        }
        return nil
    }
}

/// The live "beads": nine round accent jelly capsules that swell with the voice.
/// In silence they sit as small dots with a slow ripple running through them;
/// with speech each bead grows with the level, shaped by a soft centre-weighted
/// envelope and its own slow wobble, so the row looks organic rather than
/// like an equalizer.
enum FlowPillBeadMath {
    static let count = 9
    static let width: CGFloat = 3
    static let gap: CGFloat = 2.5
    static let minHeight = 3.0
    static let maxHeight = 14.0
    static let containerHeight: CGFloat = 16
    /// Peak extra height of the idle ripple, in points.
    static let rippleAmplitude = 1.25

    /// Signed distance from the centre bead.
    static func offset(index: Int, count: Int = count) -> Double {
        Double(index) - Double(count - 1) / 2
    }

    /// 1 at the centre, 0.45 at the outermost bead.
    static func envelope(index: Int, count: Int = count) -> Double {
        let half = Double(count - 1) / 2
        guard half > 0 else { return 1 }
        let d = offset(index: index, count: count) / half
        return 1 - 0.55 * d * d
    }

    /// Per-bead wobble in 0.7...1, each bead at its own slow rate.
    static func wobble(index: Int, time: Double) -> Double {
        let rate = 1.3 + 0.17 * Double((index * 5) % 7)
        let phase = Double((index * 3) % 5) / 5
        return 0.85 + 0.15 * sin(2 * .pi * (time * rate + phase))
    }

    /// The idle ripple, 0...1, travelling left to right every 1.6 s.
    static func ripple(index: Int, time: Double) -> Double {
        0.5 + 0.5 * sin(2 * .pi * (time / 1.6 - Double(index) * 0.09))
    }

    /// Bead height in points for a displayed level in 0...1.
    /// `time` nil freezes wobble and ripple (Reduce Motion).
    static func height(index: Int, level: Double, time: Double?) -> Double {
        let l = min(1, max(0, level))
        let w = time.map { wobble(index: index, time: $0) } ?? 1
        let r = time.map { ripple(index: index, time: $0) } ?? 0
        let grown = (maxHeight - minHeight) * l * envelope(index: index) * w
        return min(maxHeight, minHeight + grown + rippleAmplitude * r * (1 - l))
    }

    /// Bead opacity: quiet beads are softer, speaking beads full strength.
    static func opacity(level: Double) -> Double { 0.55 + 0.45 * min(1, max(0, level)) }
}

/// Transcribing: a soft band of light travels through the beads, lifting each
/// bead as it passes. Not a spinner: it reads as the words being gathered up.
enum FlowPillSweepMath {
    static let period = 1.25
    /// The band starts and ends this many beads beyond the row.
    static let overshoot = 2.5

    /// 0...1 brightness of bead `index` at `time`.
    static func bump(index: Int, time: Double, count: Int = FlowPillBeadMath.count) -> Double {
        var p = time.truncatingRemainder(dividingBy: period) / period
        if p < 0 { p += 1 }
        let centre = -overshoot + p * (Double(count - 1) + 2 * overshoot)
        let d = Double(index) - centre
        return exp(-d * d / 2.4)
    }

    static func height(index: Int, time: Double) -> Double {
        FlowPillBeadMath.minHeight + 5.5 * bump(index: index, time: time)
    }

    static func opacity(index: Int, time: Double) -> Double {
        0.4 + 0.6 * bump(index: index, time: time)
    }
}

/// Per-frame easing of the displayed level (~60 fps). Rises fast so the beads
/// answer the first syllable, falls slower so they settle instead of flicker.
struct FlowPillLevelSmoother {
    static let attack = 0.45
    static let release = 0.12
    private(set) var value: Double = 0

    mutating func step(toward target: Double) -> Double {
        let t = min(1, max(0, target))
        let k = t > value ? Self.attack : Self.release
        value += (t - value) * k
        if value < 0.0005 { value = 0 }
        return value
    }

    mutating func reset() { value = 0 }
}

/// Maps the app's live level (`AudioRecorder.audioLevel`, already passed
/// through `LiveAudioLevelNormalizer`) to the pill's 0...1 target.
///
/// The normalizer reports roughly 0.05-0.15 in a quiet room and 0.6-0.85
/// during speech (it keeps 8 dB of headroom above the tracked peak).
/// Subtracting a 0.12 dead zone and dividing by 0.6 keeps a quiet room at 0
/// and puts speech at 0.8-1.
enum FlowPillLevelMapping {
    static let deadZone = 0.12
    static let span = 0.6

    static func target(forNormalizedLevel level: Float) -> Double {
        guard level.isFinite else { return 0 }
        return min(1, max(0, (Double(level) - deadZone) / span))
    }
}

/// The speech engine's readiness, as the pill shows it.
enum FlowPillEngineStatus: Equatable {
    case ready, loading, failed(String)
}

/// "Getting ready": the slot fills like a slow tide. We don't know the real
/// progress, so the fill eases toward full (about 90% at 10 s) and never
/// claims to be done before the engine says so.
enum FlowPillWarmUpMath {
    static let timeConstant = 4.4
    static let minimumFill = 0.08

    static func fill(elapsed: Double) -> Double {
        max(minimumFill, 1 - exp(-max(0, elapsed) / timeConstant))
    }
}

/// Timing of the "inserted" moment: the check pops, holds, then the bubble
/// settles back to the resting pebble.
enum FlowPillSuccessTiming {
    static let hold: TimeInterval = 0.9
}

/// The error pill's head shake: three damped swings, 6 pt at most.
enum FlowPillShakeMath {
    static let amplitude = 6.0
    static let swings = 3.0

    /// Horizontal offset at progress `p` (0...1); 0 at both ends.
    static func offset(_ p: Double) -> Double {
        let t = min(1, max(0, p))
        return amplitude * sin(t * swings * 2 * .pi) * (1 - t)
    }
}
