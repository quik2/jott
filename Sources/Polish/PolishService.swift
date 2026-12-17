import Foundation
import Observation
import os

private let polishLog = OSLog(subsystem: AppName.bundleIdentifier, category: "polish")

/// Runs the Polish model off the main thread: one serial queue for all model
/// work. The model is kept loaded and its instructions processed whenever
/// Polish is on and its model is installed (from launch, after waking, after
/// a download or a change of model), so a dictation never waits for a load.
/// It is freed when Polish is switched off, and when macOS says memory is
/// short (it is loaded again once memory has been back to normal for a
/// while). At key-down the start of the request (the context) is processed
/// while the user speaks. Never logs text.
final class PolishEngine: @unchecked Sendable {
    static let shared = PolishEngine()

    /// What a dictation needs to be polished, read on the main thread.
    struct Request: Equatable {
        let files: PolishLlama.Files
        /// The Dictionary's words.
        let glossary: [String]
        /// The slower Max model, which gets a longer deadline (`PolishStep.deadline`).
        var isLarge = false
        /// What the model is told about where the text goes: the app, the
        /// screen, what the user wrote there before. This dictation's only;
        /// never stored or logged.
        var context = PolishPrompt.Context()
        /// The place shows Markdown, so `code` in the reply stays.
        var keepsCode = false
        /// Wait for the model to load instead of answering "not ready" at
        /// once (Retry in history, where nothing waits to be typed).
        var waitsForModel = false
    }

    enum Reply: Equatable {
        case text(String)
        /// A long dictation of which only the first `polished` of `of`
        /// pieces were done in time: those pieces' replies, then the rest
        /// as given.
        case partial(String, polished: Int, of: Int)
        case skipped(PolishStep.Skip)
        /// The model had begun a message the user asked for and did not
        /// finish it in time.
        case unfinishedMessage(PolishStep.Skip)
    }

    /// Called on the main thread when a model cannot be loaded.
    var onLoadFailure: (@MainActor () -> Void)?

    /// How long memory must be back to normal before a model freed for it
    /// is loaded again.
    static let reloadAfterPressure: TimeInterval = 30

    private let queue = DispatchQueue(label: "\(AppName.bundleIdentifier).polish", qos: .userInitiated)
    /// The model and instructions that are loaded and processed, readable
    /// from any thread, so a dictation can tell at once whether Polish can run.
    private let readyLock = NSLock()
    private var readyFor: (files: PolishLlama.Files, glossary: [String])?
    // Only touched on `queue`:
    private var llama: PolishLlama?
    private var failedFiles: PolishLlama.Files?
    /// The model and instructions to keep loaded (no dictation's context),
    /// nil when Polish is off.
    private var wanted: Request?
    private var memoryShort = false
    private var isShutDown = false
    private var pressureSource: DispatchSourceMemoryPressure?
    private var reloadTimer: DispatchSourceTimer?

    init() {
        queue.async { [self] in watchMemoryPressure() }
    }

