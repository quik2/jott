import SwiftUI

// The six setup screens.

// MARK: 1. Welcome

struct SetupWelcome: View {
    @Environment(JotServices.self) private var services
    @State private var appeared = false
    @Environment(\.jotReduceMotion) private var reduceMotion
    @Environment(\.jotPointer) private var pointer

    var body: some View {
        SetupPage(title: services.firstName.isEmpty ? "Hi there." : "Hi, \(services.firstName).",
                  message: "Texts, email, Slack, Claude: say it, and Jott types it.") {
            // The brand mark itself, floating, catching the accent light.
            JotAppIconImage(size: 156)
                .shadow(color: JotColor.vivid.opacity(0.35), radius: 30, y: 14)
                .rotation3DEffect(.degrees(reduceMotion || !JotPlayful.enabled ? 0 : Double(((pointer?.x ?? 0.5) - 0.5) * 10)),
                                  axis: (x: 0, y: 1, z: 0))
                .rotation3DEffect(.degrees(reduceMotion || !JotPlayful.enabled ? 0 : Double((0.5 - (pointer?.y ?? 0.5)) * 8)),
                                  axis: (x: 1, y: 0, z: 0))
                .animation(.spring(response: 0.9, dampingFraction: 0.92), value: pointer)
                .scaleEffect(appeared || reduceMotion ? 1 : 0.82)
                .opacity(appeared ? 1 : 0)
                .onAppear { withAnimation(JotMotion.pick(JotMotion.pop.delay(0.1), reduceMotion: reduceMotion)) { appeared = true } }
        } extra: {
            // Plain text, not a capsule: it is a promise, not a button.
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").foregroundStyle(JotColor.ink)
                Text("Free. No account. Your words stay on this Mac.")
                    .foregroundStyle(JotColor.secondary)
            }
            .font(JotFont.make(.secondary, .semibold))
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: 2. Microphone

struct SetupMicrophone: View {
    @Environment(JotServices.self) private var services
    @State private var heardYou = false

    var body: some View {
        let granted = services.permissions.microphone == .granted
        let level = services.inputLevel.level
        SetupPage(title: granted ? "Say something." : "Let Jott hear you.",
                  message: granted
                    ? "Talk normally and watch the bars move. That\u{2019}s Jott listening, right here on this Mac."
                    : (services.permissions.microphone == .denied
                        ? "Microphone access is off. Turn on Jott in Privacy & Security, then come back."
                        : "Jott turns your voice into text right here, on this Mac. Nothing is uploaded, ever.")) {
            ZStack {
                if granted {
                    JotVoiceBars(level: level, count: 17, maxHeight: 120)
                        .padding(.horizontal, 30)
                        .frame(height: 160)
                        .jotGlass(radius: 40)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else {
                    JotHeroArt(art: .microphone, height: 176, fallbackSymbol: "mic")
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
            }
            .jotAnimation(JotMotion.gentle, value: granted)
        } extra: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(JotColor.ink)
                    .symbolEffect(.bounce, value: heardYou)
                Text("Jott can hear you.")
                    .font(JotFont.make(.body, .semibold))
                    .foregroundStyle(JotColor.primary)
            }
            .opacity(heardYou ? 1 : 0)
            .scaleEffect(heardYou ? 1 : 0.8)
            .accessibilityHidden(!heardYou)
            .frame(height: 24)
        }
        .onAppear { if granted { services.inputLevel.startMonitoring() } }
        .onDisappear { services.inputLevel.stopMonitoring() }
        .onChange(of: granted) { _, now in
            if now { services.inputLevel.startMonitoring(); JotHaptics.success() }
        }
        .onChange(of: level > 0.35) { _, loud in
            if loud && !heardYou {
                withJotAnimation(JotMotion.pop) { heardYou = true }
                JotHaptics.tap()
            }
        }
    }
}

// MARK: 3. Accessibility

struct SetupAccessibility: View {
    @Environment(JotServices.self) private var services
    let advance: () -> Void
    @State private var poll: Task<Void, Never>?
    @State private var showCheck = false

    var body: some View {
        let granted = services.permissions.accessibility == .granted
        SetupPage(title: granted ? "Jott can type for you." : "Let Jott type for you.",
                  message: granted
                    ? "That\u{2019}s it. Jott can now put your words into any app."
                    : "To type into other apps and read the text around your cursor, macOS asks you to turn Jott on.") {
            ZStack {
                if showCheck {
                    SetupGlassCheck()
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                } else {
                    JotHeroArt(art: .accessibility, height: 120, fallbackSymbol: "switch.2")
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
        } extra: {
            // The card tells the truth: its switch is off while we wait and
            // turns on when permission arrives.
            VStack(spacing: 12) {
                SetupSettingsRowMock(on: granted)
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to turn it on\u{2026}")
                        .font(JotFont.meta)
                        .foregroundStyle(JotColor.secondary)
                }
                .frame(height: 20)
                .opacity(granted ? 0 : 1)
                .accessibilityHidden(granted)
            }
        }
        .onAppear {
            if granted { showCheck = true }
            startPolling()
        }
        .onDisappear { poll?.cancel() }
        .onChange(of: granted) { _, now in
            guard now else { return }
            withJotAnimation(JotMotion.pop) { showCheck = true }
            JotHaptics.success()
            // Let the check land, then move on by itself.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.4))
                if services.permissions.accessibility == .granted { advance() }
            }
        }
    }

    private func startPolling() {
        poll?.cancel()
        poll = Task { @MainActor in
            while !Task.isCancelled {
                services.permissions.refresh()
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }
}

/// A small copy of the exact System Settings row they need. The switch shows
/// the real state: off while waiting, sliding on once Jott is allowed.
struct SetupSettingsRowMock: View {
    let on: Bool
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            JotAppIconImage(size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text("Jott").font(JotFont.make(.body, .semibold)).foregroundStyle(JotColor.primary)
                Text("Privacy & Security \u{203A} Accessibility").font(JotFont.make(.small)).foregroundStyle(JotColor.secondary)
            }
            Spacer(minLength: 16)
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? JotColor.fill : JotColor.capsule.opacity(2.4))
                Circle().fill(JotColor.knob).shadow(color: JotColor.knobShadow, radius: 2, y: 1).padding(2.5)
            }
            .frame(width: 42, height: 25)
        }
        .padding(.leading, 14)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .jotGlass()
        .animation(JotMotion.pick(JotMotion.pop, reduceMotion: reduceMotion), value: on)
        .accessibilityElement()
        .accessibilityLabel(on ? "Jott is turned on under Privacy and Security, Accessibility."
                               : "In System Settings, turn on Jott under Privacy and Security, Accessibility.")
    }
}

