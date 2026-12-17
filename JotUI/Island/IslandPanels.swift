import AppKit
import SwiftUI

// What grows above the bar: the three chips' panels (Microphone, Polish,
// the app in front) and ⋯ All settings. Each part is also what a typed
// result shows open (IslandResultsView), so a setting looks the same
// wherever it is found.

// MARK: Microphone

struct IslandMicList: View {
    @Bindable var model: IslandModel
    var top = true

    var body: some View {
        let st = model.services.settings
        VStack(spacing: 0) {
            row(id: nil, name: "Automatic", detail: "Picks the best mic that\u{2019}s connected", glyph: .auto)
            ForEach(st.microphones) { mic in
                row(id: mic.id, name: mic.name, detail: Self.detail(mic.link), glyph: Self.glyph(mic))
            }
        }
    }

    enum Glyph { case auto, symbol(String) }

    private func row(id: String?, name: String, detail: String, glyph: Glyph) -> some View {
        let chosen = model.services.settings.selectedMicrophoneID == id
        return IslandRow(model: model, key: "mic-" + (id ?? "auto"), title: Text(name),
                         subtitle: detail.isEmpty ? nil : Text(detail), top: top,
                         action: { model.setMicrophone(id) }) {
            Group {
                switch glyph {
                case .auto:
                    ZStack(alignment: .topTrailing) {
                        Text("A").font(.system(size: 15, weight: .light)).frame(width: 18, height: 18)
                        Image(systemName: "sparkle").font(.system(size: 6, weight: .bold)).offset(x: 2, y: 0)
                    }
                case .symbol(let s): Image(systemName: s).font(.system(size: 14))
                }
            }
            .foregroundStyle(chosen ? Color.white : IslandPalette.fg2)
            .animation(.easeOut(duration: 0.2), value: chosen)
            .frame(width: 18, height: 18)
        } trail: {
            HStack(spacing: 14) {
                if chosen, id != nil {
                    IslandMicMeter(model: model)
                }
                IslandCheck(on: chosen)
            }
        }
    }

    static func detail(_ link: MicrophoneDevice.Link) -> String {
        switch link {
        case .builtIn: return "Built in"
        case .bluetooth: return "Bluetooth"
        case .usb: return "USB"
        case .other: return ""
        }
    }

    static func glyph(_ mic: MicrophoneDevice) -> Glyph {
        let n = mic.name.lowercased()
        if n.contains("airpods") { return .symbol("airpods") }
        if n.contains("display") || n.contains("monitor") { return .symbol("display") }
        switch mic.link {
        case .builtIn: return .symbol("laptopcomputer")
        case .bluetooth: return .symbol("headphones")
        default: return .symbol("mic")
        }
    }
}

/// Five teal bars on the live microphone, only while the panel shows it.
struct IslandMicMeter: View {
    @Bindable var model: IslandModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: model.fixedTime != nil)) { context in
            let t = model.fixedTime ?? context.date.timeIntervalSinceReferenceDate
            let level = model.fixedTime != nil ? 0.05 : model.services.inputLevel.level
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { i in
                    let n = 0.7 + 0.4 * sin(t * (8 + 2.1 * Double(i)) + Double(i))
                    let h = 14 * min(max(level * (1.25 - abs(Double(i) - 2) * 0.17) * n * 1.3, 0.3), 1)
                    Capsule().fill(IslandPalette.teal).frame(width: 3, height: h)
                }
            }
            .frame(height: 14)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Polish

struct IslandPolishControl: View {
    @Bindable var model: IslandModel