    /// Runs model work on the engine's queue as work someone is waiting for.
    /// Jott is a background app most of the time, and macOS naps it (its
    /// threads drop to background priority, measured: priority 4 instead of
    /// 31): a typed line's read then took longer than its 4 s deadline on an
    /// idle Mac. The activity keeps the work at full speed while it runs.
    private func modelWork(_ work: @escaping () -> Void) {
        queue.async {
            let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                                 reason: "Polish")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            work()
        }
    }

    /// Loads the model and processes the instructions, if not done already,
    /// and keeps them until Polish is switched off or memory runs short.
    func keepReady(_ request: Request) {
        modelWork { [self] in
            wanted = Self.bare(request)
            // Running the model over a token or two also brings its weights
            // back into memory (after the Mac slept, or a long idle time).
            guard let llama = load(request) else { return }
            try? llama.prepare(PolishPrompt.lead(PolishPrompt.Context())) { work in try GPUGate.shared.run("polish", work) }
        }
    }

    /// A dictation started: keeps the model ready and processes the start of
    /// its request (`PolishPrompt.lead`: the context) while the user speaks,
    /// in pieces that leave the GPU to Whisper between them.
    func prepare(_ request: Request) {
        modelWork { [self] in
            wanted = Self.bare(request)
            guard let llama = load(request) else { return }
            let started = DispatchTime.now()
            do {
                try llama.prepare(PolishPrompt.lead(request.context)) { work in try GPUGate.shared.run("polish", work) }
                os_log(.info, log: polishLog, "context processed in %.0f ms", DictationTimings.milliseconds(since: started))
            } catch {
                os_log(.error, log: polishLog, "context failed: %{public}@", String(describing: error))
            }
        }
    }

    /// Whether the model for `request` is loaded with its instructions processed.
    func isReady(for request: Request) -> Bool {
        readyLock.withLock { readyFor.map { $0.files == request.files && $0.glossary == request.glossary } ?? false }
    }

    /// The model's reply to `input`, or why there is none. Answers "not
    /// ready" at once when the model is not loaded and primed (unless the
    /// request waits for it). Returns at the latest at `deadline`, earlier
    /// when the speed measured so far says the reply cannot make it; then a
    /// long dictation keeps the pieces that were done (`.partial`), a
    /// message the model had begun is `.unfinishedMessage`, and anything
    /// else is `.skipped(.late)`.
    /// `composeDeadline`: the budget of a message the user asked for
    /// (`PolishStep.composeDeadline`), which holds while the reply may still
    /// be one (`PolishLlama.reply`); nil when the dictation is too long.
    func reply(to input: String, _ request: Request, deadline: DispatchTime,
               composeDeadline: DispatchTime? = nil) async -> Reply {
        if !request.waitsForModel, !isReady(for: request) { return .skipped(.notReady) }
        let progress = ReplyPieces(pieces: PolishPrompt.chunks(input).filter { !$0.isEmpty })
        // Only a dictation of one piece may be a request for a message.
        let composeDeadline = progress.pieces.count == 1 ? composeDeadline : nil
        if composeDeadline == nil { progress.composing = false }
        return await withCheckedContinuation { continuation in
            func answerLate() {
                if progress.claim() { continuation.resume(returning: progress.reply()) }
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline) {
                // A message being written (or a reply too short to tell) has longer.
                if let composeDeadline, progress.composing != false {
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: composeDeadline) { answerLate() }
                } else {
                    answerLate()
                }
            }
            modelWork { [self] in
                // Until the reply says what it is, a short dictation has the longer budget.
                let lastStart = composeDeadline ?? deadline
                guard DispatchTime.now() < lastStart, !progress.isClaimed else { return }
                guard let llama = load(request) else {
                    if progress.claim() { continuation.resume(returning: .skipped(.failed)) }
                    return
                }
                guard DispatchTime.now() < lastStart else { return }  // the timer answers "not ready"
                progress.started = true
                var stats = PolishLlama.Stats()
                do {
                    for (index, piece) in progress.pieces.enumerated() {
                        let reply = try GPUGate.shared.run("polish") {
                            try llama.reply(to: PolishPrompt.request(piece, context: request.context),
                                            maxTokens: PolishPrompt.maxReplyTokens(for: piece),
                                            deadline: deadline, composeDeadline: composeDeadline,
                                            onComposing: { progress.composing = true }, stats: &stats)
                        }
                        if progress.composing == nil { progress.composing = false }
                        // Cannot be done in time: keep what is done, now.
                        guard let reply else { break }
                        progress.done(index, PolishPrompt.cleanedReply(reply))
                    }
                } catch {
                    os_log(.error, log: polishLog, "decoding failed: %{public}@", String(describing: error))
                    if progress.claim() { continuation.resume(returning: progress.polished == 0 ? .skipped(.failed) : progress.reply()) }
                    return
                }
                os_log(.info, log: polishLog, "rewrite: %d of %d pieces, %d prompt tokens (%d prepared), %d reply tokens, %d of %d drafts accepted (%d of %d from the transcript), %.0f ms",
                       progress.polished, progress.pieces.count, stats.promptTokens, stats.reusedTokens, stats.replyTokens,
                       stats.acceptedDrafts, stats.drafted, stats.lookupAccepted, stats.lookupDrafted, stats.prefillMs + stats.generateMs)
                if progress.claim() { continuation.resume(returning: progress.reply()) }
            }
        }
    }

    /// Why `answer` has no text.
    enum AnswerFailure: Error, Equatable {
        /// The model is not in memory (Polish off, not downloaded, still
        /// loading, or freed for memory). `answer` never loads it.
        case notLoaded
        /// A newer question came while this one waited in line.
        case superseded
        /// No reply by the deadline.
        case late
        case failed
    }

    /// The one way to ask the loaded model something other than a rewrite:
    /// one user turn after Polish's cached instructions, holding `brief` (the
    /// task, which replaces the rewrite for this turn) and `input`; greedy, at
    /// most `maxTokens`. Polish's instructions stay in the context untouched,
    /// so nothing has to be processed again for the next dictation (whose
    /// request simply replaces this turn). Runs only when the model is
    /// already loaded. The reply is untrusted text: the caller validates it.
    /// Neither the input nor the reply is logged.
    func answer(brief: String, input: String, maxTokens: Int, budget: TimeInterval,
                onStart: @escaping @Sendable () -> Void = {}) async -> Result<String, AnswerFailure> {
        let asked = DispatchTime.now()
        let generation = answerGeneration.withLock { $0 += 1; return $0 }
        return await withCheckedContinuation { continuation in
            modelWork { [self] in
                let queued = DictationTimings.milliseconds(since: asked)
                // A newer question came while this one waited: it is stale.
                guard answerGeneration.withLock({ $0 }) == generation else {
                    os_log(.info, log: polishLog, "answer: superseded after %.0f ms in line", queued)
                    continuation.resume(returning: .failure(.superseded))
                    return
                }
                guard let llama, llama.isPrimed else {
                    os_log(.info, log: polishLog, "answer: model not loaded (%.0f ms in line)", queued)
                    continuation.resume(returning: .failure(.notLoaded))
                    return
                }
                // The budget starts now, not when the question was asked: a
                // question that waited for the model to load is not late.
                onStart()
                let deadline = DispatchTime.now() + .milliseconds(Int(budget * 1000))
                let turn = PolishAnswer.turn(task: brief, input: input)
                var stats = PolishLlama.Stats()
                let result: Result<String, AnswerFailure>
                _ = GPUGate.shared.takeWaited("polish")
                do {
                    let reply = try GPUGate.shared.run("polish") {
                        try llama.reply(to: turn, maxTokens: maxTokens, deadline: deadline, stats: &stats)
                    }
                    result = reply.map { .success(PolishPrompt.cleanedReply($0)) } ?? .failure(.late)
                } catch {
                    os_log(.error, log: polishLog, "answer failed: %{public}@", String(describing: error))
                    result = .failure(.failed)
                }
                // Stages and timings only, never the line or the reply.
                let outcome: String = switch result {
                case .success(let text): text.isEmpty ? "empty" : "ok"
                case .failure(let why): "\(why)"
                }
                os_log(.info, log: polishLog,
                       "answer: %{public}@; %.0f ms in line, %.0f ms for the GPU, %d prompt tokens (%d kept) in %.0f ms, %d reply tokens in %.0f ms, %.0f ms in all",
                       outcome, queued, GPUGate.shared.takeWaited("polish"), stats.promptTokens, stats.reusedTokens, stats.prefillMs,
                       stats.replyTokens, stats.generateMs, DictationTimings.milliseconds(since: asked))
                continuation.resume(returning: result)
            }
        }
    }

    /// Processes the start of every question with this task (`PolishAnswer.lead`)
    /// ahead of time, when the island opens, so a question then only adds its
    /// own line (about 20 tokens instead of 600). Nothing when the model is
    /// not loaded. The next dictation processes its own start again while
    /// the user speaks, as it always does.
    func prepareAnswers(brief: String) {
        modelWork { [self] in
            guard let llama, llama.isPrimed else { return }
            let started = DispatchTime.now()
            do {
                try llama.prepare(PolishAnswer.lead(task: brief)) { work in try GPUGate.shared.run("polish", work) }
                os_log(.info, log: polishLog, "answers prepared in %.0f ms", DictationTimings.milliseconds(since: started))
            } catch {
                os_log(.error, log: polishLog, "answers not prepared: %{public}@", String(describing: error))
            }
        }
    }

    /// The model is loaded and its instructions processed (any model).
    var isLoaded: Bool { readyLock.withLock { readyFor != nil } }

    /// Counts questions, so one that waited behind a newer one is dropped.
    private let answerGeneration = OSAllocatedUnfairLock(initialState: 0)

    /// Forgets a failed load, so the next dictation tries again.
    func clearFailure() {
        queue.async { [self] in failedFiles = nil }
    }

    /// Frees the model now and keeps it freed (Polish switched off, or
    /// another model chosen, which `keepReady` then loads).
    func unload() {
        queue.async { [self] in
            wanted = nil
            free()
        }
    }

    /// On Quit: frees the model before `exit()` runs ggml's static teardown,
    /// which asserts if a Metal buffer is still alive. False when the model
    /// was busy and could not be freed within a second (then the app skips
    /// that teardown).
    func shutDown() -> Bool {
        let freed = DispatchSemaphore(value: 0)
        queue.async { [self] in
            isShutDown = true
            wanted = nil
            free()
            freed.signal()
        }
        return freed.wait(timeout: .now() + 1) == .success
    }

    // MARK: - On the queue

    private func load(_ request: Request) -> PolishLlama? {
        if let llama, llama.files != request.files { free() }
        if llama == nil {
            // Not while memory is short; it is loaded again when there is room.
            guard failedFiles != request.files, !memoryShort, !isShutDown else { return nil }
            let started = DispatchTime.now()
            do {
                llama = try PolishLlama(files: request.files)
                os_log(.info, log: polishLog, "model loaded in %.0f ms (speculative: %{public}@)",
                       DictationTimings.milliseconds(since: started), llama?.speculative == true ? "yes" : "no")
            } catch {
                failedFiles = request.files
                os_log(.error, log: polishLog, "model load failed: %{public}@", String(describing: error))
                let callback = onLoadFailure
                DispatchQueue.main.async { MainActor.assumeIsolated { callback?() } }
                return nil
            }
        }
        guard let llama else { return nil }
        do {
            let started = DispatchTime.now()
            let wasPrimed = llama.isPrimed
            try llama.prime(PolishPrompt.prefix(glossary: request.glossary)) { work in
                try GPUGate.shared.run("polish", work)
            }
            if !wasPrimed {
                os_log(.info, log: polishLog, "instructions processed in %.0f ms", DictationTimings.milliseconds(since: started))
            }
            readyLock.withLock { readyFor = (request.files, request.glossary) }
            return llama
        } catch {
            os_log(.error, log: polishLog, "instructions failed: %{public}@", String(describing: error))
            free()
            return nil
        }
    }

    private static func bare(_ request: Request) -> Request {
        var bare = request
        bare.context = PolishPrompt.Context()
        return bare
    }

    private func free() {
        readyLock.withLock { readyFor = nil }
        llama = nil
    }

    /// Frees the model when macOS warns that memory is short (its weights
    /// are mapped from the file and could be paged out anyway; its working
    /// memory could not), and loads it again once memory has stayed normal
    /// for `reloadAfterPressure`.
    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        source.setEventHandler { [weak self, unowned source] in
            guard let self else { return }
            let event = source.data
            reloadTimer?.cancel()
            reloadTimer = nil
            if event.contains(.warning) || event.contains(.critical) {
                memoryShort = true
                if llama != nil {
                    free()
                    os_log(.info, log: polishLog, "model freed: memory is short")
                }
            } else if event.contains(.normal), memoryShort {
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + Self.reloadAfterPressure)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    memoryShort = false
                    reloadTimer = nil
                    if let wanted { _ = load(wanted) }
                }
                timer.resume()
                reloadTimer = timer
            }
        }
        source.resume()
        pressureSource = source
    }
}

