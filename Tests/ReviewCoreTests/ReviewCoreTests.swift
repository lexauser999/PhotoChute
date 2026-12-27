import XCTest
@testable import ReviewCore

final class ReviewStateTests: XCTestCase {
    private var store: ReviewStore!

    override func setUp() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ReviewStore(url: folder.appendingPathComponent("review.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    func testQueueAndPutBack() {
        var state = ReviewState()
        state.setQueued(true, "a")
        state.setQueued(true, "b")
        state.setQueued(true, "a")
        XCTAssertEqual(state.chute, ["a", "b"])
        XCTAssertTrue(state.isQueued("a"))
        state.setQueued(false, "a")
        state.setQueued(false, "unknown")
        XCTAssertEqual(state.chute, ["b"])
        XCTAssertFalse(state.isQueued("a"))
    }

    func testMarkDeletedRemovesOnlyThosePhotos() {
        var state = ReviewState()
        state.setQueued(true, "a")
        state.setQueued(true, "b")
        state.markDeleted(["a"], sizes: ["a": 500])
        XCTAssertEqual(state.deletedCount, 1)
        XCTAssertEqual(state.deletedBytes, 500)
        XCTAssertEqual(state.chute, ["b"])
        XCTAssertFalse(state.isQueued("a"))
    }

    func testSaveAndReload() throws {
        var state = ReviewState()
        state.setQueued(true, "a")
        try store.save(state)
        let loaded = store.load()
        XCTAssertEqual(loaded.state, state)
        XCTAssertTrue(loaded.state.isQueued("a"))
        XCTAssertFalse(loaded.recovered)
    }

    func testKeptItemsSurvive() throws {
        var state = ReviewState()
        state.setReviewed(true, ["a/L0/001", "b/L0/001", "c/L0/001"])
        state.setReviewed(false, ["b/L0/001"])
        XCTAssertTrue(state.isDone("a/L0/001"))
        XCTAssertFalse(state.isDone("b/L0/001"))
        try store.save(state)
        XCTAssertEqual(store.load().state, state)
        // The short file can be saved alone. The list keeps what it had.
        state.setQueued(true, "b/L0/001")
        try store.save(state, withReviewed: false)
        XCTAssertEqual(store.load().state, state)
        XCTAssertTrue(state.isDone("b/L0/001"))
        store.erase()
        XCTAssertEqual(store.load().state, ReviewState())
    }

    /// Version 1.5 kept a date for each month.
    func testDatesFromVersion15BecomeItems() throws {
        let june = Month(year: 2025, month: 6)
        try store.save(ReviewState())
        try Data(#"{"chute":["x"],"places":{"2025-6":100,"2020-1":5},"deletedCount":2,"deletedBytes":9}"#.utf8).write(to: store.url)
        var state = store.load().state
        func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
        state.adopt(june, [("a", at(50)), ("b", at(100)), ("c", at(101)), ("d", nil)])
        XCTAssertEqual(state.reviewed, ["a", "b"])
        XCTAssertEqual(Array(state.places.keys), ["2020-1"], "A month that isn't there now keeps its date")
        state.adopt(june, [("c", at(101))])
        XCTAssertEqual(state.reviewed, ["a", "b"], "Only once")
        XCTAssertEqual(state.chute, ["x"])
        XCTAssertEqual(state.deletedCount, 2)
    }

    func testSpaceSavedBySmallerCopies() throws {
        var state = ReviewState()
        state.setQueued(true, "movie")
        state.setQueued(true, "photo")
        state.addSmaller("movie", before: 1000, after: 300)
        state.addSmaller("kept", before: 500, after: 100)
        XCTAssertEqual(state.waiting.count, 1, "Only what is in the trash is about to be freed")
        XCTAssertEqual(state.waiting.bytes, 700)
        XCTAssertEqual(state.savedBytes, 0)
        state.markDeleted(["movie", "photo"], sizes: ["movie": 1000, "photo": 40])
        XCTAssertEqual(state.savedBytes, 700)
        XCTAssertEqual(state.shrunkCount, 1)
        XCTAssertEqual(state.deletedCount, 1, "The original must not count twice")
        XCTAssertEqual(state.deletedBytes, 40)
        XCTAssertEqual(state.waiting.count, 0)
        // Deleted in the Photos app instead.
        state.forget(["kept"])
        XCTAssertEqual(state.savedBytes, 1100)
        XCTAssertEqual(state.deletedCount, 1)
        try store.save(state)
        XCTAssertEqual(store.load().state, state)
    }

    /// Which videos were made smaller is remembered for as long as they exist, also after the original is gone.
    func testCopiesAreRemembered() throws {
        var state = ReviewState()
        state.addSmaller("movie", before: 1000, after: 300, copy: "small")
        state.addSmaller("old", before: 10, after: 3)
        state.setCopy("found", of: "old")
        XCTAssertEqual(state.made["small"], .init(before: 1000, after: 300))
        XCTAssertEqual(state.made["found"], .init(before: 10, after: 3))
        state.markDeleted(["movie"])
        XCTAssertNotNil(state.made["small"])
        state.forget(["small"])
        XCTAssertNil(state.made["small"])
        // Version 1.7 only wrote down pairs.
        try store.save(ReviewState())
        try Data(#"{"chute":[],"smaller":{"a":{"before":9,"after":4,"copy":"b"},"c":{"before":9,"after":4,"copy":"d","isCopyGone":true}}}"#.utf8)
            .write(to: store.url)
        XCTAssertEqual(store.load().state.made, ["b": .init(before: 9, after: 4)])
    }

    /// Undoing a compression by putting the original back and deleting the copy, in any order.
    func testAnOriginalWithoutItsCopyIsTheLastVersion() {
        var state = ReviewState()
        state.setQueued(true, ["movie", "old", "photo"])
        state.addSmaller("movie", before: 1000, after: 300, copy: "small")
        state.addSmaller("old", before: 10, after: 3)
        var library: Set = ["movie", "old", "photo", "small", "found"]
        func last() -> [String] { state.lastVersions(among: state.chute, exists: library.contains) }
        XCTAssertEqual(last(), ["old"], "Nobody knows where that copy is")
        state.setCopy("found", of: "old")
        XCTAssertEqual(last(), [])
        // The copy is about to go as well.
        state.setQueued(true, "small")
        XCTAssertEqual(last(), ["movie"])
        state.setQueued(false, "small")
        // The copy is gone. The original counts as an ordinary item from then on.
        library.remove("small")
        XCTAssertEqual(last(), ["movie"])
        state.forget(["small"])
        XCTAssertFalse(state.hasSmallerCopy("movie"))
        XCTAssertEqual(last(), ["movie"])
        XCTAssertEqual(state.waiting.count, 1)
        XCTAssertEqual(state.savedBytes, 0)
        state.markDeleted(["movie"], sizes: ["movie": 1000])
        XCTAssertEqual(state.deletedBytes, 1000)
        XCTAssertEqual(state.shrunkCount, 0)
        // Both together: nothing was saved, everything was deleted.
        state.markDeleted(["old", "found"], sizes: ["old": 10, "found": 3])
        XCTAssertEqual(state.deletedBytes, 1013)
        XCTAssertEqual(state.savedBytes, 0)
    }

    func testTidyingUpAfterAnotherApp() {
        var state = ReviewState()
        state.setQueued(true, ["gone", "here"])
        state.setReviewed(true, ["kept", "lost", "frame"])
        state.setPicked(["frame"], in: "burst")
        state.addSmaller("gone", before: 100, after: 40, copy: "kept")
        state.setNotSimilar(["kept", "lost", "here"])
        state.setNotSimilar(["kept", "lost"])
        let library: Set = ["here", "kept"]
        XCTAssertTrue(state.tidy(exists: library.contains))
        XCTAssertEqual(state.chute, ["here"])
        XCTAssertEqual(state.reviewed, ["kept", "frame"], "Hidden frames of a burst aren't listed, but exist")
        XCTAssertEqual(state.savedBytes, 60)
        XCTAssertEqual(state.notSimilar, [["kept", "lost", "here"]])
        XCTAssertFalse(state.tidy(exists: library.contains), "Nothing left to do")
        // A library that is still being restored looks almost empty.
        state.setReviewed(true, (0..<500).map { "k\($0)" })
        let before = state
        XCTAssertFalse(state.tidy(exists: library.contains))
        XCTAssertEqual(state, before)
    }

    func testForgettingWhatWasDeletedElsewhere() {
        var state = ReviewState()
        state.setQueued(true, "a")
        state.setReviewed(true, ["b"])
        state.forget(["a", "b", "unknown"])
        XCTAssertEqual(state, ReviewState())
    }

    func testNotSimilar() {
        var state = ReviewState()
        state.setNotSimilar(["a", "b", "c"])
        XCTAssertTrue(state.isNotSimilar(["a", "c"]), "What is left of the group stays apart")
        XCTAssertFalse(state.isNotSimilar(["a", "d"]))
        state.takeBackNotSimilar(["a", "b", "c"])
        XCTAssertFalse(state.isNotSimilar(["a", "c"]))
    }

    func testMissingFileStartsEmpty() {
        let loaded = store.load()
        XCTAssertEqual(loaded.state, ReviewState())
        XCTAssertFalse(loaded.recovered)
    }

    func testUnreadableFileIsMovedAside() throws {
        try store.save(ReviewState())
        try Data("not json".utf8).write(to: store.url)
        let loaded = store.load()
        XCTAssertEqual(loaded.state, ReviewState())
        XCTAssertTrue(loaded.recovered)
        let files = try FileManager.default.contentsOfDirectory(
            at: store.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains("unreadable") }
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: files[0]), Data("not json".utf8))
    }

    /// The exact shapes written by versions 0.1, 0.2 and 1.0. The chute must survive an update.
    func testFilesFromEarlierVersionsStillLoad() throws {
        for (json, deleted) in [
            (#"{"kept":["a"],"chute":["b"],"history":["a","b"]}"#, 0),
            (#"{"kept":["a"],"chute":["b"],"history":["a","b"],"deletedCount":7}"#, 7),
            (#"{"kept":["a"],"chute":["b"],"history":["a","b"],"deletedCount":7,"deletedBytes":900}"#, 7),
        ] {
            try store.save(ReviewState())
            try Data(json.utf8).write(to: store.url)
            let loaded = store.load()
            XCTAssertFalse(loaded.recovered)
            XCTAssertEqual(loaded.state.chute, ["b"])
            XCTAssertTrue(loaded.state.isQueued("b"))
            XCTAssertFalse(loaded.state.isQueued("a"))
            XCTAssertEqual(loaded.state.deletedCount, deleted)
        }
    }
}

final class DeckTests: XCTestCase {
    private var queued: Set<String> = []
    private func isQueued(_ id: String) -> Bool { queued.contains(id) }
    private func deck(_ ids: String..., from: String? = nil) -> Deck {
        Deck(scope: .all, ids: ids, from: from, isSkipped: isQueued)
    }

    func testForwardAndBack() {
        var deck = deck("a", "b")
        XCTAssertNil(deck.goBack(isQueued: isQueued))
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "a")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.upcoming(5, isSkipped: isQueued), [])
        XCTAssertEqual(deck.goBack(isQueued: isQueued), "b")
        XCTAssertEqual(deck.goBack(isQueued: isQueued), "a")
        XCTAssertNil(deck.goBack(isQueued: isQueued))
    }

    func testUndoTakesBackTheLastDecision() {
        var deck = deck("a", "b", "c", "d")
        XCTAssertNil(deck.undo())
        deck.advance(wasQueued: false, isSkipped: isQueued)
        queued = ["b"]
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "c")
        // Looking back changes nothing that undo would take back.
        deck.goBack(isQueued: isQueued)
        deck.goBack(isQueued: isQueued)
        XCTAssertEqual(deck.current, "a")
        XCTAssertEqual(deck.undo()?.place, "b")
        XCTAssertEqual(deck.current, "b")
        queued = []
        XCTAssertEqual(deck.undo()?.place, "a")
        XCTAssertEqual(deck.current, "a")
        XCTAssertFalse(deck.hasMoved)
        // Also after going somewhere else.
        deck.advance(wasQueued: true, isSkipped: isQueued)
        deck.jump(to: "d")
        XCTAssertEqual(deck.undo(), Deck.Action(id: "a", wasQueued: true))
        XCTAssertEqual(deck.current, "a")
    }

    func testResumePoint() {
        var done: Set<String> = []
        var deck = Deck(scope: .all, ids: ["a", "b", "c", "d"], isReversed: true, isSkipped: isQueued)
        XCTAssertEqual(deck.ids, ["d", "c", "b", "a"])
        XCTAssertNil(deck.resumePoint { done.contains($0) }, "Nothing is done yet")
        done = ["d", "c", "a"]
        XCTAssertEqual(deck.resumePoint { done.contains($0) }, 2, "In any order, and with gaps")
        deck.jump(to: "b")
        XCTAssertNil(deck.resumePoint { done.contains($0) }, "Already there")
        done.insert("b")
        XCTAssertNil(deck.resumePoint { done.contains($0) }, "Everything is done")
    }

    func testSkippingWhatWasKept() {
        let kept: Set<String> = ["a", "b", "d"]
        var deck = Deck(scope: .all, ids: ["a", "b", "c", "d", "e"], isSkipped: kept.contains)
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.upcoming(5, isSkipped: kept.contains), ["c", "e"])
        deck.advance(wasQueued: false, isSkipped: kept.contains)
        XCTAssertEqual(deck.current, "e")
        XCTAssertNil(Deck(scope: .all, ids: ["a", "b"], isSkipped: kept.contains).current)
    }

