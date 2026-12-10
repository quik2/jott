import SwiftUI

/// One dictation, directly on the canvas: time, app, text. The whole row is
/// clickable (it opens the full text) and hovering shows what you can do with
/// it: copy, expand, delete. A dictation that came back empty shows what
/// happened in the text's place, and Retry instead of copy.
struct JotHistoryRow: View {
    let entry: DictationEntry
    @Bindable var state: JotMainState
    let query: String
    let onDelete: () -> Void

    @Environment(JotServices.self) private var services
    @State private var hovered = false
    /// Heights of the text laid out in full and clipped to two lines; the row
    /// can expand only when they differ.
    @State private var fullHeight: CGFloat = 0
    @State private var clippedHeight: CGFloat = 0
    @State private var retrying = false
    /// Briefly true after a retry that found nothing.
    @State private var stillNothing = false

    private var expanded: Bool { state.expanded.contains(entry.id) }
    private var copied: Bool { state.copiedEntry == entry.id }
    private var showActions: Bool { hovered || copied || retrying }
    private var truncates: Bool { fullHeight > clippedHeight + 0.5 }
    private var isEmptyRun: Bool { entry.status != .normal }
    private var original: String? { entry.originalToShow }
    /// Names "Use what's on screen" gave the speech model for this dictation
    /// (this session's dictations only; never stored).
    private var screenWords: [String] { services.history.screenWords[entry.id] ?? [] }
    /// More to see: text cut at two lines, an original that differs, or
    /// names from the screen.
    private var canExpand: Bool { !isEmptyRun && (truncates || original != nil || !screenWords.isEmpty) }

    var body: some View {
        // Time and icon sit on the first line; a one-line row is centred in
        // its 44 pt minimum, and every row has the same padding, so the space
        // between rows is constant.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(entry.date.formatted(date: .omitted, time: .shortened))
                .font(JotFont.make(.secondary, .medium))
                .foregroundStyle(JotColor.secondary)
                .frame(width: 68, alignment: .leading)
            JotAppIcon(bundleID: entry.appBundleID, size: 18)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .help(entry.appName ?? "")
            VStack(alignment: .leading, spacing: 10) {
                Group {
                    if isEmptyRun { emptyLabel } else { text }
                }
                .overlay(alignment: .topTrailing) {
                    actions
                        .alignmentGuide(.top) { $0[VerticalAlignment.center] - Self.firstLineMid }
                        .offset(x: Self.actionsWidth + 12)
                }
                if expanded, let original {
                    originalBlock(original)
                }
                if expanded, !screenWords.isEmpty {
                    screenWordsLine
                }
            }
            Color.clear.frame(width: Self.actionsWidth, height: 1)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, JotLayout.rowInset)
        .frame(minHeight: 44)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(hovered ? JotColor.hover : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { if canExpand { state.toggleExpanded(entry.id) } }
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .contextMenu {
            if isEmptyRun {
                if entry.canRetry { Button("Retry", action: retry).disabled(retrying) }
            } else {
                Button("Copy") { state.copy(entry) }
                if original != nil {
                    Button("Copy Original") { state.copyOriginal(entry) }
                }
                if canExpand {
                    Button(expanded ? "Collapse" : "Show All") { state.toggleExpanded(entry.id) }
                }
            }
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .modifier(JotHistoryRowAccessibility(entry: entry, state: state, retry: retry, onDelete: onDelete))
    }

    private static let actionsWidth: CGFloat = 96
    /// Half the first line's height at 15 pt with this line spacing.
    private static let firstLineMid: CGFloat = 10

    private var text: some View {
        // Plain text unless a search is highlighting it: an attributed string
        // is rebuilt and compared on every update of every row on screen.
        let content = query.isEmpty ? Text(entry.text) : Text(JotHighlight.attributed(entry.text, query: query))
        func styled(_ t: Text) -> some View {
            t.font(JotFont.make(.body)).lineSpacing(3)
        }
        return styled(content)
            .foregroundStyle(JotColor.primary)
            .lineLimit(expanded ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Measures whether two lines are enough, at the row's real width.
            .background(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    styled(content).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeight = $0 }
                    styled(content).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { clippedHeight = $0 }
                }
                .hidden()
                .accessibilityHidden(true)
            }
    }