/// One reply's pieces and what is done of them, shared by the engine's queue
/// and the deadline's timer; whichever claims it first answers.
private final class ReplyPieces: @unchecked Sendable {
    let pieces: [String]
    private let lock = NSLock()
    private var claimed = false
    private var startedFlag = false
    private var composingFlag: Bool?
    private var replies: [String] = []

    init(pieces: [String]) {
        self.pieces = pieces
    }

    var isClaimed: Bool { lock.withLock { claimed } }
    var started: Bool {
        get { lock.withLock { startedFlag } }
        set { lock.withLock { startedFlag = newValue } }
    }
    var polished: Int { lock.withLock { replies.count } }
    /// Whether the reply is a message the user asked for: nil until its
    /// first tokens tell.
    var composing: Bool? {
        get { lock.withLock { composingFlag } }
        set { lock.withLock { composingFlag = newValue } }
    }

    func done(_ index: Int, _ reply: String) {
        lock.withLock { if index == replies.count { replies.append(reply) } }
    }

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }

    /// The answer as things stand: every piece done, some (then the rest
    /// as given), or none.
    func reply() -> PolishEngine.Reply {
        let (done, started, composing) = lock.withLock { (replies, startedFlag, composingFlag) }
        if done.isEmpty {
            return composing == true ? .unfinishedMessage(.late) : .skipped(started ? .late : .notReady)
        }
        let text = PolishPrompt.joinReplies(pieces: pieces, replies: done + pieces.dropFirst(done.count))
        return done.count == pieces.count ? .text(text) : .partial(text, polished: done.count, of: pieces.count)
    }
}

