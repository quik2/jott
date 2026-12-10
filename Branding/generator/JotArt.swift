// JotArt.swift: the Jott brand generator.
//
// Every asset is drawn in code from one vector mark: a single brush stroke
// (a quick handwritten scribble) and an aqua dot, on a cream tile. The stroke's
// outline below was traced from the chosen design and fitted with cubic
// Béziers, so it is crisp at every size.
//
// Build and run (from Branding/):   ./build.sh
//   or: swiftc -O generator/JotArt.swift -o .build/jotart && .build/jotart all .

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

// MARK: - Palette (sRGB; BRAND.md lists the same values)

enum Brand {
    static let tile: UInt32 = 0xF6F2EC       // cream tile
    static let ink: UInt32 = 0x181818        // the stroke
    static let aqua: UInt32 = 0x02B2C3       // the dot
    static let darkTile: UInt32 = 0x262626   // dark variant tile
    static let darkInk: UInt32 = 0xFFFFFF    // dark variant stroke
}

func srgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255, blue: CGFloat(hex & 0xff) / 255, alpha: a)
}
func hexString(_ hex: UInt32) -> String { String(format: "#%06X", hex) }

// MARK: - The mark

// Icon units: a 1024 canvas whose tile is the macOS 824 body, y pointing down
// (as in SVG). The mark sits where it sits in the design: about 76% of the
// tile's width, a touch right of centre and a touch above it.

/// The stroke's outline: a start point, then one cubic per row
/// (control 1, control 2, end point).
let strokeStart = CGPoint(x: 218.6, y: 671.1)
let strokeCurves: [[CGFloat]] = [
    [188.9, 641.2, 236.9, 582.3, 255.2, 557.4],
    [301.9, 494.0, 358.3, 435.4, 420.9, 387.7],
    [450.6, 365.1, 483.3, 341.6, 519.8, 331.6],
    [528.6, 329.2, 538.1, 327.7, 547.3, 328.3],
    [559.6, 329.1, 571.5, 333.8, 580.3, 342.6],
    [615.4, 378.2, 580.3, 447.8, 565.6, 485.8],
    [561.6, 496.0, 546.1, 531.1, 555.1, 539.7],
    [564.2, 548.4, 588.0, 527.2, 595.5, 521.5],
    [623.2, 500.9, 673.6, 459.9, 710.2, 478.7],
    [718.8, 483.1, 725.0, 489.6, 728.2, 498.8],
    [732.1, 510.0, 731.7, 527.5, 719.5, 533.8],
    [711.7, 537.8, 688.4, 532.2, 662.4, 544.1],
    [620.7, 563.0, 547.9, 638.7, 500.8, 601.5],
    [458.3, 568.0, 501.2, 485.3, 515.9, 446.3],
    [520.0, 435.3, 537.1, 397.5, 510.6, 402.4],
    [486.3, 407.0, 454.8, 435.7, 436.9, 452.3],
    [383.0, 502.5, 338.5, 561.9, 299.0, 623.9],
    [285.6, 644.9, 269.8, 681.4, 240.7, 680.7],
    [232.6, 680.5, 224.3, 676.8, 218.6, 671.1],
]
/// The dot: centre and radius.
let dotCentre = CGPoint(x: 789.4, y: 546.7)
let dotRadius: CGFloat = 44.7

/// The macOS icon body: 824 units, centred on the 1024 canvas.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)

func strokePath() -> CGPath {
    let p = CGMutablePath()
    p.move(to: strokeStart)
    for c in strokeCurves {
        p.addCurve(to: CGPoint(x: c[4], y: c[5]), control1: CGPoint(x: c[0], y: c[1]), control2: CGPoint(x: c[2], y: c[3]))
    }
    p.closeSubpath()
    return p
}

func dotPath(grow: CGFloat = 0) -> CGPath {
    let r = dotRadius + grow
    return CGPath(ellipseIn: CGRect(x: dotCentre.x - r, y: dotCentre.y - r, width: 2 * r, height: 2 * r), transform: nil)
}

