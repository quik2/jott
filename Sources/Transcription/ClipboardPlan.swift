import Foundation

/// The clipboard across a burst of deliveries, as one value: what must be on
/// the clipboard when the burst is over. Pure (generic over the snapshot type
/// so it is unit-tested without a pasteboard); AppState does the reading and
/// writing.
///
/// - It starts as the user's own clipboard, snapshotted before Jott's first write.
/// - If the user copies something during the burst (the clipboard changed
///   since Jott's last write, and it is not Jott's text), that becomes the value
///   (a fresh snapshot): the user's latest copy is what they get back.
/// - An item that could only go to the clipboard makes the value its text
///   (later ones are appended with a space), so "Press ⌘V" pastes what the
///   notice refers to; items that can paste still paste, then the value is
///   put back.
/// - Jott's own pasted texts are never the value.
struct ClipboardPlan<Snapshot> {
    enum Value {
        case snapshot(Snapshot)
        case text(String)
    }

    private(set) var value: Value
    /// The clipboard's change count right after Jott's last write (or when the
    /// burst began), and what Jott wrote.
    private(set) var lastChangeCount: Int
    private(set) var lastWritten: String?

    init(snapshot: Snapshot, changeCount: Int) {
        value = .snapshot(snapshot)
        lastChangeCount = changeCount
    }

    /// Call before Jott writes or restores. True when the user copied
    /// something since Jott's last write (it then became the value).
    @discardableResult
    mutating func noteUserCopy(changeCount: Int, currentText: String?, snapshot: () -> Snapshot) -> Bool {
        guard changeCount != lastChangeCount else { return false }
        // Something bumped the count but the clipboard still holds Jott's text
        // (browsers, Universal Clipboard): not the user's copy.
        if let lastWritten, currentText == lastWritten {
            lastChangeCount = changeCount
            return false
        }
        value = .snapshot(snapshot())
        lastChangeCount = changeCount
        return true
    }

    /// Jott wrote `text`; the clipboard's change count is now `changeCount`.
    mutating func didWrite(_ text: String, changeCount: Int) {
        lastWritten = text
        lastChangeCount = changeCount
    }

    /// An item could only go to the clipboard: the value becomes its text,
    /// joined to earlier ones of this burst. Returns the text to write now.
    mutating func addClipboardOnly(_ text: String) -> String {
        if case .text(let earlier) = value {
            value = .text(earlier + " " + text)
        } else {
            value = .text(text)
        }
        if case .text(let joined) = value { return joined }
        return text
    }

    /// After a pasted item: the value must go back at once (a clipboard-only
    /// text the user may be about to paste), not only at the burst's end.
    var restoresAfterEachPaste: Bool {
        if case .text = value { return true }
        return false
    }
}