    /// Going on with what is left shows nothing that was decided before, in either direction.
    func testContinuingLeavesOutWhatWasDecided() {
        var done: Set = ["a", "c", "d"]
        func isDone(_ id: String) -> Bool { done.contains(id) || queued.contains(id) }
        var deck = deck("a", "b", "c", "d", "e", "f")
        deck.continueOpen(isDone: isDone)
        XCTAssertTrue(deck.isOnlyOpen)
        XCTAssertEqual(deck.ids, ["b", "e", "f"])
        XCTAssertEqual(deck.all.count, 6)
        XCTAssertEqual(deck.current, "b")
        XCTAssertNil(deck.previous(isQueued: isQueued))
        // What is decided from here on can be looked at again.
        done.insert("b")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "e")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "b")
        XCTAssertNil(deck.resumePoint(isDone: isDone))
        deck.reverse(isDone: isDone, isSkipped: isQueued)
        XCTAssertEqual(deck.ids, ["f", "e", "b"])
        XCTAssertEqual(deck.current, "f")
        // Picking one that was left out brings back its neighbours.
        XCTAssertTrue(deck.jump(to: "c"))
        XCTAssertEqual(deck.ids, ["f", "e", "d", "c", "b", "a"])
        XCTAssertEqual(deck.current, "c")
        deck.continueOpen(isDone: isDone)
        XCTAssertEqual(deck.ids, ["f", "e"])
        deck.showAll()
        XCTAssertEqual(deck.current, "f")
        XCTAssertEqual(deck.ids.count, 6)
        // With nothing left, it stays as it is.
        done = ["a", "b", "c", "d", "e", "f"]
        deck.continueOpen(isDone: isDone)
        XCTAssertEqual(deck.ids.count, 6)
    }

    /// A decision from before continuing can still be undone, and its item is open again.
    func testUndoAfterContinuing() {
        var done: Set<String> = []
        var deck = deck("a", "b", "c", "d")
        for id in ["a", "b"] {
            done.insert(id)
            deck.advance(wasQueued: false, isSkipped: isQueued)
        }
        deck.continueOpen { done.contains($0) }
        XCTAssertEqual(deck.ids, ["c", "d"])
        XCTAssertEqual(deck.undo()?.place, "b")
        done.remove("b")
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.ids, ["b", "c", "d"])
        XCTAssertNil(deck.previous(isQueued: isQueued))
        deck.keepOnly({ $0 != "c" && $0 != "a" }, isSkipped: isQueued)
        XCTAssertEqual(deck.ids, ["b", "d"])
        XCTAssertEqual(deck.all, ["b", "d"])
        deck.restart(isSkipped: isQueued)
        XCTAssertEqual(deck.current, "b")
    }

    func testUndoSkipsWhatWasDeleted() {
        var deck = deck("a", "b", "c")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.keepOnly({ $0 != "b" }, isSkipped: isQueued)
        XCTAssertEqual(deck.undo()?.place, "a")
        XCTAssertNil(deck.undo())
    }

    func testQueuedItemsAreSkipped() {
        queued = ["a", "c", "d"]
        var deck = deck("a", "b", "c", "d", "e")
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.upcoming(5, isSkipped: isQueued), ["b", "e"])
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "e")
        XCTAssertEqual(deck.goBack(isQueued: isQueued), "b", "Back is what was last seen, not a skipped item")
        XCTAssertNil(deck.previous(isQueued: isQueued), "What is in the trash can't be swiped back to")
    }

    func testAllQueuedStartsAtTheEnd() {
        queued = ["a", "b"]
        XCTAssertNil(deck("a", "b").current)
        XCTAssertEqual(deck("a", "b", from: "b").current, "b")
    }

    func testJumping() {
        queued = ["c"]
        var deck = deck("a", "b", "c", "d")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertTrue(deck.jump(to: "b"))
        XCTAssertEqual(deck.previous(isQueued: isQueued), "a")
        XCTAssertTrue(deck.hasMoved, "Going to the current item changes nothing")
        XCTAssertTrue(deck.jump(to: "c"), "A queued item can be opened on purpose")
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "b")
        XCTAssertFalse(deck.jump(to: "unknown"))
        XCTAssertTrue(deck.jump(to: "a"))
        XCTAssertNil(deck.previous(isQueued: isQueued))
    }

    func testTrashedItemsCannotBeSwipedBackTo() {
        var deck = deck("a", "b", "c", "d", "e")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        for id in ["b", "c"] {
            queued.insert(id)
            deck.advance(wasQueued: false, isQueued: true, isSkipped: isQueued)
        }
        XCTAssertEqual(deck.last, "c")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "a")
        XCTAssertEqual(deck.goBack(isQueued: isQueued), "a")
        // Forward again goes past them, and undo still returns to the one trashed last.
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "d")
        XCTAssertEqual(deck.undo()?.place, "a")
        XCTAssertTrue(deck.actions.last!.isTrashing)
        XCTAssertEqual(deck.undo()?.place, "c")
        XCTAssertEqual(deck.current, "c")
        queued.remove("c")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "a")
        // After a jump as well.
        deck.jump(to: "d")
        queued = ["a", "b", "c"]
        XCTAssertNil(deck.previous(isQueued: isQueued))
        XCTAssertNil(deck.goBack(isQueued: isQueued))
        XCTAssertEqual(deck.current, "d")
    }

    /// Skipping, looking back, undo and deciding elsewhere, in every mixture. Whatever happens,
    /// nothing in the trash is behind the current item, and undoing everything restores the start.
    func testAnyMixtureCanBeUndone() {
        var random = SeededGenerator(seed: 7)
        for round in 0..<300 {
            let ids = (0..<12).map { "i\($0)" }
            var state = ReviewState()
            state.setQueued(true, "i3")
            state.setReviewed(true, ["i5", "i6"])
            state.setPicked(["x"], in: "i7")
            let start = state
            let skipsKept = round % 2 == 0
            func skip(_ id: String) -> Bool { state.isQueued(id) || (skipsKept && state.isDone(id)) }
            func change(_ id: String, _ isQueued: Bool) -> Deck.Change {
                let change = Deck.Change(
                    id: id, wasQueued: state.isQueued(id), wasReviewed: state.reviewed.contains(id), isQueued: isQueued)
                state.setQueued(isQueued, id)
                state.setReviewed(!isQueued, [id])
                return change
            }
            var deck = Deck(scope: .all, ids: ids, isSkipped: skip)
            for _ in 0..<30 {
                switch Int.random(in: 0..<7, using: &random) {
                case 0, 1, 2:
                    guard let current = deck.current else { continue }
                    let action = Deck.Action(place: current, changes: [change(current, Bool.random(using: &random))])
                    deck.advance(action, isSkipped: skip)
                case 3: deck.goBack(isQueued: state.isQueued)
                case 4:
                    let some = ids.shuffled(using: &random).prefix(3)
                    let picks = [Deck.Pick(burst: "i7", was: state.pickedFrames["i7"])]
                    deck.note(Deck.Action(place: nil, changes: some.map { change($0, true) }, picks: picks))
                    state.setPicked(["y"], in: "i7")
                case 5: if let action = deck.undo() { state.restore(action) }
                default: deck.jump(to: ids.randomElement(using: &random)!)
                }
                if let previous = deck.previous(isQueued: state.isQueued) { XCTAssertFalse(state.isQueued(previous)) }
                XCTAssertFalse(deck.upcoming(4, isSkipped: skip).dropFirst().contains(where: skip))
            }
            while let action = deck.undo() { state.restore(action) }
            XCTAssertEqual(Set(state.chute), Set(start.chute))
            XCTAssertEqual(state.reviewed, start.reviewed)
            XCTAssertEqual(state.pickedFrames, start.pickedFrames)
        }
    }

    func testUndoingAGroup() {
        var state = ReviewState()
        state.setReviewed(true, ["b"])
        var deck = deck("a", "b", "c")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.note(Deck.Action(place: nil, changes: [
            Deck.Change(id: "b", wasQueued: false, wasReviewed: true, isQueued: true),
            Deck.Change(id: "x", wasQueued: false, isQueued: true),
        ]))
        state.setQueued(true, ["b", "x"])
        let place = deck.current
        let action = deck.undo()
        XCTAssertEqual(deck.current, place, "Something decided elsewhere doesn't move the deck")
        state.restore(action!)
        XCTAssertEqual(state.chute, [])
        XCTAssertEqual(state.reviewed, ["b"])
        // The same can be taken back from a message. Undo doesn't do it again then.
        deck.note(action!)
        XCTAssertNil(deck.take(["b"]))
        XCTAssertEqual(deck.take(["x", "b"]), action)
        XCTAssertEqual(deck.undo()?.place, "a")
    }

    func testReversingAndSkippingKeepWhatCanBeUndone() {
        var deck = deck("a", "b", "c", "d")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        var kept: Set = ["a", "b"]
        deck.reverse(isDone: kept.contains, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "d", "The other end, not back over what was just kept")
        XCTAssertTrue(deck.isReversed)
        XCTAssertEqual(deck.undo()?.place, "b")
        XCTAssertEqual(deck.current, "b")
        kept = ["b", "a"]
        deck.pass(isSkipped: kept.contains)
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.undo()?.place, "a")
        deck.pass(isSkipped: { _ in false })
        XCTAssertEqual(deck.current, "a")
        deck.restart(isSkipped: isQueued)
        XCTAssertEqual(deck.current, "d")
        deck.reverse(isDone: { _ in true }, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "a", "All done, so it starts again")
    }

    func testDeletedPhotosDisappear() {
        queued = ["d"]
        var deck = deck("a", "b", "c", "d", "e")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.keepOnly({ $0 != "b" }, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.previous(isQueued: isQueued), "a")
        deck.keepOnly({ $0 != "c" }, isSkipped: isQueued)
        XCTAssertEqual(deck.ids, ["a", "d", "e"])
        XCTAssertEqual(deck.current, "e")
    }
}

