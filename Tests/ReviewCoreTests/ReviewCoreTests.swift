import XCTest
@testable import ReviewCore

final class ReviewCoreTests: XCTestCase {
    private var store: ReviewStore!

    override func setUp() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = ReviewStore(url: folder.appendingPathComponent("review.json"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    func testKeepAndQueue() {
        var state = ReviewState()
        state.keep("a")
        state.queue("b")
        state.queue("c")
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, ["b", "c"])
        XCTAssertEqual(state.history, ["a", "b", "c"])
        XCTAssertEqual(state.decided, ["a", "b", "c"])
    }

    func testChangingADecisionNeverLeavesAPhotoInBothPlaces() {
        var state = ReviewState()
        state.queue("a")
        state.keep("a")
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, [])
        XCTAssertEqual(state.history, ["a"])
    }

    func testClearDecisionMakesPhotoUnreviewed() {
        var state = ReviewState()
        state.keep("a")
        state.queue("b")
        state.clearDecision("b")
        XCTAssertEqual(state.decided, ["a"])
        XCTAssertEqual(state.history, ["a"])
        state.clearDecision("a")
        XCTAssertEqual(state, ReviewState())
    }

    func testForgetRemovesOnlyDeletedPhotos() {
        var state = ReviewState()
        state.keep("a")
        state.queue("b")
        state.queue("c")
        state.forget(["b"])
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, ["c"])
        XCTAssertEqual(state.history, ["a", "c"])
    }

    func testHistoryLimitKeepsAllDecisions() {
        var state = ReviewState()
        let total = ReviewState.historyLimit + 10
        for i in 0..<total { state.keep("\(i)") }
        XCTAssertEqual(state.history.count, ReviewState.historyLimit)
        XCTAssertEqual(state.history.last, "\(total - 1)")
        XCTAssertEqual(state.kept.count, total)
    }

    func testSaveAndReload() throws {
        var state = ReviewState()
        state.keep("a")
        state.queue("b")
        try store.save(state)
        let loaded = store.load()
        XCTAssertEqual(loaded.state, state)
        XCTAssertFalse(loaded.recovered)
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
        let backup = store.url.appendingPathExtension("unreadable")
        XCTAssertEqual(try Data(contentsOf: backup), Data("not json".utf8))
    }
}
