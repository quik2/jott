import Foundation
import Combine
import CWhisper
import os

private let whisperLog = OSLog(subsystem: AppName.bundleIdentifier, category: "Whisper")

/// Where the Whisper and Silero VAD model files are.
struct WhisperModelPaths: Sendable {
    let model: URL
    let vad: URL

    /// The files the Makefile copies into `Contents/Resources/Models`, named in Info.plist.
    static func bundled(in bundle: Bundle = .main) throws -> WhisperModelPaths {
        guard
            let modelName = bundle.object(forInfoDictionaryKey: WhisperSettings.modelInfoKey) as? String,
            let vadName = bundle.object(forInfoDictionaryKey: WhisperSettings.vadModelInfoKey) as? String,
            let resources = bundle.resourceURL
        else {
            throw LocalWhisperError.modelNotBundled
        }
        let directory = resources.appendingPathComponent(WhisperSettings.modelsResourceDirectory, isDirectory: true)
        return WhisperModelPaths(
            model: directory.appendingPathComponent(modelName),
            vad: directory.appendingPathComponent(vadName)
        )
    }
}

/// One transcription: the text, what the decoder reported about it, and
/// timings in milliseconds.
struct WhisperTranscription: Sendable {
    /// Empty when the stock-phrase filter dropped Whisper's text.
    let text: String
    /// Whisper's text before the stock-phrase filter (for the test tool).
    let unfilteredText: String
    /// `whisper_full_get_token_p` of each text token in order (special and
    /// timestamp tokens left out), before the filter.
    let textTokenProbabilities: [Float]
    /// True when the text was a stock phrase invented from non-speech.
    let droppedStockPhrase: Bool
    let audioSeconds: Double
    /// Time actually spent speaking (`SpeechTime`), for speaking speed.
    var speechSeconds: Double? = nil
    /// Time from the request to the model being ready (near 0 once it is loaded).
    let modelWaitMs: Double
    let audioDecodeMs: Double
    let whisperMs: Double
}

/// Owns the one `whisper_context` of the process. The model is loaded once on
/// a background queue and kept; every call runs on the same serial queue,
/// because a whisper context is not thread-safe. A transcription queued
/// before the load finishes simply waits for it. A failed load is remembered
/// (not retried on every dictation) until `retryLoad()`.
final class LocalWhisperEngine: ObservableObject, @unchecked Sendable {
    static let shared = LocalWhisperEngine(pathsProvider: { try WhisperModelPaths.bundled() })

    /// Whether the model can be used. Changes on the main thread only.
    @Published private(set) var state: WhisperEngineState = .loading

    private let queue = DispatchQueue(label: "\(AppName.bundleIdentifier).whisper", qos: .userInitiated)
    private let pathsProvider: () throws -> WhisperModelPaths
    // Touched only on `queue`.
    private var context: OpaquePointer?
    private var paths: WhisperModelPaths?
    /// Built from the model's vocabulary once it is loaded.
    private var promptTokenizer: WhisperPromptTokenizer?
    private var loadMilliseconds: Double?
    private var loadError: LocalWhisperError?
    private var isShutDown = false
    /// whisper.cpp frees nothing when `whisper_init` fails half way, so Metal
    /// buffers it allocated stay alive until the process ends.
    private var failedLoadLeftBuffers = false
    // Read from any thread.
    private let isLoading = OSAllocatedUnfairLock(initialState: false)
    /// The decode in progress, so `shutDown()` can abort it.
    private let currentRun = OSAllocatedUnfairLock<CancellationFlag?>(initialState: nil)

    init(pathsProvider: @escaping () throws -> WhisperModelPaths) {
        self.pathsProvider = pathsProvider
        Self.silenceLibraryLogs()
    }

    convenience init(paths: WhisperModelPaths) {
        self.init(pathsProvider: { paths })
    }

    deinit {
        if let context {
            whisper_free(context)
        }
    }

    /// Starts loading the model in the background. Safe to call more than once;
    /// does nothing once loaded or after a remembered failure.
    func preload() {
        queue.async { [self] in
            _ = try? loadIfNeeded()
        }
    }

    /// Forgets a failed load and tries again in the background.
    func retryLoad() {
        queue.async { [self] in
            guard context == nil, !isShutDown else { return }
            loadError = nil
            _ = try? loadIfNeeded()
        }
    }

