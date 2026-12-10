import SwiftUI

/// Writing, a page of the main window: everything about how text comes out.
/// Polish and what's on screen, the texting style, and the style for each
/// kind of app, each shown with a sentence written by the real rules. Built
/// from the same groups and rows as Settings.
struct JotWritingView: View {
    @Environment(JotServices.self) private var services

    var body: some View {
        JotPage(title: JotSection.writing.title,
                subtitle: "How Jott turns what you say into text.") {
            VStack(alignment: .leading, spacing: JotSettingsLayout.groupGap) { groups }
                .padding(.top, JotLayout.headerGap)
        }
    }

    @ViewBuilder private var groups: some View {
        JotSettingsGroup {
            if let polish = services.polish {
                JotPolishRows(polish: polish)
                JotSettingsDivider()
            }
            JotSettingsRow("Use what\u{2019}s on screen",
                           subtitle: "Reads the text near your cursor so names come out right. Nothing is kept.") {
                JotSettingsSwitch(label: "Use what\u{2019}s on screen",
                                  isOn: services.settings.binding(\.usesScreenContext))
            }
        }
        if let service = JotPersonalStyleHooks.service {
            JotTextingStyleGroup(service: service)
        }
        JotSettingsGroup("Style by app",
                         footer: "Styles change only capitals and punctuation. Apps in a browser count as everything else.") {
            ForEach(Array(AppKind.allCases.enumerated()), id: \.element) { index, kind in
                if index > 0 { JotSettingsDivider() }
                JotStyleRow(kind: kind, style: Binding(get: { services.settings.style(for: kind) },
                                                       set: { services.settings.setStyle($0, for: kind) }))
            }
        }
    }
}

// MARK: - Polish

/// The Off / On / Max choice, and under it, only when there is something to
/// say, one line about the model with its one button.
struct JotPolishRows: View {
    let polish: any PolishProviding

    var body: some View {
        JotSettingsRow("Polish", subtitle: "Tidies your sentences, and writes the reply when you say \u{201C}respond\u{201D}. An AI model that runs on this Mac.") {
            modePicker
        }
        if let status = polish.status {
            JotSettingsDivider()
            JotSettingsRow("Model", subtitle: status.message) {
                HStack(spacing: 12) {
                    if let progress = status.progress {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .tint(JotColor.fill)
                            .frame(width: 96)
                            .accessibilityLabel("Download progress")
                    }
                    actionButton(status.action)
                }
            }
        }
    }

    /// A native segmented control. A Mac without enough memory for Max still
    /// shows it, as a disabled segment (`selectionDisabled` disables that one
    /// segment of the underlying NSSegmentedControl).
    private var modePicker: some View {
        Picker("", selection: Binding(get: { polish.mode }, set: { polish.mode = $0 })) {
            ForEach(JotPolishMode.allCases) { mode in
                Text(mode.title)
                    .tag(mode)
                    .selectionDisabled(mode == .max && !polish.isMaxAvailable)
            }
        }
        .jotSegmentedPicker("Polish")
        .help(polish.isMaxAvailable ? "Max uses a larger model." : JotPolishStatus.needsMoreMemory.message)
    }

    @ViewBuilder
    private func actionButton(_ action: JotPolishStatus.Action?) -> some View {
        switch action {
        case .download:
            Button("Download") { polish.download() }
                .jotSecondaryButton()
                .accessibilityLabel("Download the model")
        case .cancel:
            Button("Cancel") { polish.cancelDownload() }
                .jotSecondaryButton()
                .accessibilityLabel("Cancel the download")
        case .retry:
            Button("Try Again") { polish.retry() }
                .jotSecondaryButton()
        case nil:
            EmptyView()
        }
    }
}

// MARK: - Style by app

