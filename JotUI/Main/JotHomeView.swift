import AppKit
import SwiftUI

/// Home answers two things: how much am I using this, and where is that thing
/// I dictated. A greeting, one "This week" card, then history on the canvas
/// with its own search.
struct JotHomeView: View {
    @Environment(JotServices.self) private var services
    @Bindable var state: JotMainState
    @FocusState private var searchFocused: Bool

    private var now: Date { services.now() }

    // The page works from one pass over history per update: history is kept
    // newest first, so nothing is sorted, and every figure below reads the
    // same filtered lists instead of filtering and sorting all of history
    // again for each one.

    var body: some View {
        let now = self.now
        let pending = state.pendingDeletes
        let all = pending.isEmpty ? services.history.entries
                                  : services.history.entries.filter { !pending.contains($0.id) }
        /// Dictations that produced text. Empty runs kept for Retry are listed in
        /// History but count toward nothing: words, speed, time saved, streak,
        /// chart and "so far today".
        let counted = all.filter { $0.status == .normal }
        let query = state.historyQuery.trimmingCharacters(in: .whitespaces)
        let visible = query.isEmpty ? all : all.filter { JotInsights.matches($0, query: query) }

        JotPage(title: JotInsights.greeting(firstName: services.firstName, now: now),
                subtitle: streakLine(isEmpty: all.isEmpty, counted: counted, now: now)) {
            if all.isEmpty {
                JotFirstRunCard()
                    .padding(.top, JotLayout.headerGap)
                // Where history will be: one quiet line, centred in the space.
                Spacer(minLength: 40)
                Text("Your dictations appear here.")
                    .font(JotFont.make(.body))
                    .foregroundStyle(JotColor.tertiary)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 40)
            } else {
                JotWeekCard(entries: counted, now: now)
                    .padding(.top, JotLayout.headerGap)
                JotSectionHeader(title: "History") {
                    JotInlineSearch(text: $state.historyQuery, prompt: "Search", focused: $searchFocused)
                        .frame(width: 220)
                }
                .padding(.top, JotLayout.sectionGap)
                history(visible, query: query, now: now)
            }
        }
        // Every opened page is kept, so only the one on screen takes ⌘F.
        .onChange(of: state.searchFocusRequest) { if state.section == .home { searchFocused = true } }
        // The window should open at rest, not with the caret in the search field.
        .onAppear { DispatchQueue.main.async { searchFocused = false; NSApp.keyWindow?.makeFirstResponder(nil) } }
    }

    /// Says something the numbers below do not.
    private func streakLine(isEmpty: Bool, counted: [DictationEntry], now: Date) -> String {
        if isEmpty { return "There is only one thing to learn." }
        let streak = JotInsights.dayStreak(counted, now: now)
        if streak >= 2 { return "You\u{2019}re on a \(streak)-day streak." }
        let today = JotInsights.entries(counted, in: .today, now: now).count
        if today > 0 { return today == 1 ? "One dictation so far today." : "\(today) dictations so far today." }
        return "Nothing dictated yet today."
    }

    // MARK: History

    /// Day headings and rows as one flat list. A lazy stack can then go
    /// straight to the rows on screen; with a list per day inside a list of
    /// days it walked every day of history on every scroll step.
    private enum HistoryItem: Identifiable {
        case day(JotInsights.DayGroup)
        case entry(DictationEntry)

        enum ID: Hashable { case day(Date), entry(DictationEntry.ID) }

        var id: ID {
            switch self {
            case .day(let group): .day(group.day)
            case .entry(let entry): .entry(entry.id)
            }
        }
    }

    private func history(_ visible: [DictationEntry], query: String, now: Date) -> some View {
        var items: [HistoryItem] = []
        items.reserveCapacity(visible.count + 64)
        for group in JotInsights.groupByDay(visible, now: now) {
            items.append(.day(group))
            for entry in group.entries { items.append(.entry(entry)) }
        }
        let order = visible.map(\.id)
        return LazyVStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text("Nothing matches \u{201C}\(query)\u{201D}.")
                    .font(JotFont.make(.body))
                    .foregroundStyle(JotColor.secondary)
                    .padding(.top, 18)
            }
            ForEach(items) { item in
                switch item {
                case .day(let group):
                    HStack(alignment: .firstTextBaseline) {
                        Text(group.title.uppercased())
                            .font(JotFont.eyebrow)
                            .tracking(0.7)
                            .foregroundStyle(JotColor.tertiary)
                        Rectangle().fill(JotColor.hairline).frame(height: 1)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                    }
                    .padding(.top, 20)
                    .padding(.bottom, 6)
                case .entry(let entry):
                    JotHistoryRow(entry: entry, state: state, query: query) {
                        state.delete([entry.id], visibleOrder: order)
                    }
                    .padding(.horizontal, -JotLayout.rowInset)
                    .transition(.opacity)
                }
            }
        }
        .padding(.top, 4)
    }
}

// MARK: - This week

/// One card for the whole overview: three numbers and the seven days they
/// come from, read left to right as a single thought.
struct JotWeekCard: View {
    let entries: [DictationEntry]
    let now: Date

