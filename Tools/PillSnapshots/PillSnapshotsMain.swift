import AppKit
import SwiftUI

/// `make pill-snapshots`: renders the Jott pill as the window server draws it
/// (real Liquid Glass needs the window server; `ImageRenderer` draws no glass).
///
/// Each render is a borderless window of this process holding a synthetic
/// backdrop with the real `FlowPillRootView` on top; the tool captures only
/// its own windows, so nothing else on screen is ever read.
///
/// Output (in the output directory):
/// - `sheet-<light|dark>@<1x|2x>.png`: every state over a white document, a
///   dark app and a colourful photo.
/// - `states/<state>-<backdrop>-<appearance>@2x.png`: one image per cell.
/// - `transitions/<name>-<backdrop>.png`: frame strips of the key transitions
///   captured live at ~30 fps (left to right), plus `frames/` per frame.
///
/// Usage: PillSnapshots <output dir> <fonts dir> [--states-only | --transitions-only]
///        [--accent <preset name or #RRGGBB>]   (default Lagoon)
@main
struct PillSnapshots {
    @MainActor
    static func main() {
        let args = CommandLine.arguments
        let outDir = URL(fileURLWithPath: args.count > 1 ? args[1] : "build/pill-snapshots", isDirectory: true)
        let fontDir = URL(fileURLWithPath: args.count > 2 ? args[2] : "Resources/Fonts", isDirectory: true)
        let statesOnly = args.contains("--states-only")
        let transitionsOnly = args.contains("--transitions-only")
        if let i = args.firstIndex(of: "--accent"), i + 1 < args.count {
            JotAccentStore.shared.choice = JotAccentChoice(storageValue: args[i + 1])
        }
        try? FileManager.default.removeItem(at: outDir)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        FlowPillFonts.registerBundled(from: fontDir)
        if !FlowPillFonts.hasFigtree { print("warning: Figtree not found in \(fontDir.path); using the system font") }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let runner = SnapshotRunner(outDir: outDir)
        Task { @MainActor in
            if !transitionsOnly { await runner.renderSheets() }
            if !statesOnly { await runner.renderTransitions() }
            print("wrote \(runner.written) images to \(outDir.path)")
            exit(0)
        }
        app.run()
    }
}

// MARK: - Cases

@MainActor
struct SnapshotCase {
    var name: String
    var time: Double = 0.3
    var setup: (FlowPillModel) -> Void
}

@MainActor
enum SnapshotCases {
    static let holdKey = "fn"
    static let toggleKey = "⌃ Space"

    static func model(_ c: SnapshotCase) -> FlowPillModel {
        let m = FlowPillModel()
        m.fixedTime = c.time
        m.holdKeyLabel = holdKey
        m.toggleKeyLabel = toggleKey
        c.setup(m)
        return m
    }

