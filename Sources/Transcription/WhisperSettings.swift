import Foundation
import AVFoundation

// This file holds everything about transcription that does not need the
// whisper C API (settings, engine state, errors, audio reading), so the test
// runner and the command-line tool can compile it without `CWhisper`.

/// Decoding settings for the bundled whisper.cpp model. They reproduce the
/// `whisper-server` the app used to talk to, as it ran from its LaunchAgent
/// (language en, 8 threads, `--suppress-nst`, Silero VAD at threshold 0.35,
/// 400 ms speech pad, 100 ms minimum speech) with every other value at the
/// server's default: greedy best-of 2 with temperature fallback, no context,
/// timestamps on, token timestamps on and segments wrapped at 60 characters.
/// The last three change the decoding itself (timestamp tokens steer where
/// whisper ends each 30 s window), so turning timestamps off changes words.
enum WhisperSettings {
    static let language = "en"
    static let maxThreads = 8
    static let suppressNonSpeechTokens = true
    static let noContext = true

    // The server's defaults: `no_timestamps` false, `token_timestamps` true,
    // `max_len` 0 which the server turns into 60, `split_on_word` false.
    static let noTimestamps = false
    static let tokenTimestamps = true
    static let maxSegmentLength: Int32 = 60
    static let splitOnWord = false

    // Greedy decoding with temperature fallback, as whisper-server does it.
    static let greedyBestOf: Int32 = 2
    static let temperature: Float = 0.0
    static let temperatureIncrement: Float = 0.2
    static let entropyThreshold: Float = 2.4
    static let logProbabilityThreshold: Float = -1.0
    static let noSpeechThreshold: Float = 0.6

    // Voice activity detection (Silero v5.1.2).
    static let vadThreshold: Float = 0.35
    static let vadMinSpeechDurationMs: Int32 = 100
    static let vadMinSilenceDurationMs: Int32 = 100
    static let vadMaxSpeechDurationSeconds: Float = .greatestFiniteMagnitude
    static let vadSpeechPadMs: Int32 = 400
    static let vadSamplesOverlapSeconds: Float = 0.1

    /// whisper.cpp wants 16 kHz mono Float32 samples.
    static let sampleRate: Double = 16_000

    /// Info.plist keys the Makefile writes with the bundled file names.
    static let modelInfoKey = "JotWhisperModel"
    static let vadModelInfoKey = "JotVADModel"
    static let modelsResourceDirectory = "Models"

    /// Custom vocabulary limits for the initial prompt. whisper.cpp keeps only
    /// the last 223 prompt tokens (400 characters of terms stay well under
    /// that), and a long prompt slows every dictation and makes Whisper
    /// likelier to copy it, so the prompt keeps the first terms the user
    /// listed, up to these limits.
    static let maxVocabularyTerms = 40
    static let maxPromptCharacters = 400

    /// The thread count: 8, or the number of performance cores if lower.
    static func threadCount(performanceCores: Int?, activeProcessors: Int) -> Int32 {
        let available = max(1, performanceCores ?? activeProcessors)
        return Int32(min(maxThreads, available))
    }

    static func currentThreadCount() -> Int32 {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let found = sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0 && cores > 0
        return threadCount(
            performanceCores: found ? Int(cores) : nil,
            activeProcessors: ProcessInfo.processInfo.activeProcessorCount
        )
    }

    /// Whisper's initial prompt for the custom vocabulary: one short, ordinary
    /// sentence that uses the terms, "I talked about Jott." or "I talked about
    /// Jott, Slack and Figma."; nil when there are none.
    ///
    /// Whisper reads its prompt as the transcript that came just before and
    /// carries on in its style. The bare list Jott used to pass ("Jott") has no
    /// capital or full stop, and Whisper then drops punctuation: on long
    /// synthetic monologues sentence ends fell from 8.5 to 6.8 per 100 words
    /// with 16 of 72 left nearly unpunctuated, and on one speaker's real
    /// recordings from 7.3 to 4.8. With this sentence none is. The sentence
    /// also tells Whisper the terms are names (docs/DESIGN.md, "The
    /// Dictionary's prompt", has the numbers).
    static func initialPrompt(fromVocabulary vocabulary: String) -> String? {
        let terms = vocabularyTerms(fromVocabulary: vocabulary)
        guard let last = terms.last else { return nil }
        let list = terms.count == 1 ? last : terms.dropLast().joined(separator: ", ") + " and " + last
        let ending = last.last.map { ".!?".contains($0) } == true ? "" : "."
        return promptLead + list + ending
    }

    static let promptLead = "I talked about "

