import CoreGraphics

/// The closed island's window, which is its click target: the window server
/// sends a click to whichever window is under it, so a point outside this
/// window goes to the app beneath (a browser tab, say), however close to the
/// pill. Pure, so the tests hold the target's size.
enum IslandGeometry {
    /// The closed pill's click target: invisible and much larger than the
    /// 52×12 it draws, so a click next to the pill still opens it.
    static let restHitTarget = CGSize(width: 120, height: 36)
    /// Room around a changing shape for its spring.
    static let springMargin: CGFloat = 8

    /// What the window must hold while closed, in "anchor space": x from
    /// the pill's centre, y up from the edge the pill sits on. `pillInset`
    /// is the pill's distance from that edge.
    static func closedExtent(shape: CGSize, pillInset: CGFloat) -> CGRect {
        var r = CGRect(x: -shape.width / 2 - springMargin, y: pillInset - springMargin,
                       width: shape.width + 2 * springMargin, height: shape.height + 2 * springMargin)
        let t = restHitTarget
        let center = pillInset + 4   // the resting pill's centre line
        r = r.union(CGRect(x: -t.width / 2, y: center - t.height / 2, width: t.width, height: t.height))
        // Never the screen's last point: the edge push still reaches an
        // auto-hidden Dock.
        if r.minY < 1 { r.size.height -= 1 - r.minY; r.origin.y = 1 }
        return r.integral
    }
}
