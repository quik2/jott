import SwiftUI

/// A faithful, self-contained replica of the floating pill (Sources/FlowPill),
/// for setup's "Try it" step. Same sizes, black fill, #30302f border, 10 white
/// bars, lavender spinner. Kept separate so JotUI builds without the engine.
struct JotMiniPill: View {
    var phase: DictationPhase
    var level: Double

    @Environment(\.jotReduceMotion) private var reduceMotion

    private var size: CGSize {
        switch phase {
        case .idle: return CGSize(width: 40, height: 8)
        case .listening: return CGSize(width: 73, height: 30)
        case .processing: return CGSize(width: 98, height: 30)
        }
    }

    var body: some View {
        let radius: CGFloat = phase == .idle ? 6 : 22.5
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(phase == .idle ? Color.black.opacity(0.5) : Color.black)
            shape.strokeBorder(phase == .idle ? Color.white.opacity(0.5) : JotColor.pillBorder, lineWidth: 1)
            content
        }
        .frame(width: size.width, height: size.height)
        // The real pill uses a 100 ms curve for size; a critically damped spring
        // reads the same at this scale and can be interrupted mid-press.
        .animation(reduceMotion ? JotMotion.reduced : .spring(response: 0.28, dampingFraction: 1), value: phase)
        .accessibilityElement()
        .accessibilityLabel("Jott dictation bar")
        .accessibilityValue(phase == .listening ? "Listening" : phase == .processing ? "Working" : "Ready")
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .idle:
            EmptyView()
        case .listening:
            PillBars(level: level, live: true).transition(.opacity)
        case .processing:
            HStack(spacing: 6) {
                PillBars(level: 0.3, live: false)
                PillSpinner()
            }
            .transition(.opacity)
        }
    }
}

private struct PillBars: View {
    var level: Double
    var live: Bool
    private let shape: [Double] = [0.35, 0.55, 0.8, 0.6, 1.0, 0.75, 0.9, 0.55, 0.7, 0.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !live)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<10, id: \.self) { i in
                    let wobble = live ? 0.65 + 0.35 * sin(t * 11 + Double(i) * 1.7) : 1
                    let h = 2 + 14 * shape[i] * max(0.12, level) * wobble
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Color.white.opacity(live ? 1 : 0.4))
                        .frame(width: 2, height: h)
                }
            }
            .frame(height: 18)
        }
    }
}

private struct PillSpinner: View {
    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<8, id: \.self) { i in
                    let phase = (t * 1.25 - Double(i) / 8).truncatingRemainder(dividingBy: 1)
                    let alpha = 0.25 + 0.75 * (1 - (phase < 0 ? phase + 1 : phase))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(JotColor.vivid.opacity(alpha))
                        .frame(width: 2, height: 5)
                        .offset(y: -5.5)
                        .rotationEffect(.degrees(Double(i) * 45))
                }
            }
            .frame(width: 16, height: 16)
        }
    }
}
