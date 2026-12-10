import AppKit
import SwiftUI

/// `make pill-preview`: a stand-alone app that drives the real
/// `RecordingOverlayManager` (and so the real pill panel) with fake audio.
/// It uses no microphone, Accessibility or Screen Recording access.
///
/// What to check by hand: hover the resting pill (it grows, tooltip after
/// 150 ms), click it while a TextEdit window is focused (focus must stay in
/// TextEdit), click-through around the pill, the hands-free buttons, the
/// right-click menu, and following the pointer between displays.
@main
struct PillPreviewMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = PillPreviewDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        _ = delegate
    }
}

@MainActor
final class PillPreviewDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let controls = PillPreviewControls()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let dir = ProcessInfo.processInfo.environment["PILL_PREVIEW_SCRIPT"] {
            if ProcessInfo.processInfo.environment["PILL_PREVIEW_DARK"] != nil { NSApp.appearance = NSAppearance(named: .darkAqua) }
            if ProcessInfo.processInfo.environment["PILL_PREVIEW_LIGHT"] != nil { NSApp.appearance = NSAppearance(named: .aqua) }
            Task { await PillPreviewScript.run(dir: URL(fileURLWithPath: dir)) }
            return
        }
        controls.start()
        let host = NSHostingView(rootView: PillPreviewControlView(controls: controls))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 640),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Jott Pill Preview"
        window.contentView = host
        window.center()
        window.setFrameOrigin(NSPoint(x: window.frame.minX, y: window.frame.minY + 120))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class PillPreviewControls: ObservableObject {
    enum Audio: String, CaseIterable, Identifiable {
        case silent = "Silent", quiet = "Quiet room", speech = "Speech", loud = "Loud speech"
        var id: String { rawValue }
    }

    let manager = RecordingOverlayManager()
    @Published var audio: Audio = .speech
    @Published var idleBarEnabled = true
    @Published var log: [String] = []
    @Published var lastLevel: Float = 0

    private var mode: RecordingTriggerMode = .hold
    private var normalizer = LiveAudioLevelNormalizer()
    private var audioTimer: Timer?
    private var clock = 0.0

    func start() {
        manager.onPillClicked = { [weak self] in
            MainActor.assumeIsolated {
                self?.note("pill clicked: start hands-free")
                self?.startHandsFree()
            }
        }
        manager.onStopButtonPressed = { [weak self] in
            MainActor.assumeIsolated {
                self?.note("stop pressed: processing, then rest")
                self?.processThenRest()
            }
        }
        manager.onCancelButtonPressed = { [weak self] in
            MainActor.assumeIsolated {
                self?.note("cancel pressed: rest without paste")
                self?.manager.dismiss()
            }
        }
        manager.onOpenSettings = { [weak self] in MainActor.assumeIsolated { self?.note("menu: Settings…") } }
        manager.onPasteLastTranscript = { [weak self] in MainActor.assumeIsolated { self?.note("menu: Paste last transcript") } }
        manager.canPasteLastTranscript = { true }
        manager.setShortcutLabels(hold: "fn", toggle: "Cmd ⌘ + fn")
        manager.setIdleBarEnabled(true)

        // 1024-frame buffers at 48 kHz, as AVCapture delivers them (~47 Hz).
        let timer = Timer(timeInterval: 1024.0 / 48_000, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickAudio() }
        }
        RunLoop.main.add(timer, forMode: .common)
        audioTimer = timer
    }

    func note(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        log.insert("\(stamp)  \(line)", at: 0)
        if log.count > 40 { log.removeLast() }
    }

    func setIdleBar(_ enabled: Bool) {
        idleBarEnabled = enabled
        manager.setIdleBarEnabled(enabled)
    }

    func rest() { manager.dismiss() }

    func initializing(_ mode: RecordingTriggerMode) {
        self.mode = mode
        normalizer.reset()
        manager.showInitializing(mode: mode)
    }

    func listening(_ mode: RecordingTriggerMode) {
        self.mode = mode
        normalizer.reset()
        manager.showRecording(mode: mode, showsRecordingTimer: false)
    }

    func startHandsFree() {
        initializing(.toggle)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.manager.transitionToRecording(mode: .toggle, showsRecordingTimer: false)
        }
    }

    func latchToHandsFree() {
        mode = .toggle
        manager.setRecordingTriggerMode(.toggle, animated: true)
    }

    func processing() { manager.showTranscribing() }

    func processThenRest() {
        manager.showTranscribing()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.manager.showSuccess() }
    }

    func failure() { manager.showFailureIndicator() }

    func error() { manager.showError("Rate limit reached. Try again in a minute.") }

    func longError() {
        manager.showError("Transcription failed: the server returned an unexpected response while uploading the recording. Check your connection.")
    }

    func success() { manager.showSuccess() }

    @Published var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    @Published var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

    func setReduceMotion(_ on: Bool) {
        reduceMotion = on
        manager.setAccessibilityOverrides(reduceMotion: on, reduceTransparency: reduceTransparency)
    }

    func setReduceTransparency(_ on: Bool) {
        reduceTransparency = on
        manager.setAccessibilityOverrides(reduceMotion: reduceMotion, reduceTransparency: on)
    }

    func engine(_ status: FlowPillEngineStatus) { manager.setEngineStatus(status) }

    /// Synthetic microphone RMS, passed through the app's real normalizer and
    /// then the manager's real mapping.
    private func tickAudio() {
        clock += 1024.0 / 48_000
        let noise = 0.0008 * (1 + 0.3 * Double.random(in: -1...1))
        var rms = noise
        switch audio {
        case .silent: rms = 0.00001
        case .quiet: break
        case .speech, .loud:
            let peakDB = audio == .speech ? -24.0 : -14.0
            let syllable = pow(max(0, sin(2 * .pi * 3.7 * clock)), 0.6)
            let phrase = sin(2 * .pi * 0.25 * clock) > -0.6 ? 1.0 : 0.0   // short pauses between phrases
            let db = -45 + (peakDB + 45) * syllable * phrase
            rms = max(noise, pow(10, db / 20))
        }
        let level = normalizer.normalizedLevel(forRMS: Float(rms))
        lastLevel = level
        manager.updateAudioLevel(level)
    }
}

