import Foundation

/// The clipboard across a burst: one value, what must be there at the end.
enum ClipboardPlanTests {
    static func run() {
        plainBurstRestoresTheUsersClipboard()
        userCopyBetweenItems()
        mixedBursts()
        userCopyAfterTheLastItem()
        jotsOwnTextIsNeverTheValue()
        slowSecondItemStartsANewBurst()
    }

    /// A stand-in pasteboard: a change count and a string.
    private struct Board {
        var count = 10
        var text = "user's own"
        mutating func write(_ t: String) { count += 1; text = t }
    }

    private static func value(_ plan: ClipboardPlan<String>) -> String {
        switch plan.value {
        case .snapshot(let s): return "snapshot:" + s
        case .text(let t): return "text:" + t
        }
    }

    private static func plainBurstRestoresTheUsersClipboard() {
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        for item in ["one", "two"] {
            plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text }
            board.write(item); plan.didWrite(item, changeCount: board.count)
        }
        plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text }
        TestSupport.expectEqual(value(plan), "snapshot:user's own")
    }

    private static func userCopyBetweenItems() {
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        board.write("one"); plan.didWrite("one", changeCount: board.count)
        board.write("copied by the user")   // between the two pastes
        TestSupport.expect(plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text },
                           "a user copy is noticed")
        board.write("two"); plan.didWrite("two", changeCount: board.count)
        plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text }
        TestSupport.expectEqual(value(plan), "snapshot:copied by the user")
    }

    private static func mixedBursts() {
        // Clipboard-only first, then a paste: the paste happens, then the
        // clipboard-only text is put back.
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        let first = plan.addClipboardOnly("one")
        TestSupport.expectEqual(first, "one")
        board.write(first); plan.didWrite(first, changeCount: board.count)
        TestSupport.expect(plan.restoresAfterEachPaste, "the text the notice refers to comes back after a paste")
        plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text }
        board.write("two"); plan.didWrite("two", changeCount: board.count)
        TestSupport.expectEqual(value(plan), "text:one")
        // Paste first, then clipboard-only: the value becomes that text.
        var board2 = Board()
        var plan2 = ClipboardPlan(snapshot: board2.text, changeCount: board2.count)
        board2.write("one"); plan2.didWrite("one", changeCount: board2.count)
        TestSupport.expect(!plan2.restoresAfterEachPaste, "a plain burst restores only at its end")
        TestSupport.expectEqual(plan2.addClipboardOnly("two"), "two")
        TestSupport.expectEqual(plan2.addClipboardOnly("three"), "two three")
        TestSupport.expectEqual(value(plan2), "text:two three")
    }

    private static func userCopyAfterTheLastItem() {
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        board.write("one"); plan.didWrite("one", changeCount: board.count)
        board.write("newer copy")
        // At the end: the user's newer copy is the value, so putting it back changes nothing.
        TestSupport.expect(plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text },
                           "noticed at the end")
        TestSupport.expectEqual(value(plan), "snapshot:newer copy")
    }

    private static func jotsOwnTextIsNeverTheValue() {
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        board.write("one"); plan.didWrite("one", changeCount: board.count)
        board.count += 3   // something bumped the count; the text is still Jott's
        TestSupport.expect(!plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text },
                           "Jott's own text is not a user copy")
        TestSupport.expectEqual(value(plan), "snapshot:user's own")
    }

    private static func slowSecondItemStartsANewBurst() {
        // Burst 1 ends (its value restored), the slow item later starts burst 2
        // from whatever is on the clipboard then.
        var board = Board()
        var plan = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        board.write("one"); plan.didWrite("one", changeCount: board.count)
        plan.noteUserCopy(changeCount: board.count, currentText: board.text) { board.text }
        if case .snapshot(let s) = plan.value { board.write(s) }   // restored
        TestSupport.expectEqual(board.text, "user's own")
        let plan2 = ClipboardPlan(snapshot: board.text, changeCount: board.count)
        TestSupport.expectEqual(value(plan2), "snapshot:user's own")
    }
}
