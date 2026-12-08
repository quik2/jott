import Darwin
import Foundation

/// `JotUpdater fetch-model <name>`: downloads one of Polish's models (see
/// `PolishModelCatalog`) into `~/Library/Application Support/<App>/Models/<name>/`,
/// only when the user clicked Download in the app.
///
/// - Works in every build: it needs no update source and no Developer ID.
/// - One fetch at a time (`Models/.lock`).
/// - Needs the bytes still to download plus 2 GB free, or downloads nothing.
/// - Each file arrives as `<file>.part`, resumed with a range request when a
///   part exists, and is renamed into place only after its size and SHA-256
///   match the catalog. A file already in place with the right size is kept.
/// - Talks only to `PolishModelHosts`, never to the release hosts.
/// - Writes `Models/status.json` (`PolishModelStatus`) as it goes.
/// - SIGTERM (or SIGINT) stops it: the status says `cancelled`, the partial
///   file stays for a later resume, and it exits 0.
enum ModelFetcher {
    static func run(name: String) throws -> Int32 {
        CancelSignal.install()
        let c = try UpdaterConfiguration.make()
        try Files.makePrivateDirectory(c.modelsDirectory)
        do {
            try RunLock.acquire(in: c.modelsDirectory, busy: "Another model download is already running.")
        } catch {
            // The status file belongs to the fetch that holds the lock.
            say("\(error)")
            return 1
        }
        let total = c.modelCatalog.first { $0.name == name }?.totalBytes ?? 0
        let writer = ModelStatusWriter(file: c.modelStatusFile,
                                       status: PolishModelStatus(model: name, state: .downloading, bytesDone: 0, bytesTotal: total))
        CancelSignal.whenCancelled {
            writer.finish { $0.state = .cancelled }
        }

        guard let model = c.modelCatalog.first(where: { $0.name == name }), let source = c.modelSources[name] else {
            writer.finish { $0.state = .failed; $0.reason = .unknownModel }
            say("There is no model called \(name).")
            return 1
        }
        do {
            return try fetch(model, source: source, c, writer)
        } catch let error as UpdaterError {
            fail(writer, model: model, error)
            return 1
        } catch {
            fail(writer, model: model, UpdaterError("\(error)"))
            return 1
        }
    }

    private struct Item {
        let file: PolishModelFile
        let destination: URL
        let partial: URL
        var inPlace: Bool
    }

    private static func fetch(_ model: PolishModel, source: PolishModelSource, _ c: UpdaterConfiguration,
                              _ writer: ModelStatusWriter) throws -> Int32 {
        let folder = model.directory(in: c.modelsDirectory)
        try Files.makePrivateDirectory(folder)

        // What is on disk already. Anything in a file's place that is not the
        // file at its full size (a stray copy, a link, a folder) is removed.
        var items: [Item] = []
        var remaining: Int64 = 0
        for file in model.files {
            guard UpdaterNames.isSafeFileName(file.name), UpdaterNames.isSHA256(file.sha256), file.size > 0 else {
                throw UpdaterError("The catalog entry for \(file.name) is not valid.")
            }
            let destination = folder.appendingPathComponent(file.name)
            let partial = folder.appendingPathComponent(file.name + ".part")
            let inPlace = Files.size(of: destination) == file.size
            if !inPlace { Files.remove(destination) }
            if inPlace || Files.size(of: partial) == nil { Files.remove(partial) }
            remaining += PolishModelFetchPlan.remaining(expected: file.size, inPlace: inPlace, partSize: Files.size(of: partial))
            items.append(Item(file: file, destination: destination, partial: partial, inPlace: inPlace))
        }
        let present = model.totalBytes - remaining

        if remaining > 0, let available = c.availableCapacity(folder),
           case let .needed(needed) = PolishModelFetchPlan.space(available: available, remaining: remaining) {
            writer.finish {
                $0.state = .failed
                $0.reason = .notEnoughSpace
                $0.bytesNeeded = needed
                $0.bytesDone = present
            }
            say("Not enough free space: \(model.name) needs \(needed) bytes free (\(available) available).")
            return 1
        }

        if items.contains(where: { !$0.inPlace }) {
            writer.set(force: true) { $0.state = remaining > 0 ? .downloading : .verifying; $0.bytesDone = present }
        }
        let downloader = Downloader(policy: c.modelURLPolicy, userAgent: c.userAgent)
        var onDisk = present

        for item in items where !item.inPlace {
            let file = item.file
            let partSize = Files.size(of: item.partial) ?? 0
            let resume = PolishModelFetchPlan.resume(partSize: partSize, expected: file.size)
            if resume != .verifyOnly {
                let from: Int64
                if case let .resume(offset) = resume { from = offset } else { from = 0 }
                if resume == .restart { Files.remove(item.partial) }
                guard let url = PolishModelSources.url(base: c.modelBase, source: source, file: file.name) else {
                    throw UpdaterError("The source of \(file.name) is not valid.")
                }
                say(from > 0 ? "Resuming \(file.name) at \(from) of \(file.size) bytes."
                             : "Downloading \(file.name) (\(file.size) bytes).")
                // Bytes of the other files, plus this file's as it grows.
                let others = onDisk - (resume == .restart ? 0 : partSize)
                writer.set(force: true) { $0.state = .downloading; $0.bytesDone = others + from }
                try downloader.download(url, to: item.partial, size: file.size, resumeFrom: from,
                                        timeout: UpdaterLimits.modelFileTimeout) { bytes in
                    writer.set { $0.bytesDone = others + bytes }
                }
                onDisk = others + file.size
            }

            writer.set(force: true) { $0.state = .verifying; $0.bytesDone = onDisk }
            guard Files.size(of: item.partial) == file.size else {
                Files.remove(item.partial)
                throw UpdaterError("\(file.name) is not the catalogued size.", kind: .checksumMismatch)
            }
            let digest = try Files.sha256(of: item.partial) { _ in writer.set { _ in } }
            guard digest == file.sha256 else {
                Files.remove(item.partial)
                throw UpdaterError("\(file.name) does not match its SHA-256.", kind: .checksumMismatch)
            }
            guard rename(item.partial.path, item.destination.path) == 0 else {
                throw UpdaterError("Could not move \(file.name) into place: \(String(cString: strerror(errno))).")
            }
            say("Verified \(file.name).")
        }

        guard model.isInstalled(in: c.modelsDirectory) else {
            throw UpdaterError("\(model.name) is not complete after the download.")
        }
        writer.finish { $0.state = .ready; $0.bytesDone = model.totalBytes; $0.reason = nil }
        say("\(model.name) is ready.")
        return 0
    }