/// The Polish setting, the model on disk and its download, for Settings and
/// the dictation pipeline. Main thread. The download itself is done by the
/// update helper (`JotUpdater fetch-model`); the app only starts it, reads
/// its status file and stops it.
@MainActor
@Observable
final class PolishController {
    static let shared = PolishController()

    private(set) var mode: PolishMode
    let isMaxAvailable: Bool
    /// The helper's status while a download runs or after it ended this session.
    private(set) var downloadStatus: PolishModelStatus?
    /// Set when there was not enough free space to start (bytes needed).
    private(set) var spaceNeeded: Int64?
    private(set) var engineFailed = false
    /// Bumped when files may have changed on disk, so views re-read them.
    private(set) var filesRevision = 0

    @ObservationIgnored private let helper: URL
    @ObservationIgnored private(set) var modelsDirectory: URL?
    @ObservationIgnored private var fetchProcess: Process?
    @ObservationIgnored private var pollTimer: Timer?

    init(bundle: Bundle = .main) {
        mode = PolishSettings.mode(UserDefaults.standard.string(forKey: PolishSettings.modeKey))
        isMaxAvailable = PolishSettings.hasMemory(for: PolishModelCatalog.large, physicalMemory: ProcessInfo.processInfo.physicalMemory)
        helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/JotUpdater")
        modelsDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("\(AppName.displayName)/Models", isDirectory: true)
        PolishEngine.shared.onLoadFailure = { [weak self] in self?.engineFailed = true }
    }

