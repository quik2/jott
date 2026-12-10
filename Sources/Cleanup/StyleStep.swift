import Foundation

/// The last steps of a dictation, after the Replacements and Polish: the
/// Style for the kind of app, then, for a messaging app with a learned
/// texting style, that style's measured habits in place of the Style's
/// (`shape`) and its word-level switches (`PersonalStyleSwitches`).
/// Both are fixed code; neither touches a replacement's text, and the
/// switches leave the Dictionary's words alone too. A dictation and Retry
/// both finish here. Pure; the test runner compiles this file.
enum StyleStep {
    struct Output: Equatable {
        let text: String
        /// The Style the user chose for the kind of app.
        let style: DictationStyle
        /// For the timings line: "personal casual", or "personal casual +
        /// texting style" when the texting style was applied.
        let note: String
    }

    /// `replaced`: the text after the Replacements (or Polish's result) and
    /// where the replacements' texts are in it. `hint`: the texting style,
    /// when one is learned; it is used for messaging apps only, whatever the
    /// caller passes. `composed`: the text is a message Polish wrote on
    /// request; only then are the user's abbreviations used, because words
    /// the user said are never swapped for others ("you" stays "you").
    static func apply(
        _ replaced: ReplacementRules.Output,
        kind: AppKind,
        chosen: DictationStyle,
        hint: PersonalStyleHint?,
        dictionary: [String],
        composed: Bool = false,
        names: NameRecognizing = SystemNameRecognizer()
    ) -> Output {
        var hint = PersonalStyleHints.messagingKinds.contains(kind) ? hint : nil
        if !composed { hint?.abbreviations = [] }
        // Style first: it must see the final punctuation, and its exceptions
        // (a capital "I'm") are judged on the words as said. The switches
        // come last, so nothing after them can undo the user's own spelling.
        let styled = StyleRules.styled(shape(chosen, hint: hint), to: replaced.text, dictionary: dictionary,
                                       protected: replaced.protected, names: names)
        guard let hint else {
            return Output(text: SpokenEmoji.noFullStopAfterEmoji(styled.text), style: chosen,
                          note: "\(kind.rawValue) \(chosen.rawValue)")
        }
        let text = PersonalStyleSwitches.apply(styled.text, hint: hint, protected: styled.protected, dictionary: dictionary)
        return Output(text: SpokenEmoji.noFullStopAfterEmoji(text), style: chosen,
                      note: "\(kind.rawValue) \(chosen.rawValue) + texting style")
    }

    /// The chosen Style, with each habit the texting style settled in place
    /// of the Style's own: what the user measurably does wins over the
    /// setting, one habit at a time, and the setting decides the rest.
    static func shape(_ chosen: DictationStyle, hint: PersonalStyleHint?) -> StyleRules.Shape {
        var shape = StyleRules.Shape(chosen)
        guard let hint else { return shape }
        if let lower = hint.lowercaseStart { shape.starts = lower ? .lower : .capital }
        if let drop = hint.dropFinalPeriod { shape.finalStop = drop ? .drop : .add }
        if let drop = hint.dropCommas { shape.commas = drop ? .dropAll : .asWritten }
        return shape
    }
}
