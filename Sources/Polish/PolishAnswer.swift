import Foundation

/// A question for the loaded model that is not a rewrite (the island's typed
/// line, and whatever else asks the model through `PolishEngine.answer`):
/// one user turn after Polish's cached instructions, holding the task and
/// the input. Pure, so the app and `make island-eval` build the very same
/// turn.
enum PolishAnswer {
    /// Short structured answers; more means the model is rambling.
    static let maxTokens = 80

    static func turn(task: String, input: String) -> [PolishPrompt.Segment] {
        lead(task: task) + [PolishPrompt.Segment(text: input, trusted: false),
                            PolishPrompt.Segment(text: "\n</line><turn|>\n<|turn>model\n", trusted: true)]
    }

    /// The turn up to the input: the same for every question with this task,
    /// so it can be processed ahead (`PolishEngine.prepareAnswers`) and a
    /// question then only adds its own line. Each segment is tokenized on its
    /// own, so these tokens are exactly the turn's first ones.
    static func lead(task: String) -> [PolishPrompt.Segment] {
        [PolishPrompt.Segment(text: "<|turn>user\n<task>\n", trusted: true),
         PolishPrompt.Segment(text: task, trusted: false),
         PolishPrompt.Segment(text: "\n</task>\n<line>\n", trusted: true)]
    }
}
