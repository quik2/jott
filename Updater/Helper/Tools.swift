import CommonCrypto
import Darwin
import Foundation

/// Runs a system tool with an argument array: never a shell, never a
/// downloaded string as a command. The environment is reduced to a fixed PATH.
enum SystemTool {
    struct Result {
        let status: Int32
        let output: String
        let errorOutput: String
        var succeeded: Bool { status == 0 }
    }

    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 600) throws -> Result {
        precondition(path.hasPrefix("/usr/") || path.hasPrefix("/bin/") || path.hasPrefix("/sbin/"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        // Read both pipes while the tool runs, so a long listing cannot fill a
        // pipe and stall it.
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { outData = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > deadline {
                process.terminate()
                process.waitUntilExit()
                throw UpdaterError("\(URL(fileURLWithPath: path).lastPathComponent) did not finish in time.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        group.wait()
        return Result(status: process.terminationStatus,
                      output: String(decoding: outData, as: UTF8.self),
                      errorOutput: String(decoding: errData, as: UTF8.self))
    }
}

enum Files {
    static let manager = FileManager.default

    static func exists(_ url: URL) -> Bool { manager.fileExists(atPath: url.path) }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return manager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    /// A directory itself, not a symbolic link to one.
    static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func remove(_ url: URL) {
        if exists(url) || (try? manager.destinationOfSymbolicLink(atPath: url.path)) != nil {
            try? manager.removeItem(at: url)
        }
    }

    /// Creates a folder only the user can read (0700).
    static func makePrivateDirectory(_ url: URL) throws {
        try manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
    }

    /// Writes through a temporary file and a rename, so a reader never sees half a file.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic])
    }

    /// Lowercase hexadecimal SHA-256 of a file, read in 1 MiB pieces (never
    /// the whole file in memory). `progress` gets the bytes hashed so far.
    static func sha256(of url: URL, progress: ((Int64) -> Void)? = nil) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var context = CC_SHA256_CTX()
        CC_SHA256_Init(&context)
        var hashed: Int64 = 0
        // A pool per piece, so a model file of several GB never piles up in memory.
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            chunk.withUnsafeBytes { buffer in
                _ = CC_SHA256_Update(&context, buffer.baseAddress, CC_LONG(buffer.count))
            }
            hashed += Int64(chunk.count)
            progress?(hashed)
            return true
        }) {}
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256_Final(&digest, &context)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func size(of url: URL) -> Int64? {
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber else { return nil }
        return size.int64Value
    }

    /// Copies a file as an APFS clone when the volume allows it (instant, no
    /// extra space), otherwise as a plain copy.
    static func cloneOrCopy(_ source: URL, to destination: URL) throws {
        guard copyfile(source.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_ALL)) == 0 else {
            throw UpdaterError("Could not copy \(source.lastPathComponent): \(String(cString: strerror(errno))).")
        }
    }

    static func deviceID(_ url: URL) -> dev_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_dev : nil
    }

    /// Removes `com.apple.quarantine` from a folder and everything in it.
    /// Only ever called on an app the helper itself downloaded and unpacked.
    static func removeQuarantine(_ root: URL) {
        removexattr(root.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        guard let walker = manager.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else { return }
        for case let url as URL in walker {
            removexattr(url.path, "com.apple.quarantine", XATTR_NOFOLLOW)
        }
    }

    static func readPlist(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), data.count <= 1 << 20 else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}

/// Running processes, through libproc (part of libSystem).
enum Processes {
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// A process that has exited but not yet been reaped (a zombie) has no
    /// executable path, so it counts as exited.
    static func isRunning(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        return executablePath(of: pid) != nil
    }

    /// Processes whose executable lies inside `bundle`.
    static func running(inside bundle: URL) -> [pid_t] {
        let prefix = bundle.resolvingSymlinksInPath().path + "/"
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return [] }
        return pids.prefix(Int(filled)).filter { pid in
            pid > 0 && pid != getpid() && (executablePath(of: pid)?.hasPrefix(prefix) ?? false)
        }
    }

    /// Waits until `pid` has exited; false if it is still running at the deadline.
    static func waitForExit(_ pid: pid_t, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while isRunning(pid) {
            if Date() > deadline { return false }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    /// Asks the processes to quit, then forces them after five seconds.
    static func stop(_ pids: [pid_t]) {
        for pid in pids { kill(pid, SIGTERM) }
        let deadline = Date().addingTimeInterval(5)
        while pids.contains(where: isRunning), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        for pid in pids where isRunning(pid) { kill(pid, SIGKILL) }
    }
}
