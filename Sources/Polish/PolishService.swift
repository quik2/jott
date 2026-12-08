import Foundation
import Observation
import os

private let polishLog = OSLog(subsystem: AppName.bundleIdentifier, category: "polish")

/// Runs the Polish model off the main thread: one serial queue for all model
/// work, the model loaded when Polish is on and a dictation starts (so it
/// warms up while the user speaks), kept while it is used, and unloaded after
/// five idle minutes. Never logs text.
final class PolishEngine: @unchecked Sendable {
    static let shared = PolishEngine()

    /// What a dictation needs to be polished, read on the main thread.
    struct Request: Equatable {
        let files: PolishLlama.Files
        /// The Dictionary's words.
        let glossary: [String]
        /// How to write for the app the text goes to.
        var profile = PolishProfiles.defaults[PolishProfiles.other]!
        /// The user's own messaging style, for a messaging profile; nil, as
        /// now, puts nothing about it in the prompt.
        var style: PolishPrompt.StyleHint?
        /// Emoji the guard lets the model add (from the user's own messages); none by default.
        var allowedEmoji: Set<String> = []
        /// Seconds per word of the deadline (`PolishStep.deadline`): more for the slower Max model.
        var deadlinePerWord = PolishStep.deadlinePerWord
        /// What was on screen where the text goes ("Use what's on screen");
        /// nil when the setting is off or nothing could be read. This
        /// dictation's only; never stored or logged.
        var screen: PolishPrompt.ScreenHint?
        /// Names seen on screen: the projection may correct a mis-heard word
        /// toward them as it does toward the Dictionary's words.
        var screenTerms: [String] = []

        /// The Dictionary's words, then the names seen on screen.
        var projectionGlossary: [String] { glossary + screenTerms }
    }

    enum Reply: Equatable {
        case text(String)
        case skipped(PolishStep.Skip)
    }

    /// Called on the main thread when a model cannot be loaded.
    var onLoadFailure: (@MainActor () -> Void)?

    private let queue = DispatchQueue(label: "\(AppName.bundleIdentifier).polish", qos: .userInitiated)
    // Only touched on `queue`:
    private var llama: PolishLlama?
    private var failedFiles: PolishLlama.Files?
    private var idleTimer: DispatchSourceTimer?

    /// Loads the model and processes the instructions, if not done already.
    func warm(_ request: Request) {
        queue.async { [self] in
            _ = prepare(request)
            scheduleUnload()
        }
    }

    /// The model's reply to `input`, or why there is none. Returns at the
    /// latest at `deadline` (then `.skipped(.late)` or `.skipped(.notReady)`),
    /// so a dictation never waits for Polish past it.
    func reply(to input: String, _ request: Request, deadline: DispatchTime) async -> Reply {
        let once = Once<Reply>()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline) {
                if once.claim() { continuation.resume(returning: .skipped(once.started ? .late : .notReady)) }
            }
            queue.async { [self] in
                defer { scheduleUnload() }
                guard DispatchTime.now() < deadline, !once.isClaimed else { return }
                guard let llama = prepare(request) else {
                    if once.claim() { continuation.resume(returning: .skipped(.failed)) }
                    return
                }
                guard DispatchTime.now() < deadline else { return }  // the timer answers "not ready"
                once.started = true
                let pieces = PolishPrompt.chunks(input).filter { !$0.isEmpty }
                var replies: [String] = []
                var stats = PolishLlama.Stats()
                do {
                    for piece in pieces {
                        let reply = try GPUGate.shared.run("polish") {
                            try llama.reply(to: PolishPrompt.request(piece, instructions: request.profile.instructions,
                                                                         style: request.style, screen: request.screen),
                                            maxTokens: PolishPrompt.maxReplyTokens(for: piece),
                                            deadline: deadline, stats: &stats)
                        }
                        guard let reply else { return }  // past the deadline; the timer answers
                        replies.append(PolishPrompt.cleanedReply(reply))
                    }
                } catch {
                    os_log(.error, log: polishLog, "decoding failed: %{public}@", String(describing: error))
                    if once.claim() { continuation.resume(returning: .skipped(.failed)) }
                    return
                }
                os_log(.info, log: polishLog, "rewrite: %d prompt tokens, %d reply tokens, %d of %d drafts accepted, %.0f ms",
                       stats.promptTokens, stats.replyTokens, stats.acceptedDrafts, stats.drafted, stats.prefillMs + stats.generateMs)
                if once.claim() {
                    continuation.resume(returning: .text(PolishPrompt.joinReplies(pieces: pieces, replies: replies)))
                }
            }
        }
    }

    /// Forgets a failed load, so the next dictation tries again.
    func clearFailure() {
        queue.async { [self] in failedFiles = nil }
    }

    /// Frees the model now (Polish switched off, or another model chosen).
    func unload() {
        queue.async { [self] in
            llama = nil
            idleTimer?.cancel()
            idleTimer = nil
        }
    }

    // MARK: - On the queue

    private func prepare(_ request: Request) -> PolishLlama? {
        if let llama, llama.files != request.files { self.llama = nil }
        if llama == nil {
            guard failedFiles != request.files else { return nil }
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
            return llama
        } catch {
            os_log(.error, log: polishLog, "instructions failed: %{public}@", String(describing: error))
            self.llama = nil
            return nil
        }
    }

    private func scheduleUnload() {
        idleTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + PolishSettings.idleUnload)
        timer.setEventHandler { [weak self] in
            self?.llama = nil
            self?.idleTimer = nil
            os_log(.info, log: polishLog, "model unloaded after idle time")
        }
        timer.resume()
        idleTimer = timer
    }
}

/// Resumes a continuation once, whichever of two paths gets there first.
private final class Once<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private var startedFlag = false

    var isClaimed: Bool { lock.withLock { claimed } }
    var started: Bool {
        get { lock.withLock { startedFlag } }
        set { lock.withLock { startedFlag = newValue } }
    }

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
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
    /// profile is the one for the app the text goes to (bundle identifier only).
    func request(glossary: [String], bundleIdentifier: String? = nil) -> PolishEngine.Request? {
        guard let model, modelFitsThisMac, !engineFailed, let modelsDirectory, isInstalled(model),
              let files = PolishSettings.files(of: model, in: modelsDirectory) else { return nil }
        return PolishEngine.Request(files: PolishLlama.Files(model: files.main, draft: files.draft), glossary: glossary,
                                    profile: PolishProfiles.profile(forBundleIdentifier: bundleIdentifier, in: profiles),
                                    deadlinePerWord: model == PolishModelCatalog.large
                                        ? PolishStep.deadlinePerWordLarge : PolishStep.deadlinePerWord)
    }

    /// The stored profiles (`PolishProfiles.storageKey`), or the defaults.
    var profiles: [String: PolishProfile] {
        PolishProfiles.load(UserDefaults.standard.data(forKey: PolishProfiles.storageKey))
    }

    /// A dictation started: warm the model while the user speaks. Returns
    /// whether Polish will run (so the texting style can warm up too).
    @discardableResult
    func dictationStarted(glossary: [String]) -> Bool {
        guard let request = request(glossary: glossary) else { return false }
        PolishEngine.shared.warm(request)
        return true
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
        } else {
            download()
        }
    }

    private func fetchEnded() {
        fetchProcess = nil
        pollTimer?.invalidate()
        pollTimer = nil
        readStatus()
        if downloadStatus?.state == .ready || downloadStatus?.state == .cancelled { downloadStatus = nil }
        filesRevision += 1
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