/// The stroke made `grow` units fatter on every side (for small sizes, where
/// the drawn weight would fall under a pixel and a half).
func strokePath(grow: CGFloat) -> CGPath {
    let base = strokePath()
    guard grow > 0 else { return base }
    return base.union(base.copy(strokingWithWidth: 2 * grow, lineCap: .round, lineJoin: .round, miterLimit: 4))
}

/// The tight box around stroke and dot, in icon units.
func markBounds() -> CGRect { markPath().boundingBoxOfPath }

/// The macOS icon shape: a superellipse (exponent 5) reads like the system's
/// continuous-corner mask.
func tilePath(_ r: CGRect = tileRect) -> CGPath {
    let p = CGMutablePath()
    let n: CGFloat = 5, steps = 720
    for i in 0..<steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = r.midX + r.width / 2 * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = r.midY + r.height / 2 * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

// MARK: - Drawing

func bitmap(_ w: Int, _ h: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    return ctx
}

/// Maps icon units (y down) onto a `px`-wide context, with `box` (icon units)
/// filling the canvas.
func useIconSpace(_ ctx: CGContext, px: CGFloat, box: CGRect = CGRect(x: 0, y: 0, width: 1024, height: 1024)) {
    let k = px / box.width
    ctx.translateBy(x: 0, y: CGFloat(ctx.height))
    ctx.scaleBy(x: k, y: -k)
    ctx.translateBy(x: -box.minX, y: -box.minY)
}

/// Small sizes are drawn a little differently, as Apple's small reps are: the
/// stroke gets heavier so it stays over a pixel and a half wide, and stroke and
/// dot move apart so the gap between them stays open (it is under a pixel in
/// the design at these sizes). Both are in icon units; `k` is pixels per unit.
struct SmallSize {
    var grow: CGFloat = 0      // added to the stroke on every side
    var spread: CGFloat = 0    // added to the stroke-to-dot gap
    var dotGrow: CGFloat = 0   // added to the dot's radius
    init(k: CGFloat) {
        if k < 0.02 { grow = 14; spread = 72; dotGrow = 20 }   // the 16 px icon
        else if k < 0.045 { grow = 7; spread = 26 }             // 32 px, and the 32 px favicon
    }
    init(grow: CGFloat, spread: CGFloat, dotGrow: CGFloat) { self.grow = grow; self.spread = spread; self.dotGrow = dotGrow }
}

func placedStroke(_ t: SmallSize) -> CGPath {
    var m = CGAffineTransform(translationX: -t.spread / 2, y: 0)
    return strokePath(grow: t.grow).copy(using: &m)!
}
func placedDot(_ t: SmallSize) -> CGPath {
    var m = CGAffineTransform(translationX: t.spread / 2, y: 0)
    return dotPath(grow: t.dotGrow).copy(using: &m)!
}

/// The stroke and the dot as one path (for templates and knock-outs).
func markPath(_ t: SmallSize = SmallSize(k: 1)) -> CGPath {
    let p = CGMutablePath()
    p.addPath(placedStroke(t)); p.addPath(placedDot(t))
    return p
}

func drawMark(_ ctx: CGContext, ink: UInt32, dot: UInt32, _ t: SmallSize) {
    ctx.addPath(placedStroke(t)); ctx.setFillColor(srgb(ink)); ctx.fillPath()
    ctx.addPath(placedDot(t)); ctx.setFillColor(srgb(dot)); ctx.fillPath()
}

/// The app icon at `px` pixels: the system drop shadow, the cream tile, the mark.
func appIcon(px: Int, dark: Bool = false) -> CGImage {
    let ctx = bitmap(px, px)
    let k = CGFloat(px) / 1024
    ctx.saveGState()
    useIconSpace(ctx, px: CGFloat(px))
    // Apple's grid: shadow under the body, 12 down, soft, 30% black.
    // (Shadow offsets and blur are in device pixels, not icon units.)
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 32 * k, color: srgb(0x000000, 0.30))
    ctx.addPath(tilePath()); ctx.setFillColor(srgb(dark ? Brand.darkTile : Brand.tile)); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    drawMark(ctx, ink: dark ? Brand.darkInk : Brand.ink, dot: Brand.aqua, SmallSize(k: k))
    ctx.restoreGState()
    return ctx.makeImage()!
}

// MARK: - Files

func ensureDir(_ path: String) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
}

