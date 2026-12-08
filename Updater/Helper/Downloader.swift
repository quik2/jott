import Foundation

/// HTTPS GET with a host allowlist on every redirect, a size limit enforced
/// while the bytes arrive, and timeouts. Each request uses a fresh ephemeral
/// session: no cookies, no cache, no credentials. The only headers the helper
/// chooses are `User-Agent: <App>-Updater/<version>`, `Accept-Language: en`
/// (pinned so the user's language is not sent) and, to resume a model file,
/// `Range`.
final class Downloader {
    private let policy: UpdaterURLPolicy
    private let userAgent: String

    init(policy: UpdaterURLPolicy, userAgent: String) {
        self.policy = policy
        self.userAgent = userAgent
    }

    /// Fetches `url` into memory (`destination` nil) or into a new file.
    /// Throws if the size would pass `limit`, a redirect leaves the allowed
    /// hosts, the server answers anything but 200, or `timeout` passes.
    @discardableResult
    func get(_ url: URL, limit: Int64, timeout: TimeInterval, to destination: URL? = nil) throws -> Data {
        guard policy.permits(url) else { throw UpdaterError("Refusing to contact \(url.host ?? "an unknown host").") }
        let transfer = Transfer(policy: policy, limit: limit)
        if let destination {
            Files.remove(destination)
            transfer.handle = try Self.openForWriting(destination)
        }
        run(transfer, request: request(for: url, rangeFrom: 0), timeout: timeout)
        if let failure = transfer.failure {
            if let destination { Files.remove(destination) }
            throw failure
        }
        return transfer.data
    }

    /// Downloads a file of exactly `size` bytes into `partial`, appending to
    /// the `resumeFrom` bytes already there with `Range: bytes=<resumeFrom>-`.
    /// The server must answer 206 with exactly that range; a 200 means it
    /// ignored the range, so the file restarts from zero. Never accepts more
    /// than `size` bytes. `progress` gets the bytes in the file as they grow.
    /// On failure the partial file is left for a later resume.
    func download(_ url: URL, to partial: URL, size: Int64, resumeFrom: Int64, timeout: TimeInterval,
                  progress: @escaping (Int64) -> Void) throws {
        guard policy.permits(url) else { throw UpdaterError("Refusing to contact \(url.host ?? "an unknown host").", kind: .server) }
        let transfer = Transfer(policy: policy, limit: size)
        if resumeFrom > 0 {
            guard Files.size(of: partial) == resumeFrom, let handle = FileHandle(forWritingAtPath: partial.path) else {
                throw UpdaterError("Could not reopen \(partial.lastPathComponent).")
            }
            try handle.seekToEnd()
            transfer.handle = handle
            transfer.offset = resumeFrom
            transfer.rangeFrom = resumeFrom
        } else {
            Files.remove(partial)
            transfer.handle = try Self.openForWriting(partial)
        }
        transfer.progress = progress
        run(transfer, request: request(for: url, rangeFrom: resumeFrom), timeout: timeout)
        if let failure = transfer.failure { throw failure }
        guard transfer.offset + transfer.received == size else {
            throw UpdaterError("The download of \(partial.lastPathComponent) ended early.", kind: .network)
        }
    }

    private static func openForWriting(_ file: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let handle = FileHandle(forWritingAtPath: file.path) else {
            throw UpdaterError("Could not create \(file.lastPathComponent).")
        }
        return handle
    }

