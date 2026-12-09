import Foundation

/// The last steps of a dictation, after the Replacements and Polish: the
/// Style for the kind of app, then, for a messaging app with a learned
/// texting style, that style's word-level switches (`PersonalStyleSwitches`).
/// Both are fixed code; neither touches a replacement's text, and the
/// switches leave the Dictionary's words alone too. A dictation and Retry
/// both finish here. Pure; the test runner compiles this file.
enum StyleStep {
    struct Output: Equatable {
        let text: String
        /// The Style applied: the user's, made more casual by the texting
        /// style, never less.
        let style: DictationStyle
        /// For the timings line: "personal casual", or "personal very casual
        /// + texting style" when the texting style was applied.
        let note: String
    }

    /// `replaced`: the text after the Replacements (or Polish's result) and
    /// where the replacements' texts are in it. `hint`: the texting style,
    /// when one is learned; it is used for messaging apps only, whatever the
    /// caller passes.
    static func apply(
        _ replaced: ReplacementRules.Output,
        kind: AppKind,
        chosen: DictationStyle,
        hint: PersonalStyleHint?,
        dictionary: [String],
        names: NameRecognizing = SystemNameRecognizer()
    ) -> Output {
        let hint = PersonalStyleHints.messagingKinds.contains(kind) ? hint : nil
        var style = chosen
        if let hint {
            style = moreCasual(style, hint.lowercaseStart ? .veryCasual : hint.dropFinalPeriod ? .casual : .formal)
        }
        // Style first: it must see the final punctuation, and its exceptions
        // (a capital "I'm") are judged on the words as said. The switches
        // come last, so nothing after them can undo the user's own spelling.
        let styled = StyleRules.styled(style, to: replaced.text, dictionary: dictionary,
                                       protected: replaced.protected, names: names)
        guard let hint else {
            return Output(text: SpokenEmoji.noFullStopAfterEmoji(styled.text), style: style,
                          note: "\(kind.rawValue) \(style.rawValue)")
        }
        let text = PersonalStyleSwitches.apply(styled.text, hint: hint, protected: styled.protected, dictionary: dictionary)
        return Output(text: SpokenEmoji.noFullStopAfterEmoji(text), style: style,
                      note: "\(kind.rawValue) \(style.rawValue) + texting style")
    }

    /// The more casual of two Styles: the texting style can make the
    /// user's Style more casual (lower-case starts are Very casual, no final
    /// full stop is Casual), never less.
    static func moreCasual(_ chosen: DictationStyle, _ other: DictationStyle) -> DictationStyle {
        let rank: [DictationStyle: Int] = [.formal: 0, .casual: 1, .veryCasual: 2]
        return (rank[other] ?? 0) > (rank[chosen] ?? 0) ? other : chosen
    }
}