    /// Loads the model now (blocking the caller) and returns the load time in ms,
    /// or nil if it was already loaded. Used by the command-line test tool.
    @discardableResult
    func loadSynchronously() throws -> Double? {
        try queue.sync {
            let wasLoaded = context != nil
            try loadIfNeeded()
            return wasLoaded ? nil : loadMilliseconds
        }
    }

    /// Model load time in ms once loaded.
    var modelLoadMilliseconds: Double? {
        queue.sync { loadMilliseconds }
    }

    /// Call once as the process ends. Aborts a decode in progress and frees the
    /// model so ggml's static teardown finds no live Metal buffers.
    ///
    /// Returns false when that teardown is not safe: the model is still loading
    /// (waiting could take seconds), or a failed load left buffers whisper.cpp
    /// cannot free. ggml then trips `GGML_ASSERT([rsets->data count] == 0)` in
    /// `ggml_metal_rsets_free` from a static destructor during `exit()`, and
    /// the app crashes on Quit. The caller should end the process with
    /// `_exit` instead, which skips static destructors.
    func shutDown() -> Bool {
        currentRun.withLock { $0?.cancel() }
        if isLoading.withLock({ $0 }) {
            return false
        }
        return queue.sync {
            isShutDown = true
            if let context {
                whisper_free(context)
                self.context = nil
            }
            return !failedLoadLeftBuffers
        }
    }

    /// Transcribes an audio file of any format AVFoundation reads. `vad: false`
    /// skips the Silero voice-activity gate for this one call and decodes the
    /// whole recording: used by Retry on a dictation that came back "Nothing
    /// heard" (and by the test tool). The stock-phrase filter applies either way.
    func transcribe(fileURL: URL, vocabulary: String, vad: Bool = true) async throws -> WhisperTranscription {
        try await transcribe(fileURL: fileURL, prompt: WhisperSettings.initialPrompt(fromVocabulary: vocabulary), vad: vad)
    }