    var body: some View {
        let p = model.services.polish
        let mode = p?.mode ?? .off
        VStack(alignment: .leading, spacing: 0) {
            IslandSegmented(options: JotPolishMode.allCases.map(\.title),
                            selected: JotPolishMode.allCases.firstIndex(of: mode) ?? 0,
                            disabled: (p?.isMaxAvailable ?? true) ? [] : [2]) { i in
                model.setPolish(JotPolishMode.allCases[i])
            }
            Text(Self.describe(mode))
                .font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                .id(mode)
                .transition(.asymmetric(insertion: .opacity.animation(IslandMotion.enter.delay(0.06)),
                                        removal: .opacity.animation(.easeIn(duration: 0.06))))
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                .padding(.top, 10)
            IslandExpansion(open: statusLine != nil, indent: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) {
                        Text(statusLine?.text ?? "").font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                        if let action = statusLine?.action {
                            Text(" \u{00B7} ").font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                            Button(action.title) { action.run() }
                                .buttonStyle(.plain).font(IslandFont.body).foregroundStyle(IslandPalette.fg)
                        }
                    }
                    .padding(.top, 8)
                    if let f = statusLine?.progress {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08))
                                Capsule().fill(IslandPalette.teal).frame(width: g.size.width * f)
                            }
                        }
                        .frame(height: 2)
                        .padding(.top, 8)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .animation(IslandMotion.h.animation, value: statusLine?.text)
        .onChange(of: p?.status) { old, new in
            if case .downloading? = old, new == nil {
                model.maxReady = true
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(1600))
                    model.maxReady = false
                }
            }
        }
    }

    static func describe(_ mode: JotPolishMode) -> String {
        switch mode {
        case .off: return "Types exactly what you said."
        case .on: return "Removes filler, fixes punctuation, writes lists."
        case .max: return "Also tightens wording, with a larger model on this Mac."
        }
    }

    struct Line {
        struct Action { var title: String; var run: () -> Void }
        var text: String
        var action: Action?
        var progress: Double?
    }

    private var statusLine: Line? {
        if model.maxReady { return Line(text: "Max is ready.") }
        guard let p = model.services.polish, let s = p.status else { return nil }
        switch s {
        case let .downloading(f, done, total):
            return Line(text: "Downloading \(done) of \(total)", action: .init(title: "Cancel") {
                p.cancelDownload()
                if p.mode == .max { p.mode = .on }
            }, progress: min(max(f, 0), 1))
        case .needsDownload(let size):
            return Line(text: "Needs a \(size) download", action: .init(title: "Download") { p.download() })
        case .notEnoughSpace, .failed, .couldNotStart:
            return Line(text: s.message, action: .init(title: "Try again") { p.retry() })
        case .verifying, .needsMoreMemory:
            return Line(text: s.message)
        }
    }
}

// MARK: Styles (the app in front, and each kind of app)

/// The same sentence written three ways; the chosen way has the check.
struct IslandStyleRows: View {
    @Bindable var model: IslandModel
    var kind: AppKind
    var sentence: String
    var top = true

    var body: some View {
        let current = model.services.settings.style(for: kind)
        VStack(spacing: 0) {
            ForEach(DictationStyle.allCases) { style in
                IslandRow(model: model, key: "style-\(style.rawValue)" + (top ? "" : "-\(kind.rawValue)"),
                          title: Text(IslandSample.tinted(sentence, style)), subtitle: Text(style.islandTitle), top: top,
                          action: { model.setStyle(style, for: kind) }) {
                    EmptyView()
                } trail: {
                    IslandCheck(on: current == style)
                }
            }
        }
    }
}

/// Friends · Messages, WhatsApp   Very casual  (each opens in place).
struct IslandKindsList: View {
    @Bindable var model: IslandModel
    var depth: Int
    var top = false
    var indent: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ForEach(AppKind.allCases) { kind in
                let key = "kind-\(kind.rawValue)"
                let open = model.isExpanded(key)
                IslandRow(model: model, key: key,
                          title: Text.two(kind.islandTitle, kind.islandApps.isEmpty ? "" : " \u{00B7} \(kind.islandApps)"),
                          top: top, compact: true, hideHighlight: open,
                          action: { model.toggleExpanded(key, depth: depth) }) {
                    EmptyView()
                } trail: {
                    Text(model.services.settings.style(for: kind).islandTitle).font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                }
                IslandExpansion(open: open, indent: indent) {
                    IslandStyleRows(model: model, kind: kind, sentence: IslandSample.sentence(for: kind), top: false)
                }
            }
        }
    }
}

struct IslandHerePanel: View {
    @Bindable var model: IslandModel

    var body: some View {
        let open = model.isExpanded("other")
        VStack(spacing: 0) {
            IslandStyleRows(model: model, kind: model.appKind, sentence: IslandSample.here)
            IslandRow(model: model, key: "other", title: Text("Other apps"), hideHighlight: open,
                      action: { model.toggleExpanded("other", depth: 0) }) {
                EmptyView()
            } trail: {
                HStack(spacing: 8) {
                    Text("By kind of app").font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                    IslandChevron(open: open)
                }
            }
            IslandExpansion(open: open, indent: 0) {
                IslandKindsList(model: model, depth: 1)
            }
        }
    }
}

// MARK: All settings (⋯)