final class SwipeRuleTests: XCTestCase {
    /// If iOS reports most of a swipe at once, it still has to count.
    func testLateFirstReport() {
        let small = CGPoint(x: -8, y: 3)
        XCTAssertEqual(SwipeRule.start(of: small), small)
        let late = CGPoint(x: -160, y: 0)
        let start = SwipeRule.start(of: late)
        XCTAssertEqual(SwipeRule.decision(at: CGPoint(x: late.x - start.x, y: late.y - start.y)), .keep)
    }

    private func rule(_ x: CGFloat, _ y: CGFloat, speed: (CGFloat, CGFloat) = (0, 0)) -> Decision? {
        SwipeRule.decision(offset: CGPoint(x: x, y: y), velocity: CGPoint(x: speed.0, y: speed.1))
    }

    func testDistance() {
        XCTAssertEqual(rule(-120, 10), .keep)
        XCTAssertEqual(rule(10, -120), .chute)
        XCTAssertNil(rule(-60, 0))
        XCTAssertNil(rule(120, 0))
        XCTAssertNil(rule(0, 120))
    }

    func testFlicksAndDiagonals() {
        XCTAssertEqual(rule(-35, 5, speed: (-600, 40)), .keep)
        XCTAssertEqual(rule(-5, -35, speed: (-80, -700)), .chute)
        XCTAssertEqual(rule(-130, -90), .keep)
        XCTAssertEqual(rule(-90, -130), .chute)
        XCTAssertNil(rule(-5, 0, speed: (-900, 0)), "Too short to be meant")
        XCTAssertNil(rule(-15, 5, speed: (-900, 0)), "A twitch is not a flick")
        XCTAssertNil(rule(-120, -118), "Halfway between two directions means neither")
        XCTAssertNil(SwipeRule.lean(of: CGPoint(x: -20, y: -20)))
    }

