import SwiftUI

/// Dictionary > Replacements: "when Jott hears X, write Y". A heading, one
/// line saying what it is, an add card in the same style as the word field,
/// and, once there are any, one card of rows in the settings-row style.
struct JotReplacementsSection: View {
    @Environment(JotServices.self) private var services

    private enum Field { case heard, written }

    @State private var heard = ""
    @State private var written = ""
    @State private var note: String?
    @State private var fresh: DictionaryReplacement.ID?
    @FocusState private var focus: Field?

    /// Newest first, so the one you just added is where you are looking.
    private var list: [DictionaryReplacement] { Array(services.dictionary.replacements.reversed()) }
    private var canAdd: Bool {
        !heard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !written.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            JotSectionHeader(title: "Replacements", count: list.isEmpty ? nil : list.count) { EmptyView() }
            Text("When Jott hears one thing, write another. For names it gets wrong, or text you say often.")
                .font(JotFont.make(.secondary))
                .foregroundStyle(JotColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            addCard
                .padding(.top, 16)
            if !list.isEmpty {
                listCard
                    .padding(.top, 16)
            }
        }
        .onChange(of: heard) { note = nil }
        .onChange(of: written) { note = nil }
    }

    // MARK: Add

    private var addCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                field("When Jott hears", text: $heard, as: .heard)
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(JotColor.tertiary)
                    .accessibilityHidden(true)
                field("Write", text: $written, as: .written)
                if canAdd {
                    Button("Add", action: add)
                        .buttonStyle(JotBubblePress(scale: 0.94))
                        .font(JotFont.make(.body, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(Capsule().fill(JotColor.fill))
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
            }
            .frame(minHeight: 30)
            .padding(.horizontal, JotMetric.cardPaddingH)
            .padding(.vertical, JotMetric.cardPaddingV)
            .jotGlass()
            .overlay(
                RoundedRectangle(cornerRadius: JotMetric.cardRadius, style: .continuous)
                    .strokeBorder(JotColor.tintFocus.opacity(focus != nil ? 1 : 0), lineWidth: 1.5)
            )
            .animation(JotMotion.hover, value: focus != nil)
            .animation(JotMotion.snappy, value: canAdd)

            if let note {
                Text(note)
                    .font(JotFont.make(.secondary))
                    .foregroundStyle(JotColor.secondary)
                    .padding(.leading, 4)
                    .transition(.opacity)
            }
        }
    }

    /// Both fields are one line. A growing "Write" (vertical axis) was tried
    /// and sat 4 pt off the other field's baseline, so longer text scrolls.
    private func field(_ title: String, text: Binding<String>, as which: Field) -> some View {
        TextField(title, text: text, prompt: Text(title).foregroundStyle(JotColor.tertiary))
            .textFieldStyle(.plain)
            .font(JotFont.make(.large))
            .focused($focus, equals: which)
            .onSubmit { if canAdd { add() } }
            .frame(maxWidth: .infinity)
    }

    private func add() {
        let result = services.dictionary.addReplacement(heard: heard, written: written, matchCase: false)
        withJotAnimation(JotMotion.gentle) {
            switch result {
            case .added(let replacement):
                heard = ""
                written = ""
                note = nil
                fresh = replacement.id
                JotHaptics.success()
            case .duplicate(let existing):
                note = "Jott already replaces \u{201C}\(existing)\u{201D}."
                fresh = services.dictionary.replacements.first { $0.heard == existing }?.id
            case .heardTooLong:
                note = "Keep what Jott hears to 60 characters or fewer."
            case .writtenTooLong:
                note = "Keep what Jott writes to 2,000 characters or fewer."
            case .empty:
                note = nil
            }
        }
        if case .added = result { focus = .heard }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            withJotAnimation(JotMotion.gentle) { fresh = nil }
        }
    }

    // MARK: List

    private var listCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, replacement in
                if index > 0 { JotSettingsDivider() }
                JotReplacementRow(replacement: replacement, isFresh: fresh == replacement.id) {
                    withJotAnimation(JotMotion.gentle) { services.dictionary.removeReplacement(replacement.id) }
                    JotHaptics.tap()
                }
                .transition(.opacity)
            }
        }
        .padding(.vertical, JotMetric.cardPaddingV - JotSettingsRow<EmptyView>.verticalPadding)
        .jotSurface()
        .animation(JotMotion.gentle, value: list)
    }
}

/// heard → written. The remove button appears on hover at the trailing edge,
/// as a history row's actions do; a context menu and an accessibility action
/// say "Remove" too.
struct JotReplacementRow: View {
    let replacement: DictionaryReplacement
    var isFresh = false
    let onRemove: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(replacement.heard)
                .font(JotFont.make(.body))
                .foregroundStyle(JotColor.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(JotColor.tertiary)
                .accessibilityHidden(true)
            Text(Self.oneLine(replacement.written))
                .font(JotFont.make(.body))
                .foregroundStyle(JotColor.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            JotRowAction(symbol: "xmark", help: "Remove", tint: JotColor.secondary, action: onRemove)
                .opacity(hovered ? 1 : 0)
                .allowsHitTesting(hovered)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, JotSettingsRow<EmptyView>.verticalPadding)
        .frame(minHeight: 60)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isFresh ? JotColor.tintSelection : .clear)
                .padding(.horizontal, JotLayout.rowInset)
        )
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .contextMenu { Button("Remove", role: .destructive, action: onRemove) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(replacement.heard), written as \(Self.oneLine(replacement.written))")
        .accessibilityAction(named: "Remove", onRemove)
    }

    /// Line breaks in `written` are kept when it is typed; the row shows it on one line.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }
}