struct IslandAllSettings: View {
    @Bindable var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            setting(.shortcut, "shortcut", "keyboard") { IslandShortcutLines(model: model) }
            setting(.sounds, "sounds", "speaker.wave.2") { EmptyView() }
            setting(.openAtLogin, "openAtLogin", "power") { EmptyView() }
            IslandSeparator()
            setting(.pressEnter, "pressEnter", "return") { EmptyView() }
            setting(.voiceMacros, "voiceMacros", "text.bubble") { IslandMacrosList(model: model) }
            setting(.handsFree, "handsFree", "hand.raised") {
                IslandKeyLine(title: "Turn hands-free on and off", caption: "Or add Space while holding fn",
                              model: model, role: .handsFree)
            }
            setting(.pasteLast, "pasteLast", "doc.on.clipboard") {
                IslandKeyLine(title: "Paste your last dictation again", model: model, role: .pasteLast)
            }
            IslandSeparator()
            setting(.microphone, "microphone", "mic") { IslandMicList(model: model, top: false) }
            setting(.polish, "polish", "sparkles") { IslandPolishControl(model: model) }
            setting(.writing(.other), "writing", "pencil", title: "How Jott writes", value: "By app") {
                IslandKindsList(model: model, depth: 1)
            }
            IslandSeparator()
            setting(.words, "words", "book.closed") { IslandWordsList(model: model) }
            setting(.keepHistory, "keepHistory", "clock") { IslandKeepControl(model: model) }
            setting(.screenContext, "screenContext", "eye") { EmptyView() }
            IslandAboutLine(model: model)
        }
    }

    private func setting<C: View>(_ s: IslandSetting, _ key: String, _ icon: String, title: String? = nil, value: String? = nil,
                                  @ViewBuilder content: @escaping () -> C) -> some View {
        let open = model.isExpanded(key)
        return VStack(spacing: 0) {
            IslandRow(model: model, key: key, title: Text(title ?? s.title), compact: true, hideHighlight: open,
                      action: { if s.isToggle { model.toggle(s) } else { model.toggleExpanded(key, depth: 0) } }) {
                IslandGlyph(symbol: icon)
            } trail: {
                if s.isToggle {
                    IslandToggle(on: model.isOn(s))
                } else {
                    Text(value ?? model.value(s)).font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                }
            }
            if !s.isToggle {
                IslandExpansion(open: open) { content() }
            }
        }
    }
}

/// "Hold to talk  fn" and "Open Jott  ⌃ ⌥ J": click the keys to rebind.
struct IslandShortcutLines: View {
    @Bindable var model: IslandModel

    var body: some View {
        VStack(spacing: 0) {
            IslandKeyLine(title: "Hold to talk", caption: "Add Space while holding to go hands-free",
                          model: model, role: .dictation)
            IslandKeyLine(title: "Open Jott", model: model, role: .open)
        }
    }
}

/// One shortcut on a line, its keys a button that records new ones.
struct IslandKeyLine: View {
    var title: String
    var caption: String? = nil
    @Bindable var model: IslandModel
    var role: IslandKeyRecorder.Role

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                if let caption { Text(caption).font(IslandFont.small).foregroundStyle(IslandPalette.fg2.opacity(0.8)) }
            }
            Spacer()
            IslandKeyRecorder(model: model, role: role)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, caption == nil ? 0 : 6)
        .frame(minHeight: 32)
    }
}

/// Click, then press the keys. Esc cancels; a clash is refused with why.
struct IslandKeyRecorder: View {
    enum Role { case dictation, handsFree, pasteLast, open }
    @Bindable var model: IslandModel
    var role: Role
    @State private var recording = false
    @State private var live: [String] = []
    @State private var error: String?
    @State private var monitor: Any?

    private var current: DictationShortcut? {
        let s = model.services.settings
        switch role {
        case .dictation: return s.shortcut
        case .handsFree: return s.handsFreeShortcut
        case .pasteLast: return s.pasteLastShortcut
        case .open: return s.openShortcut
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let error {
                Text(error).font(IslandFont.small).foregroundStyle(IslandPalette.amber).lineLimit(2)
                    .frame(maxWidth: 200, alignment: .trailing)
            }
            HStack(spacing: 4) {
                let keys = recording ? (live.isEmpty ? ["Press keys"] : live) : (current?.keys ?? ["Off"])
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in IslandKbd(label: k) }
            }
            .padding(3)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(recording ? IslandPalette.teal : Color.white.opacity(0.10), lineWidth: 1))
            .contentShape(Rectangle())
            .islandButton(recording ? "Recording shortcut" : "\(current?.keys.joined(separator: " ") ?? "No shortcut"). Change") {
                recording ? stop() : start()
            }
            if role == .handsFree || role == .pasteLast, current != nil, !recording {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(IslandPalette.fg2)
                    .frame(width: 16, height: 16)
                    .islandButton("Turn off") { clear() }
            }
        }
        .onDisappear { if recording { stop() } }
    }

    private func start() {
        error = nil
        live = []
        recording = true
        model.services.settings.beginShortcutCapture()
        var peak: [String] = []
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                if event.type == .keyDown {
                    if event.keyCode == 53 { stop(); return }
                    commit(DictationShortcut(keys: ShortcutKeyNames.modifiers(event.modifierFlags) + [ShortcutKeyNames.key(event)],
                                             isHold: false))
                } else {
                    let mods = ShortcutKeyNames.modifiers(event.modifierFlags, keyCode: event.keyCode)
                    if mods.count >= peak.count { peak = mods }
                    live = mods
                    if mods.isEmpty, peak.count == 1, role == .dictation {
                        commit(DictationShortcut(keys: peak, isHold: true))
                    } else if mods.isEmpty { peak = [] }
                }
            }
            return nil
        }
    }

    private func commit(_ shortcut: DictationShortcut) {
        let s = model.services.settings
        let message: String? = switch role {
        case .dictation: s.setShortcut(shortcut)
        case .handsFree: s.setHandsFreeShortcut(shortcut)
        case .pasteLast: s.setPasteLastShortcut(shortcut)
        case .open: s.setOpenShortcut(shortcut)
        }
        if let message { error = message; live = []; return }
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        live = []
        model.services.settings.endShortcutCapture()
    }

    private func clear() {
        if role == .handsFree { model.services.settings.clearHandsFreeShortcut() } else { model.services.settings.clearPasteLastShortcut() }
    }
}