    /// The custom vocabulary (terms separated by commas, semicolons or new
    /// lines), spaces inside a term collapsed. Duplicates are dropped
    /// (case-insensitively, first spelling wins). At most `maxVocabularyTerms`
    /// terms and `maxPromptCharacters` characters counted as joined by ", ";
    /// whole terms are kept, later ones dropped.
    static func vocabularyTerms(fromVocabulary vocabulary: String) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        var length = 0
        for piece in vocabulary.split(whereSeparator: { $0.isNewline || $0 == "," || $0 == ";" }) {
            let word = piece
                .split(whereSeparator: { $0.isWhitespace })
                .joined(separator: " ")
            guard !word.isEmpty, word.count <= maxPromptCharacters,
                  seen.insert(word.lowercased()).inserted else { continue }
            let addedLength = (words.isEmpty ? 0 : 2) + word.count
            guard words.count < maxVocabularyTerms, length + addedLength <= maxPromptCharacters else { break }
            words.append(word)
            length += addedLength
        }
        return words
    }

    /// Joins segment texts exactly as whisper-server's `text` field does (each
    /// segment followed by a new line), then trims the ends as the old client
    /// did. With 60-character segments the text keeps "\n" between segments;
    /// the cleanup rules turn those into spaces.
    static func joinedText(_ segments: [String]) -> String {
        segments
            .map { $0 + "\n" }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Stock hallucinations

/// Whisper invents a stock phrase ("Thank you.", "Bye.") from sound that is
/// not speech (a tone, a thump, music) when the VAD lets it through. This drops
/// such a result, judged on the decoder's own token probabilities.
///
/// The signal, measured on synthetic data with the bundled large-v3-turbo q8_0
/// (docs/DESIGN.md, "The stock-phrase filter"): an
/// invented phrase starts unsure (first token p below 0.5) and then recites the
/// rest, ending punctuation included, with near certainty (every later token
/// p 0.90 or more). Real speech of the same phrase leaves its ending unsure
/// (later tokens 0.62 or less whenever the first token is below 0.5). Whisper's
/// segment no-speech probability carries no information with this model (about
/// 1e-9 for speech and noise alike) and is not used.
///
/// Shaped so it cannot eat other dictation: only a text that is, as a whole,
/// one of `phrases` (after case and punctuation folding) can ever be dropped,
/// and only when it ends in . ! or ? and has at least two text tokens.
enum StockHallucinationFilter {
    /// Compared after lowercasing and trimming whitespace and punctuation at
    /// both ends. Kept short and exact.
    static let phrases: Set<String> = [
        "thank you",
        "thank you very much",
        "thank you so much",
        "thank you for watching",
        "thanks for watching",
        "please subscribe",
        "like and subscribe",
        "subtitles by the amara.org community",
        "bye",
        "you",
    ]

    /// The first text token's probability must be below this...
    static let firstTokenCeiling: Float = 0.5
    /// ...and every later text token's at least this.
    static let restTokenFloor: Float = 0.8

    static func normalized(_ text: String) -> String {
        text.lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
    }

    static func isStockPhrase(_ text: String) -> Bool {
        phrases.contains(normalized(text))
    }

    /// True when `text` should be replaced by empty text. `textTokenProbabilities`
    /// are the decoder's probabilities of the text tokens, in order.
    static func shouldDiscard(text: String, textTokenProbabilities: [Float]) -> Bool {
        guard isStockPhrase(text),
              let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last,
              ".!?".contains(last),
              let first = textTokenProbabilities.first,
              textTokenProbabilities.count >= 2,
              first < firstTokenCeiling
        else { return false }
        return textTokenProbabilities.dropFirst().allSatisfy { $0 >= restTokenFloor }
    }
}

// MARK: - Prompt tokens

/// Turns the prompt text into the token ids Whisper itself would produce for
/// it, the way OpenAI's tokenizer does: split into words (GPT-2's pattern),
/// then byte-pair merges, always merging the adjacent pair whose joined bytes
/// have the lowest id in the vocabulary (in Whisper's vocabulary a token's id
/// is its merge rank).
///
/// whisper.cpp's own `whisper_tokenize` instead takes the longest vocabulary
/// entry from the left, which gives sequences Whisper never writes: " Jott"
/// becomes " Jo" + "t" where Whisper writes " J" + "ot", and " Quellix"
/// " Quel" + "li" + "x" against " Que" + "ll" + "ix". Shown such a prompt,
/// Whisper copies the odd split and spells the name wrong ("JoT", "Joht",
/// "Quelix"). Measured in docs/DESIGN.md, "The Dictionary's prompt".
///
/// Pure (the vocabulary is passed in), so the tests run it on a toy vocabulary.
struct WhisperPromptTokenizer {
    /// Token bytes to id, for every text token (ids below end-of-text).
    let ranks: [[UInt8]: Int32]

    init(ranks: [[UInt8]: Int32]) {
        self.ranks = ranks
    }

    /// GPT-2's pre-tokenisation pattern, the one whisper.cpp and OpenAI use.
    private static let wordPattern = try! NSRegularExpression(
        pattern: #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+(?!\S)|\s+"#
    )

    /// The ids, or nil when some byte has no token (never so for Whisper's
    /// byte-level vocabulary; the caller then lets whisper.cpp tokenize).
    func encode(_ text: String) -> [Int32]? {
        let string = text as NSString
        var ids: [Int32] = []
        for match in Self.wordPattern.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            var parts = Array(string.substring(with: match.range).utf8).map { [$0] }
            while parts.count > 1 {
                var best: (index: Int, rank: Int32)?
                for i in 0..<(parts.count - 1) {
                    if let rank = ranks[parts[i] + parts[i + 1]], rank < (best?.rank ?? .max) {
                        best = (i, rank)
                    }
                }
                guard let best else { break }
                parts[best.index] += parts[best.index + 1]
                parts.remove(at: best.index + 1)
            }
            for part in parts {
                guard let id = ranks[part] else { return nil }
                ids.append(id)
            }
        }
        return ids
    }
}