/// One kind of app: its name and a few of its apps, the three styles, and
/// under them the same sentence written the chosen way by the real rules.
private struct JotStyleRow: View {
    let kind: AppKind
    @Binding var style: DictationStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 16) {
                HStack(spacing: 8) {
                    Text(kind.title).font(JotFont.rowEmphasis).foregroundStyle(JotColor.primary)
                    HStack(spacing: 4) {
                        ForEach(kind.installedApps, id: \.self) { JotAppIcon(bundleID: $0, size: 16) }
                    }
                }
                .help(kind.examples)
                Spacer(minLength: 12)
                Picker("", selection: $style) {
                    ForEach(DictationStyle.allCases) { Text($0.title).tag($0) }
                }
                .jotSegmentedPicker("\(kind.title) style")
            }
            // Written by the same rules that style a real dictation.
            Text(StyleRules.apply(style, to: kind.sample))
                .font(JotFont.meta)
                .foregroundStyle(JotColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .animation(JotMotion.snappy, value: style)
                .accessibilityLabel("Example: \(StyleRules.apply(style, to: kind.sample))")
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, JotSettingsRow<EmptyView>.verticalPadding)
        .accessibilityElement(children: .contain)
    }
}

extension DictationStyle {
    var title: String {
        switch self {
        case .formal: return "Formal"
        case .casual: return "Casual"
        case .veryCasual: return "Very casual"
        }
    }
}

extension AppKind {
    var title: String {
        switch self {
        case .personal: return "Personal messages"
        case .work: return "Work messages"
        case .email: return "Email"
        case .aiAndCode: return "AI and code"
        case .other: return "Everything else"
        }
    }

    /// Which apps count, shown as the row's help.
    var examples: String {
        switch self {
        case .personal: return "Messages, WhatsApp and similar"
        case .work: return "Slack and Teams"
        case .email: return "Mail, Outlook and similar"
        case .aiAndCode: return "Claude, ChatGPT, code editors and terminals"
        case .other: return "Notes, documents, apps in a browser and any other app"
        }
    }

    /// What you might say there. Each is styled live by the real rules.
    var sample: String {
        switch self {
        case .personal: return StyleRules.exampleSentence
        case .work: return "Hi, quick update. The build is ready for review, and I'll share the link after standup."
        case .email: return "Hello, thanks for sending this over. I'll read it tonight and reply by Friday."
        case .aiAndCode: return "Okay, run the tests again. Then tell me which ones fail."
        case .other: return "Okay, the first draft is done. Next I need to check the numbers."
        }
    }

    /// Up to three of this kind's apps that are on this Mac, for their icons.
    @MainActor var installedApps: [String] {
        Array((AppKindTable.entries[self] ?? []).filter { JotAppIcon.icon(for: $0) != nil }.prefix(3))
    }
}

// MARK: - Your texting style

/// "Your texting style": Jott learns, once and on this Mac, how the user
/// writes in their sent messages, so a dictated text sounds like them.
/// Nothing is read until the user clicks Learn; when macOS needs Full Disk
/// Access first, "Allow Access" walks through it and learning starts by
/// itself once access works. Forgetting it is in Settings, under Privacy & data.
private struct JotTextingStyleGroup: View {
    let service: any JotPersonalStyleServicing

    @Environment(\.jotPageShown) private var pageShown
    @State private var appeared = false
    @State private var showingExamples = false

    var body: some View {
        JotSettingsGroup { rows }
            .onAppear {
                appeared = true
                service.setSectionVisible(pageShown)
                if JotPersonalStyleHooks.opensExamples { showingExamples = true }
            }
            .onDisappear {
                appeared = false
                service.setSectionVisible(false)
            }
            .onChange(of: pageShown) { _, shown in service.setSectionVisible(appeared && shown) }
            .animation(JotMotion.gentle, value: service.state)
            .sheet(isPresented: $showingExamples) {
                JotPersonalStyleExamplesSheet(service: service)
            }
    }