struct PillPreviewControlView: View {
    @ObservedObject var controls: PillPreviewControls

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The pill sits above the Dock on the display under the pointer.")
                .font(.callout)
                .foregroundStyle(.secondary)

            group("Idle") {
                Button("Rest (dismiss)") { controls.rest() }
                Toggle("Idle bar shown", isOn: Binding(get: { controls.idleBarEnabled }, set: { controls.setIdleBar($0) }))
            }
            group("Hold to talk") {
                Button("Initializing") { controls.initializing(.hold) }
                Button("Listening") { controls.listening(.hold) }
                Button("Latch to hands-free") { controls.latchToHandsFree() }
            }
            group("Hands-free") {
                Button("Initializing") { controls.initializing(.toggle) }
                Button("Listening") { controls.listening(.toggle) }
            }
            group("Engine") {
                Button("Loading") { controls.engine(.loading) }
                Button("Ready") { controls.engine(.ready) }
                Button("Failed") { controls.engine(.failed("The speech model couldn't load. Open Settings to retry.")) }
            }
            group("Access") {
                Toggle("Reduce Motion", isOn: Binding(get: { controls.reduceMotion }, set: { controls.setReduceMotion($0) }))
                Toggle("Reduce Transparency", isOn: Binding(get: { controls.reduceTransparency },
                                                            set: { controls.setReduceTransparency($0) }))
            }
            group("After") {
                Button("Processing") { controls.processing() }
                Button("Failure") { controls.failure() }
                Button("Error") { controls.error() }
                Button("Long error") { controls.longError() }
                Button("Inserted") { controls.success() }
            }
            HStack {
                Picker("Fake audio", selection: $controls.audio) {
                    ForEach(PillPreviewControls.Audio.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(String(format: "%.2f", controls.lastLevel))
                    .font(.caption.monospacedDigit())
                    .frame(width: 34)
            }
            Divider()
            Text("Callbacks").font(.caption.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(controls.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced()).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(16)
        .frame(width: 520, height: 640, alignment: .topLeading)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).frame(width: 78, alignment: .leading)
            content()
        }
    }
}

// MARK: - Scripted capture (PILL_PREVIEW_SCRIPT=<dir>)