    func testChangeOfMind() {
        XCTAssertNil(rule(-130, 0, speed: (180, 0)))
        XCTAssertEqual(rule(-130, 0, speed: (60, 0)), .keep, "A finger drifts a little when it lifts")
    }

    func testGoingBack() {
        XCTAssertTrue(SwipeRule.startsGoingBack(CGPoint(x: 10, y: 3)))
        XCTAssertFalse(SwipeRule.startsGoingBack(CGPoint(x: 5, y: -10)))
        XCTAssertTrue(SwipeRule.goesBack(travel: 60, velocity: 600, width: 390))
        XCTAssertFalse(SwipeRule.goesBack(travel: 60, velocity: 0, width: 390))
    }
}

final class LibraryTests: XCTestCase {
    func testMonthOrder() {
        let months = [Month(year: 2024, month: 2), .undated, Month(year: 2023, month: 12)]
        XCTAssertEqual(months.sorted(), [.undated, Month(year: 2023, month: 12), Month(year: 2024, month: 2)])
    }

    func testCategories() {
        var today = MediaInfo(id: "")
        today.month = Month(year: 2025, month: 6)
        today.day = 14
        var video = MediaInfo(id: "v", month: Month(year: 2024, month: 6), day: 14, kind: .video)
        video.isScreenCapture = true
        XCTAssertTrue(Category.videos.contains(video, today: today))
        XCTAssertTrue(Category.screenRecordings.contains(video, today: today))
        XCTAssertFalse(Category.screenshots.contains(video, today: today))
        XCTAssertTrue(Category.onThisDay.contains(video, today: today))
        XCTAssertFalse(Category.onThisDay.contains(today, today: today), "Today itself is not a memory")
    }

