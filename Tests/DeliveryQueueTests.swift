import Foundation

/// The delivery queue: results go out one at a time, in the order the
/// dictations stopped, whatever order they finish transcribing in.
enum DeliveryQueueTests {
    static func run() {
        deliversInStopOrder()
        laterResultWaitsForEarlier()
        oneAtATime()
        cancelledAndEmptyOnesUnblockTheLine()
        cancelWhileDelivering()
        expectAfterCancel()
        resolvingTwice()
    }

    private static func deliversInStopOrder() {
        var q = DictationDeliveryQueue<String>()
        q.expect(1); q.expect(2)
        q.resolve(1, "one"); q.resolve(2, "two")
        TestSupport.expectEqual(q.next()?.item, "one")
        TestSupport.expect(!q.finished(1), "two is still in line")
        TestSupport.expectEqual(q.next()?.item, "two")
        TestSupport.expect(q.finished(2), "the burst is over")
        TestSupport.expect(q.isIdle, "idle")
    }

    private static func laterResultWaitsForEarlier() {
        var q = DictationDeliveryQueue<String>()
        q.expect(1); q.expect(2)
        q.resolve(2, "two")   // the later, shorter one finishes first
        TestSupport.expect(q.next() == nil, "two waits for one")
        q.resolve(1, "one")
        TestSupport.expectEqual(q.next()?.item, "one")
        q.finished(1)
        TestSupport.expectEqual(q.next()?.item, "two")
    }

    private static func oneAtATime() {
        var q = DictationDeliveryQueue<String>()
        q.expect(1); q.expect(2)
        q.resolve(1, "one"); q.resolve(2, "two")
        TestSupport.expectEqual(q.next()?.id, 1)
        TestSupport.expect(q.next() == nil, "nothing else while one is being pasted")
        q.expect(3)
        TestSupport.expect(!q.finished(1), "two and three are in line")
        TestSupport.expectEqual(q.next()?.id, 2)
        TestSupport.expectEqual(q.pendingIDs, [3])
        // finished with a wrong id changes nothing.
        TestSupport.expect(!q.finished(99), "still delivering two")
        TestSupport.expect(q.next() == nil, "two is still being delivered")
    }

    private static func cancelledAndEmptyOnesUnblockTheLine() {
        var q = DictationDeliveryQueue<String?>()
        q.expect(1); q.expect(2); q.expect(3)
        q.resolve(3, "three")
        q.cancel(1)                      // Esc took the first
        q.resolve(2, nil)                // the second came back empty: delivered as nothing
        q.resolve(1, "late")             // the cancelled one's late result is ignored
        let first = q.next()
        TestSupport.expect(first?.id == 2 && first?.item == nil, "the empty one goes through in its place")
        q.finished(2)
        TestSupport.expectEqual(q.next()?.item, "three")
        TestSupport.expect(q.finished(3), "done")
    }

    private static func cancelWhileDelivering() {
        // Esc while an item is being pasted: it is no longer in line, so the
        // cancel changes nothing; the line moves on once it is finished.
        var q = DictationDeliveryQueue<String>()
        q.expect(1); q.expect(2)
        q.resolve(1, "one"); q.resolve(2, "two")
        TestSupport.expectEqual(q.next()?.id, 1)
        q.cancel(1)
        TestSupport.expect(q.next() == nil, "still delivering one")
        q.finished(1)
        TestSupport.expectEqual(q.next()?.item, "two")
    }

    private static func expectAfterCancel() {
        // AppState never reuses an id; if it did, the id would go to the back.
        var q = DictationDeliveryQueue<String>()
        q.expect(1); q.expect(2)
        q.cancel(1)
        q.expect(1)
        TestSupport.expectEqual(q.pendingIDs, [2, 1])
    }

    private static func resolvingTwice() {
        var q = DictationDeliveryQueue<String>()
        q.expect(1)
        q.resolve(1, "first")
        q.resolve(1, "second")        // still in line: the later result wins
        TestSupport.expectEqual(q.next()?.item, "second")
        q.resolve(1, "third")         // already handed out: ignored
        TestSupport.expect(q.finished(1), "done")
        TestSupport.expect(q.next() == nil, "nothing more")
    }
}
