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
        for id in ["a", "b", "c"] { XCTAssertTrue(state.isDecided(id)) }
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
        XCTAssertTrue(state.isDecided("a"))
        XCTAssertFalse(state.isDecided("b"))
        XCTAssertEqual(state.history, ["a"])
        state.clearDecision("a")
        XCTAssertEqual(state, ReviewState())
    }

    func testMarkDeletedRemovesOnlyThosePhotos() {
        var state = ReviewState()
        state.keep("a")
        state.queue("b")
        state.queue("c")
        state.markDeleted(["b"])
        XCTAssertEqual(state.deletedCount, 1)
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
        let files = try FileManager.default.contentsOfDirectory(
            at: store.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: files[0]), Data("not json".utf8))
    }

    /// The exact shape written by version 0.1.0.
    func testFileFromFirstVersionStillLoads() throws {
        try store.save(ReviewState())
        try Data(#"{"kept":["a"],"chute":["b"],"history":["a","b"]}"#.utf8).write(to: store.url)
        let loaded = store.load()
        XCTAssertFalse(loaded.recovered)
        XCTAssertEqual(loaded.state.kept, ["a"])
        XCTAssertEqual(loaded.state.chute, ["b"])
        XCTAssertEqual(loaded.state.history, ["a", "b"])
        XCTAssertEqual(loaded.state.deletedCount, 0)
    }

    func testMonthFromDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let lastSecondOf2023 = Date(timeIntervalSince1970: 1_704_067_199)
        XCTAssertEqual(Month(lastSecondOf2023, calendar: calendar), Month(year: 2023, month: 12))
        XCTAssertEqual(Month(lastSecondOf2023 + 1, calendar: calendar), Month(year: 2024, month: 1))
        XCTAssertEqual(Month(nil, calendar: calendar), .undated)
    }

    func testMonthOrderAndKey() {
        let months = [Month(year: 2024, month: 2), .undated, Month(year: 2023, month: 12)]
        XCTAssertEqual(months.sorted(), [.undated, Month(year: 2023, month: 12), Month(year: 2024, month: 2)])
        for month in months { XCTAssertEqual(Month(key: month.key), month) }
        XCTAssertNil(Month(key: "nonsense"))
    }
}