    static let all: [SnapshotCase] = [
        SnapshotCase(name: "01 resting") { _ in },
        SnapshotCase(name: "02 hover") { m in
            m.hovering = true
            m.tooltip = m.defaultTooltip
        },
        SnapshotCase(name: "03 starting mic") { m in m.phase = .recording },
        SnapshotCase(name: "04 listening, quiet", time: 0.9) { m in
            m.phase = .recording; m.micActive = true
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.10))
        },
        SnapshotCase(name: "05 listening, speech", time: 0.55) { m in
            m.phase = .recording; m.micActive = true
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.45))
        },
        SnapshotCase(name: "06 listening, loud", time: 0.2) { m in
            m.phase = .recording; m.micActive = true
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.8))
        },
        SnapshotCase(name: "07 hands-free", time: 0.7) { m in
            m.phase = .recording; m.micActive = true; m.triggerMode = .toggle
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.6))
            m.hovering = true
            m.tooltip = m.defaultTooltip
        },
        SnapshotCase(name: "08 transcribing", time: FlowPillSweepMath.period * 0.45) { m in
            m.phase = .processing; m.micActive = true
        },
        SnapshotCase(name: "09 inserted") { m in m.phase = .success },
        SnapshotCase(name: "10 error") { m in m.showingError = true },
        SnapshotCase(name: "11 error card") { m in
            m.showingError = true
            m.notice = FlowPillNotice(status: .error, title: "Couldn't hear anything. Check your microphone.")
        },
        SnapshotCase(name: "12 long error card") { m in
            m.showingError = true
            m.notice = FlowPillNotice(status: .error, title: "Transcription failed: the speech model could not be loaded from the app bundle. Reinstall Jott and try again.")
        },
        SnapshotCase(name: "13 info card") { m in
            m.notice = FlowPillNotice(status: .info, title: "Copied instead of pasted", action: .init(title: "Undo") {})
        },
        SnapshotCase(name: "19 cancelled, undo") { m in
            m.notice = FlowPillNotice(status: .info, title: "Dictation cancelled", action: .init(title: "Undo") {})
        },
        SnapshotCase(name: "20 hold hint") { m in
            m.hint = FlowPillTooltip(text: FlowPillHint.holdKey, keyLabel: holdKey)
        },
        SnapshotCase(name: "21 hands-free, cancel hovered", time: 0.7) { m in
            m.phase = .recording; m.micActive = true; m.triggerMode = .toggle
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.6))
            m.hovering = true
            m.setHoveredButton(.cancel)
        },
        SnapshotCase(name: "22 hands-free, stop hovered", time: 0.7) { m in
            m.phase = .recording; m.micActive = true; m.triggerMode = .toggle
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.6))
            m.hovering = true
            m.setHoveredButton(.stop)
        },
        SnapshotCase(name: "16 getting ready", time: 4) { m in m.engineStatus = .loading },
        SnapshotCase(name: "17 getting ready, hover", time: 9) { m in
            m.engineStatus = .loading
            m.hovering = true
            m.tooltip = m.defaultTooltip
        },
        SnapshotCase(name: "18 model failed, hover") { m in
            m.engineStatus = .failed("The speech model couldn't load. Open Settings to retry.")
            m.hovering = true
            m.tooltip = m.defaultTooltip
        },
        SnapshotCase(name: "14 solid: listening", time: 0.55) { m in
            m.reduceTransparencyOverride = true
            m.phase = .recording; m.micActive = true
            m.settleLevel(toward: FlowPillLevelMapping.target(forNormalizedLevel: 0.45))
        },
        SnapshotCase(name: "15 solid: hover") { m in
            m.reduceTransparencyOverride = true
            m.hovering = true
            m.tooltip = m.defaultTooltip
        },
    ]
}

// MARK: - Backdrops

enum Backdrop: String, CaseIterable {
    case document, darkApp = "dark-app", photo

    var title: String {
        switch self {
        case .document: return "White document"
        case .darkApp: return "Dark app"
        case .photo: return "Photo"
        }
    }
}

/// Synthetic backdrops (invented text, no real content).
struct BackdropView: View {
    let kind: Backdrop

