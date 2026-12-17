import AppKit
import SwiftUI

/// The one island outline. Its bottom edge never moves (its top edge when it
/// grows down): centred on `anchorX + offsetX`, `bottomPad` above the
/// window's bottom.
struct IslandShape: Shape {
    var size: CGSize
    var offsetX: CGFloat
    var anchorX: CGFloat
    var bottomPad: CGFloat
    var growsDown: Bool

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { .init(.init(size.width, size.height), offsetX) }
        set { size = CGSize(width: newValue.first.first, height: newValue.first.second); offsetX = newValue.second }
    }

    func frame(in rect: CGRect) -> CGRect {
        let x = anchorX + offsetX - size.width / 2
        let y = growsDown ? rect.minY + bottomPad : rect.maxY - bottomPad - size.height
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    func path(in rect: CGRect) -> Path {
        RoundedRectangle(cornerRadius: IslandMetric.radius(size), style: .continuous).path(in: frame(in: rect))
    }
}

/// The island as it fills its window: one glass shape (the capsule or the
/// open island), the open content in its own hosting view under a mask that
/// follows the shape, the chips, and the capsule's own contents.
struct IslandRootView: View {
    @Bindable var model: IslandModel
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @State private var wasOpen = false
    @State private var lastSize = IslandMetric.rest
    @State private var chipDelay: Double = 0.215

    private var reduceTransparency: Bool { model.reduceTransparencyOverride ?? systemReduceTransparency }

    /// The spring for this change: the width's to open, the height's while
    /// open, the closing one to fold or settle smaller.
    private var spring: IslandSpring {
        if model.reduceMotion { return .reduced }
        let s = model.shapeSize
        switch (wasOpen, model.isOpen || model.foldSize != nil) {
        case (false, true): return IslandMotion.w
        case (true, true): return IslandMotion.h
        case (true, false): return IslandMotion.close
        case (false, false): return s.width * s.height < lastSize.width * lastSize.height ? IslandMotion.close : IslandMotion.w
        }
    }

    var body: some View {
        let size = model.shapeSize
        let spring = spring
        let open = model.isOpen
        let offset = open || model.foldSize != nil ? model.offsetX : 0
        let shape = IslandShape(size: size, offsetX: offset, anchorX: model.anchorX, bottomPad: model.bottomPad,
                                growsDown: model.growsDown)
        let hidden = model.pill == .hidden && !open && model.peek == nil && model.foldSize == nil

        ZStack(alignment: .topLeading) {
            Color.clear
            IslandSurface(model: model, size: size, offsetX: offset, reduceTransparency: reduceTransparency)
                .scaleEffect(breath, anchor: baseAnchor)
                .scaleEffect(x: squished ? 1.05 : 1, y: squished ? 0.88 : 1, anchor: baseAnchor)
                .animation(spring.animation, value: size)
                .animation(spring.animation, value: offset)
                .animation(.spring(response: 0.16, dampingFraction: 0.9), value: squished)
                .allowsHitTesting(false)
            // The open content, laid out once in its own hosting view and
            // revealed by a mask that follows the glass on the same spring.
            IslandCardLayer(model: model, open: open, reduceMotion: model.reduceMotion,
                            mask: IslandCardMask(frame: shape.frame(in: CGRect(origin: .zero, size: model.windowSize)),
                                                 radius: IslandMetric.radius(size), spring: spring))
                .frame(width: model.windowSize.width, height: model.windowSize.height)
            // The chips: above the bar, or the open panel's tabs.
            IslandChips(model: model, delay: chipDelay)
                .frame(width: IslandMetric.width - 2 * 10, alignment: .leading)
                .position(x: model.anchorX + model.offsetX,
                          y: model.growsDown ? model.bottomPad + IslandMetric.chipLift + IslandMetric.chipHeight / 2
                                             : model.windowSize.height - model.bottomPad - IslandMetric.chipLift - IslandMetric.chipHeight / 2)
            // The capsule's own contents.
            IslandPillContent(model: model)
                .frame(width: size.width, height: size.height)
                .position(x: model.anchorX,
                          y: model.growsDown ? model.bottomPad + size.height / 2 : model.windowSize.height - model.bottomPad - size.height / 2)
                .opacity(open || model.foldSize != nil ? 0 : 1)
                .animation(spring.animation, value: size)
                .allowsHitTesting(!open)
        }
        .frame(width: model.windowSize.width, height: model.windowSize.height)
        .opacity(hidden ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: hidden)
        .environment(\.colorScheme, .dark)
        .onChange(of: model.isOpen || model.foldSize != nil) { _, now in
            wasOpen = now
            chipDelay = 0.215
        }
        .onChange(of: model.query.isEmpty) { _, _ in chipDelay = 0 }
        .onChange(of: model.view) { _, _ in chipDelay = 0 }
        .onChange(of: size) { old, _ in lastSize = old }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Jott")
    }

    private var squished: Bool { model.pressed && !model.isOpen && !model.reduceMotion }

    /// Breathing with the voice while listening (closed).
    private var breath: CGFloat {
        guard !model.isOpen, case .listening = model.pill, !model.reduceMotion else { return 1 }
        return 1 + CGFloat(IslandSurface.lv(model.voiceLevel)) * 0.025
    }

    private var baseAnchor: UnitPoint {
        let w = max(model.windowSize.width, 1), h = max(model.windowSize.height, 1)
        let y = model.growsDown ? model.bottomPad : h - model.bottomPad
        return UnitPoint(x: model.anchorX / w, y: y / h)
    }
}