/// A round Liquid Glass disc tinted with the accent, with a white check that draws itself
/// in, resting on the same soft light as the other illustrations. Used for
/// "permission granted" and "you\u{2019}re all set".
struct SetupGlassCheck: View {
    var size: CGFloat = 104
    @State private var tick: CGFloat = 0
    @State private var popped = false
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        CheckShape()
            .trim(from: 0, to: tick)
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round))
            .frame(width: size * 0.4, height: size * 0.3)
            .frame(width: size, height: size)
            .glassEffect(.regular.tint(JotColor.vivid.opacity(0.75)), in: Circle())
            .jotArtGround(width: size * 0.9, height: size * 0.16)
            .scaleEffect(popped || reduceMotion ? 1 : 0.8)
            .onAppear {
                if reduceMotion { tick = 1; popped = true; return }
                withAnimation(JotMotion.pop) { popped = true }
                withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.42).delay(0.18)) { tick = 1 }
            }
            .accessibilityElement()
            .accessibilityLabel("Done")
    }
}

private struct CheckShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.midY + r.height * 0.05))
        p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        return p
    }
}

// MARK: 4. Try it

struct SetupTryIt: View {
    @Environment(JotServices.self) private var services
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let activity = services.activity
        let key = services.settings.shortcut
        SetupPage(title: headline(activity), message: subtitle(activity, key: key)) {
            ZStack {
                // A soft accent pool under the key that brightens while you hold it.
                Ellipse()
                    .fill(JotColor.vivid.opacity(activity.isShortcutPressed ? 0.34 : 0.14))
                    .frame(width: 220, height: 56)
                    .blur(radius: 22)
                    .offset(y: 54)
                JotKeycapRow(keys: key.keys, size: .large, isPressed: activity.isShortcutPressed)
            }
            .jotAnimation(JotMotion.pop, value: activity.isShortcutPressed)
        } extra: {
            VStack(spacing: 12) {
                // The floating pill, as it appears on screen: only while the key
                // is held or the words are on their way. Its slot stays, so the
                // field never moves.
                JotMiniPill(phase: activity.phase, level: services.inputLevel.level)
                    .opacity(activity.phase == .idle ? 0 : 1)
                    .accessibilityHidden(activity.phase == .idle)
                    .frame(height: 30)
                field
            }
        }
        .jotAnimation(JotMotion.gentle, value: activity.phase)
        .jotAnimation(JotMotion.hover, value: focused)
        .onAppear {
            focused = true
            // Sample data only: fill after focus lands, so the text isn't selected-all.
            if !activity.typesResults, let t = activity.lastTranscript, text.isEmpty {
                DispatchQueue.main.async { text = t }
            }
        }
        // No meter here: the pill shows only while a dictation records, and
        // then the level is the recorder's own. Opening the microphone for
        // the whole step would switch a Bluetooth headset to call mode.
        .onChange(of: activity.lastTranscript) { _, new in
            // One writer only. The real app types into this focused field
            // itself, exactly as it does in any other app; filling it here as
            // well typed the sentence twice. Sample data types nothing, so
            // there the view shows the text.
            guard !activity.typesResults else {
                if new != nil { JotHaptics.success() }
                return
            }
            if let new, !text.contains(new) {
                withJotAnimation(JotMotion.gentle) { text = text.isEmpty ? new : text + " " + new }
                JotHaptics.success()
            }
        }
    }

    private func subtitle(_ activity: any DictationActivityProviding, key: DictationShortcut) -> String {
        switch activity.phase {
        case .listening: return "Keep talking. Let go of \(key.spoken) when you\u{2019}re done."
        case .processing: return "Your words are on their way."
        case .idle:
            if activity.lastTranscript != nil { return "Say it messy, send it clean. It works the same in every app." }
            return focused ? "Hold \(key.spoken) and talk the way you think, then let go."
                           : "Click in the box, then hold \(key.spoken) and talk."
        }
    }

    private func headline(_ activity: any DictationActivityProviding) -> String {
        switch activity.phase {
        case .listening: return "Listening\u{2026}"
        case .processing: return "Typing it out\u{2026}"
        case .idle: return activity.lastTranscript == nil ? "Give it a try." : "That\u{2019}s it."
        }
    }

    private var field: some View {
        TextField("", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(JotFont.make(.large))
            .lineLimit(3...4)
            .focused($focused)
            // Our own placeholder, set in a few points so the caret never sits on it.
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Your words will appear here.")
                        .font(JotFont.make(.large))
                        .foregroundStyle(JotColor.tertiary)
                        .padding(.leading, 4)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .jotGlass()
            .overlay(RoundedRectangle(cornerRadius: JotMetric.cardRadius, style: .continuous)
                .strokeBorder(JotColor.tintFocus.opacity(focused ? 1 : 0), lineWidth: 2))
            .accessibilityLabel("Practice text")
    }
}