    var body: some View {
        switch kind {
        case .document:
            ZStack(alignment: .topLeading) {
                Color.white
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<12, id: \.self) { i in
                        Text(i % 4 == 0 ? "Quarterly notes, draft three" : "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore.")
                            .font(.system(size: i % 4 == 0 ? 15 : 13, weight: i % 4 == 0 ? .semibold : .regular, design: .serif))
                            .foregroundStyle(Color.black.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .padding(14)
            }
        case .darkApp:
            ZStack(alignment: .topLeading) {
                Color(red: 0.11, green: 0.11, blue: 0.12)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<12, id: \.self) { i in
                        HStack(spacing: 6) {
                            Text("\(i + 41)").foregroundStyle(Color.white.opacity(0.25))
                            Text(["let level = smoother.step(toward: target)", "if state == .listening { glow.opacity = level }",
                                  "func render(_ frame: Frame) -> Image {", "    return pipeline.run(frame) // TODO"][i % 4])
                                .foregroundStyle(i % 3 == 0 ? Color(red: 0.98, green: 0.56, blue: 0.75) : Color(red: 0.8, green: 0.85, blue: 0.95))
                        }
                        .font(.system(size: 13, design: .monospaced))
                    }
                }
                .padding(14)
            }
        case .photo:
            ZStack {
                LinearGradient(colors: [Color(red: 0.98, green: 0.62, blue: 0.32), Color(red: 0.86, green: 0.27, blue: 0.47),
                                        Color(red: 0.33, green: 0.2, blue: 0.62)], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Color(red: 1, green: 0.9, blue: 0.5).opacity(0.85), .clear], center: UnitPoint(x: 0.3, y: 0.85),
                               startRadius: 2, endRadius: 140)
                RadialGradient(colors: [Color(red: 0.1, green: 0.45, blue: 0.35).opacity(0.9), .clear], center: UnitPoint(x: 0.72, y: 0.95),
                               startRadius: 2, endRadius: 120)
                RadialGradient(colors: [Color.white.opacity(0.7), .clear], center: UnitPoint(x: 0.55, y: 0.78),
                               startRadius: 1, endRadius: 40)
            }
        }
    }
}

// MARK: - Rendering

typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

@MainActor
final class SnapshotRunner {
    let outDir: URL
    var written = 0
    /// `CGWindowListCreateImage` is marked unavailable in Swift; it still works
    /// and is used here only on this process's own windows.
    private let capture: WindowImageFn = unsafeBitCast(
        dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")!, to: WindowImageFn.self)

    /// Each cell shows the bottom of the pill window: room for a card above the pill.
    static let cell = CGSize(width: 512, height: 190)
    static let labelWidth: CGFloat = 150

    init(outDir: URL) { self.outDir = outDir }

    private func makeWindow(size: CGSize, appearance: NSAppearance.Name, root: some View) -> NSWindow {
        // Placed off every display so nothing flashes on screen; the window
        // server still composites it.
        let w = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: appearance)
        w.isReleasedWhenClosed = false
        w.hasShadow = false
        w.contentView = NSHostingView(rootView: root.frame(width: size.width, height: size.height))
        w.orderFrontRegardless()
        return w
    }

    private func grab(_ w: NSWindow, scale2x: Bool) -> CGImage? {
        let options: UInt32 = (1 << 0) | (scale2x ? (1 << 3) : (1 << 4))
        return capture(.null, 1 << 3, UInt32(w.windowNumber), options)?.takeRetainedValue()
    }

    private func save(_ image: CGImage, _ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        if (try? data.write(to: url)) != nil { written += 1 }
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    // MARK: State sheets

    func renderSheets() async {
        let cases = SnapshotCases.all
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let sheet = StateSheet(cases: cases, appearanceName: appearanceName)
            let size = CGSize(width: Self.labelWidth + Self.cell.width * 3,
                              height: 34 + Self.cell.height * CGFloat(cases.count))
            let w = makeWindow(size: size, appearance: appearance, root: sheet)
            await pause(1.0)
            for scale2x in [false, true] {
                if let img = grab(w, scale2x: scale2x) {
                    save(img, outDir.appendingPathComponent("sheet-\(appearanceName)@\(scale2x ? 2 : 1)x.png"))
                    if scale2x { cropCells(img, cases: cases, appearanceName: appearanceName) }
                }
            }
            w.orderOut(nil)
        }
    }