/// `PILL_PREVIEW_SCRIPT=<dir>`: shows the real pill panel, drives it through
/// shape changes with no input, captures only its own pill window about 150
/// times a second, and writes the frames under `<dir>/<transition>/`.
/// `PILL_PREVIEW_DARK=1` / `PILL_PREVIEW_LIGHT=1` set the app's appearance (the
/// pill must look the same either way), `PILL_PREVIEW_SOLID=1` and
/// `PILL_PREVIEW_REDUCE_MOTION=1` force those settings, `PILL_PREVIEW_DRAG=1`
/// adds a scripted drag to another spot. The model is changed exactly as
/// `RecordingOverlayManager` changes it; hover comes from a stand-in pointer.
@MainActor
enum PillPreviewScript {
    typealias WindowImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    /// Marked unavailable in Swift; used here only on this process's own window.
    static let capture: WindowImageFn = unsafeBitCast(
        dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")!, to: WindowImageFn.self)

    static func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    static func run(dir: URL) async {
        let env = ProcessInfo.processInfo.environment
        let model = FlowPillModel()
        model.holdKeyLabel = "fn"
        if env["PILL_PREVIEW_SOLID"] != nil { model.reduceTransparencyOverride = true }
        if env["PILL_PREVIEW_REDUCE_MOTION"] != nil { model.reduceMotionOverride = true }
        let controller = FlowPillController(model: model)
        // Far from the pill unless a step stands the pointer on it.
        var pointer = CGPoint(x: -10_000, y: -10_000)
        controller.pointerLocation = { pointer }
        // PILL_PREVIEW_POSITION=top-right etc.; the preview never writes defaults.
        var position = FlowPillPosition(storageValue: env["PILL_PREVIEW_POSITION"])
        controller.loadPosition = { position }
        controller.savePosition = { position = $0 }
        controller.show()
        // A steady speaking voice, so frames compare from run to run.
        let audio = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let t = Date().timeIntervalSinceReferenceDate
                let level = Float(0.45 + 0.15 * sin(2 * .pi * 3.7 * t))
                model.setLevelTarget(FlowPillLevelMapping.target(forNormalizedLevel: level))
            }
        }
        RunLoop.main.add(audio, forMode: .common)
        await pause(1.0)
        guard let panel = NSApp.windows.first(where: { $0.title == "Jott Pill" }) else { print("no pill window"); exit(1) }
        let restingPill = FlowPillGeometry.pillRect(size: FlowPillState.resting.size, window: panel.frame, position: position)
        let onPill = CGPoint(x: restingPill.midX, y: restingPill.midY)
        // PILL_PREVIEW_BACKDROP=light|dark: this process's own plain window
        // under the pill, so the glass samples a known backdrop.
        if let backdrop = env["PILL_PREVIEW_BACKDROP"] {
            let under = NSWindow(contentRect: CGRect(x: onPill.x - 120, y: onPill.y - 40, width: 240, height: 80),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
            under.backgroundColor = backdrop == "light" ? .white : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            under.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
            under.ignoresMouseEvents = true
            under.isReleasedWhenClosed = false
            under.orderFrontRegardless()
            await pause(0.5)
        }

        // RecordingOverlayManager's changes, verbatim.
        func record(_ mode: RecordingTriggerModeLite = .hold) {
            model.showingError = false; model.notice = nil
            model.triggerMode = mode; model.micActive = true; model.phase = .recording
            model.startMetering(); model.refreshTooltip()
        }
        func transcribe() {
            model.stopMetering(); model.micActive = true; model.phase = .processing; model.refreshTooltip()
        }
        func rest() {
            model.stopMetering(); model.phase = .idle; model.micActive = false
            model.showingError = false; model.notice = nil; model.refreshTooltip()
        }
        func error() { rest(); model.showingError = true }

        var steps: [(String, () -> Void, () -> Void)] = [
            ("rest-to-listening", { rest() }, { record() }),
            ("listening-to-rest", { record() }, { rest() }),
            ("listening-to-transcribing", { record() }, { transcribe() }),
            ("transcribing-to-rest", { transcribe() }, { rest() }),
            ("hands-free-to-rest", { record(.toggle) }, { rest() }),
            ("listening-to-error", { record() }, { error() }),
            ("error-to-rest", { error() }, { rest() }),
            ("ready-to-listening", { rest(); pointer = onPill }, { pointer = CGPoint(x: -10_000, y: -10_000); record() }),
            ("card-in", { rest() }, {
                error()
                model.notice = FlowPillNotice(status: .error, title: "Couldn't hear anything. Check your microphone.")
            }),
        ]
        // PILL_PREVIEW_ONLY=name,name runs a few.
        if let only = env["PILL_PREVIEW_ONLY"]?.split(separator: ",").map(String.init) {
            steps = steps.filter { only.contains($0.0) }
        }
        for (name, setup, change) in steps {
            setup()
            await pause(1.2)
            let primaryHeight = NSScreen.screens.first!.frame.height
            let f = panel.frame
            // 200 x 60 pt of the window at its pill edge, centred on the pill.
            let cx = FlowPillGeometry.pillCenterX(window: f, position: position)
            let edgeY = position.isTop ? f.maxY - 60 : f.minY
            // PILL_PREVIEW_FULL=1: the whole window instead.
            let rect = env["PILL_PREVIEW_FULL"] != nil
                ? CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
                : CGRect(x: cx - 100, y: primaryHeight - (edgeY + 60), width: 200, height: 60)
            let grab = { capture(rect, 1 << 3, UInt32(panel.windowNumber), (1 << 0) | (1 << 3))?.takeRetainedValue() }
            var frames: [CGImage] = []
            if let g = grab() { frames.append(g) }
            change()
            let start = Date()
            while Date().timeIntervalSince(start) < 0.7 {
                if let g = grab() { frames.append(g) }
                await pause(0.004)
            }
            let sub = dir.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for (i, img) in frames.enumerated() {
                let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
                try? data?.write(to: sub.appendingPathComponent(String(format: "%03d.png", i)))
            }
            print("\(name): \(frames.count) frames")
        }
        if env["PILL_PREVIEW_DRAG"] != nil { await dragDemo(dir: dir, panel: panel, controller: controller,
                                                            pointer: { pointer = $0 }) }
        exit(0)
    }