    /// In the text's place: what happened to this dictation.
    private var emptyLabel: some View {
        Text(stillNothing ? "Still nothing heard"
             : entry.status == .failed ? "Couldn\u{2019}t transcribe" : "Nothing heard")
            .font(JotFont.make(.body))
            .lineSpacing(3)
            .foregroundStyle(JotColor.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
    }

    /// What the speech model heard, under the full text, when it differs.
    private func originalBlock(_ original: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(JotColor.hairline).frame(height: 0.5)
            Text("ORIGINAL")
                .font(JotFont.eyebrow)
                .tracking(0.7)
                .foregroundStyle(JotColor.tertiary)
            Text(original)
                .font(JotFont.make(.body))
                .lineSpacing(3)
                .foregroundStyle(JotColor.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .transition(.opacity)
    }

    /// The names from the screen that went into the speech model's prompt:
    /// only the words, never the screen's text.
    private var screenWordsLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "eye")
                .font(.system(size: 10, weight: .semibold))
            Text("From screen: " + screenWords.joined(separator: ", "))
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(JotFont.make(.small))
        .foregroundStyle(JotColor.tertiary)
        .help("Names Jott read on screen and listened for in this dictation. Kept until Jott quits.")
        .transition(.opacity)
    }

    /// Copy, delete, then the chevron, which shows only when there is more to
    /// see. Its slot is always reserved so copy and delete never move. An
    /// empty run has Retry (while it runs, a spinner) and delete only.
    @ViewBuilder private var actions: some View {
        HStack(spacing: 2) {
            if isEmptyRun {
                if entry.canRetry {
                    if retrying {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 30, height: 28)
                            .accessibilityLabel("Retrying")
                    } else {
                        JotRowAction(symbol: "arrow.clockwise", help: "Retry", tint: JotColor.secondary, action: retry)
                    }
                }
                JotRowAction(symbol: "trash", help: "Delete", tint: JotColor.secondary, action: onDelete)
            } else {
                JotRowAction(symbol: copied ? "checkmark" : "doc.on.doc", help: "Copy",
                               tint: copied ? JotColor.ink : JotColor.secondary) { state.copy(entry) }
                JotRowAction(symbol: "trash", help: "Delete", tint: JotColor.secondary, action: onDelete)
                JotRowAction(symbol: expanded ? "chevron.up" : "chevron.down",
                               help: expanded ? "Collapse" : "Show all", tint: JotColor.secondary) {
                    state.toggleExpanded(entry.id)
                }
                .opacity(canExpand ? 1 : 0)
                .allowsHitTesting(canExpand)
                .accessibilityHidden(!canExpand)
            }
        }
        .opacity(showActions ? 1 : 0)
        .allowsHitTesting(showActions)
        .frame(width: Self.actionsWidth, alignment: .trailing)
    }

    private func retry() {
        guard entry.canRetry, !retrying else { return }
        withJotAnimation(JotMotion.snappy) {
            retrying = true
            stillNothing = false
        }
        Task { @MainActor in
            let result = await services.history.retry(entry.id)
            withJotAnimation(JotMotion.snappy) {
                retrying = false
                stillNothing = result == .stillNothing
            }
            guard result == .stillNothing else {
                JotHaptics.success()
                return
            }
            try? await Task.sleep(for: .seconds(2.5))
            withJotAnimation(JotMotion.gentle) { stillNothing = false }
        }
    }
}

/// The row's actions for VoiceOver and keyboard users, matching what hover shows.
private struct JotHistoryRowAccessibility: ViewModifier {
    let entry: DictationEntry
    let state: JotMainState
    let retry: () -> Void
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        if entry.status == .normal {
            content
                .accessibilityAction(named: "Copy") { state.copy(entry) }
                .accessibilityAction(named: "Delete", onDelete)
        } else if entry.canRetry {
            content
                .accessibilityAction(named: "Retry", retry)
                .accessibilityAction(named: "Delete", onDelete)
        } else {
            content.accessibilityAction(named: "Delete", onDelete)
        }
    }
}

/// A row action: a 30 pt target that shows a plate on hover and squeezes on press.
struct JotRowAction: View {
    let symbol: String
    let help: String
    let tint: Color
    let action: () -> Void

    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(hovered ? JotColor.primary : tint)
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(hovered ? JotColor.capsule : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(JotBubblePress(scale: 0.9))
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .help(help)
        .accessibilityLabel(help)
    }
}

enum JotHighlight {
    static func attributed(_ text: String, query: String) -> AttributedString {
        var out = AttributedString(text)
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return out }
        for r in JotInsights.matchRanges(in: text, query: query) {
            guard let lower = AttributedString.Index(r.lowerBound, within: out),
                  let upper = AttributedString.Index(r.upperBound, within: out) else { continue }
            out[lower..<upper].backgroundColor = JotColor.tintHighlight
        }
        return out
    }
}