/// "sign off → Talk soon, Alex", each removable, and a line to add one.
struct IslandMacrosList: View {
    @Bindable var model: IslandModel
    @State private var command = ""
    @State private var text = ""

    var body: some View {
        let st = model.services.settings
        VStack(spacing: 0) {
            ForEach(st.voiceMacros) { m in
                HStack(spacing: 8) {
                    Text.two("\u{201C}\(m.command)\u{201D}", "  \u{2192}  \(m.text.replacingOccurrences(of: "\n", with: " "))",
                             first: IslandPalette.fg)
                        .font(IslandFont.body).lineLimit(1)
                    Spacer()
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(IslandPalette.fg2)
                        .frame(width: 16, height: 16)
                        .islandButton("Remove \(m.command)") { st.removeVoiceMacro(m.id) }
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
            }
            HStack(spacing: 8) {
                field("Say", $command).frame(width: 130)
                Text("\u{2192}").font(IslandFont.body).foregroundStyle(IslandPalette.fg2)
                field("Jott types", $text)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
        }
    }

    private func field(_ prompt: String, _ value: Binding<String>) -> some View {
        TextField("", text: value, prompt: Text(prompt).foregroundStyle(IslandPalette.fg2))
            .textFieldStyle(.plain)
            .font(IslandFont.body)
            .foregroundStyle(IslandPalette.fg)
            .tint(IslandPalette.teal)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.06)))
            .onSubmit(add)
    }

    private func add() {
        guard model.services.settings.addVoiceMacro(command: command, text: text) else { return }
        command = ""
        text = ""
    }
}

/// "Jott 2.0.1 · Up to date · About · Quit".
struct IslandAboutLine: View {
    @Bindable var model: IslandModel

    var body: some View {
        HStack(spacing: 0) {
            Text(versionText).foregroundStyle(IslandPalette.fg2)
            dot
            IslandTextButton(title: "About") { model.actions.openAbout() }
            dot
            IslandTextButton(title: "Quit") { model.actions.quit() }
            Spacer()
        }
        .font(IslandFont.small)
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 2, trailing: 12))
    }

    private var dot: some View { Text(" \u{00B7} ").foregroundStyle(IslandPalette.fg2) }

    private var versionText: String {
        var t = "Jott \(model.services.settings.appVersion)"
        if let u = model.services.updates, u.isAvailable {
            switch u.status {
            case .upToDate?: t += " \u{00B7} Up to date"
            case .ready?: t += " \u{00B7} Update ready"
            default: break
            }
        }
        return t
    }
}

/// A quiet word that acts (About, Quit, Undo).
struct IslandTextButton: View {
    var title: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Text(title)
            .foregroundStyle(hover ? IslandPalette.fg : IslandPalette.fg2)
            .underline(hover, color: IslandPalette.fg2)
            .onHover { hover = $0 }
            .islandButton(title, action: action)
    }
}

struct IslandKeepControl: View {
    @Bindable var model: IslandModel

    var body: some View {
        let all = HistoryKeep.allCases
        IslandSegmented(options: all.map(\.title), selected: all.firstIndex(of: model.services.settings.retention) ?? 0,
                        width: 300) { i in model.services.settings.retention = all[i] }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }
}

/// Your words, as they are spelled.
struct IslandWordsList: View {
    @Bindable var model: IslandModel

    var body: some View {
        IslandFlow(spacing: 12, lineSpacing: 4) {
            ForEach(model.services.dictionary.words, id: \.self) { w in
                Text(w).font(IslandFont.body).foregroundStyle(IslandPalette.fg).frame(minHeight: 20)
            }
        }
        .padding(EdgeInsets(top: 4, leading: 12, bottom: 8, trailing: 12))
    }
}

/// Wraps its children into lines.
struct IslandFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + lineSpacing; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
        }
        return CGSize(width: width, height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += line + lineSpacing; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
