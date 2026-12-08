import Foundation

/// Delivers dictation results one at a time, strictly in the order the
/// dictations stopped. A dictation takes its place in line when recording
/// stops (`expect`); its result is filed when transcription ends (`resolve`),
/// whatever it is: text to paste, a notice, or nothing. A result waits until
/// every earlier dictation has been delivered, has come back with nothing,
/// has failed, or was cancelled (`cancel`). Only one item is delivered at a
/// time: `next()` hands out nothing until `finished(_:)`.
///
/// Pure, so the ordering is unit-tested; AppState drives it and does the
/// pasting (see `AppState.pumpDelivery`).
struct DictationDeliveryQueue<Item> {
    private enum Slot {
        case pending
        case ready(Item)
    }

    private var line: [(id: UInt64, slot: Slot)] = []
    /// The item handed out by `next()` and not yet `finished`.
    private(set) var delivering: UInt64?

    /// The first in line has its result and could go now (or after the
    /// item being delivered).
    var hasReadyItem: Bool {
        guard let first = line.first, case .ready = first.slot else { return false }
        return true
    }

    /// Something is still in line (transcribing or waiting its turn).
    var hasWaitingItems: Bool { !line.isEmpty }

    /// Nothing waiting, nothing being delivered.
    var isIdle: Bool { line.isEmpty && delivering == nil }

    /// Dictations whose result has not arrived yet.
    var pendingIDs: [UInt64] {
        line.compactMap { if case .pending = $0.slot { return $0.id } else { return nil } }
    }

    /// A dictation stopped: it takes the next place in line.
    mutating func expect(_ id: UInt64) {
        guard !line.contains(where: { $0.id == id }), delivering != id else { return }
        line.append((id, .pending))
    }

    /// A dictation's result arrived. Unknown or cancelled ids are ignored.
    mutating func resolve(_ id: UInt64, _ item: Item) {
        guard let index = line.firstIndex(where: { $0.id == id }) else { return }
        line[index].slot = .ready(item)
    }

    /// Takes a dictation out of line without delivering it (cancelled).
    mutating func cancel(_ id: UInt64) {
        line.removeAll { $0.id == id }
    }

    /// The next item to deliver: the first in line, once it is ready and
    /// nothing else is being delivered.
    mutating func next() -> (id: UInt64, item: Item)? {
        guard delivering == nil, let first = line.first, case .ready(let item) = first.slot else { return nil }
        line.removeFirst()
        delivering = first.id
        return (first.id, item)
    }

    /// The item from `next()` is fully delivered (its paste has settled).
    /// Returns true when nothing else is in line: a burst of deliveries is over.
    @discardableResult
    mutating func finished(_ id: UInt64) -> Bool {
        if delivering == id { delivering = nil }
        return isIdle
    }
}