    var body: some View {
        let week = JotInsights.entries(entries, in: .week, now: now)
        let stats = JotInsights.stats(for: week)
        let saved = JotInsights.savedParts(stats.minutesSaved)
        VStack(alignment: .leading, spacing: 18) {
            Text("THIS WEEK")
                .font(JotFont.eyebrow)
                .tracking(0.7)
                .foregroundStyle(JotColor.tertiary)
            HStack(alignment: .bottom, spacing: 0) {
                JotStat(symbol: "text.alignleft", value: JotInsights.formatNumber(stats.words),
                          unit: nil, label: "Words jotted")
                divider
                JotStat(symbol: "gauge.with.needle", value: stats.wordsPerMinute.map(String.init) ?? "–",
                          unit: stats.wordsPerMinute == nil ? nil : "wpm", label: "Average speed")
                divider
                JotStat(symbol: "hourglass", value: saved.value, unit: saved.unit, label: "Time saved")
                Spacer(minLength: 24)
                JotSparkline(bars: JotInsights.lastSevenDays(entries, now: now))
            }
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, JotMetric.cardPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jotGlass()
        .accessibilityElement(children: .contain)
    }

    private var divider: some View {
        Rectangle().fill(JotColor.hairline).frame(width: 1, height: 44).padding(.horizontal, 26)
    }
}

struct JotStat: View {
    let symbol: String
    let value: String
    let unit: String?
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(JotFont.make(.stat, .bold))
                    .monospacedDigit()
                    .foregroundStyle(JotColor.primary)
                    .contentTransition(.numericText())
                if let unit {
                    Text(unit)
                        .font(JotFont.make(.body, .semibold))
                        .foregroundStyle(JotColor.secondary)
                }
            }
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(JotColor.ink)
                Text(label)
                    .font(JotFont.make(.secondary, .medium))
                    .foregroundStyle(JotColor.secondary)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Seven days of words, labelled, next to the numbers. Today is the solid
/// accent fill; past days a quieter tint that still reads on the card.
struct JotSparkline: View {
    let bars: [JotInsights.DayBar]
    @State private var grown = false
    @State private var hovered: Date?
    @Environment(\.jotReduceMotion) private var reduceMotion

    var body: some View {
        let peak = max(bars.map(\.words).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 7) {
            ForEach(Array(bars.enumerated()), id: \.element.id) { index, bar in
                let isToday = index == bars.count - 1
                let height = max(4, 44 * CGFloat(bar.words) / CGFloat(peak))
                VStack(spacing: 6) {
                    Capsule()
                        .fill(isToday || hovered == bar.day ? JotColor.fill : JotColor.tintBar)
                        .frame(width: 8, height: grown || reduceMotion ? height : 4)
                        .animation(.spring(response: 0.5, dampingFraction: 0.85).delay(Double(index) * 0.04), value: grown)
                    Text(bar.day.formatted(.dateTime.weekday(.narrow)))
                        .font(JotFont.make(.label, .semibold))
                        .foregroundStyle(isToday ? JotColor.primary : JotColor.tertiary)
                }
                .frame(height: 64, alignment: .bottom)
                .contentShape(Rectangle())
                .onHover { hovered = $0 ? bar.day : (hovered == bar.day ? nil : hovered) }
                .help("\(JotInsights.formatNumber(bar.words)) words")
            }
        }
        .animation(JotMotion.hover, value: hovered)
        .onAppear { grown = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Words per day, last seven days")
    }
}

// MARK: - Search and empty state

/// A compact search field that belongs to the list under it.
struct JotInlineSearch: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(JotColor.tertiary)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(JotColor.tertiary))
                .textFieldStyle(.plain)
                .font(JotFont.make(.body))
                .focused(focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(JotColor.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(Capsule().fill(JotColor.capsule))
        .overlay(Capsule().strokeBorder(JotColor.tintFocus.opacity(focused.wrappedValue ? 1 : 0), lineWidth: 1.5))
        .animation(JotMotion.hover, value: focused.wrappedValue)
        .animation(JotMotion.hover, value: text.isEmpty)
    }
}

/// New user: the one gesture, with the real key.
struct JotFirstRunCard: View {
    @Environment(JotServices.self) private var services

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("Hold")
                JotKeycapRow(keys: services.settings.shortcut.keys, size: .medium,
                               isPressed: services.activity.isShortcutPressed)
                Text("and think out loud.")
            }
            .font(JotFont.make(.heading, .bold))
            .foregroundStyle(JotColor.primary)
            Text("Let go and Jott types what you said into whatever app you\u{2019}re in.")
                .font(JotFont.make(.body))
                .foregroundStyle(JotColor.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if services.polish.map({ $0.mode != .off }) == true {
                Text("In a chat, say \u{201C}respond\u{201D} or \u{201C}tell them\u{2026}\u{201D} and Jott writes the reply in your voice.")
                    .font(JotFont.make(.body))
                    .foregroundStyle(JotColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, JotMetric.cardPaddingH)
        .padding(.vertical, JotMetric.cardPaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jotGlass()
    }
}
