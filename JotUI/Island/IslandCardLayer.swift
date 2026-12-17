import AppKit
import QuartzCore
import SwiftUI

// The open card's content lives in its own hosting view, under a Core
// Animation mask that follows the glass shape. While the shape springs,
// SwiftUI redraws only the small surface (the shape and the pill); the
// card's view tree is never re-rendered per frame, and its fade runs in the
// render server. Measured with `--island-perf`.

/// The glass shape's target outline and the spring it moves on.
struct IslandCardMask: Equatable {
    var frame: CGRect
    var radius: CGFloat
    var spring: IslandSpring
}

struct IslandCardLayer: NSViewRepresentable {
    @Bindable var model: IslandModel
    var open: Bool
    var reduceMotion: Bool
    var mask: IslandCardMask

    func makeNSView(context: Context) -> IslandCardContainer {
        let view = IslandCardContainer(rootView: IslandCardPlaced(model: model))
        view.setMask(mask, animated: false)
        view.setOpen(open, reduceMotion: reduceMotion, animated: false)
        return view
    }

    func updateNSView(_ view: IslandCardContainer, context: Context) {
        view.setMask(mask, animated: true)
        view.setOpen(open, reduceMotion: reduceMotion, animated: true)
    }
}

/// A flipped container (top-left origin, like SwiftUI) whose layer is
/// masked by the glass outline and faded by Core Animation.
final class IslandCardContainer: NSView {
    let host: NSHostingView<IslandCardPlaced>
    let mask = CAShapeLayer()
    private var isOpen = false

    init(rootView: IslandCardPlaced) {
        host = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = mask
        mask.fillColor = NSColor.black.cgColor
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        host.frame = bounds
        mask.frame = bounds
    }

    private var currentMask: IslandCardMask?

    /// Moves the mask to the glass shape's new outline on the same spring,
    /// in the render server, starting from wherever it is now.
    func setMask(_ m: IslandCardMask, animated: Bool) {
        guard m.frame != currentMask?.frame || m.radius != currentMask?.radius else { return }
        currentMask = m
        let path = RoundedRectangle(cornerRadius: m.radius, style: .continuous).path(in: m.frame).cgPath
        if animated, let from = mask.presentation()?.path ?? mask.path {
            let anim: CABasicAnimation
            if m.spring.response == 0 {
                anim = CABasicAnimation(keyPath: "path")
                anim.duration = 0.20
                anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            } else {
                let spring = CASpringAnimation(keyPath: "path")
                spring.mass = 1
                spring.stiffness = m.spring.stiffness
                spring.damping = m.spring.dampingCoefficient
                spring.duration = spring.settlingDuration
                anim = spring
            }
            anim.fromValue = from
            anim.toValue = path
            mask.add(anim, forKey: "path")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.path = path
        CATransaction.commit()
    }

    /// Only the card's own outline takes clicks, and only while open.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isOpen, let path = mask.path else { return nil }
        let local = convert(point, from: superview)
        guard path.contains(local) else { return nil }
        return super.hitTest(point)
    }

    /// The content arrives once the shape is 55% of its way (200 ms, soft
    /// ease-out) and leaves at once (80 ms ease-in), in the render server.
    func setOpen(_ open: Bool, reduceMotion: Bool, animated: Bool) {
        guard let layer, open != isOpen || !animated else { return }
        isOpen = open
        let target: Float = open ? 1 : 0
        if animated {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
            fade.toValue = target
            fade.duration = open ? 0.20 : 0.08
            if open && !reduceMotion { fade.beginTime = CACurrentMediaTime() + IslandMotion.at55; fade.fillMode = .backwards }
            fade.timingFunction = open ? CAMediaTimingFunction(controlPoints: 0.2, 0.75, 0.25, 1)
                                       : CAMediaTimingFunction(controlPoints: 0.4, 0, 1, 1)
            layer.add(fade, forKey: "fade")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        host.isHidden = false
    }
}

/// The open content, from the island's baseline up, placed by offsets.
struct IslandCardPlaced: View {
    @Bindable var model: IslandModel

    var body: some View {
        IslandOpenContent(model: model)
            .frame(width: IslandMetric.width, height: max(model.maxHeight, IslandMetric.barHeight))
            .frame(width: model.windowSize.width, height: model.windowSize.height,
                   alignment: model.growsDown ? .top : .bottom)
            .offset(x: model.anchorX + model.offsetX - model.windowSize.width / 2,
                    y: model.bottomPad * (model.growsDown ? 1 : -1))
            .environment(\.colorScheme, .dark)
    }
}
