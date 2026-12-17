import AppKit
import SwiftUI

// What the closed capsule holds: the "⌃⌥J" hint, the level bars from the
// first frame of listening, a peek, a blocker.

/// Nine white bars, 3 pt, breathing with the voice. Their clock runs only
/// while listening (IslandTickClock).
struct IslandBars: View {
    var level: Double
    var reduceMotion: Bool
    var fixedTime: Double?

    private static let opacity: [Double] = [0.40, 0.55, 0.70, 0.82, 0.90, 0.82, 0.70, 0.55, 0.40]
    private static let shape: [Double] = [0.42, 0.6, 0.8, 0.95, 1, 0.92, 0.78, 0.58, 0.4]

    var body: some View {
        if let fixedTime {
            row(fixedTime)
        } else if reduceMotion || !IslandTickClock.runs(.listening) {
            row(0)
        } else {
            TimelineView(.animation(minimumInterval: 1 / IslandTickClock.rate(.listening))) { context in
                row(context.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func row(_ t: Double) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<9, id: \.self) { i in
                let n = reduceMotion ? 1 : 0.65 + 0.45 * sin(t * (9 + 1.7 * Double(i)) + 1.3 * Double(i))
                let h = 3 + 11 * min(max(level * Self.shape[i] * n * 1.6 - 0.1, 0), 1)
                Capsule(style: .continuous).fill(Color.white.opacity(Self.opacity[i])).frame(width: 3, height: h)
            }
        }
        .frame(height: 14)
        .accessibilityLabel("Listening")
    }
}

/// The capsule's contents for every closed state. Each layer fades in once
/// the shape has made room for it, and out at once.
struct IslandPillContent: View {
    @Bindable var model: IslandModel

    var body: some View {
        ZStack {
            if let peek = model.peek {
                peekLayer(peek).transition(.island(delay: 0.12))
            } else if model.hovering && model.blocker != nil && model.pill.isResting {
                blockerLine.transition(.island(delay: 0.1))
            } else if case .listening(let handsFree, let ready) = model.pill {
                HStack(spacing: 6) {
                    if handsFree { round("xmark", "Cancel") { model.actions.cancelHandsFree() } }
                    IslandBars(level: ready ? model.voiceLevel : 0, reduceMotion: model.reduceMotion, fixedTime: model.fixedTime)
                    if handsFree { round("stop.fill", "Finish") { model.actions.stopHandsFree() } }
                }
            } else if model.showsHint && model.hovering {
                Text("\u{2303}\u{2325}J").font(.system(size: 11)).tracking(0.66)
                    .foregroundStyle(.white.opacity(0.55)).fixedSize()
                    .transition(.island(delay: 0.15))
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func round(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                .frame(width: 20, height: 20).background(Circle().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private func peekLayer(_ p: IslandPeek) -> some View {
        let t = model.peekText(p)
        return HStack(spacing: 8) {
            Image(systemName: Self.symbol(p)).font(.system(size: 12, weight: .medium)).foregroundStyle(IslandPalette.fg2)
            Text(t.label).font(.system(size: 12, weight: .medium)).foregroundStyle(IslandPalette.fg).lineLimit(1)
            if let action = t.action {
                if action == "\u{2318}V" {
                    IslandKbd(label: action)
                } else {
                    Button(action) {
                        if case .notice = p { model.actions.noticeAction() } else { model.actions.retryLast() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(action == "Retry" ? IslandPalette.teal : IslandPalette.fg)
                }
            }
        }
        .padding(.horizontal, 14)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    static func symbol(_ p: IslandPeek) -> String {
        switch p {
        case .copied: return "doc.on.clipboard"
        case .secureField: return "lock"
        case .notCaught, .cantHear: return "waveform"
        case .micLost: return "mic.slash"
        case .notice: return "info.circle"
        }
    }

    private var blockerLine: some View {
        HStack(spacing: 7) {
            if case .secureInput = model.blocker {
                Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(IslandPalette.amber)
            } else {
                Circle().fill(IslandPalette.amber).frame(width: 5, height: 5)
            }
            Text(model.blockerText).font(.system(size: 12, weight: .medium)).foregroundStyle(IslandPalette.fg).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .fixedSize()
    }
}

extension IslandPillState {
    var isResting: Bool {
        switch self {
        case .rest, .warmingUp, .unavailable, .hidden, .error: return true
        case .listening, .processing: return false
        }
    }
}