    private func cropCells(_ img: CGImage, cases: [SnapshotCase], appearanceName: String) {
        let s = CGFloat(img.width) / (Self.labelWidth + Self.cell.width * 3)
        // Close-up sheet: the 240 x 80 pt around the pill in every cell, for judging detail.
        let close = CGSize(width: 240 * s, height: 80 * s)
        let W = Int(close.width * 3), H = Int(close.height * CGFloat(cases.count))
        if let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            for (row, _) in cases.enumerated() {
                for col in 0..<3 {
                    let r = CGRect(x: (Self.labelWidth + Self.cell.width * CGFloat(col) + 136) * s,
                                   y: (34 + Self.cell.height * CGFloat(row + 1) - 80) * s,
                                   width: close.width, height: close.height).integral
                    guard let c = img.cropping(to: r) else { continue }
                    ctx.draw(c, in: CGRect(x: CGFloat(col) * close.width, y: CGFloat(H) - CGFloat(row + 1) * close.height,
                                           width: close.width, height: close.height))
                }
            }
            if let out = ctx.makeImage() { save(out, outDir.appendingPathComponent("closeups-\(appearanceName)@2x.png")) }
        }
        for (row, c) in cases.enumerated() {
            for (col, b) in Backdrop.allCases.enumerated() {
                let r = CGRect(x: (Self.labelWidth + Self.cell.width * CGFloat(col)) * s,
                               y: (34 + Self.cell.height * CGFloat(row)) * s,
                               width: Self.cell.width * s, height: Self.cell.height * s).integral
                guard let cell = img.cropping(to: r) else { continue }
                let slug = c.name.lowercased().replacingOccurrences(of: ",", with: "")
                    .replacingOccurrences(of: ":", with: "").replacingOccurrences(of: " ", with: "-")
                save(cell, outDir.appendingPathComponent("states/\(slug)-\(b.rawValue)-\(appearanceName)@2x.png"))
            }
        }
    }

    // MARK: Transitions

    struct Transition {
        var name: String
        var start: (FlowPillModel) -> Void
        var change: (FlowPillModel) -> Void
        var duration: Double = 0.75
    }

    static let transitions: [Transition] = [
        Transition(name: "1-rest-to-hover", start: { _ in }, change: { m in
            m.hovering = true
            m.tooltip = m.defaultTooltip
        }),
        Transition(name: "2-hover-to-listening", start: { m in
            m.hovering = true
        }, change: { m in
            m.hovering = false
            m.phase = .recording; m.micActive = true
            m.level = 0.7
        }),
        Transition(name: "3-listening-to-transcribing", start: { m in
            m.phase = .recording; m.micActive = true
            m.level = 0.75
        }, change: { m in
            m.level = 0
            m.phase = .processing
        }),
        Transition(name: "4-transcribing-to-inserted-to-rest", start: { m in
            m.phase = .processing; m.micActive = true
        }, change: { m in
            m.phase = .success
            DispatchQueue.main.asyncAfter(deadline: .now() + FlowPillSuccessTiming.hold) {
                m.phase = .idle
                m.micActive = false
            }
        }, duration: 1.6),
        Transition(name: "5-error-card-in", start: { m in
            m.phase = .processing; m.micActive = true
        }, change: { m in
            m.phase = .idle
            m.showingError = true
            m.notice = FlowPillNotice(status: .error, title: "Couldn't hear anything. Check your microphone.")
        }, duration: 0.9),
        Transition(name: "6-error-card-out", start: { m in
            m.showingError = true
            m.notice = FlowPillNotice(status: .error, title: "Couldn't hear anything. Check your microphone.")
        }, change: { m in m.closeNotice() }),
        Transition(name: "7-listening-to-hands-free", start: { m in
            m.phase = .recording; m.micActive = true
            m.level = 0.6
        }, change: { m in m.triggerMode = .toggle }),
    ]

    func renderTransitions() async {
        for t in Self.transitions {
            for (backdrop, appearance, label) in [(Backdrop.document, NSAppearance.Name.aqua, "document-light"),
                                                  (.photo, .darkAqua, "photo-dark")] {
                let model = FlowPillModel()
                model.holdKeyLabel = SnapshotCases.holdKey
                model.toggleKeyLabel = SnapshotCases.toggleKey
                t.start(model)
                let root = PillOnBackdrop(model: model, backdrop: backdrop, size: CGSize(width: 512, height: 160))
                let w = makeWindow(size: CGSize(width: 512, height: 160), appearance: appearance, root: root)
                await pause(0.8)
                var frames: [CGImage] = []
                if let first = grab(w, scale2x: true) { frames.append(first) }
                t.change(model)
                let count = Int(t.duration * 30)
                let start = Date()
                for i in 1...count {
                    let due = start.addingTimeInterval(Double(i) / 30)
                    let wait = due.timeIntervalSinceNow
                    if wait > 0 { await pause(wait) }
                    if let img = grab(w, scale2x: true) { frames.append(img) }
                }
                w.orderOut(nil)
                let dir = outDir.appendingPathComponent("transitions/frames/\(t.name)-\(label)")
                for (i, f) in frames.enumerated() {
                    save(f, dir.appendingPathComponent(String(format: "%03d.png", i)))
                }
                if let strip = Self.strip(frames, every: max(1, frames.count / 12)) {
                    save(strip, outDir.appendingPathComponent("transitions/\(t.name)-\(label).png"))
                }
            }
        }
    }

    /// Lays out every `every`th frame, cropped to the pill's neighbourhood, in a grid of 4 columns.
    static func strip(_ frames: [CGImage], every: Int) -> CGImage? {
        let picked = stride(from: 0, to: frames.count, by: every).map { frames[$0] }
        guard let f0 = picked.first else { return nil }
        let s = CGFloat(f0.width) / 512
        let crop = CGRect(x: 56 * s, y: 0, width: 400 * s, height: 160 * s)
        let cols = 4
        let rows = (picked.count + cols - 1) / cols
        let gap = 4 * s
        let W = Int(CGFloat(cols) * crop.width + CGFloat(cols - 1) * gap)
        let H = Int(CGFloat(rows) * crop.height + CGFloat(rows - 1) * gap)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        for (i, f) in picked.enumerated() {
            guard let c = f.cropping(to: crop) else { continue }
            let col = i % cols, row = i / cols
            let x = CGFloat(col) * (crop.width + gap)
            let y = CGFloat(H) - CGFloat(row + 1) * crop.height - CGFloat(row) * gap
            ctx.draw(c, in: CGRect(x: x, y: y, width: crop.width, height: crop.height))
        }
        return ctx.makeImage()
    }
}