// MARK: - Engine state

/// Whether the speech model can be used, for the pill and the menu bar.
/// Published on the main thread by `LocalWhisperEngine.state`, mirrored by
/// `AppState.speechEngineState`.
enum WhisperEngineState: Equatable {
    /// The model is loading (or not yet asked to load).
    case loading
    case ready
    /// Loading failed; the message is user-facing. Not retried on its own
    /// (`LocalWhisperEngine.retryLoad()` tries again).
    case failed(String)

    var isReady: Bool { self == .ready }

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

// MARK: - Errors

enum LocalWhisperError: LocalizedError, Equatable {
    case modelNotBundled
    case modelMissing(String)
    case modelLoadFailed(String)
    case audioUnreadable(String)
    case transcriptionFailed(Int32)
    case shuttingDown

    var errorDescription: String? {
        switch self {
        case .modelNotBundled:
            return "The speech model is missing from the app. Reinstall \(AppName.displayName)."
        case .modelMissing(let name):
            return "The speech model file \(name) is missing. Reinstall \(AppName.displayName)."
        case .modelLoadFailed(let name):
            return "Could not load the speech model \(name). Reinstall \(AppName.displayName)."
        case .audioUnreadable(let reason):
            return "Could not read the recording: \(reason)"
        case .transcriptionFailed(let code):
            return "Transcription failed (whisper error \(code))."
        case .shuttingDown:
            return "\(AppName.displayName) is quitting."
        }
    }
}

// MARK: - Audio

enum WhisperAudio {
    /// Length in seconds from the file's header (no samples are read); nil
    /// when the file cannot be opened.
    static func durationSeconds(of url: URL) -> Double? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let rate = file.fileFormat.sampleRate
        guard rate > 0 else { return nil }
        return Double(file.length) / rate
    }

    /// Reads any AVFoundation-readable file and converts it to 16 kHz mono
    /// Float32 (stereo is mixed down).
    static func loadSamples(from url: URL) throws -> [Float] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw LocalWhisperError.audioUnreadable(error.localizedDescription)
        }
        let inputFormat = file.processingFormat
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: WhisperSettings.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw LocalWhisperError.audioUnreadable("no output format")
        }
        let totalFrames = AVAudioFrameCount(max(0, file.length))
        guard totalFrames > 0 else { return [] }

        // Already 16 kHz mono: read straight through, no resampling.
        if inputFormat.sampleRate == outputFormat.sampleRate, inputFormat.channelCount == 1 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: totalFrames) else {
                throw LocalWhisperError.audioUnreadable("could not allocate a buffer")
            }
            do {
                try file.read(into: buffer)
            } catch {
                throw LocalWhisperError.audioUnreadable(error.localizedDescription)
            }
            guard let channel = buffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw LocalWhisperError.audioUnreadable("unsupported audio format")
        }
        converter.downmix = true

        let chunkFrames: AVAudioFrameCount = 16_384
        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(totalFrames) * ratio) + 1024)
        var readError: Error?

        while true {
            let capacity = AVAudioFrameCount(Double(chunkFrames) * ratio) + 1024
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw LocalWhisperError.audioUnreadable("could not allocate a buffer")
            }
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
                // `AVAudioFile.read` throws at the end of the file instead of
                // returning an empty buffer, so check the position first.
                guard readError == nil, file.framePosition < file.length else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: chunkFrames) else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: input, frameCount: chunkFrames)
                } catch {
                    readError = error
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                guard input.frameLength > 0 else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return input
            }
            if let readError {
                throw LocalWhisperError.audioUnreadable(readError.localizedDescription)
            }
            if status == .error {
                throw LocalWhisperError.audioUnreadable(conversionError?.localizedDescription ?? "conversion failed")
            }
            if output.frameLength > 0, let channel = output.floatChannelData?[0] {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            // The callback never answers "no data now", so a dry converter
            // with nothing produced has nothing more to give.
            if status == .endOfStream || (status == .inputRanDry && output.frameLength == 0) {
                break
            }
        }
        return samples
    }
}
