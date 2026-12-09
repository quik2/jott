import Accelerate
import CLlama
import Foundation

/// One Gemma model and its multi-token-prediction (MTP) draft head, loaded
/// in this process through llama.cpp. Greedy decoding with speculative
/// drafts: the draft head proposes up to `draftMax` tokens from the main
/// model's last hidden state, the main model checks them all in one pass,
/// and every token it agrees with is kept. The output is exactly what plain
/// greedy decoding would give, only faster.
///
/// The fixed instructions and examples are processed once (`prime`) and
/// kept in the context; each request removes the previous request's tokens
/// and processes only its own.
///
/// Not thread-safe: `PolishService` calls it from one serial queue only.
/// It never logs text. It is the only file that imports `CLlama`.
final class PolishLlama {
    struct Files: Equatable {
        let model: URL
        /// The MTP draft head; nil decodes without speculation.
        let draft: URL?
    }

    struct Options: Equatable {
        /// The brief and examples (about 1,900 tokens), the largest context
        /// block (about 800), a 250-word piece and its reply fit with room.
        var contextLength: UInt32 = 6144
        var draftMax = 4
        var gpuLayers: Int32 = 999
    }

    /// Counts for the evaluation tool and the timing log.
    struct Stats: Equatable {
        var promptTokens = 0
        var replyTokens = 0
        var drafted = 0
        var acceptedDrafts = 0
        var prefillMs = 0.0
        var generateMs = 0.0
    }

    enum Failure: Error, Equatable {
        case modelLoad
        case draftLoad
        case context
        case tokenize
        case decode(Int32)
        case contextFull
    }

    let files: Files
    let options: Options
    /// Whether the draft head is in use (it shares the main model's memory).
    let speculative: Bool

    private let model: OpaquePointer
    private let draftModel: OpaquePointer?
    private let context: OpaquePointer
    private let draftContext: OpaquePointer?
    private let vocab: OpaquePointer
    private let batch: OpaquePointer
    private let draftBatch: OpaquePointer?
    private let hiddenSize: Int
    private let vocabularySize: Int
    private var prefixTokens: [llama_token] = []

    private static let backend: Void = {
        llama_log_set({ _, _, _ in }, nil)  // llama.cpp's own log could include prompt text; Jot logs no text
        llama_backend_init()
    }()