    private func run(_ transfer: Transfer, request: URLRequest, timeout: TimeInterval) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = UpdaterLimits.idleTimeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 1
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        configuration.httpAdditionalHeaders = [:]

        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: queue)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: request).resume()
        transfer.done.wait()
        try? transfer.handle?.close()
    }

    private func request(for url: URL, rangeFrom: Int64) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        if url.host == "api.github.com" {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        }
        if rangeFrom > 0 {
            request.setValue("bytes=\(rangeFrom)-", forHTTPHeaderField: "Range")
        }
        return request
    }

    private final class Transfer: NSObject, URLSessionDataDelegate {
        let policy: UpdaterURLPolicy
        /// The most bytes the whole file (or response, for `get`) may have.
        let limit: Int64
        var handle: FileHandle?
        var data = Data()
        /// Bytes already in the file before this response's body.
        var offset: Int64 = 0
        /// The `Range` start asked for; 0 when no range was asked for.
        var rangeFrom: Int64 = 0
        var received: Int64 = 0
        var progress: ((Int64) -> Void)?
        var failure: UpdaterError?
        var redirects = 0
        let done = DispatchSemaphore(value: 0)

        init(policy: UpdaterURLPolicy, limit: Int64) {
            self.policy = policy
            self.limit = limit
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            redirects += 1
            guard let url = request.url, redirects <= UpdaterLimits.redirects, policy.permits(url) else {
                failure = UpdaterError("Refusing a redirect to \(request.url?.host ?? "an unknown host").", kind: .server)
                completionHandler(nil)
                task.cancel()
                return
            }
            // A new request with only the helper's own headers.
            var next = URLRequest(url: url)
            next.httpMethod = "GET"
            for field in ["User-Agent", "Accept-Language", "Accept", "Range"] {
                if let value = task.originalRequest?.value(forHTTPHeaderField: field) { next.setValue(value, forHTTPHeaderField: field) }
            }
            completionHandler(next)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard failure == nil else { completionHandler(.cancel); return }
            guard let http = response as? HTTPURLResponse, let url = http.url, policy.permits(url) else {
                fail("Unexpected response.", .server, completionHandler)
                return
            }
            switch (rangeFrom > 0, http.statusCode) {
            case (false, 200):
                break
            case (true, 206):
                guard PolishModelFetchPlan.contentRange(http.value(forHTTPHeaderField: "Content-Range"),
                                                        matchesStart: rangeFrom, total: limit) else {
                    fail("The server did not answer with the range asked for.", .server, completionHandler)
                    return
                }
            case (true, 200):
                // The server ignored the range and is sending the whole file:
                // start the file again from zero.
                do { try handle?.truncate(atOffset: 0) } catch {
                    fail("Could not restart the download: \(error.localizedDescription)", .general, completionHandler)
                    return
                }
                offset = 0
                progress?(0)
            default:
                fail("The server answered \(http.statusCode).", .server, completionHandler)
                return
            }
            if http.expectedContentLength > limit - offset {
                fail("The download is larger than allowed.", .server, completionHandler)
                return
            }
            completionHandler(.allow)
        }

        private func fail(_ message: String, _ kind: UpdaterError.Kind,
                          _ completionHandler: (URLSession.ResponseDisposition) -> Void) {
            failure = UpdaterError(message, kind: kind)
            completionHandler(.cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard failure == nil else { return }
            received += Int64(chunk.count)
            guard offset + received <= limit else {
                failure = UpdaterError("The download is larger than allowed.", kind: .server)
                dataTask.cancel()
                return
            }
            if let handle {
                do { try handle.write(contentsOf: chunk) } catch {
                    let code = (error as NSError).code
                    let full = code == NSFileWriteOutOfSpaceError || code == Int(ENOSPC) || code == Int(EDQUOT)
                    failure = UpdaterError("Could not save the download: \(error.localizedDescription)",
                                           kind: full ? .noSpace : .general)
                    dataTask.cancel()
                    return
                }
                progress?(offset + received)
            } else {
                data.append(chunk)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if failure == nil, let error {
                let nsError = error as NSError
                failure = nsError.code == NSURLErrorTimedOut
                    ? UpdaterError("The connection timed out.", kind: .network)
                    : UpdaterError("The download failed: \(nsError.localizedDescription)", kind: .network)
            }
            done.signal()
        }
    }
}