    /// Records a failure. Partial files stay for a later resume, except a
    /// file that turned out wrong, which `fetch` has already deleted.
    private static func fail(_ writer: ModelStatusWriter, model: PolishModel, _ error: UpdaterError) {
        writer.finish { status in
            status.state = .failed
            switch error.kind {
            case .server: status.reason = .server
            case .checksumMismatch: status.reason = .checksum
            case .noSpace:
                status.reason = .notEnoughSpace
                status.bytesNeeded = max(0, status.bytesTotal - status.bytesDone) + PolishModelFetchPlan.spaceReserve
            case .network, .general: status.reason = .network
            }
        }
        say("Couldn't download \(model.name): \(error.message)")
    }
}

/// Writes `Models/status.json` through a temporary file and a rename,
/// at most about twice a second unless told otherwise. Thread-safe: progress
/// arrives on the download's queue, cancellation on the signal queue. After
/// `finish` nothing more is written, so a late progress update can never
/// overwrite the final state.
final class ModelStatusWriter {
    static let interval: TimeInterval = 0.5

    private let file: URL
    private let lock = NSLock()
    private var status: PolishModelStatus
    private var lastWrite = Date.distantPast
    private var finished = false

    init(file: URL, status: PolishModelStatus) {
        self.file = file
        self.status = status
    }

    /// Applies `change`; writes if forced, if the state changed, or if the
    /// last write was more than `interval` ago.
    func set(force: Bool = false, _ change: (inout PolishModelStatus) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        let before = status.state
        change(&status)
        let now = Date()
        guard force || status.state != before || now.timeIntervalSince(lastWrite) >= Self.interval else { return }
        write(now)
    }

    /// The last write.
    func finish(_ change: (inout PolishModelStatus) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        change(&status)
        write(Date())
    }

    private func write(_ now: Date) {
        status.updatedAt = now
        lastWrite = now
        try? Files.writeAtomically(status.encoded(), to: file)
    }
}

/// SIGTERM (the app's Cancel) and SIGINT, handled on a dispatch queue rather
/// than in a signal handler, so writing the final status is safe. Until the
/// fetch holds its lock there is nothing to record and the helper just exits.
enum CancelSignal {
    private static let queue = DispatchQueue(label: "JotUpdater.cancel")
    private static var sources: [DispatchSourceSignal] = []
    private static var action: (() -> Void)?

    static func install() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler {
                action?()
                say("Cancelled.")
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
    }

    static func whenCancelled(_ run: @escaping () -> Void) {
        queue.sync { action = run }
    }
}