    @ViewBuilder private var rows: some View {
        switch service.state {
        case .notLearned:
            JotSettingsRow("Your texting style",
                           subtitle: "Learns from your sent messages so texts sound like you.") {
                Button("Learn") { service.learn() }
                    .jotSecondaryButton()
                    .accessibilityLabel("Learn my texting style")
            }
        case .needsPermission:
            JotSettingsRow("Your texting style",
                           subtitle: "Jott needs Full Disk Access to read your sent messages.") {
                HStack(spacing: 8) {
                    if service.hasSavedStyle { cancelButton }
                    Button("Allow Access") { service.allowAccess() }
                        .jotSecondaryButton()
                }
            }
        case .waitingForAccess(let restartSuggested):
            JotSettingsRow("Waiting for Full Disk Access",
                           subtitle: restartSuggested
                               ? "Switched it on? macOS may need Jott to restart first."
                               : "In System Settings, drag Jott into the list and switch it on.") {
                HStack(spacing: 8) {
                    cancelButton
                    if restartSuggested {
                        Button("Restart Jott") { service.restart() }
                            .jotSecondaryButton()
                    } else {
                        Button("Open System Settings") { service.allowAccess() }
                            .jotSecondaryButton()
                    }
                }
            }
        case .learning(let line):
            JotSettingsRow("Learning your texting style", subtitle: line) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Learning")
            }
        case .learned(let summary):
            JotSettingsRow("Your texting style", subtitle: summary.description) {
                Button("Update") { service.learn() }
                    .jotSecondaryButton()
                    .help("Read your sent messages again and relearn")
            }
            JotSettingsDivider()
            JotSettingsRow("Examples",
                           subtitle: "From \(summary.messageCount.formatted()) messages, \(summary.learnedAt.formatted(date: .long, time: .omitted)).") {
                Button("Show\u{2026}") { showingExamples = true }
                    .jotSecondaryButton()
                    .accessibilityLabel("Show examples")
            }
        case .failed(let message):
            JotSettingsRow("Your texting style", subtitle: message) {
                HStack(spacing: 8) {
                    if service.hasSavedStyle { cancelButton }
                    Button("Try Again") { service.learn() }
                        .jotSecondaryButton()
                }
            }
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { service.showSaved() }
            .buttonStyle(JotTextButtonStyle())
    }
}

/// The kept examples, each removable.
private struct JotPersonalStyleExamplesSheet: View {
    let service: any JotPersonalStyleServicing
    @Environment(\.dismiss) private var dismiss

    private var examples: [JotPersonalStyleExample] {
        if case .learned(let summary) = service.state { return summary.examples }
        return []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    JotSectionHeader(title: "Examples", count: examples.isEmpty ? nil : examples.count) { EmptyView() }
                    Text("Messages you sent, for the voice of replies you ask Jott to write. Remove any you\u{2019}d rather it didn\u{2019}t use.")
                        .font(JotFont.meta)
                        .foregroundStyle(JotColor.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 16)
                Button("Done") { dismiss() }
                    .jotSecondaryButton()
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, JotMetric.cardPaddingH)
            .padding(.top, JotMetric.cardPaddingV)
            .padding(.bottom, 14)

            if examples.isEmpty {
                Text("No examples left. Jott still matches your formatting.")
                    .font(JotFont.row)
                    .foregroundStyle(JotColor.secondary)
                    .padding(.horizontal, JotMetric.cardPaddingH)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(examples.enumerated()), id: \.element.id) { index, example in
                            if index > 0 { JotSettingsDivider() }
                            JotPersonalStyleExampleRow(example: example) {
                                withJotAnimation(JotMotion.gentle) { service.removeExample(example.id) }
                                JotHaptics.tap()
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollEdgeEffectHidden(true, for: .all)
            }
        }
        .frame(width: 520, height: 520)
    }
}

private struct JotPersonalStyleExampleRow: View {
    let example: JotPersonalStyleExample
    let onRemove: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(example.text)
                .font(JotFont.row)
                .foregroundStyle(JotColor.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            JotRowAction(symbol: "xmark", help: "Remove", tint: JotColor.secondary, action: onRemove)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .contextMenu { Button("Remove", role: .destructive, action: onRemove) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(example.text)
        .accessibilityAction(named: "Remove", onRemove)
    }
}
