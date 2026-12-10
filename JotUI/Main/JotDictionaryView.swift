import SwiftUI

/// Dictionary: the names and terms Jott should always spell right. Same page
/// grammar as Home: a title, one card to act in, then the list with its search.
struct JotDictionaryView: View {
    @Environment(JotServices.self) private var services
    @Bindable var state: JotMainState

    @State private var draft = ""
    @State private var note: String?
    @State private var fresh: String?
    @FocusState private var fieldFocused: Bool
    @FocusState private var searchFocused: Bool

    private var query: String { state.dictionaryQuery.trimmingCharacters(in: .whitespaces) }
    private var typed: String { draft.trimmingCharacters(in: .whitespaces) }

    /// Newest first, so the word you just added is where you are looking.
    private var words: [String] {
        let all = Array(services.dictionary.words.reversed())
        return query.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    /// Search earns its place only once the list is long enough to need it.
    private var showsSearch: Bool { services.dictionary.words.count >= 10 }

    var body: some View {
        JotPage(title: "Dictionary", subtitle: "Jott listens for these names and terms and spells them your way.") {
            addCard
                .padding(.top, JotLayout.headerGap)

            if !services.dictionary.words.isEmpty {
                JotSectionHeader(title: "Your words", count: services.dictionary.words.count) {
                    if showsSearch {
                        JotInlineSearch(text: $state.dictionaryQuery, prompt: "Search", focused: $searchFocused)
                            .frame(width: 220)
                    }
                }
                .padding(.top, JotLayout.sectionGap)
                list
                    .padding(.top, 16)
            }

            // No separate "No words yet": with Replacements under it the page is
            // never bare, and the add field's own prompt says what to do.
            JotReplacementsSection()
                .padding(.top, JotLayout.sectionGap)
        }
        .onChange(of: state.searchFocusRequest) {
            // Every opened page is kept, so only the one on screen takes ⌘F.
            guard state.section == .dictionary else { return }
            if showsSearch { searchFocused = true } else { fieldFocused = true }
        }
        .onChange(of: showsSearch) { _, shows in if !shows { state.dictionaryQuery = "" } }
        .onChange(of: draft) { note = nil }
    }

    // MARK: Add

    private var addCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(typed.isEmpty ? JotColor.tertiary : JotColor.ink)
                TextField("Add a word or name", text: $draft,
                          prompt: Text("Add a word or name").foregroundStyle(JotColor.tertiary))
                    .textFieldStyle(.plain)
                    .font(JotFont.make(.large))
                    .focused($fieldFocused)
                    .onSubmit(add)
                if !typed.isEmpty {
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
                    .strokeBorder(JotColor.tintFocus.opacity(fieldFocused ? 1 : 0), lineWidth: 1.5)
            )
            .animation(JotMotion.hover, value: fieldFocused)
            .animation(JotMotion.snappy, value: typed.isEmpty)

            if let note {
                Text(note)
                    .font(JotFont.make(.secondary))
                    .foregroundStyle(JotColor.secondary)
                    .padding(.leading, 4)
                    .transition(.opacity)
            }
        }
    }

    private func add() {
        let result = services.dictionary.add(draft)
        withJotAnimation(JotMotion.gentle) {
            switch result {
            case .added(let word):
                draft = ""
                note = nil
                fresh = word
                JotHaptics.success()
            case .duplicate(let existing):
                note = "\u{201C}\(existing)\u{201D} is already in your dictionary."
                fresh = existing
            case .empty:
                note = nil
            }
        }
        fieldFocused = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            withJotAnimation(JotMotion.gentle) { fresh = nil }
        }
    }

    // MARK: List

    @ViewBuilder private var list: some View {
        if words.isEmpty {
            Text("Nothing matches \u{201C}\(query)\u{201D}.")
                .font(JotFont.make(.body))
                .foregroundStyle(JotColor.secondary)
        } else {
            JotFlowLayout(spacing: 8, lineSpacing: 8) {
                ForEach(words, id: \.self) { word in
                    JotWordChip(word: word, isFresh: fresh == word) {
                        withJotAnimation(JotMotion.gentle) { services.dictionary.remove(word) }
                        JotHaptics.tap()
                    }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .animation(JotMotion.gentle, value: words)
        }
    }
}

/// A word. Neutral at rest; the remove button appears on hover without
/// changing the chip's width. A new word is tinted with the accent for a moment.
struct JotWordChip: View {
    let word: String
    var isFresh = false
    let onRemove: () -> Void

    @State private var hovered = false

    var body: some View {
        Text(word)
            .font(JotFont.make(.body, .medium))
            .foregroundStyle(JotColor.primary)
            .lineLimit(1)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .background(Capsule().fill(isFresh ? JotColor.tintSelection : JotColor.card))
            .overlay(Capsule().strokeBorder(isFresh ? JotColor.tintFocus : JotColor.hairline, lineWidth: 1))
            .overlay(alignment: .trailing) {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(JotColor.primary)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(JotColor.card))
                        .overlay(Circle().strokeBorder(JotColor.hairline, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(JotBubblePress(scale: 0.85))
                .padding(.trailing, 7)
                .opacity(hovered ? 1 : 0)
                .scaleEffect(hovered ? 1 : 0.8)
                .help("Remove")
                .accessibilityLabel("Remove \(word)")
            }
        .contentShape(Capsule())
        .onHover { hovered = $0 }
        .animation(JotMotion.hover, value: hovered)
        .contextMenu { Button("Remove", role: .destructive, action: onRemove) }
        // The remove button only exists on hover, so VoiceOver and keyboard
        // users get the word as one element with a Remove action.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(word)
        .accessibilityAction(named: "Remove", onRemove)
    }
}