    func testFilters() {
        var video = MediaInfo(id: "v")
        video.kind = .video
        video.isScreenCapture = true
        var shot = MediaInfo(id: "s")
        shot.isScreenCapture = true
        var live = MediaInfo(id: "l")
        live.kind = .livePhoto
        let photo = MediaInfo(id: "p")
        func found(_ filter: MediaFilter) -> String {
            [video, shot, live, photo].filter { filter.contains($0, isDone: $0.id == "p") }.map(\.id).joined()
        }
        XCTAssertEqual(MediaFilter.allCases.map(found), ["vslp", "vsl", "v", "p", "l", "s"])
    }

    func testStats() {
        let june = Month(year: 2024, month: 6)
        func info(
            _ id: String, _ month: Month, day: Int = 1, at time: TimeInterval = 0, kind: MediaInfo.Kind = .photo
        ) -> MediaInfo {
            MediaInfo(id: id, date: Date(timeIntervalSince1970: time), month: month, day: day, kind: kind)
        }
        var long = info("a", Month(year: 2022, month: 1), at: 5, kind: .video)
        long.duration = 60
        var screenshot = info("e", june, at: 20)
        screenshot.isScreenCapture = true
        let infos = [
            long, info("b", june, day: 3, at: 10), info("c", june, day: 3, at: 11), screenshot, MediaInfo(id: "d"),
        ]
        let stats = LibraryStats(
            infos, sizes: ["a": 10, "b": 30, "c": 5], now: Date(timeIntervalSince1970: 400 * 86_400))
        XCTAssertEqual(stats.groups[.videos], .init(count: 1, bytes: 10))
        XCTAssertEqual(stats.groups[.photos], .init(count: 3, bytes: 35))
        XCTAssertEqual(stats.totalBytes, 45)
        XCTAssertEqual(stats.largest, ["b", "a", "c"])
        XCTAssertEqual(stats.years.map(\.year), [2022, 2023, 2024])
        XCTAssertEqual(stats.years.map(\.total.count), [1, 0, 3])
        XCTAssertEqual(stats.largestMonths.map(\.month), [june, Month(year: 2022, month: 1)])
        XCTAssertEqual(stats.targets[.oldScreenshots]?.count, 1)
        XCTAssertNil(stats.targets[.shortVideos])
        XCTAssertEqual(stats.busiestDay?.day, 3)
        XCTAssertEqual(stats.busiestDay?.count, 2)
        XCTAssertEqual(stats.longestVideo?.id, "a")
    }

    func testStatsOfAnEmptyLibrary() {
        let stats = LibraryStats([], sizes: [:])
        XCTAssertEqual(stats.totalBytes, 0)
        XCTAssertTrue(stats.years.isEmpty && stats.largestMonths.isEmpty)
        XCTAssertNil(stats.busiestDay)
    }

