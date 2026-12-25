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

    func testDecisions() {
        var state = ReviewState()
        state.set(.keep, for: "a")
        state.set(.chute, for: "b")
        state.set(.chute, for: "c")
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, ["b", "c"])
        XCTAssertEqual(state.history, ["a", "b", "c"])
        XCTAssertEqual(state.decision(for: "a"), .keep)
        XCTAssertEqual(state.decision(for: "b"), .chute)
        XCTAssertNil(state.decision(for: "d"))
    }

    func testChangingADecisionNeverLeavesAPhotoInBothPlaces() {
        var state = ReviewState()
        state.set(.chute, for: "a")
        state.set(.keep, for: "a")
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, [])
        XCTAssertEqual(state.history, ["a"])
        XCTAssertEqual(state.decision(for: "a"), .keep)
    }

    func testClearingADecision() {
        var state = ReviewState()
        state.set(.keep, for: "a")
        state.set(.chute, for: "b")
        state.set(nil, for: "b")
        XCTAssertNil(state.decision(for: "b"))
        XCTAssertEqual(state.history, ["a"])
        state.set(nil, for: "a")
        XCTAssertEqual(state, ReviewState())
    }

    func testMarkDeletedRemovesOnlyThosePhotos() {
        var state = ReviewState()
        state.set(.keep, for: "a")
        state.set(.chute, for: "b")
        state.set(.chute, for: "c")
        state.markDeleted(["b"], bytes: 500)
        XCTAssertEqual(state.deletedCount, 1)
        XCTAssertEqual(state.deletedBytes, 500)
        XCTAssertEqual(state.kept, ["a"])
        XCTAssertEqual(state.chute, ["c"])
        XCTAssertNil(state.decision(for: "b"))
        XCTAssertEqual(state.history, ["a", "c"])
    }

    func testHistoryLimitKeepsAllDecisions() {
        var state = ReviewState()
        let total = ReviewState.historyLimit + 10
        for i in 0..<total { state.set(.keep, for: "\(i)") }
        XCTAssertEqual(state.history.count, ReviewState.historyLimit)
        XCTAssertEqual(state.history.last, "\(total - 1)")
        XCTAssertEqual(state.kept.count, total)
    }

    func testSaveAndReload() throws {
        var state = ReviewState()
        state.set(.keep, for: "a")
        state.set(.chute, for: "b")
        try store.save(state)
        let loaded = store.load()
        XCTAssertEqual(loaded.state, state)
        XCTAssertEqual(loaded.state.decision(for: "b"), .chute)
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

    /// The exact shapes written by versions 0.1 and 0.2.
    func testFilesFromEarlierVersionsStillLoad() throws {
        for (json, deleted) in [
            (#"{"kept":["a"],"chute":["b"],"history":["a","b"]}"#, 0),
            (#"{"kept":["a"],"chute":["b"],"history":["a","b"],"deletedCount":7}"#, 7),
        ] {
            try store.save(ReviewState())
            try Data(json.utf8).write(to: store.url)
            let loaded = store.load()
            XCTAssertFalse(loaded.recovered)
            XCTAssertEqual(loaded.state.decision(for: "a"), .keep)
            XCTAssertEqual(loaded.state.decision(for: "b"), .chute)
            XCTAssertEqual(loaded.state.history, ["a", "b"])
            XCTAssertEqual(loaded.state.deletedCount, deleted)
        }
    }
}

final class DeckTests: XCTestCase {
    private func deck(passed: [String] = [], _ upcoming: String...) -> Deck {
        Deck(scope: .all, passed: passed, upcoming: upcoming)
    }

    func testForwardAndBack() {
        var deck = deck("a", "b")
        XCTAssertNil(deck.goBack())
        deck.advance()
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.previous, "a")
        XCTAssertEqual(Array(deck.reviewed), ["a"])
        deck.advance()
        deck.advance()
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.left, 0)
        XCTAssertEqual(deck.goBack(), "b")
        XCTAssertEqual(deck.goBack(), "a")
        XCTAssertNil(deck.goBack())
        XCTAssertEqual(deck.left, 2)
    }

    func testGoingBackBeforeTheSession() {
        var deck = deck(passed: ["x", "y"], "a")
        XCTAssertEqual(deck.total, 1)
        XCTAssertEqual(deck.goBack(), "y")
        XCTAssertEqual(deck.total, 2)
        XCTAssertEqual(Array(deck.reviewed), [])
        XCTAssertEqual(Array(deck.upcoming(5)), ["y", "a"])
    }

    func testDecisionsMadeElsewhere() {
        var deck = deck("a", "b", "c")
        deck.markPassed("b")
        XCTAssertEqual(deck.current, "a")
        XCTAssertEqual(deck.previous, "b")
        XCTAssertEqual(deck.left, 2)
        deck.bringBack("b")
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.left, 3)
        deck.markPassed("unknown")
        deck.bringBack("unknown")
        XCTAssertEqual(deck.ids, ["b", "a", "c"])
    }

    func testDeletedPhotosDisappear() {
        var deck = deck(passed: ["x"], "a", "b", "c")
        deck.advance()
        deck.keepOnly { $0 != "a" && $0 != "c" }
        XCTAssertEqual(deck.ids, ["x", "b"])
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.previous, "x")
        XCTAssertEqual(Array(deck.reviewed), [])
    }
}

final class SwipeRuleTests: XCTestCase {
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
        XCTAssertEqual(rule(-25, 5, speed: (-600, 40)), .keep)
        XCTAssertEqual(rule(-5, -25, speed: (-80, -700)), .chute)
        XCTAssertEqual(rule(-130, -90), .keep)
        XCTAssertEqual(rule(-90, -130), .chute)
        XCTAssertNil(rule(-5, 0, speed: (-900, 0)), "Too short to be meant")
    }

    func testChangeOfMind() {
        XCTAssertNil(rule(-130, 0, speed: (180, 0)))
    }

    func testGoingBack() {
        XCTAssertTrue(SwipeRule.startsGoingBack(CGPoint(x: 10, y: 3)))
        XCTAssertFalse(SwipeRule.startsGoingBack(CGPoint(x: 5, y: -10)))
        XCTAssertTrue(SwipeRule.goesBack(travel: 60, velocity: 600, width: 390))
        XCTAssertFalse(SwipeRule.goesBack(travel: 60, velocity: 0, width: 390))
    }
}

final class LibraryTests: XCTestCase {
    func testMonthOrderAndKey() {
        let months = [Month(year: 2024, month: 2), .undated, Month(year: 2023, month: 12)]
        XCTAssertEqual(months.sorted(), [.undated, Month(year: 2023, month: 12), Month(year: 2024, month: 2)])
        for month in months { XCTAssertEqual(Month(key: month.key), month) }
        XCTAssertNil(Month(key: "nonsense"))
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

    func testStats() {
        let infos = [
            MediaInfo(id: "a", month: Month(year: 2022, month: 1), kind: .video),
            MediaInfo(id: "b", month: Month(year: 2024, month: 1), kind: .video),
            MediaInfo(id: "c", month: Month(year: 2024, month: 5)),
            MediaInfo(id: "d"),
        ]
        let stats = LibraryStats(infos, sizes: ["a": 10, "b": 30, "c": 5])
        XCTAssertEqual(stats.counts, [.videos: 2, .photos: 2])
        XCTAssertEqual(stats.totalBytes, 45)
        XCTAssertEqual(stats.largestVideos.map(\.id), ["b", "a"])
        XCTAssertEqual(stats.years.map(\.year), [2022, 2023, 2024])
        XCTAssertEqual(stats.years.map(\.count), [1, 0, 2])
    }
}
