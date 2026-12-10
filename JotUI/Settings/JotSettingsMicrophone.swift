import SwiftUI

/// Settings > Microphone: which input, and a test. Opening Settings never
/// touches the microphone: it is opened only while a test runs (Test, then
/// five seconds or Stop), because merely opening a Bluetooth headset's
/// microphone switches it to call mode and cuts its music.
struct JotSettingsMicrophone: View {
    /// The window is open and not covered. A test stops when it turns false.
    let windowVisible: Bool

    @Environment(JotServices.self) private var services

    var body: some View {
        JotSettingsPage(section: .microphone) {
            JotSettingsGroup(footer: "Automatic avoids Bluetooth headsets. Jott opens the microphone only while you dictate or test it.") {
                JotSettingsRow("Input") {
                    microphonePicker
                }
                JotSettingsDivider()
                JotMicrophoneTestRow(windowVisible: windowVisible)
            }
        }
    }

    private var microphonePicker: some View {
        let settings = services.settings
        let auto = "Automatic" + (settings.systemDefaultMicrophoneName.map { " (\($0))" } ?? "")
        return Picker("", selection: Binding<String>(
            get: { settings.selectedMicrophoneID ?? "__auto" },
            set: { settings.selectedMicrophoneID = $0 == "__auto" ? nil : $0 })) {
            Text(auto).tag("__auto")
            Divider()
            ForEach(settings.microphones) { Text($0.name).tag($0.id) }
        }
        .jotMenuPicker("Microphone")
    }
}

/// "Test microphone": the meter lights only between Test and Stop (or five
/// seconds), and says afterwards whether Jott heard anything.
struct JotMicrophoneTestRow: View {
    let windowVisible: Bool

    @Environment(JotServices.self) private var services
    @Environment(\.jotPageShown) private var pageShown

    enum Phase: Equatable { case idle, testing, heard, silent }
    @State private var phase: Phase = .idle
    @State private var heardDuringTest = false
    @State private var timer: Task<Void, Never>?

    static let duration: Duration = .seconds(5)

    var body: some View {
        let denied = services.permissions.microphone == .denied
        JotSettingsRow("Test microphone", subtitle: denied ? "Jott isn\u{2019}t allowed to use the microphone." : subtitle) {
            HStack(spacing: 14) {
                if denied {
                    Button("Open System Settings") { services.permissions.openMicrophoneSettings() }
                        .jotSecondaryButton()
                } else {
                    // The bars follow the level themselves; this row does not redraw with it.
                    JotLevelMeter(source: services.inputLevel, bars: 14, height: 16, barWidth: 4)
                        .opacity(phase == .testing ? 1 : 0.55)
                    Button(phase == .testing ? "Stop" : "Test") { phase == .testing ? stop() : start() }
                        .jotSecondaryButton()
                        .frame(minWidth: 72)
                        .accessibilityLabel(phase == .testing ? "Stop the microphone test" : "Test the microphone")
                }
            }
        }
        .background {
            // Only while testing: watches the level for "Jott can hear you".
            if phase == .testing {
                JotHearingProbe(source: services.inputLevel) { heardDuringTest = true }
            }
        }
        .jotAnimation(JotMotion.snappy, value: phase)
        .onChange(of: pageShown) { _, shown in if !shown { stop() } }
        .onChange(of: windowVisible) { _, visible in if !visible { stop() } }
        .onDisappear { stop() }
        .onAppear { if JotSettingsHooks.startsMicrophoneTest { start() } }
    }

    private var subtitle: String {
        switch phase {
        case .idle: return "Check that Jott can hear you."
        case .testing: return "Say something\u{2026}"
        case .heard: return "Jott can hear you."
        case .silent: return "Jott heard nothing. Try another input."
        }
    }

    private func start() {
        guard phase != .testing else { return }
        if services.permissions.microphone == .notDetermined { services.permissions.requestMicrophone() }
        heardDuringTest = false
        phase = .testing
        services.inputLevel.startMonitoring()
        timer = Task { @MainActor in
            try? await Task.sleep(for: Self.duration)
            guard !Task.isCancelled else { return }
            stop()
        }
    }

    /// Releases the microphone. Safe to call when no test is running.
    private func stop() {
        timer?.cancel()
        timer = nil
        guard phase == .testing else { return }
        services.inputLevel.stopMonitoring()
        phase = heardDuringTest ? .heard : .silent
        if heardDuringTest { JotHaptics.success() }
    }
}

/// Reads the input level (so only this tiny view redraws with it) and
/// reports the first time it rises above speech level.
private struct JotHearingProbe: View {
    let source: any InputLevelProviding
    let onHeard: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: source.level > 0.3) { _, loud in if loud { onHeard() } }
            .accessibilityHidden(true)
    }
}

/// Preview hooks; the app leaves these alone.
@MainActor
enum JotSettingsHooks {
    /// The preview's `--mic-test` starts a test as the page opens, for a capture.
    static var startsMicrophoneTest = false
}