    func testVideoTargets() {
        func video(_ id: String, _ seconds: Double, isScreen: Bool = false) -> MediaInfo {
            var info = MediaInfo(id: id, kind: .video)
            info.duration = seconds
            info.isScreenCapture = isScreen
            return info
        }
        let stats = LibraryStats(
            [video("short", 1), video("big", 90), video("screen", 30, isScreen: true)],
            sizes: ["short": 5, "big": Target.largeVideo, "screen": 7])
        XCTAssertEqual(stats.targets[.shortVideos], .init(count: 1, bytes: 5))
        XCTAssertEqual(stats.targets[.largeVideos], .init(count: 1, bytes: Target.largeVideo))
        XCTAssertEqual(stats.targets[.category(.screenRecordings)], .init(count: 1, bytes: 7))
    }

    /// Catches anything that compares every item with every other. That would take minutes, not seconds.
    func testFiftyThousandItems() {
        var sizes: [String: Int64] = [:]
        let infos = (0..<50_000).map { index -> MediaInfo in
            let id = String(index)
            sizes[id] = Int64(index % 9_000) * 1_000
            return MediaInfo(
                id: id, date: Date(timeIntervalSince1970: Double(50_000 - index) * 2_000),
                month: Month(year: 2015 + index % 10, month: 1 + index % 12), day: 1 + index % 28,
                kind: index % 10 == 0 ? .video : .photo)
        }
        let start = Date()
        let stats = LibraryStats(infos, sizes: sizes)
        var deck = Deck(scope: .all, ids: infos.map(\.id), isSkipped: { _ in false })
        for _ in 0..<500 {
            deck.advance(wasQueued: false, isSkipped: { _ in false })
            _ = deck.upcoming(5, isSkipped: { _ in false })
        }
        var state = ReviewState()
        state.setReviewed(true, infos.map { "\($0.id)-0000-0000-0000-000000000000/L0/001" })
        var copy = ReviewState()
        copy.readReviewed(state.reviewedData)
        XCTAssertEqual(copy, state)
        let runs = Similar.runs(in: infos)
        XCTAssertTrue(runs.isEmpty)
        let seconds = Date().timeIntervalSince(start)
        print("50,000 items took \(seconds) s")
        XCTAssertEqual(stats.groups.values.reduce(0) { $0 + $1.count }, 50_000)
        XCTAssertLessThan(seconds, 10)
    }

    func testRecent() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func info(_ id: String, daysAgo: Double?) -> MediaInfo {
            var info = MediaInfo(id: id)
            info.date = daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
            return info
        }
        XCTAssertEqual(Recent.ids(in: [info("a", daysAgo: 0), info("b", daysAgo: 6.9), info("c", daysAgo: 7.1)], now: now), ["a", "b"])
        // Nothing new for a while: the last week that has something.
        XCTAssertEqual(Recent.ids(in: [info("a", daysAgo: 100), info("b", daysAgo: 104), info("c", daysAgo: 108)], now: now), ["a", "b"])
        // A wrong date in the future must not hide what is really recent.
        XCTAssertEqual(Recent.ids(in: [info("x", daysAgo: -900), info("a", daysAgo: 1), info("b", daysAgo: 9)], now: now), ["x", "a"])
        XCTAssertEqual(Recent.ids(in: [info("a", daysAgo: nil)], now: now), [])
    }
}

final class SimilarTests: XCTestCase {
    private func photo(_ id: String, _ time: Double, kind: MediaInfo.Kind = .photo, isScreen: Bool = false) -> MediaInfo {
        var info = MediaInfo(id: id, date: Date(timeIntervalSince1970: time), kind: kind)
        info.isScreenCapture = isScreen
        return info
    }

    func testRuns() {
        let runs = Similar.runs(in: [
            photo("g", 1000), photo("video", 999, kind: .video), photo("f", 950), photo("alone", 800),
            photo("screen2", 510, isScreen: true), photo("screen1", 505, isScreen: true),
            photo("c", 200), photo("b", 141), photo("a", 100), MediaInfo(id: "undated"),
        ])
        XCTAssertEqual(runs.map { $0.map(\.id) }, [["f", "g"], ["a", "b", "c"]])
        XCTAssertTrue(Similar.runs(in: []).isEmpty)
    }

    private func groups(_ photos: [(String, Double, Double)]) -> [[String]] {
        var grouper = Similar.Grouper<Double>(limit: 1) { abs($0 - $1) }
        for (id, look, time) in photos { grouper.add(id, look, at: Date(timeIntervalSince1970: time)) }
        return grouper.finish().sorted { $0[0] < $1[0] }
    }

    func testGroups() {
        // Two subjects photographed in turns.
        XCTAssertEqual(groups([("a", 0, 0), ("x", 9, 1), ("b", 0.4, 2), ("y", 9.3, 3), ("z", 50, 4)]), [["a", "b"], ["x", "y"]])
        // A slow pan: each one is close to the last, but the end has nothing to do with the start.
        XCTAssertEqual(groups([("a", 0, 0), ("b", 0.8, 1), ("c", 1.6, 2), ("d", 2.4, 3)]), [["a", "b"], ["c", "d"]])
        XCTAssertEqual(groups([("a", 0, 0), ("b", 0, 61)]), [], "Too far apart in time")
    }

    func testSharpness() {
        // The same stripes, once crisp and once soft.
        let side = 32
        let crisp = (0..<side * side).map { UInt8($0 % side / 4 % 2 == 0 ? 0 : 200) }
        let soft = (0..<side * side).map { UInt8(100 + 100 * sin(Double($0 % side) * .pi / 4)) }
        XCTAssertGreaterThan(Similar.sharpness(crisp, width: side, height: side), 2 * Similar.sharpness(soft, width: side, height: side))
        XCTAssertEqual(Similar.sharpness(Array(repeating: 90, count: side * side), width: side, height: side), 0)
        XCTAssertEqual(Similar.sharpness([1, 2], width: 2, height: 1), 0, "Too small to tell")
    }