// MARK: 5. Make it yours

/// The optional extras, in one card: the texting style, what's on screen,
/// Polish's model when it is not here yet, and where the pill goes. Each can
/// be left as it is; Settings has all of them later.
struct SetupMakeItYours: View {
    @Environment(JotServices.self) private var services
    /// Polish's row stays for the whole step once shown, so a download that
    /// finishes here ends on "Ready" instead of the row vanishing.
    @State private var showsPolish = false

    var body: some View {
        SetupPage(title: "Make it yours.",
                  message: "A few extras, all optional. They\u{2019}re under Writing later too.",
                  wide: true) {
            EmptyView()
        } extra: {
            VStack(alignment: .leading, spacing: 14) {
                JotSettingsCard {
                    if let style = JotPersonalStyleHooks.service {
                        SetupTextingStyleRow(service: style)
                        JotSettingsDivider()
                    }
                    JotSettingsRow("Use what\u{2019}s on screen",
                                   subtitle: "Reads the text near your cursor so names come out right.") {
                        JotSettingsSwitch(label: "Use what\u{2019}s on screen",
                                          isOn: services.settings.binding(\.usesScreenContext))
                    }
                    if showsPolish, let polish = services.polish {
                        JotSettingsDivider()
                        SetupPolishRow(polish: polish)
                    }
                }
                HStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                        .foregroundStyle(JotColor.ink)
                    Text("Tip: drag the pill anywhere on your screen.")
                        .foregroundStyle(JotColor.secondary)
                }
                .font(JotFont.make(.secondary, .semibold))
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .onAppear {
            let status = services.polish?.status
            showsPolish = status != nil && status != .needsMoreMemory
        }
    }
}

/// Learn my texting style, in one row: the button turns into what is
/// happening (Full Disk Access, learning, learned).
private struct SetupTextingStyleRow: View {
    let service: any JotPersonalStyleServicing

    var body: some View {
        JotSettingsRow("Learn my texting style", subtitle: subtitle) { control }
            .animation(JotMotion.gentle, value: service.state)
            .onAppear { service.setSectionVisible(true) }
            .onDisappear { service.setSectionVisible(false) }
    }

    private var subtitle: String {
        switch service.state {
        case .notLearned: return "So texts sound like you. Reads sent messages on this Mac."
        case .needsPermission: return "Jott needs Full Disk Access to read your sent messages."
        case .waitingForAccess: return "In System Settings, drag Jott into the list and switch it on."
        case .learning(let line): return line
        case .learned: return "Learned. Your texts will sound like you."
        case .failed(let message): return message
        }
    }