    /// Drags the resting pill from its spot toward the top right of the screen
    /// through the controller's own press handlers (no synthetic events), lets
    /// go, and records the whole window and where it is, every few ms, until it
    /// settles. `<dir>/drag/frames.tsv` lists each frame's window origin.
    static func dragDemo(dir: URL, panel: NSWindow, controller: FlowPillController,
                         pointer: (CGPoint) -> Void) async {
        let sub = dir.appendingPathComponent("drag")
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let primaryHeight = NSScreen.screens.first!.frame.height
        var log = "frame\tphase\tx\ty\tclick\n"
        var n = 0
        func shoot(_ phase: String) {
            let f = panel.frame
            let rect = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
            if let img = capture(rect, 1 << 3, UInt32(panel.windowNumber), (1 << 0) | (1 << 4))?.takeRetainedValue(),
               let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                try? data.write(to: sub.appendingPathComponent(String(format: "%03d.png", n)))
            }
            log += "\(n)\t\(phase)\t\(f.minX)\t\(f.minY)\t\(clicked)\n"
            n += 1
        }
        var clicked = false
        controller.model.onPillClick = { clicked = true }
        let start = FlowPillGeometry.pillRect(size: FlowPillState.ready.size, window: panel.frame,
                                              position: controller.model.position)
        let from = CGPoint(x: start.midX, y: start.midY)
        let screen = panel.screen?.visibleFrame ?? .zero
        let to = CGPoint(x: screen.maxX - 260, y: screen.maxY - 140)
        pointer(from)
        await pause(0.6)             // hover: the ready bubble
        shoot("hover")
        controller.pressBegan()
        for i in 1...30 {
            let t = Double(i) / 30
            pointer(CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
            controller.pressMoved()
            await pause(0.016)
            shoot("drag")
        }
        controller.pressEnded()
        let end = Date()
        while Date().timeIntervalSince(end) < 0.6 { shoot("settle"); await pause(0.008) }
        pointer(CGPoint(x: -10_000, y: -10_000))
        await pause(0.4)
        shoot("rest")
        try? log.write(to: sub.appendingPathComponent("frames.tsv"), atomically: true, encoding: .utf8)
        print("drag: \(n) frames, position \(controller.model.position.rawValue), clicked \(clicked)")
    }
}