/// The glass: tint, Liquid Glass, outline, a light that follows the pointer
/// along the rim, the voice's glow, and the polishing sheen. Its size is
/// animatable, so how open it looks follows the spring frame by frame.
struct IslandSurface: View, Animatable {
    @Bindable var model: IslandModel
    var size: CGSize
    var offsetX: CGFloat
    var reduceTransparency: Bool

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { .init(.init(size.width, size.height), offsetX) }
        set { size = CGSize(width: newValue.first.first, height: newValue.first.second); offsetX = newValue.second }
    }

    static func lv(_ level: Double) -> Double { min(max((level - 0.2) * 1.4, 0), 1) }

    var body: some View {
        let o = IslandPalette.openness(height: size.height)
        let shape = IslandShape(size: size, offsetX: offsetX, anchorX: model.anchorX, bottomPad: model.bottomPad,
                                growsDown: model.growsDown)
        let frame = shape.frame(in: CGRect(origin: .zero, size: model.windowSize))
        let r = RoundedRectangle(cornerRadius: IslandMetric.radius(size), style: .continuous)
        let listening = model.pill.isListening
        let lv = listening ? Self.lv(model.voiceLevel) : 0

        ZStack {
            Group {
                if reduceTransparency {
                    r.fill(IslandPalette.solid)
                } else {
                    r.fill(IslandPalette.fill(o)).glassEffect(.regular, in: r)
                }
            }
            .shadow(color: .black.opacity(0.12 + 0.33 * o), radius: 30, y: 24)
            .shadow(color: .black.opacity(0.6 * o), radius: 0.5)
            // Lights and outline, rendered on the GPU in one pass (drawn by
            // Core Graphics they cost most of each frame of the spring).
            ZStack {
                // A soft top light and the pointer's glow inside.
                r.fill(EllipticalGradient(colors: [.white.opacity(0.09), .clear], center: .top, endRadiusFraction: 0.6))
                    .opacity(o)
                r.fill(RadialGradient(colors: [.white.opacity(0.07), .clear], center: pointerPoint(frame),
                                      startRadius: 0, endRadius: 130))
                    .opacity(o)
                // Outline, the inset light along its top, and the rim highlight.
                r.strokeBorder(IslandPalette.border(o, hovered: model.hovering), lineWidth: 1)
                r.strokeBorder(LinearGradient(colors: [.white.opacity(0.28 * o), .white.opacity(0.07 * o), .white.opacity(0.06 * o)],
                                              startPoint: .top, endPoint: .bottom), lineWidth: 1)
                r.strokeBorder(RadialGradient(stops: [.init(color: .white.opacity(0.9), location: 0),
                                                      .init(color: .white.opacity(0.22), location: 0.4),
                                                      .init(color: .clear, location: 0.72)],
                                              center: pointerPoint(frame), startRadius: 0, endRadius: 140), lineWidth: 1.5)
                    .opacity(o)
            }
            .drawingGroup()
            // The voice: a white glow closed, the teal rim open.
            if listening {
                if model.isOpen {
                    r.strokeBorder(IslandPalette.teal.opacity(0.25 + 0.55 * lv), lineWidth: 1)
                    r.strokeBorder(IslandPalette.teal.opacity(0.06 + 0.16 * lv), lineWidth: 6)
                        .blur(radius: 4 + 9 * lv).clipShape(r)
                } else {
                    r.strokeBorder(Color.white.opacity(0.16 * lv), lineWidth: 3).blur(radius: 2 + 5 * lv).clipShape(r)
                }
            }
            if model.pill == .processing && !model.isOpen {
                IslandSheen(fixedTime: model.fixedTime, reduceMotion: model.reduceMotion).clipShape(r)
                    .transition(.opacity.animation(.easeInOut(duration: 0.35)))
            }
        }
        .frame(width: frame.width, height: frame.height)
        .position(x: frame.midX, y: frame.midY)
        .frame(width: model.windowSize.width, height: model.windowSize.height)
    }

    /// The pointer in the glass's own space; with no pointer, above its middle.
    private func pointerPoint(_ frame: CGRect) -> UnitPoint {
        let p = model.pointer ?? CGPoint(x: frame.midX, y: frame.maxY - 300)
        return UnitPoint(x: min(max((p.x - frame.minX) / max(frame.width, 1), 0), 1),
                         y: min(max((p.y - frame.minY) / max(frame.height, 1), 0), 1))
    }
}

/// The polishing sheen: a soft band of light crossing the capsule every
/// 1.5 s. Its clock runs only while polishing.
struct IslandSheen: View {
    var fixedTime: Double?
    var reduceMotion: Bool

    var body: some View {
        if let fixedTime {
            band(fixedTime)
        } else if reduceMotion {
            Color.white.opacity(0.05)
        } else {
            TimelineView(.animation(minimumInterval: 1 / IslandTickClock.rate(.sweep))) { c in
                band(c.date.timeIntervalSinceReferenceDate)
            }
        }
    }

    private func band(_ t: Double) -> some View {
        GeometryReader { g in
            let p = t.truncatingRemainder(dividingBy: 1.5) / 1.5
            let e = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            let w = g.size.width * 2.6
            LinearGradient(stops: [.init(color: .clear, location: 0.28), .init(color: .white.opacity(0.11), location: 0.5),
                                   .init(color: .clear, location: 0.72)],
                           startPoint: UnitPoint(x: 0, y: 0.4), endPoint: UnitPoint(x: 1, y: 0.6))
                .frame(width: w)
                .offset(x: (g.size.width - w) * (1 - e))
        }
        .allowsHitTesting(false)
    }
}