    #if JOT_ACCEPTANCE
    /// The acceptance run sets the app's data aside, models included; it
    /// points Polish at the set-aside models (or at none) and can shorten
    /// the deadline to force a late reply.
    func acceptanceConfigure(mode: PolishMode, modelsDirectory: URL?, deadline: TimeInterval?) {
        setMode(mode)
        if let modelsDirectory { self.modelsDirectory = modelsDirectory }
        acceptanceDeadline = deadline
        engineFailed = false
        filesRevision += 1
    }
    @ObservationIgnored nonisolated(unsafe) static var acceptanceDeadlineValue: TimeInterval?
    @ObservationIgnored private var acceptanceDeadline: TimeInterval? {
        get { Self.acceptanceDeadlineValue }
        set { Self.acceptanceDeadlineValue = newValue }
    }
    #endif

    func setMode(_ newValue: PolishMode) {
        guard newValue != mode else { return }
        mode = newValue
        UserDefaults.standard.set(newValue.rawValue, forKey: PolishSettings.modeKey)
        engineFailed = false
        spaceNeeded = nil
        PolishEngine.shared.clearFailure()
        PolishEngine.shared.unload()
        keepReady()
    }

    /// The model the current mode asks for, nil for Off.
    var model: PolishModel? { PolishSettings.model(for: mode) }

    var modelFitsThisMac: Bool { model.map { PolishSettings.hasMemory(for: $0, physicalMemory: ProcessInfo.processInfo.physicalMemory) } ?? false }

    func isInstalled(_ model: PolishModel) -> Bool {
        _ = filesRevision
        guard let modelsDirectory else { return false }
        return model.isInstalled(in: modelsDirectory)
    }

    var isDownloading: Bool { fetchProcess != nil }

    /// What a dictation needs to be polished now, or nil: Polish off, no
    /// model on disk, not enough memory, or the model failed to load. The
    /// profile is the one for the app the text goes to (bundle identifier
    /// only); the app's name goes into the model's context.
    func request(glossary: [String], bundleIdentifier: String? = nil, appName: String? = nil) -> PolishEngine.Request? {
        guard let model, modelFitsThisMac, !engineFailed, let modelsDirectory, isInstalled(model),
              let files = PolishSettings.files(of: model, in: modelsDirectory) else { return nil }
        let profile = PolishProfiles.profile(forBundleIdentifier: bundleIdentifier, in: profiles)
        return PolishEngine.Request(files: PolishLlama.Files(model: files.main, draft: files.draft), glossary: glossary,
                                    isLarge: model == PolishModelCatalog.large,
                                    context: PolishPrompt.Context(appName: appName ?? "", setting: profile.setting),
                                    keepsCode: profile.showsCode)
    }

