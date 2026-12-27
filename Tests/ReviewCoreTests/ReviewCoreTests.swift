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

    /// Made smaller, and then from that copy once more: what counts is how large it was in the beginning.
    func testTheFirstSizeIsRemembered() {
        var state = ReviewState()
        state.addSmaller("movie", before: 1000, after: 400, copy: "small")
        state.addSmaller("small", before: 400, after: 200, copy: "tiny")
        XCTAssertEqual(state.made["tiny"], .init(before: 1000, after: 200))
        XCTAssertEqual(state.original(of: "tiny"), "small")
    }

    func testWhichOfTheTwoCounts() {
        var state = ReviewState()
        state.setQueued(true, "movie")
        state.addSmaller("movie", before: 1000, after: 300, copy: "small")
        XCTAssertEqual(state.copy(of: "movie"), "small")
        XCTAssertEqual(state.original(of: "small"), "movie")
        XCTAssertEqual(state.waiting.count, 1)
        // Someone decides for the original after all.
        state.setQueued(false, "movie")
        state.setQueued(true, "small")
        XCTAssertFalse(state.hasSmallerCopy("movie"), "It can be made smaller again")
        XCTAssertNil(state.copy(of: "movie"))
        state.setQueued(true, "movie")
        XCTAssertEqual(state.waiting.count, 0, "Nothing is saved by a copy that goes as well")
        state.setQueued(false, "small")
        XCTAssertEqual(state.copy(of: "movie"), "small")
        state.forget(["small"])
        XCTAssertNil(state.copy(of: "movie"))
        XCTAssertNil(state.original(of: "small"))
    }

    /// A better copy takes the place of an older one.
    func testABetterCopyReplacesTheOldOne() {
        var state = ReviewState()
        state.setQueued(true, "movie")
        state.addSmaller("movie", before: 1000, after: 100, copy: "coarse")
        state.addSmaller("movie", before: 1000, after: 300, copy: "better")
        state.setQueued(true, "coarse")
        XCTAssertEqual(state.copy(of: "movie"), "better")
        XCTAssertNil(state.original(of: "coarse"))
        XCTAssertEqual(state.waiting.bytes, 700)
        state.forget(["coarse"])
        XCTAssertEqual(state.copy(of: "movie"), "better", "Only the old one is gone")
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
        for _ in 0..<300 {
            let ids = (0..<12).map { "i\($0)" }
            var state = ReviewState()
            state.setQueued(true, "i3")
            state.setReviewed(true, ["i5", "i6"])
            state.setPicked(["x"], in: "i7")
            let start = state
            func skip(_ id: String) -> Bool { state.isQueued(id) }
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
            sizes: ["short": 5, "big": 100, "screen": 7])
        XCTAssertEqual(stats.targets[.shortVideos], .init(count: 1, bytes: 5))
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
    private func facts(_ width: Int, _ height: Int, _ rate: Double, megabits: Double, seconds: Double = 60) -> VideoFacts {
        VideoFacts(
            width: width, height: height, framesPerSecond: rate, seconds: seconds,
            bytes: Int64(megabits * 1_000_000 * seconds / 8), otherRate: 100_000)
    }

    private func usual(_ facts: VideoFacts) -> [Goal] { ShrinkPlan.usual(for: facts).map(\.goal) }

    func testWhatIsUsuallyPossible() {
        // Typical iPhone recordings.
        XCTAssertEqual(usual(facts(3840, 2160, 60, megabits: 53)), [.best, .smaller, .hd])
        XCTAssertEqual(usual(facts(3840, 2160, 30, megabits: 25)), [.best, .smaller, .hd])
        XCTAssertEqual(usual(facts(1920, 1080, 30, megabits: 8)), [.best, .smaller])
        // From a messenger: nothing sensible left to save.
        XCTAssertEqual(usual(facts(848, 480, 30, megabits: 1)), [])
        for seconds in [Double.nan, .infinity, 0, -1] {
            XCTAssertNil(ShrinkPlan(.best, base: 3, facts: VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: seconds, bytes: 9)))
        }
    }

    /// The resolution only changes when someone chose that, and it never goes below 1080p.
    func testTheResolutionStays() throws {
        for (width, height) in [(3840, 2160), (2160, 3840), (1920, 1440), (2560, 1440), (1920, 1080), (1280, 720), (641, 361)] {
            let facts = facts(width, height, 30, megabits: 90)
            for base in ShrinkPlan.rungs {
                for goal in [Goal.best, .smaller] {
                    let plan = try XCTUnwrap(ShrinkPlan(goal, base: base, facts: facts))
                    XCTAssertEqual(Double(plan.width), Double(width), accuracy: 1)
                    XCTAssertEqual(Double(plan.height), Double(height), accuracy: 1)
                    XCTAssertTrue(plan.width % 2 == 0 && plan.height % 2 == 0)
                }
            }
            if let plan = ShrinkPlan(.hd, base: 3, facts: facts) {
                XCTAssertEqual(min(plan.width, plan.height), 1080)
            } else {
                XCTAssertLessThan(min(width, height), 1300)
            }
        }
    }

    func testSizes() throws {
        let facts = VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: 10, bytes: 100_000_000)
        let plan = try XCTUnwrap(ShrinkPlan(.smaller, base: 3, facts: facts))
        XCTAssertEqual(plan.bitrate, 3_000_000)
        XCTAssertEqual(plan.bytes, 3_750_000)
        // What the pieces really took counts more.
        let tried = try XCTUnwrap(ShrinkPlan(.smaller, base: 3, facts: facts, rate: 2_000_000, score: 0.8))
        XCTAssertEqual(tried.bytes, 2_500_000)
        XCTAssertEqual(tried.pictureRate(facts), 2_000_000, accuracy: 1)
    }

    /// Every step has more room than the one before it, and the last one saves nothing to speak of on an iPhone video.
    func testABetterStep() throws {
        let facts = facts(1920, 1080, 30, megabits: 8)
        var plan = try XCTUnwrap(ShrinkPlan(.smaller, base: ShrinkPlan.rungs[0], facts: facts, rate: 1_500_000, score: 0.8))
        var steps = 0
        while let next = plan.better(for: facts) {
            XCTAssertGreaterThan(next.bitrate, plan.bitrate)
            XCTAssertGreaterThan(next.bytes, plan.bytes)
            XCTAssertTrue(next.isWorthIt(for: facts))
            XCTAssertEqual(next.score, plan.score, "What was promised stays the same")
            plan = next
            steps += 1
        }
        XCTAssertGreaterThan(steps, 1)
        XCTAssertLessThan(Double(plan.bytes), 0.8 * Double(facts.bytes) + 1)
    }

    /// The search has to find the first good step, however few there are, and look at hardly any.
    func testTheSmallestGoodStep() async throws {
        for count in 0...8 {
            let steps = (0..<count).map(Double.init)
            for first in 0...count {
                var tries = 0
                let found = await ShrinkCheck.least(of: steps) { step in
                    tries += 1
                    return step >= Double(first)
                }
                XCTAssertEqual(found, first < count ? Double(first) : nil)
                XCTAssertLessThanOrEqual(tries, 4)
            }
        }
    }

    /// What versions before 1.9 left behind when they were closed in the middle of the work.
    func testReadingOldWork() throws {
        func read(_ text: String) throws -> ShrinkWork { try JSONDecoder().decode(ShrinkWork.self, from: Data(text.utf8)) }
        XCTAssertEqual(try read(#"{"video":{"_0":"light"}}"#), .video(.best, nil))
        XCTAssertEqual(try read(#"{"video":{"_0":"balanced"}}"#), .video(.smaller, nil))
        XCTAssertEqual(try read(#"{"video":{"_0":"strong"}}"#), .video(.hd, nil))
        XCTAssertEqual(try read(#"{"still":{}}"#), .still)
        XCTAssertThrowsError(try read(#"{"video":{"_0":"what"}}"#))
        let choice = ShrinkCheck.Choice(goal: .best, base: 4, score: 0.9, rate: 1)
        for work in [ShrinkWork.video(.best, nil), .video(.best, choice), .visible, .still] {
            XCTAssertEqual(try JSONDecoder().decode(ShrinkWork.self, from: JSONEncoder().encode(work)), work)
        }
    }
}

final class ShrinkStateTests: XCTestCase {
    private let large = VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: 60, bytes: 100_000_000)

    func testWhatIsSaidAboutAVideo() {
        let some = VideoFacts(width: 1920, height: 1080, framesPerSecond: 30, seconds: 60, bytes: 45_000_000)
        let small = VideoFacts(width: 1280, height: 720, framesPerSecond: 30, seconds: 60, bytes: 12_000_000)
        XCTAssertEqual(ShrinkState(facts: large).kind, .lots)
        XCTAssertGreaterThanOrEqual(ShrinkState(facts: large).canSave ?? 0, 70_000_000)
        XCTAssertEqual(ShrinkState(facts: some).kind, .some)
        XCTAssertEqual(ShrinkState(facts: small).kind, .compact)
        XCTAssertEqual(ShrinkState(facts: nil).kind, .compact)
        XCTAssertEqual(ShrinkState(facts: large, isPossible: false).kind, .impossible)
        // Whoever made it smaller once isn't asked to do it again.
        let again = ShrinkState(facts: large, madeFrom: 300_000_000)
        XCTAssertEqual(again.kind, .made)
        XCTAssertNil(again.canSave)
        XCTAssertNil(ShrinkState(facts: large, hasCopy: true).canSave)
        // The version before an edit goes as well.
        var edited = large
        edited.total = 250_000_000
        XCTAssertEqual(ShrinkState(facts: edited).canSave, ShrinkState(facts: large).canSave! + 150_000_000)
    }

    /// Looking at a video closely counts more than its numbers.
    func testWhatWasTriedCounts() {
        let nothing = ShrinkState(facts: large, check: ShrinkCheck(choices: []))
        XCTAssertEqual(nothing.kind, .compact, "Even the gentlest way could be seen")
        XCTAssertTrue(nothing.isChecked)
        let check = ShrinkCheck(choices: [.init(goal: .best, base: 7.5, score: 0.9, rate: 9_000_000)])
        let one = ShrinkState(facts: large, check: check)
        XCTAssertEqual(one.kind, .some)
        XCTAssertEqual(one.canSave, 100_000_000 - 67_500_000)
        // Two that come out nearly the same are only one choice.
        let both = ShrinkCheck(choices: [
            .init(goal: .smaller, base: 5.5, score: 0.8, rate: 5_000_000), .init(goal: .best, base: 5.5, score: 0.9, rate: 5_100_000)])
        XCTAssertEqual(both.plans(for: large).map(\.goal), [.best])
    }

    /// What was made smaller must not be offered the same thing again.
    func testNothingIsOfferedTwice() {
        for (width, height, rate) in [(3840, 2160, 60.0), (3840, 2160, 30), (1920, 1080, 60), (1920, 1080, 30), (1080, 1920, 24)] {
            let facts = VideoFacts(width: width, height: height, framesPerSecond: rate, seconds: 30, bytes: 400_000_000)
            for plan in ShrinkPlan.usual(for: facts) {
                let result = VideoFacts(width: plan.width, height: plan.height, framesPerSecond: rate, seconds: 30, bytes: plan.bytes)
                XCTAssertFalse(ShrinkPlan.usual(for: result).contains { $0.goal == plan.goal }, "\(plan)")
            }
        }
    }
}

final class QualityStepTests: XCTestCase {
    private let facts = VideoFacts(width: 3840, height: 2160, framesPerSecond: 30, seconds: 60, bytes: 200_000_000)

    /// Keeping to a quality says nothing about the size, so that always comes from the tried pieces.
    func testMoreRoom() throws {
        let plan = try XCTUnwrap(ShrinkPlan(.smaller, base: 3, quality: 0.5, facts: facts, rate: 8_000_000, score: 0.92))
        XCTAssertEqual(plan.bytes, 60_000_000)
        let better = try XCTUnwrap(plan.better(for: facts))
        XCTAssertEqual(better.quality, 0.55)
        XCTAssertEqual(Double(better.bytes), 84_000_000, accuracy: 10)
        XCTAssertEqual(better.least, plan.least)
        let large = try XCTUnwrap(ShrinkPlan(.best, base: 3, quality: 0.6, facts: facts, rate: 19_000_000, score: 0.95))
        XCTAssertNil(large.better(for: facts), "It wouldn't save enough")
        let last = try XCTUnwrap(ShrinkPlan(.best, base: 3, quality: ShrinkPlan.qualities.last, facts: facts, rate: 1_000_000))
        XCTAssertNil(last.better(for: facts))
    }

    func testRemembering() throws {
        let check = ShrinkCheck(choices: [
            .init(goal: .smaller, base: 3, score: 0.92, rate: 8_000_000, quality: 0.5), .init(goal: .best, base: 5.5, score: 0.95, rate: 12_000_000)])
        let again = try JSONDecoder().decode(ShrinkCheck.self, from: JSONEncoder().encode(check))
        XCTAssertEqual(again, check)
        let plans = again.plans(for: facts)
        XCTAssertEqual(plans.first { $0.goal == .smaller }?.quality, 0.5)
        XCTAssertNil(try XCTUnwrap(plans.first { $0.goal == .best }).quality)
    }
}

final class MatchTests: XCTestCase {
    private let size = Match.Size(width: 960, height: 540)

    /// Shapes of every size, like in a real picture, always the same.
    private func picture(seed: Double = 0, change: (Float, Int) -> Float = { value, _ in value }) -> Match.Picture {
        let values = (0..<size.width * size.height).map { index -> Float in
            let (x, y) = (Double(index % size.width), Double(index / size.width))
            let value = 128 + 40 * sin(x / 31 + seed) * cos(y / 23) + 25 * sin(x / 5.3 + y / 7.1 + seed) + 12 * sin(x * 1.3 + seed) * sin(y * 1.1)
            return change(Float(value), index)
        }
        return Match.Picture(size: size, values: values)
    }

    private func blurred(_ picture: Match.Picture, times: Int) -> Match.Picture {
        var values = picture.values
        for _ in 0..<times {
            let old = values
            for index in 1..<old.count - 1 { values[index] = (old[index - 1] + 2 * old[index] + old[index + 1]) / 4 }
        }
        return Match.Picture(size: picture.size, values: values)
    }

    func testTheOrderIsRight() {
        let original = picture()
        XCTAssertEqual(Match.score(original, original), 1, accuracy: 0.001)
        let scores = (0..<6).map { Match.score(original, blurred(original, times: $0)) }
        XCTAssertEqual(scores, scores.sorted(by: >), "Softer is worse")
        XCTAssertLessThan(scores[5], Match.slightlySofter)
        var random = SeededGenerator(seed: 1)
        let noise = (0..<size.width * size.height).map { _ in Float.random(in: -9...9, using: &random) }
        XCTAssertLessThan(Match.score(original, picture { $0 + noise[$1] }), 0.95)
        // It has as much detail, but in the wrong places.
        XCTAssertLessThan(Match.score(original, picture(seed: 2)), 0.7, "Another picture")
        XCTAssertEqual(Match.score(original, Match.Picture(size: .init(width: 480, height: 270), values: [])), 0)
    }

    /// Where there is nothing to see, a copy can't be worse. But a black one instead of a sky is broken.
    func testPlainPictures() {
        func plain(_ value: Float) -> Match.Picture {
            Match.Picture(size: size, values: Array(repeating: value, count: size.width * size.height))
        }
        XCTAssertEqual(Match.score(plain(180), plain(181)), 1, accuracy: 0.01)
        XCTAssertLessThan(Match.score(plain(180), plain(16)), 0.5)
        XCTAssertLessThan(Match.score(picture(), plain(128)), 0.5)
    }

    /// Several weak moments count. A single one hardly does.
    func testManyPictures() {
        let original = picture()
        let good = (original, original)
        let bad = (original, blurred(original, times: 5))
        XCTAssertEqual(Match.score([good]), 1, accuracy: 0.001)
        XCTAssertEqual(Match.score([]), 0)
        XCTAssertLessThan(Match.score(Array(repeating: good, count: 8) + [bad, bad]), Match.slightlySofter)
        XCTAssertGreaterThan(Match.score(Array(repeating: good, count: 59) + [bad]), Match.same, "One picture out of many isn't noticed")
    }

    /// Every size ends up on the same grid, with every point counted exactly once.
    func testReducing() {
        for (width, height) in [(3840, 2160), (2160, 3840), (1920, 1080), (1440, 1920), (1280, 720), (854, 480), (640, 358)] {
            let grid = Match.grid(width: width, height: height)
            XCTAssertGreaterThan(min(grid.width, grid.height), 340)
            XCTAssertLessThan(min(grid.width, grid.height), 730)
            // Brighter from left to right, in both ways a decoder can write it.
            let row = width + 13
            let bytes = (0..<row * height).map { UInt8($0 % row * 200 / row) }
            let words = bytes.map { UInt16($0) << 8 }
            let one = bytes.withUnsafeBytes {
                Match.Picture($0.baseAddress!, width: width, height: height, rowBytes: row, isDeep: false, grid: grid)
            }
            let two = words.withUnsafeBytes {
                Match.Picture($0.baseAddress!, width: width, height: height, rowBytes: row * 2, isDeep: true, grid: grid)
            }
            XCTAssertEqual(one.values.count, grid.width * grid.height)
            for (a, b) in zip(one.values, two.values) { XCTAssertEqual(a, b, accuracy: 0.01) }
            let mean = one.values.reduce(0.0) { $0 + Double($1) } / Double(one.values.count)
            let real = (0..<width).reduce(0.0) { $0 + Double($1 * 200 / row) } / Double(width)
            XCTAssertEqual(mean, real, accuracy: 0.05, "\(width) x \(height)")
        }
    }

    /// A 1080p copy lies exactly on its 4K original, also if the numbers don't divide evenly.
    func testAnotherResolution() {
        func wave(_ width: Int, _ height: Int, on grid: Match.Size) -> Match.Picture {
            let bytes = (0..<width * height).map { index -> UInt8 in
                let (x, y) = ((Double(index % width) + 0.5) / Double(width), (Double(index / width) + 0.5) / Double(height))
                return UInt8(128 + 60 * sin(x * 90) + 40 * cos(y * 60))
            }
            return bytes.withUnsafeBytes {
                Match.Picture($0.baseAddress!, width: width, height: height, rowBytes: width, isDeep: false, grid: grid)
            }
        }
        for (width, height) in [(3840, 2160), (2560, 1440)] {
            let grid = Match.grid(width: width, height: height)
            XCTAssertGreaterThan(Match.score(wave(width, height, on: grid), wave(1920, 1080, on: grid)), 0.97)
        }
    }

    func testPromises() {
        XCTAssertEqual(Look(score: 0.96), .same)
        XCTAssertEqual(Look(score: 0.92), .slightlySofter)
        XCTAssertEqual(Look(score: 0.88), .softer)
        XCTAssertGreaterThan(Match.wanted(.best), Match.wanted(.smaller))
        for goal in Goal.allCases {
            for score in [0.8, 0.9, 0.93, 1] { XCTAssertLessThan(Match.least(goal, tried: score), score) }
        }
        XCTAssertGreaterThan(Match.least(.best, tried: 0.999), Match.slightlySofter, "It must not become visibly softer")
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