    func testBestIsOnlyNamedWhenItIsClear() {
        func quality(_ sharpness: Double, faces: Double? = nil, beauty: Double? = nil) -> Similar.Quality {
            .init(sharpness: sharpness, faceCount: faces == nil ? 0 : 1, faces: faces, beauty: beauty)
        }
        XCTAssertEqual(Similar.best(of: [("a", quality(100)), ("b", quality(20))]), "a")
        XCTAssertNil(Similar.best(of: [("a", quality(100)), ("b", quality(92))]), "Too close to call")
        XCTAssertEqual(Similar.best(of: [("a", quality(100, faces: 0.2)), ("b", quality(90, faces: 0.7))]), "b", "Open eyes matter more")
        XCTAssertEqual(
            Similar.best(of: [("a", quality(100, faces: 0.2)), ("b", quality(40))]), "a", "Faces only count if all have one")
        XCTAssertNil(Similar.best(of: [("a", quality(0)), ("b", quality(0))]))
        XCTAssertNil(Similar.best(of: [("a", quality(5))]))
        // A crisp background doesn't make up for a blurred face.
        let blurred = Similar.Quality(sharpness: 100, faceSharpness: 10, faceCount: 1)
        let crisp = Similar.Quality(sharpness: 60, faceSharpness: 90, faceCount: 1)
        XCTAssertEqual(Similar.best(of: [("a", blurred), ("b", crisp)]), "b")
        XCTAssertEqual(Similar.best(of: [("a", blurred), ("b", quality(20))]), "a", "Only if most of them have one")
        // In the last one the friend moved, so no face was found. The crisp trees behind must not make it win.
        let missed = quality(500)
        XCTAssertEqual(Similar.best(of: [("a", blurred), ("b", crisp), ("c", missed)]), "b")
        XCTAssertNotEqual(Similar.best(of: [("a", crisp), ("b", crisp), ("c", crisp), ("d", missed)]), "d")
    }
}

final class ShrinkPlanTests: XCTestCase {
    private func levels(_ width: Int, _ height: Int, _ rate: Double, megabitsPerSecond: Double) -> [ShrinkPlan.Level] {
        ShrinkPlan.all(for: VideoFacts(
            width: width, height: height, framesPerSecond: rate, seconds: 60,
            bytes: Int64(megabitsPerSecond * 1_000_000 * 60 / 8), otherRate: 100_000)).map(\.level)
    }

    func testWhatIsOffered() {
        // Typical iPhone recordings.
        XCTAssertEqual(levels(3840, 2160, 60, megabitsPerSecond: 53), [.light, .balanced, .strong])
        XCTAssertEqual(levels(1920, 1080, 30, megabitsPerSecond: 8), [.light, .balanced, .strong])
        // Already 720p, so the two smaller ones would be the same.
        XCTAssertEqual(levels(1280, 720, 30, megabitsPerSecond: 7), [.light, .balanced])
        // From a messenger: nothing sensible left to save.
        XCTAssertEqual(levels(848, 480, 30, megabitsPerSecond: 1), [])
    }

    /// A video from iCloud can turn out different than expected once it is there.
    func testNeverStrongerThanAsked() {
        let facts = VideoFacts(
            width: 1920, height: 1080, framesPerSecond: 60, seconds: 60, bytes: Int64(11_200_000 * 60 / 8), otherRate: 200_000)
        XCTAssertFalse(ShrinkPlan.all(for: facts).contains { $0.level == .light }, "High quality isn't worth it here")
        XCTAssertNil(ShrinkPlan.plan(.light, for: facts))
        XCTAssertEqual(ShrinkPlan.plan(.strong, for: facts)?.level, .strong)
        // Already 720p, so the strongest one falls back to the middle one.
        let small = VideoFacts(width: 1280, height: 720, framesPerSecond: 30, seconds: 60, bytes: 52_500_000)
        XCTAssertEqual(ShrinkPlan.plan(.strong, for: small)?.level, .balanced)
        for seconds in [Double.nan, .infinity, 0] {
            XCTAssertTrue(ShrinkPlan.all(for: VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: seconds, bytes: 9)).isEmpty)
        }
    }

    func testSizes() throws {
        let facts = VideoFacts(width: 3840, height: 2160, framesPerSecond: 30, seconds: 10, bytes: 100_000_000)
        let plans = ShrinkPlan.all(for: facts)
        XCTAssertEqual(plans.map(\.width), [3840, 1920, 1280])
        XCTAssertEqual(plans.map(\.height), [2160, 1080, 720])
        XCTAssertEqual(plans[1].bitrate, 3_200_000)
        XCTAssertEqual(plans[1].bytes, 4_000_000)
    }
}

final class ShrinkStateTests: XCTestCase {
    func testWhatIsSaidAboutAVideo() {
        let large = VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: 60, bytes: 100_000_000)
        let small = VideoFacts(width: 1280, height: 720, framesPerSecond: 30, seconds: 60, bytes: 12_000_000)
        XCTAssertEqual(ShrinkState(facts: large).kind, .open)
        XCTAssertGreaterThan(ShrinkState(facts: large).canSave ?? 0, 80_000_000)
        XCTAssertEqual(ShrinkState(facts: small).kind, .nothing)
        XCTAssertEqual(ShrinkState(facts: large, isPossible: false).kind, .nothing)
        // Made smaller once, but not as far as it goes.
        let again = ShrinkState(facts: large, madeFrom: 300_000_000)
        XCTAssertEqual(again.kind, .made)
        XCTAssertNotNil(again.canSave)
        XCTAssertNil(ShrinkState(facts: small, madeFrom: 300_000_000).canSave)
        XCTAssertNil(ShrinkState(facts: large, hasCopy: true).canSave, "It was done already")
        // The version before an edit goes as well.
        var edited = large
        edited.total = 250_000_000
        XCTAssertEqual(ShrinkState(facts: edited).canSave, ShrinkState(facts: large).canSave! + 150_000_000)
    }

    /// What was made smaller must not be offered the same thing again.
    func testNothingIsOfferedTwice() {
        for (width, height, rate) in [(3840, 2160, 60.0), (3840, 2160, 30), (1920, 1080, 60), (1920, 1080, 30), (1080, 1920, 24)] {
            let facts = VideoFacts(width: width, height: height, framesPerSecond: rate, seconds: 30, bytes: 400_000_000)
            for plan in ShrinkPlan.all(for: facts) {
                let result = VideoFacts(width: plan.width, height: plan.height, framesPerSecond: rate, seconds: 30, bytes: plan.bytes)
                XCTAssertFalse(ShrinkPlan.all(for: result).contains { $0.level == plan.level }, "\(plan)")
                if plan.level == .strong { XCTAssertEqual(ShrinkState(facts: result).kind, .nothing) }
            }
        }
    }
}

