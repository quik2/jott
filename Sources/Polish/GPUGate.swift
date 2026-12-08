import Foundation

/// Whisper and the Polish model take turns on the GPU. Each holds the gate
/// for one piece of work (a Whisper decode; Polish's instructions in small
/// pieces, or one rewrite), so neither slows the other down by running at the
/// same time, and a dictation's Whisper never waits for more than one piece.
/// Pure Foundation; the test runner compiles this file.
final class GPUGate: @unchecked Sendable {
    static let shared = GPUGate()

    private let lock = NSLock()
    private let counters = NSLock()
    private var waitedMs: [String: Double] = [:]

    /// Runs `work` while holding the gate. `who` names the caller for
    /// `takeWaited`, which reports how long it waited for the other.
    func run<T>(_ who: String, _ work: () throws -> T) rethrows -> T {
        let started = DispatchTime.now()
        lock.lock()
        let waited = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        counters.lock()
        waitedMs[who, default: 0] += waited
        counters.unlock()
        defer { lock.unlock() }
        return try work()
    }

    /// Milliseconds `who` spent waiting since the last call, then resets it.
    func takeWaited(_ who: String) -> Double {
        counters.lock()
        defer { counters.unlock() }
        let value = waitedMs[who] ?? 0
        waitedMs[who] = 0
        return value
    }
}