    init(files: Files, options: Options = Options()) throws {
        _ = Self.backend
        self.files = files
        self.options = options

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = options.gpuLayers
        guard let model = llama_model_load_from_file(files.model.path, modelParams) else { throw Failure.modelLoad }
        self.model = model
        vocab = llama_model_get_vocab(model)
        vocabularySize = Int(llama_vocab_n_tokens(vocab))

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = options.contextLength
        contextParams.n_batch = options.contextLength
        contextParams.n_ubatch = 512
        contextParams.n_seq_max = 1
        contextParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
        // The whole window stays in memory, so a request's tokens can be
        // removed again without losing the instructions before them.
        contextParams.swa_full = true
        contextParams.no_perf = true
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount / 2)))
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        guard let context = llama_init_from_model(model, contextParams) else {
            llama_model_free(model)
            throw Failure.context
        }
        self.context = context
        guard let batch = llama_batch_ext_init(context) else {
            llama_free(context)
            llama_model_free(model)
            throw Failure.context
        }
        self.batch = batch

        var draftModel: OpaquePointer?
        var draftContext: OpaquePointer?
        var draftBatch: OpaquePointer?
        if let draftURL = files.draft, options.draftMax > 0 {
            draftModel = llama_model_load_from_file(draftURL.path, modelParams)
            if let draftModel {
                var draftParams = contextParams
                draftParams.ctx_type = LLAMA_CONTEXT_TYPE_MTP
                draftParams.ctx_other = context
                draftParams.n_rs_seq = 0
                draftParams.n_ctx = llama_n_ctx(context)
                draftContext = llama_init_from_model(draftModel, draftParams)
                // Gemma 4's draft head reads the main model's memory directly
                // ("shared"). Any other kind would need its own catch-up
                // decoding, which this driver does not do: run without it.
                if let created = draftContext, llama_get_ctx_other(created) != context {
                    llama_free(created)
                    draftContext = nil
                }
                if let draftContext { draftBatch = llama_batch_ext_init(draftContext) }
            }
        }
        self.draftModel = draftModel
        self.draftContext = draftContext
        self.draftBatch = draftBatch
        speculative = draftContext != nil && draftBatch != nil
        hiddenSize = Int(llama_model_n_embd_out(model))
        if speculative, let draftContext {
            llama_set_embeddings_nextn(context, true, true)
            llama_set_embeddings_nextn(draftContext, true, true)
        }
    }

    deinit {
        if let draftBatch { llama_batch_ext_free(draftBatch) }
        if let draftContext { llama_free(draftContext) }
        if let draftModel { llama_model_free(draftModel) }
        llama_batch_ext_free(batch)
        llama_free(context)
        llama_model_free(model)
    }

    /// Processes the fixed part of the conversation, unless it is already
    /// what the context holds. `gate` wraps each piece of GPU work.
    func prime(_ prefix: [PolishPrompt.Segment], gate: (() throws -> Void) throws -> Void = { try $0() }) throws {
        let tokens = try tokenize(prefix, beginning: true)
        if tokens == prefixTokens { return }
        prefixTokens = []
        llama_memory_clear(llama_get_memory(context), true)
        var start = 0
        while start < tokens.count {
            let end = min(tokens.count, start + 256)
            try gate { try self.decode(Array(tokens[start..<end]), from: Int32(start), outputLast: false) }
            start = end
        }
        prefixTokens = tokens
    }

    var isPrimed: Bool { !prefixTokens.isEmpty }

    /// The model's reply to `request` (after `prime`), or nil when `deadline`
    /// passed first. Greedy, at most `maxTokens` tokens.
    func reply(
        to request: [PolishPrompt.Segment],
        maxTokens: Int,
        deadline: DispatchTime? = nil,
        stats: inout Stats
    ) throws -> String? {
        guard isPrimed else { throw Failure.decode(-1) }
        let memory = llama_get_memory(context)
        if !llama_memory_seq_rm(memory, 0, Int32(prefixTokens.count), -1) {
            // The context could not drop the last request: start again from the instructions.
            let prefix = prefixTokens
            prefixTokens = []
            llama_memory_clear(memory, true)
            try decode(prefix, from: 0, outputLast: false)
            prefixTokens = prefix
        }
        let requestTokens = try tokenize(request, beginning: false)
        let started = DispatchTime.now()
        var position = Int32(prefixTokens.count)
        guard Int(position) + requestTokens.count + maxTokens + options.draftMax + 1 < Int(llama_n_ctx(context)) else {
            throw Failure.contextFull
        }
        try decode(requestTokens, from: position, outputLast: true)
        position += Int32(requestTokens.count)
        stats.promptTokens += requestTokens.count
        stats.prefillMs += DictationTimings.milliseconds(since: started)

        let generateStart = DispatchTime.now()
        var hidden = speculative ? copyHidden(context, index: Int32(requestTokens.count - 1)) : []
        var sampled = greedy(context, index: Int32(requestTokens.count - 1))
        var reply: [llama_token] = []
        generation: while !llama_vocab_is_eog(vocab, sampled), reply.count < maxTokens {
            if let deadline, DispatchTime.now() > deadline { return nil }
            reply.append(sampled)
            let room = maxTokens - reply.count
            let drafts = speculative && room > 0
                ? try draft(after: sampled, at: position, hidden: hidden, count: min(options.draftMax, room))
                : []
            stats.drafted += drafts.count

            // One pass of the main model over the sampled token and the drafts.
            llama_batch_ext_clear(batch)
            for (offset, token) in ([sampled] + drafts).enumerated() {
                try add(token, at: position + Int32(offset), output: true, to: batch)
            }
            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard status == 0 else { throw Failure.decode(status) }

            var accepted = 0
            var next = greedy(context, index: 0)
            while accepted < drafts.count, next == drafts[accepted] {
                accepted += 1
                next = greedy(context, index: Int32(accepted))
            }
            stats.acceptedDrafts += accepted
            if speculative { hidden = copyHidden(context, index: Int32(accepted)) }
            // Forget the drafts the main model did not agree with.
            _ = llama_memory_seq_rm(memory, 0, position + 1 + Int32(accepted), -1)
            position += 1 + Int32(accepted)
            for token in drafts.prefix(accepted) {
                if llama_vocab_is_eog(vocab, token) { break generation }
                reply.append(token)
                if reply.count >= maxTokens { break generation }
            }
            sampled = next
        }
        stats.replyTokens += reply.count
        stats.generateMs += DictationTimings.milliseconds(since: generateStart)
        return text(of: reply)
    }

    // MARK: - Private

    /// Up to `count` tokens proposed by the draft head after `token`, which
    /// will sit at `position`. Gemma 4's head reads the main model's memory,
    /// so every proposal is made at that same position, each from the
    /// hidden state the head produced for the previous one.
    private func draft(after token: llama_token, at position: Int32, hidden: [Float], count: Int) throws -> [llama_token] {
        guard let draftContext, let draftBatch else { return [] }
        var proposals: [llama_token] = []
        var current = token
        var state = hidden
        for _ in 0..<count {
            llama_batch_ext_clear(draftBatch)
            try add(current, at: position, output: true, to: draftBatch)
            let attached = state.withUnsafeBufferPointer { buffer in
                llama_batch_ext_set_embd_state(draftBatch, 0, llama_embd(data: buffer.baseAddress, n_rows: 1, n_embd: hiddenSize))
            }
            guard attached, llama_process(draftContext, LLAMA_PROCESS_TYPE_DECODE, draftBatch) == 0 else { break }
            current = greedy(draftContext, index: 0)
            proposals.append(current)
            state = copyHidden(draftContext, index: 0)
        }
        return proposals
    }

    private func decode(_ tokens: [llama_token], from start: Int32, outputLast: Bool) throws {
        var offset = 0
        let step = Int(llama_n_batch(context))
        while offset < tokens.count {
            let end = min(tokens.count, offset + step)
            llama_batch_ext_clear(batch)
            for index in offset..<end {
                try add(tokens[index], at: start + Int32(index), output: outputLast && index == tokens.count - 1, to: batch)
            }
            let status = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
            guard status == 0 else { throw Failure.decode(status) }
            offset = end
        }
    }

    private func add(_ token: llama_token, at position: Int32, output: Bool, to batch: OpaquePointer) throws {
        let index = llama_batch_ext_add_token(batch, 0, token)
        guard index >= 0 else { throw Failure.decode(index) }
        var positions: [llama_pos] = [position, 0, 0, 0]
        _ = llama_batch_ext_set_pos(batch, index, &positions)
        if output { _ = llama_batch_ext_set_output_logits(batch, index, true) }
    }

    private func greedy(_ context: OpaquePointer, index: Int32) -> llama_token {
        guard let logits = llama_get_logits_ith(context, index) else { return llama_vocab_eos(vocab) }
        var value: Float = 0
        var best: vDSP_Length = 0
        vDSP_maxvi(logits, 1, &value, &best, vDSP_Length(vocabularySize))
        return llama_token(best)
    }

    private func copyHidden(_ context: OpaquePointer, index: Int32) -> [Float] {
        guard let row = llama_get_embeddings_nextn_ith(context, index) else { return Array(repeating: 0, count: hiddenSize) }
        return Array(UnsafeBufferPointer(start: row, count: hiddenSize))
    }

    /// Trusted segments may contain control tokens ("<|turn>"); the user's
    /// own text never can: a dictated "<turn|>" stays four plain characters.
    private func tokenize(_ segments: [PolishPrompt.Segment], beginning: Bool) throws -> [llama_token] {
        var tokens: [llama_token] = []
        for (index, segment) in segments.enumerated() where !segment.text.isEmpty {
            let utf8 = Array(segment.text.utf8)
            var buffer = [llama_token](repeating: 0, count: utf8.count + 8)
            let addSpecial = beginning && index == 0
            var count = utf8.withUnsafeBufferPointer { bytes in
                bytes.withMemoryRebound(to: CChar.self) { chars in
                    llama_tokenize(vocab, chars.baseAddress, Int32(utf8.count), &buffer, Int32(buffer.count), addSpecial, segment.trusted)
                }
            }
            if count < 0 {
                buffer = [llama_token](repeating: 0, count: Int(-count))
                count = utf8.withUnsafeBufferPointer { bytes in
                    bytes.withMemoryRebound(to: CChar.self) { chars in
                        llama_tokenize(vocab, chars.baseAddress, Int32(utf8.count), &buffer, Int32(buffer.count), addSpecial, segment.trusted)
                    }
                }
            }
            guard count >= 0 else { throw Failure.tokenize }
            tokens += buffer.prefix(Int(count))
        }
        return tokens
    }

    private func text(of tokens: [llama_token]) -> String {
        var bytes: [UInt8] = []
        var piece = [CChar](repeating: 0, count: 64)
        for token in tokens {
            var count = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            if count < 0 {
                piece = [CChar](repeating: 0, count: Int(-count))
                count = llama_token_to_piece(vocab, token, &piece, Int32(piece.count), 0, false)
            }
            if count > 0 { bytes += piece.prefix(Int(count)).map { UInt8(bitPattern: $0) } }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