    /// The same with Whisper's initial prompt given as is (nil for none).
    /// The app always goes through `transcribe(fileURL:vocabulary:vad:)`;
    /// the vocabulary measurement tool uses this to compare prompts, and
    /// `whisperCppTokens` to reproduce the prompt as Jott passed it before
    /// 0.3.1 (tokenized by whisper.cpp, see `WhisperPromptTokenizer`).
    func transcribe(
        fileURL: URL,
        prompt: String?,
        vad: Bool = true,
        whisperCppTokens: Bool = false
    ) async throws -> WhisperTranscription {
        let cancellation = CancellationFlag()
        let enqueuedAt = DispatchTime.now()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<WhisperTranscription, Error>) in
                queue.async { [self] in
                    continuation.resume(with: Result {
                        if cancellation.isCancelled { throw CancellationError() }
                        // Covers waiting behind a model load still in progress.
                        let ctx = try loadIfNeeded()
                        let modelWaitMs = Self.milliseconds(since: enqueuedAt)
                        if cancellation.isCancelled { throw CancellationError() }

                        let decodeStart = DispatchTime.now()
                        let samples = try WhisperAudio.loadSamples(from: fileURL)
                        let audioDecodeMs = Self.milliseconds(since: decodeStart)
                        if cancellation.isCancelled { throw CancellationError() }

                        let whisperStart = DispatchTime.now()
                        let decoded = try run(
                            ctx,
                            samples: samples,
                            prompt: prompt,
                            cancellation: cancellation,
                            vad: vad,
                            whisperCppTokens: whisperCppTokens
                        )
                        if cancellation.isCancelled { throw CancellationError() }
                        let drop = StockHallucinationFilter.shouldDiscard(
                            text: decoded.text,
                            textTokenProbabilities: decoded.textTokenProbabilities
                        )
                        return WhisperTranscription(
                            text: drop ? "" : decoded.text,
                            unfilteredText: decoded.text,
                            textTokenProbabilities: decoded.textTokenProbabilities,
                            droppedStockPhrase: drop,
                            audioSeconds: Double(samples.count) / WhisperSettings.sampleRate,
                            speechSeconds: SpeechTime.voicedSeconds(samples: samples, sampleRate: WhisperSettings.sampleRate),
                            modelWaitMs: modelWaitMs,
                            audioDecodeMs: audioDecodeMs,
                            whisperMs: Self.milliseconds(since: whisperStart)
                        )
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    // MARK: - On the queue

    @discardableResult
    private func loadIfNeeded() throws -> OpaquePointer {
        dispatchPrecondition(condition: .onQueue(queue))
        if let context { return context }
        if isShutDown { throw LocalWhisperError.shuttingDown }
        if let loadError { throw loadError }

        isLoading.withLock { $0 = true }
        defer { isLoading.withLock { $0 = false } }
        publish(.loading)
        do {
            let ctx = try loadModel()
            publish(.ready)
            return ctx
        } catch {
            let failure = error as? LocalWhisperError ?? .modelLoadFailed(error.localizedDescription)
            loadError = failure
            publish(.failed(failure.localizedDescription))
            throw failure
        }
    }

    private func loadModel() throws -> OpaquePointer {
        let start = DispatchTime.now()
        let paths = try pathsProvider()
        for url in [paths.model, paths.vad] where !FileManager.default.fileExists(atPath: url.path) {
            throw LocalWhisperError.modelMissing(url.lastPathComponent)
        }

        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = true
        guard let ctx = whisper_init_from_file_with_params(paths.model.path, params) else {
            os_log(.error, log: whisperLog, "model load failed")
            failedLoadLeftBuffers = true
            throw LocalWhisperError.modelLoadFailed(paths.model.lastPathComponent)
        }
        context = ctx
        self.paths = paths
        promptTokenizer = Self.promptTokenizer(for: ctx)
        loadMilliseconds = Self.milliseconds(since: start)
        os_log(.info, log: whisperLog, "model loaded in %.0f ms", loadMilliseconds ?? 0)

        // Warm up: one pass over a second of silence with VAD off compiles the
        // Metal pipelines, and one with VAD on loads the Silero model, so the
        // first real dictation does not pay for either.
        let warmupStart = DispatchTime.now()
        let silence = [Float](repeating: 0, count: Int(WhisperSettings.sampleRate))
        _ = try? run(ctx, samples: silence, prompt: nil, cancellation: CancellationFlag(), vad: false)
        _ = try? run(ctx, samples: silence, prompt: nil, cancellation: CancellationFlag(), vad: true)
        os_log(.info, log: whisperLog, "warm-up took %.0f ms", Self.milliseconds(since: warmupStart))
        return ctx
    }

    private func publish(_ newState: WhisperEngineState) {
        DispatchQueue.main.async { [self] in
            if state != newState {
                state = newState
            }
        }
    }

    private func run(
        _ ctx: OpaquePointer,
        samples: [Float],
        prompt: String?,
        cancellation: CancellationFlag,
        vad: Bool = true,
        whisperCppTokens: Bool = false
    ) throws -> (text: String, textTokenProbabilities: [Float]) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !samples.isEmpty else { return ("", []) }

        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = WhisperSettings.currentThreadCount()
        params.translate = false
        params.no_context = WhisperSettings.noContext
        params.no_timestamps = WhisperSettings.noTimestamps
        params.token_timestamps = WhisperSettings.tokenTimestamps
        params.max_len = WhisperSettings.maxSegmentLength
        params.split_on_word = WhisperSettings.splitOnWord
        params.single_segment = false
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_nst = WhisperSettings.suppressNonSpeechTokens
        params.temperature = WhisperSettings.temperature
        params.temperature_inc = WhisperSettings.temperatureIncrement
        params.entropy_thold = WhisperSettings.entropyThreshold
        params.logprob_thold = WhisperSettings.logProbabilityThreshold
        params.no_speech_thold = WhisperSettings.noSpeechThreshold
        params.greedy.best_of = WhisperSettings.greedyBestOf
        params.detect_language = false

        params.vad = vad
        params.vad_params.threshold = WhisperSettings.vadThreshold
        params.vad_params.min_speech_duration_ms = WhisperSettings.vadMinSpeechDurationMs
        params.vad_params.min_silence_duration_ms = WhisperSettings.vadMinSilenceDurationMs
        params.vad_params.max_speech_duration_s = WhisperSettings.vadMaxSpeechDurationSeconds
        params.vad_params.speech_pad_ms = WhisperSettings.vadSpeechPadMs
        params.vad_params.samples_overlap = WhisperSettings.vadSamplesOverlapSeconds

        currentRun.withLock { $0 = cancellation }
        defer { currentRun.withLock { $0 = nil } }
        let unmanagedFlag = Unmanaged.passRetained(cancellation)
        defer { unmanagedFlag.release() }
        params.abort_callback = { userData in
            guard let userData else { return false }
            return Unmanaged<CancellationFlag>.fromOpaque(userData).takeUnretainedValue().isCancelled
        }
        params.abort_callback_user_data = unmanagedFlag.toOpaque()

        // The C strings must outlive whisper_full.
        let language = strdup(WhisperSettings.language)
        let vadPath = strdup(paths?.vad.path ?? "")
        let initialPrompt = prompt.map { strdup($0) } ?? nil
        defer {
            free(language)
            free(vadPath)
            free(initialPrompt)
        }
        params.language = UnsafePointer(language)
        params.vad_model_path = UnsafePointer(vadPath)
        params.initial_prompt = initialPrompt.map { UnsafePointer($0) }

        // The prompt goes in as the tokens Whisper itself would write for it
        // (`WhisperPromptTokenizer`), not through whisper.cpp's tokenizer.
        let promptTokens = whisperCppTokens ? [] : prompt.flatMap { promptTokenizer?.encode($0) } ?? []
        let status = promptTokens.withUnsafeBufferPointer { tokens in
            if !promptTokens.isEmpty {
                params.prompt_tokens = tokens.baseAddress
                params.prompt_n_tokens = Int32(tokens.count)
                params.initial_prompt = nil
            }
            // Whisper and the Polish model take turns on the GPU (`GPUGate`).
            return GPUGate.shared.run("whisper") {
                samples.withUnsafeBufferPointer { buffer in
                    whisper_full(ctx, params, buffer.baseAddress, Int32(buffer.count))
                }
            }
        }
        if cancellation.isCancelled { throw CancellationError() }
        guard status == 0 else {
            throw LocalWhisperError.transcriptionFailed(status)
        }

        let count = whisper_full_n_segments(ctx)
        var segments: [String] = []
        var probabilities: [Float] = []
        segments.reserveCapacity(Int(count))
        // Ids from end-of-text up are special and timestamp tokens.
        let firstSpecialToken = whisper_token_eot(ctx)
        for index in 0..<count {
            guard let text = whisper_full_get_segment_text(ctx, index) else { continue }
            segments.append(String(cString: text))
            for token in 0..<whisper_full_n_tokens(ctx, index)
            where whisper_full_get_token_id(ctx, index, token) < firstSpecialToken {
                probabilities.append(whisper_full_get_token_p(ctx, index, token))
            }
        }
        return (WhisperSettings.joinedText(segments), probabilities)
    }

    // MARK: - Helpers

    /// Every text token's bytes and id (ids below end-of-text; above are
    /// special and timestamp tokens). About 50,000 entries, built once.
    private static func promptTokenizer(for ctx: OpaquePointer) -> WhisperPromptTokenizer {
        var ranks: [[UInt8]: Int32] = [:]
        let end = whisper_token_eot(ctx)
        ranks.reserveCapacity(Int(end))
        for id in 0..<end {
            guard let text = whisper_token_to_str(ctx, id) else { continue }
            let bytes = Array(UnsafeBufferPointer(
                start: UnsafeRawPointer(text).assumingMemoryBound(to: UInt8.self),
                count: strlen(text)
            ))
            if !bytes.isEmpty, ranks[bytes] == nil {
                ranks[bytes] = id
            }
        }
        return WhisperPromptTokenizer(ranks: ranks)
    }

    private static func milliseconds(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    /// whisper.cpp and ggml log to stderr by default; keep the app quiet.
    private static func silenceLibraryLogs() {
        whisper_log_set({ _, _, _ in }, nil)
        ggml_log_set({ _, _, _ in }, nil)
    }
}

/// Set from Swift task cancellation, read by whisper.cpp's abort callback.
final class CancellationFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool { lock.withLock { $0 } }

    func cancel() {
        lock.withLock { $0 = true }
    }
}

extension DictationTimings {
    init(transcription: WhisperTranscription, rulesMs: Double) {
        self.init(
            audioSeconds: transcription.audioSeconds,
            modelWaitMs: transcription.modelWaitMs,
            audioDecodeMs: transcription.audioDecodeMs,
            whisperMs: transcription.whisperMs,
            rulesMs: rulesMs
        )
        droppedStockPhrase = transcription.droppedStockPhrase
        speechSeconds = transcription.speechSeconds
    }
}