    @ViewBuilder private var control: some View {
        switch service.state {
        case .notLearned:
            Button("Learn") { service.learn() }
                .jotSecondaryButton()
                .accessibilityLabel("Learn my texting style")
        case .needsPermission:
            Button("Allow Access") { service.allowAccess() }
                .jotSecondaryButton()
        case .waitingForAccess(let restartSuggested):
            if restartSuggested {
                Button("Restart Jott") { service.restart() }
                    .jotSecondaryButton()
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Waiting for Full Disk Access")
            }
        case .learning:
            ProgressView().controlSize(.small).accessibilityLabel("Learning")
        case .learned:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(JotColor.ink)
                .accessibilityLabel("Learned")
        case .failed:
            Button("Try Again") { service.learn() }
                .jotSecondaryButton()
        }
    }
}

/// Polish's model, when it is not on this Mac yet: its size and Download,
/// then the progress. Skipping it is fine; the main window's Writing page has it.
private struct SetupPolishRow: View {
    let polish: any PolishProviding

    var body: some View {
        let status = polish.status
        JotSettingsRow("Polish", subtitle: subtitle(status)) {
            HStack(spacing: 12) {
                if let progress = status?.progress {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                        .tint(JotColor.fill)
                        .frame(width: 80)
                        .accessibilityLabel("Download progress")
                }
                switch status?.action {
                case .download:
                    Button("Download") { polish.download() }
                        .jotSecondaryButton()
                        .accessibilityLabel("Download the Polish model")
                case .cancel:
                    Button("Cancel") { polish.cancelDownload() }
                        .jotSecondaryButton()
                case .retry:
                    Button("Try Again") { polish.retry() }
                        .jotSecondaryButton()
                case nil:
                    if status == nil {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(JotColor.ink)
                            .accessibilityLabel("Ready")
                    }
                }
            }
        }
    }

    private func subtitle(_ status: JotPolishStatus?) -> String {
        switch status {
        case nil: return polish.mode == .off ? "Off. Turn it on under Writing."
            : "Ready. It tidies your sentences, and writes the reply when you say \u{201C}respond\u{201D}."
        case .needsDownload(let size)?: return "Tidies your sentences and writes replies for you. The model is \(size)."
        case let other?: return other.message
        }
    }
}

// MARK: 6. Done

/// The finish: Jott's own icon, the same glass artwork that opened setup, with
/// a small check that draws itself in. A flat or tinted disc on its own does
/// not read as glass on this solid surface, so the 3D icon carries it.
private struct SetupDoneArt: View {
    @State private var appeared = false
    @State private var tick: CGFloat = 0
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        JotAppIconImage(size: 148)
            .shadow(color: JotColor.vivid.opacity(0.35), radius: 30, y: 14)
            .overlay(alignment: .bottomTrailing) {
                CheckShape()
                    .trim(from: 0, to: tick)
                    .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                    .frame(width: 17, height: 13)
                    .frame(width: 42, height: 42)
                    .background(Circle().fill(JotColor.fill))
                    .overlay(Circle().strokeBorder(JotColor.surface, lineWidth: 3.5))
                    .scaleEffect(appeared || reduceMotion ? 1 : 0.4)
                    .opacity(appeared ? 1 : 0)
                    .offset(x: 4, y: 4)
            }
            .scaleEffect(appeared || reduceMotion ? 1 : 0.9)
            .onAppear {
                if reduceMotion { appeared = true; tick = 1; return }
                withAnimation(JotMotion.pop.delay(0.1)) { appeared = true }
                withAnimation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.4).delay(0.32)) { tick = 1 }
            }
            .accessibilityElement()
            .accessibilityLabel("Done")
    }
}

struct SetupDone: View {
    @Environment(JotServices.self) private var services
    @Binding var openAtLogin: Bool

    var body: some View {
        SetupPage(title: "Just jott it.",
                  message: "Hold \(services.settings.shortcut.spoken) in any app, say what\u{2019}s on your mind, and let go."
                    + (services.polish.map { $0.mode != .off } == true
                       ? " In a chat, say \u{201C}respond\u{201D} or \u{201C}tell them\u{2026}\u{201D} and Jott writes the reply in your voice." : "")) {
            SetupDoneArt()
        } extra: {
            Toggle(isOn: $openAtLogin) {
                Text("Open at login")
                    .font(JotFont.make(.body, .semibold))
                    .foregroundStyle(JotColor.primary)
            }
            .toggleStyle(JotBubbleToggleStyle())
            .padding(.leading, 22)
            .padding(.trailing, 11)
            .frame(height: 56)
            .jotGlass()
        }
    }
}