func savePNG(_ img: CGImage, _ path: String, dpi: Int = 72) {
    ensureDir(path)
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

func loadCG(_ path: String) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func writeIconset(_ dir: String) {
    let reps: [(String, Int)] = [("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
                                 ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
                                 ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024)]
    try? FileManager.default.removeItem(atPath: dir)
    for (name, px) in reps { savePNG(appIcon(px: px), "\(dir)/\(name).png", dpi: name.contains("@2x") ? 144 : 72) }
}

// MARK: - SVG

func svgNumber(_ v: CGFloat) -> String {
    let s = String(format: "%.1f", Double(v)); return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
}

func svgStrokeData() -> String {
    var d = "M\(svgNumber(strokeStart.x)) \(svgNumber(strokeStart.y))"
    for c in strokeCurves { d += "C" + c.map(svgNumber).joined(separator: " ") }
    return d + "Z"
}

func svgDot() -> String {
    "<circle cx=\"\(svgNumber(dotCentre.x))\" cy=\"\(svgNumber(dotCentre.y))\" r=\"\(svgNumber(dotRadius))\""
}

func writeText(_ text: String, _ path: String) {
    ensureDir(path)
    try? text.write(toFile: path, atomically: true, encoding: .utf8)
}

/// The mark alone on a transparent ground, cropped to the mark with a little air.
func markSVG(ink: UInt32 = Brand.ink) -> String {
    let b = markBounds().insetBy(dx: -8, dy: -8)
    let vb = [b.minX, b.minY, b.width, b.height].map { svgNumber($0.rounded()) }.joined(separator: " ")
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(vb)">
      <path fill="\(hexString(ink))" d="\(svgStrokeData())"/>
      \(svgDot()) fill="\(hexString(Brand.aqua))"/>
    </svg>

    """
}

/// The mark on the cream tile, filling the canvas (for favicons).
func tileSVG() -> String {
    // A rounded square close to the macOS shape; corner radius 22.5% of the side.
    """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="100 100 824 824">
      <rect x="100" y="100" width="824" height="824" rx="185" fill="\(hexString(Brand.tile))"/>
      <path fill="\(hexString(Brand.ink))" d="\(svgStrokeData())"/>
      \(svgDot()) fill="\(hexString(Brand.aqua))"/>
    </svg>

    """
}

// MARK: - Icon Composer bundle (macOS 26)

/// out/Jott.icon: the stroke and the dot as two vector layers over a cream
/// fill, with a dark appearance (cream becomes charcoal, the stroke white).
/// Icon Composer's 1024 artboard is the tile, so each layer maps the tile's
/// box onto 1024 x 1024;
/// specular highlights and layer shadows are off, because the mark is flat.
func writeIconBundle(_ dir: String) {
    try? FileManager.default.removeItem(atPath: "\(dir)/Assets")
    writeText("""
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="100 100 824 824">
      <path fill="\(hexString(Brand.ink))" d="\(svgStrokeData())"/>
    </svg>

    """, "\(dir)/Assets/stroke.svg")
    writeText("""
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="100 100 824 824">
      \(svgDot()) fill="\(hexString(Brand.aqua))"/>
    </svg>

    """, "\(dir)/Assets/dot.svg")
    func comp(_ hex: UInt32) -> String {
        let c = [(hex >> 16) & 0xff, (hex >> 8) & 0xff, hex & 0xff].map { String(format: "%.5f", Double($0) / 255) }
        return "srgb:\(c.joined(separator: ",")),1.00000"
    }
    writeText("""
    {
      "fill-specializations" : [
        { "value" : { "solid" : "\(comp(Brand.tile))" } },
        { "appearance" : "dark", "value" : { "solid" : "\(comp(Brand.darkTile))" } }
      ],
      "groups" : [
        {
          "layers" : [
            { "image-name" : "dot.svg", "name" : "dot" },
            {
              "fill-specializations" : [
                { "appearance" : "dark", "value" : { "solid" : "\(comp(Brand.darkInk))" } }
              ],
              "image-name" : "stroke.svg",
              "name" : "stroke"
            }
          ],
          "shadow" : { "kind" : "none", "opacity" : 0.5 },
          "specular" : false,
          "translucency" : { "enabled" : false, "value" : 0.5 }
        }
      ],
      "supported-platforms" : { "squares" : "shared" }
    }

    """, "\(dir)/icon.json")
}

// MARK: - Menu bar template

/// The menu bar glyph: the same stroke and dot, black with alpha, on a
/// 22 x 18 pt canvas (the mark is wide). Drawn for the size: the stroke about
/// 2 pt like a regular-weight SF Symbol, the dot about 3 pt across, and a
/// 1 pt gap between them. `recording` is the inverse: a filled rounded tile
/// with the mark knocked out, so the state reads at a glance without colour.
let menuCanvas = CGSize(width: 22, height: 18)

func menuMarkPath(recording: Bool) -> CGPath {
    let t = recording ? SmallSize(grow: 10, spread: 44, dotGrow: 8) : SmallSize(grow: 2, spread: 26, dotGrow: 4)
    let mark = markPath(t)
    let b = mark.boundingBoxOfPath
    // Fit the mark's width into the canvas (or the tile), centred on its box.
    let tile = CGRect(x: 0.5, y: 1.5, width: 21, height: 15)
    let room = recording ? tile.insetBy(dx: 2.75, dy: 2) : CGRect(x: 0.5, y: 0, width: 21, height: 18)
    let k = room.width / b.width
    // The canvas has y up; icon units have y down.
    var m = CGAffineTransform(translationX: room.midX, y: room.midY)
        .scaledBy(x: k, y: -k)
        .translatedBy(x: -b.midX, y: -b.midY)
    let scaled = mark.copy(using: &m)!
    guard recording else { return scaled }
    return CGPath(roundedRect: tile, cornerWidth: 4.5, cornerHeight: 4.5, transform: nil).subtracting(scaled)
}

func writeMenuBar(_ dir: String) {
    for rec in [false, true] {
        let base = rec ? "JotMenuRecordingTemplate" : "JotMenuTemplate"
        let path = menuMarkPath(recording: rec)
        for scale in [1, 2, 3] {
            let ctx = bitmap(Int(menuCanvas.width) * scale, Int(menuCanvas.height) * scale)
            ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
            savePNG(ctx.makeImage()!, "\(dir)/\(scale == 1 ? base : "\(base)@\(scale)x").png", dpi: 72 * scale)
        }
        var box = CGRect(origin: .zero, size: menuCanvas)
        let pdf = CGContext(URL(fileURLWithPath: "\(dir)/\(base).pdf") as CFURL, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil); pdf.addPath(path); pdf.setFillColor(CGColor(gray: 0, alpha: 1)); pdf.fillPath()
        pdf.endPDFPage(); pdf.closePDF()
    }
}

// MARK: - Site assets

/// out/site/: favicons and touch icons (the tile fills the canvas: no shadow
/// margin), and the mark alone for the page's header.
func writeSite(_ dir: String) {
    writeText(tileSVG(), "\(dir)/favicon.svg")
    writeText(markSVG(), "\(dir)/mark.svg")
    func tile(_ px: Int, rounded: Bool) -> CGImage {
        let ctx = bitmap(px, px)
        useIconSpace(ctx, px: CGFloat(px), box: tileRect)
        let shape = rounded ? CGPath(roundedRect: tileRect, cornerWidth: 185, cornerHeight: 185, transform: nil) : CGPath(rect: tileRect, transform: nil)
        ctx.addPath(shape); ctx.setFillColor(srgb(Brand.tile)); ctx.fillPath()
        drawMark(ctx, ink: Brand.ink, dot: Brand.aqua, SmallSize(k: CGFloat(px) / tileRect.width))
        return ctx.makeImage()!
    }
    savePNG(tile(32, rounded: true), "\(dir)/favicon-32.png")
    for px in [64, 192, 256] { savePNG(tile(px, rounded: true), "\(dir)/icon-\(px).png") }
    // iOS rounds the corners itself; the touch icon must be opaque.
    savePNG(tile(180, rounded: false), "\(dir)/apple-touch-icon-180.png")
    // The mark alone, 512 px wide, transparent.
    let b = markBounds().insetBy(dx: -8, dy: -8)
    let w = 512, h = Int((CGFloat(w) * b.height / b.width).rounded())
    let ctx = bitmap(w, h)
    useIconSpace(ctx, px: CGFloat(w), box: b)
    drawMark(ctx, ink: Brand.ink, dot: Brand.aqua, SmallSize(k: 1))
    savePNG(ctx.makeImage()!, "\(dir)/mark.png", dpi: 144)
}

// MARK: - Review sheets (explorations/, not committed)

func makeCtx(_ w: Int, _ h: Int, _ bg: CGColor) -> CGContext {
    let ctx = bitmap(w, h)
    ctx.setFillColor(bg); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return ctx
}

func label(_ ctx: CGContext, _ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, color: CGColor, weight: CGFloat = 0, center: Bool = false) {
    let font = CTFontCreateUIFontForLanguage(.system, size, nil)!
    let traits = [kCTFontWeightTrait: weight] as CFDictionary
    let desc = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
    let f = CTFontCreateCopyWithAttributes(font, size, nil, desc)
    let attr = [kCTFontAttributeName: f, kCTForegroundColorAttributeName: color] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attr)!)
    let wdt = CTLineGetTypographicBounds(line, nil, nil, nil)
    ctx.textPosition = CGPoint(x: center ? x - CGFloat(wdt) / 2 : x, y: y)
    CTLineDraw(line, ctx)
}

func saveCtx(_ ctx: CGContext, _ path: String) { savePNG(ctx.makeImage()!, path) }

/// Draws an image at (x, top-y) with height `size` (y measured from top).
func put(_ ctx: CGContext, _ img: CGImage, _ x: CGFloat, _ yTop: CGFloat, _ size: CGFloat, pixelExact: Bool = false) {
    ctx.interpolationQuality = pixelExact ? .none : .high
    ctx.draw(img, in: CGRect(x: x, y: CGFloat(ctx.height) - yTop - size, width: size, height: size))
    ctx.interpolationQuality = .high
}

func sizeSheet(_ path: String) {
    let sizes = [1024, 512, 256, 128, 64, 32, 16]
    let W = 2440, Hh = 1340
    let ctx = makeCtx(W, Hh, srgb(0xF4F1EC))
    label(ctx, "Jott app icon: sizes (1x pixels; light and dark tile)", 60, CGFloat(Hh) - 70, size: 30, color: srgb(0x2B2926), weight: 0.3)
    for (row, bg) in [(0, UInt32(0xECE9E4)), (1, 0x1E1E20)] {
        let top = 110 + CGFloat(row) * 610
        ctx.setFillColor(srgb(bg)); ctx.fill(CGRect(x: 40, y: CGFloat(Hh) - top - 580, width: CGFloat(W - 80), height: 580))
        var x: CGFloat = 70
        for s in sizes {
            let shown = min(s, 512)
            put(ctx, appIcon(px: s, dark: row == 1), x, top + (580 - CGFloat(shown)) / 2, CGFloat(shown), pixelExact: s <= 512)
            label(ctx, s > 512 ? "1024 (shown 512)" : "\(s)", x + CGFloat(shown) / 2, CGFloat(Hh) - top - 570, size: 16,
                  color: row == 0 ? srgb(0x6B655D) : srgb(0xA8A29A), center: true)
            x += CGFloat(shown) + 46
        }
    }
    saveCtx(ctx, path)
}

func systemSheet(_ others: [(String, CGImage)], _ path: String) {
    // A Dock-like strip on light and dark wallpapers at 128, 64 and 32 px.
    let W = 2000, Hh = 1180
    let ctx = makeCtx(W, Hh, srgb(0xF4F1EC))
    label(ctx, "Jott next to macOS 26 system icons", 60, CGFloat(Hh) - 66, size: 30, color: srgb(0x2B2926), weight: 0.3)
    var all: [(String, (Int) -> CGImage)] = others.map { o in (o.0, { px in
        let c = bitmap(px, px); c.draw(o.1, in: CGRect(x: 0, y: 0, width: px, height: px)); return c.makeImage()! }) }
    all.insert(("Jott", { appIcon(px: $0) }), at: min(2, all.count))
    for (row, dark) in [false, true].enumerated() {
        let top = 100 + CGFloat(row) * 540
        let wall = dark ? (srgb(0x3A3F4A), srgb(0x15171C)) : (srgb(0xDCE6EE), srgb(0xF2E9DD))
        let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [wall.0, wall.1] as CFArray, locations: [0, 1])!
        ctx.saveGState(); ctx.clip(to: CGRect(x: 40, y: CGFloat(Hh) - top - 500, width: CGFloat(W - 80), height: 500))
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(Hh) - top), end: CGPoint(x: 0, y: CGFloat(Hh) - top - 500), options: [])
        ctx.restoreGState()
        for (k, sz) in [128, 64, 32].enumerated() {
            let y = top + [30, 210, 340][k]
            let total = CGFloat(all.count) * (CGFloat(sz) + CGFloat(sz) * 0.18)
            let x0 = (CGFloat(W) - total) / 2
            let plate = CGRect(x: x0 - 16, y: CGFloat(Hh) - y - CGFloat(sz) - 14, width: total + 32 - CGFloat(sz) * 0.18, height: CGFloat(sz) + 28)
            ctx.setFillColor(dark ? srgb(0x2C2C30, 0.72) : srgb(0xFFFFFF, 0.45))
            ctx.addPath(CGPath(roundedRect: plate, cornerWidth: CGFloat(sz) * 0.32, cornerHeight: CGFloat(sz) * 0.32, transform: nil)); ctx.fillPath()
            var x = x0
            for (_, im) in all {
                put(ctx, im(sz), x, y, CGFloat(sz), pixelExact: true)
                x += CGFloat(sz) * 1.18
            }
        }
        var x = (CGFloat(W) - CGFloat(all.count) * 128 * 1.18) / 2
        for (name, _) in all {
            label(ctx, name, x + 64, CGFloat(Hh) - top - 480, size: 15, color: dark ? srgb(0xC9C4BC) : srgb(0x4A4640), center: true)
            x += 128 * 1.18
        }
    }
    saveCtx(ctx, path)
}

/// The templates in light, dark and tinted menu bars, at 1x and 2x.
func menuPreview(_ dir: String, _ path: String) {
    let W = 900, Hh = 300
    let ctx = makeCtx(W, Hh, srgb(0xF4F1EC))
    let bars: [(String, CGColor, CGColor)] = [("light", srgb(0xF2F1F0), srgb(0x1D1D1F)), ("dark", srgb(0x232325), srgb(0xF5F5F7)),
                                              ("tinted wallpaper", srgb(0x5B6E8C), srgb(0xFFFFFF))]
    for (i, bar) in bars.enumerated() {
        let y = CGFloat(Hh) - 40 - CGFloat(i) * 84 - 48
        ctx.setFillColor(bar.1); ctx.fill(CGRect(x: 40, y: y, width: CGFloat(W - 80), height: 48))
        label(ctx, bar.0, 60, y + 16, size: 18, color: bar.2)
        for (j, base) in ["JotMenuTemplate", "JotMenuRecordingTemplate"].enumerated() {
            for (s, file) in [(1, "\(base).png"), (2, "\(base)@2x.png")] {
                guard let img = loadCG("\(dir)/\(file)") else { continue }
                let w = menuCanvas.width * CGFloat(s), h = menuCanvas.height * CGFloat(s)
                let x = CGFloat(440 + j * 180 + (s == 2 ? 60 : 0)), r = CGRect(x: x, y: y + (48 - h) / 2, width: w, height: h)
                ctx.saveGState(); ctx.clip(to: r, mask: img); ctx.setFillColor(bar.2); ctx.fill(r); ctx.restoreGState()
            }
        }
    }
    saveCtx(ctx, path)
}

// MARK: - DMG background

// A small image buffer for the paper texture.
typealias F3 = SIMD3<Float>

@inline(__always) func clamp(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
@inline(__always) func mix(_ a: F3, _ b: F3, _ t: Float) -> F3 { a + (b - a) * t }
@inline(__always) func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func len2(_ x: Float, _ y: Float) -> Float { (x * x + y * y).squareRoot() }

/// sRGB hex to linear light.
func linear(_ v: UInt32) -> F3 {
    func lin(_ c: UInt32) -> Float {
        let s = Float(c) / 255
        return s <= 0.04045 ? s / 12.92 : powf((s + 0.055) / 1.055, 2.4)
    }
    return F3(lin((v >> 16) & 0xff), lin((v >> 8) & 0xff), lin(v & 0xff))
}
func toSRGB(_ v: Float) -> Float {
    let c = clamp(v, 0, 1); return c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
}

/// Cheap deterministic hash noise in [0,1).
@inline(__always) func hash(_ x: Int, _ y: Int, _ s: Int = 0) -> Float {
    var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ s &* 1442695040)
    h = (h ^ (h >> 13)) &* 1274126177
    h = h ^ (h >> 16)
    return Float(h & 0xffffff) / Float(0x1000000)
}
/// Smooth value noise.
func vnoise(_ x: Float, _ y: Float, _ s: Int = 0) -> Float {
    let xi = Int(floorf(x)), yi = Int(floorf(y))
    let fx = x - floorf(x), fy = y - floorf(y)
    let ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy)
    let a = hash(xi, yi, s), b = hash(xi + 1, yi, s), c = hash(xi, yi + 1, s), d = hash(xi + 1, yi + 1, s)
    return mixf(mixf(a, b, ux), mixf(c, d, ux), uy)
}

/// Opaque linear-light pixels to an sRGB image, dithered against banding.
func cgImage(_ rgb: [F3], _ w: Int, _ h: Int) -> CGImage {
    var bytes = [UInt8](repeating: 255, count: w * h * 4)
    for i in 0..<(w * h) {
        let d = (hash(i % w, i / w, 77) - 0.5) / 255
        bytes[i * 4 + 0] = UInt8(clamp((toSRGB(rgb[i].x) + d) * 255 + 0.5, 0, 255))
        bytes[i * 4 + 1] = UInt8(clamp((toSRGB(rgb[i].y) + d) * 255 + 0.5, 0, 255))
        bytes[i * 4 + 2] = UInt8(clamp((toSRGB(rgb[i].z) + d) * 255 + 0.5, 0, 255))
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
}

/// 660 x 400 pt installer window. Icons are placed by the packaging script:
/// app centre (170, 196), Applications centre (490, 196), in Finder points from top-left.
let dmgApp = CGPoint(x: 170, y: 196), dmgApps = CGPoint(x: 490, y: 196)

func writeDMG(_ path1x: String, _ path2x: String) {
    for scale in [1, 2] {
        let W = 660 * scale, Hh = 400 * scale
        var rgb = [F3](repeating: .zero, count: W * Hh)
        let sc = Float(scale)
        for y in 0..<Hh { for x in 0..<W {
            let u = Float(x) / sc, v = Float(y) / sc
            // paper with a soft top light and a faint vignette
            let t = v / 400
            var c = mix(linear(0xF1ECE3), linear(0xE3DACC), t * 0.9)
            let dx = (u - 330) / 330, dy = (v - 180) / 260
            c *= 1 - 0.05 * min(dx * dx + dy * dy, 1.6)
            // two soft resting hollows where the icons sit
            for p in [dmgApp, dmgApps] {
                let r = len2(u - Float(p.x), (v - Float(p.y) - 6) * 1.15)
                c *= 1 - 0.035 * expf(-powf(r / 92, 2))
            }
            let g = (hash(x, y, 5) - 0.5) * 0.028 + (vnoise(u / 1.6, v / 1.6, 4) - 0.5) * 0.018
            rgb[y * W + x] = c * (1 + g)
        } }
        let ctx = bitmap(W, Hh)
        ctx.draw(cgImage(rgb, W, Hh), in: CGRect(x: 0, y: 0, width: W, height: Hh))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let flipY: (CGFloat) -> CGFloat = { 400 - $0 }
        // the quiet cue: a row of dots that grow toward Applications, ending in a soft chevron
        let y0 = flipY(dmgApp.y - 2)
        let xs = stride(from: CGFloat(252), through: 404, by: 13).map { $0 }
        for (i, x) in xs.enumerated() {
            let t = CGFloat(i) / CGFloat(xs.count - 1)
            let r = 1.3 + 1.1 * t
            ctx.setFillColor(srgb(0x8A8075, 0.35 + 0.35 * t))
            ctx.fillEllipse(in: CGRect(x: x - r, y: y0 - r, width: 2 * r, height: 2 * r))
        }
        // the chevron is the only colour in the window: Lagoon
        ctx.setStrokeColor(srgb(0x1FB6D5, 0.95)); ctx.setLineWidth(2.4); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: 410, y: y0 + 7)); ctx.addLine(to: CGPoint(x: 418, y: y0)); ctx.addLine(to: CGPoint(x: 410, y: y0 - 7)); ctx.strokePath()
        label(ctx, "Drag Jott to Applications", 330, flipY(318) - 26, size: 13, color: srgb(0x6E655B), weight: 0.0, center: true)
        label(ctx, "Say it messy. Send it clean.", 330, flipY(318) - 44, size: 11, color: srgb(0x9A9085), center: true)
        savePNG(ctx.makeImage()!, scale == 1 ? path1x : path2x, dpi: 72 * scale)
    }
}

/// Preview: the background with the icons composited where Finder will place them.
func dmgPreview(_ bg2x: String, _ appsIcon: CGImage?, _ path: String) {
    guard let bg = loadCG(bg2x) else { return }
    let ctx = makeCtx(1320, 800 + 56, srgb(0xD8D8D8))
    ctx.setFillColor(srgb(0xEDEAE6)); ctx.fill(CGRect(x: 0, y: 800, width: 1320, height: 56))
    label(ctx, "Jott", 660, 818, size: 26, color: srgb(0x4A4640), weight: 0.3, center: true)
    ctx.draw(bg, in: CGRect(x: 0, y: 0, width: 1320, height: 800))
    let iconPt: CGFloat = 128
    for (p, im, name) in [(dmgApp, Optional(appIcon(px: 256)), "Jott"), (dmgApps, appsIcon, "Applications")] {
        guard let im else { continue }
        let x = p.x * 2 - iconPt, yTop = p.y * 2 - iconPt + 56
        put(ctx, im, x, yTop, iconPt * 2)
        label(ctx, name, p.x * 2, 856 - (yTop + iconPt * 2 + 34), size: 24, color: srgb(0x2B2926), center: true)
    }
    saveCtx(ctx, path)
}

// MARK: - Main

let cmd = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "all"
let root = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : FileManager.default.currentDirectoryPath
let ex = "\(root)/explorations", out = "\(root)/out"

func systemIcons() -> [(String, CGImage)] {
    // Converted from /System/Applications/*.app icns by build.sh (sips).
    ["Notes", "Voice Memos", "Calculator", "Weather", "Freeform"].compactMap { n in
        loadCG("\(root)/.build/sys/\(n).png").map { (n, $0) }
    }
}

func writeIcon() {
    savePNG(appIcon(px: 1024), "\(out)/AppIcon-1024.png")
    writeText(markSVG(), "\(out)/jot-mark.svg")
    writeIconset("\(root)/.build/AppIcon.iconset")
    writeIconBundle("\(out)/Jott.icon")
    savePNG(appIcon(px: 1024, dark: true), "\(ex)/AppIcon-dark-1024.png")
    sizeSheet("\(ex)/sheet-sizes.png")
    systemSheet(systemIcons(), "\(ex)/sheet-system.png")
}

func writeExtras() {
    writeMenuBar("\(out)/menubar")
    menuPreview("\(out)/menubar", "\(ex)/sheet-menubar.png")
    writeSite("\(out)/site")
    writeDMG("\(out)/dmg-background.png", "\(out)/dmg-background@2x.png")
    dmgPreview("\(out)/dmg-background@2x.png", loadCG("\(root)/.build/sys/Applications.png"), "\(ex)/sheet-dmg-preview.png")
}

switch cmd {
case "all": writeIcon(); writeExtras()
case "icon": writeIcon()
case "extras": writeExtras()
case "dmg":
    writeDMG("\(out)/dmg-background.png", "\(out)/dmg-background@2x.png")
    dmgPreview("\(out)/dmg-background@2x.png", loadCG("\(root)/.build/sys/Applications.png"), "\(ex)/sheet-dmg-preview.png")
default:
    print("usage: jotart [all|icon|extras|dmg] <BrandingDir>")
}