final class SignatureTests: XCTestCase {
    func testReadingTheDate() {
        let text = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>ExpirationDate</key><date>2026-12-30T10:00:00Z</date></dict></plist>"
        let file = Data([0x30, 0x82, 0xFF, 0x00]) + Data(text.utf8) + Data([0xA0, 0x01])
        let ends = Date(timeIntervalSince1970: 1_798_624_800)
        XCTAssertEqual(Signature.expires(in: file), ends)
        XCTAssertNil(Signature.expires(in: Data("nothing".utf8)))
        XCTAssertNil(Signature.expires(in: Data()))
        func hours(_ count: Double) -> Date { ends.addingTimeInterval(-count * 3600) }
        XCTAssertEqual(Signature.reminders(before: ends, now: hours(100)), [hours(24), hours(6)])
        XCTAssertEqual(Signature.reminders(before: ends, now: hours(10)), [hours(6)])
        XCTAssertEqual(Signature.reminders(before: ends, now: hours(-1)), [])
        XCTAssertTrue(Signature.isWorthTelling(ends, now: hours(100)))
        XCTAssertFalse(Signature.isWorthTelling(ends, now: hours(24 * 300)))
    }
}

final class BackupTests: XCTestCase {
    private func full() -> ReviewState {
        var state = ReviewState()
        state.setReviewed(true, ["kept", "frame", "small", "twin1", "twin2"])
        state.setQueued(true, ["trash", "movie"])
        state.addSmaller("movie", before: 900, after: 300, copy: "small")
        state.setNotSimilar(["kept", "trash"])
        state.setPicked(["frame"], in: "burst")
        state.markDeleted(["old"], sizes: ["old": 70])
        return state
    }

    func testTheSameLibrary() throws {
        let state = full()
        let data = try Backup(state, mark: { "mark-" + $0 }).data
        let read = try Backup.read(data)
        let result = read.state(exists: { _ in true }, library: [])
        XCTAssertEqual(result.missing, 0)
        XCTAssertEqual(result.state, state)
        var empty = ReviewState()
        empty.merge(result.state)
        XCTAssertEqual(empty, state, "After installing the app again, everything is back")
        XCTAssertTrue(empty.isNotSimilar(["kept", "trash"]))
        empty.merge(result.state)
        XCTAssertEqual(empty, state, "Restoring twice changes nothing")
    }

    /// On a new iPhone every identifier is another one.
    func testAnotherPhone() throws {
        let read = try Backup.read(try Backup(full(), mark: { $0.hasPrefix("twin") ? "twins" : "mark-" + $0 }).data)
        let library = [("K", "mark-kept"), ("T", "mark-trash"), ("M", "mark-movie"), ("S", "mark-small"), ("1", "twins"), ("2", "twins")]
        let result = read.state(exists: { _ in false }, library: library.map { (id: $0.0, mark: $0.1) })
        XCTAssertEqual(result.state.chute, ["T", "M"])
        XCTAssertEqual(result.state.reviewed, ["K", "S"], "Two that look the same can't be told apart")
        XCTAssertTrue(result.state.hasSmallerCopy("M"))
        XCTAssertEqual(result.state.made["S"]?.before, 900)
        XCTAssertEqual(result.state.lastVersions(among: ["M"], exists: { _ in true }), [])
        XCTAssertTrue(result.state.pickedFrames.isEmpty)
        XCTAssertEqual(result.state.deletedCount, 1)
        XCTAssertEqual(result.missing, 3)
        // Without its copy, the original counts as the last version.
        let alone = read.state(exists: { $0 == "movie" }, library: [])
        XCTAssertEqual(alone.state.lastVersions(among: ["movie"], exists: { _ in true }), ["movie"])
    }

    func testDecisionsMadeSinceThenStay() {
        var now = ReviewState()
        now.setReviewed(true, ["trash"])
        now.setQueued(true, "kept")
        now.markDeleted(["x", "y"], sizes: ["x": 1, "y": 2])
        now.merge(full())
        XCTAssertFalse(now.isQueued("trash"))
        XCTAssertTrue(now.isQueued("kept"))
        XCTAssertTrue(now.isQueued("movie"))
        XCTAssertEqual(now.deletedCount, 2, "Not added up")
    }

    func testMarksAndNewerFiles() {
        let date = Date(timeIntervalSince1970: 1_750_000_000.1234)
        XCTAssertEqual(Backup.mark(date: date, width: 40, height: 30, isVideo: false, seconds: 0), "1750000000123 40x30")
        XCTAssertEqual(Backup.mark(date: date, width: 40, height: 30, isVideo: true, seconds: 3.04), "1750000000123 40x30 30")
        XCTAssertNil(Backup.mark(date: nil, width: 40, height: 30, isVideo: true, seconds: 3))
        XCTAssertThrowsError(try Backup.read(Data(#"{"edition":2}"#.utf8))) { XCTAssertTrue($0 is Backup.Problem) }
        XCTAssertThrowsError(try Backup.read(Data("[]".utf8)))
    }
}

final class FrameRateTests: XCTestCase {
    func testText() {
        XCTAssertEqual(frameRateText(29.97), "30 fps")
        XCTAssertEqual(frameRateText(59.94), "60 fps")
        XCTAssertEqual(frameRateText(23.976), "24 fps")
        XCTAssertEqual(frameRateText(239.7), "240 fps")
        for rate in [0, -1, .nan, Double.infinity] { XCTAssertNil(frameRateText(rate)) }
    }
}

/// The same numbers in every run.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}