    /// The stored profiles (`PolishProfiles.storageKey`), or the defaults.
    var profiles: [String: PolishProfile] {
        PolishProfiles.load(UserDefaults.standard.data(forKey: PolishProfiles.storageKey))
    }

    /// The Dictionary's words the model was last kept ready with.
    @ObservationIgnored private var glossary: [String] = []

    /// Keeps the chosen model loaded with its instructions processed, when
    /// Polish is on and the model is installed: at launch, after waking, when
    /// the Dictionary changes (`glossary`), and by itself after a download
    /// or a change of model. Nothing when Polish is off or has no model.
    func keepReady(glossary: [String]? = nil) {
        if let glossary { self.glossary = glossary }
        guard let request = request(glossary: self.glossary) else { return }
        PolishEngine.shared.keepReady(request)
    }

    /// A dictation started: the request for the app it goes to, so its
    /// context can be processed while the user speaks
    /// (`PolishEngine.prepare`), or nil when Polish will not run.
    func dictationStarted(glossary: [String], bundleIdentifier: String?, appName: String?) -> PolishEngine.Request? {
        self.glossary = glossary
        return request(glossary: glossary, bundleIdentifier: bundleIdentifier, appName: appName)
    }

    // MARK: - Download

    /// Starts `JotUpdater fetch-model`. Only ever called from the Download
    /// (or Try again) button.
    func download() {
        guard let model, fetchProcess == nil, let modelsDirectory else { return }
        spaceNeeded = nil
        downloadStatus = nil
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        let remaining = Self.remainingBytes(model, in: modelsDirectory)
        if let free = Self.freeSpace(at: modelsDirectory), !PolishSettings.enoughSpace(free: free, remaining: remaining) {
            spaceNeeded = remaining + PolishSettings.spareBytes
            return
        }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            downloadStatus = PolishModelStatus(model: model.name, state: .failed, bytesDone: 0, bytesTotal: model.totalBytes,
                                               reason: .unknownModel, bytesNeeded: nil, updatedAt: Date())
            return
        }
        let process = Process()
        process.executableURL = helper
        process.arguments = ["fetch-model", model.name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.fetchEnded() } }
        }
        do {
            try process.run()
        } catch {
            downloadStatus = PolishModelStatus(model: model.name, state: .failed, bytesDone: 0, bytesTotal: model.totalBytes,
                                               reason: .network, bytesNeeded: nil, updatedAt: Date())
            return
        }
        fetchProcess = process
        downloadStatus = PolishModelStatus(model: model.name, state: .downloading,
                                           bytesDone: model.totalBytes - remaining, bytesTotal: model.totalBytes,
                                           reason: nil, bytesNeeded: nil, updatedAt: Date())
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readStatus() }
        }
    }

    /// Stops the helper; it keeps what it has, and the next download resumes.
    func cancelDownload() {
        fetchProcess?.terminate()
    }

    /// "Try again": a failed download starts again; a model that failed to
    /// load is tried again at the next dictation.
    func retry() {
        if engineFailed {
            engineFailed = false
            PolishEngine.shared.clearFailure()
            keepReady()
        } else {
            download()
        }
    }

    private func fetchEnded() {
        fetchProcess = nil
        pollTimer?.invalidate()
        pollTimer = nil
        readStatus()
        let ready = downloadStatus?.state == .ready
        if ready || downloadStatus?.state == .cancelled { downloadStatus = nil }
        filesRevision += 1
        if ready { keepReady() }
    }

    private func readStatus() {
        guard let modelsDirectory, let model,
              let data = try? Data(contentsOf: modelsDirectory.appendingPathComponent("status.json")),
              let status = PolishModelStatus.decode(data), status.model == model.name else { return }
        if status != downloadStatus { downloadStatus = status }
    }

    private static func remainingBytes(_ model: PolishModel, in modelsDirectory: URL) -> Int64 {
        let folder = model.directory(in: modelsDirectory)
        return model.files.reduce(0) { total, file in
            let done = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.name).path)[.size] as? NSNumber)?.int64Value
            if done == file.size { return total }
            let part = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(file.name + ".part").path)[.size] as? NSNumber)?.int64Value ?? 0
            return total + max(0, file.size - min(part, file.size))
        }
    }

    private static func freeSpace(at folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}