/// Every case (rows) over every backdrop (columns).
struct StateSheet: View {
    let cases: [SnapshotCase]
    let appearanceName: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Jott pill · \(appearanceName)").frame(width: SnapshotRunner.labelWidth, alignment: .leading)
                ForEach(Backdrop.allCases, id: \.self) { b in
                    Text(b.title).frame(width: SnapshotRunner.cell.width)
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.secondary)
            .frame(height: 34)
            ForEach(Array(cases.enumerated()), id: \.offset) { _, c in
                HStack(spacing: 0) {
                    Text(c.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .frame(width: SnapshotRunner.labelWidth - 12, alignment: .leading)
                        .padding(.leading, 12)
                    ForEach(Backdrop.allCases, id: \.self) { b in
                        PillOnBackdrop(model: SnapshotCases.model(c), backdrop: b, size: SnapshotRunner.cell)
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

/// The bottom of the 512 x 614 pill window over a backdrop, clipped to `size`.
struct PillOnBackdrop: View {
    @ObservedObject var model: FlowPillModel
    let backdrop: Backdrop
    let size: CGSize

    var body: some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .background(alignment: .topLeading) {
                BackdropView(kind: backdrop).frame(width: size.width, height: max(size.height, 260), alignment: .topLeading)
            }
            .overlay(alignment: .bottom) {
                FlowPillRootView(model: model).frame(width: 512, height: 614)
            }
            .frame(width: size.width, height: size.height, alignment: .bottom)
            .clipped()
    }
}
