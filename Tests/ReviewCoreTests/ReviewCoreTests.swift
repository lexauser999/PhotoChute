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
        state.markDeleted(["a"], bytes: 500)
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

    func testPlacesMoveForwardAndSurvive() throws {
        let june = Month(year: 2025, month: 6)
        var state = ReviewState()
        state.reach(Date(timeIntervalSince1970: 100), in: june)
        state.reach(Date(timeIntervalSince1970: 50), in: june)
        XCTAssertEqual(state.places[june.key], Date(timeIntervalSince1970: 100))
        try store.save(state)
        XCTAssertEqual(store.load().state, state)
        state.setPlace(nil, in: june)
        XCTAssertTrue(state.places.isEmpty)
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
        Deck(scope: .all, ids: ids, from: from, isQueued: isQueued)
    }

    func testForwardAndBack() {
        var deck = deck("a", "b")
        XCTAssertNil(deck.goBack())
        deck.advance(wasQueued: false, isQueued: isQueued)
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.previous, "a")
        deck.advance(wasQueued: false, isQueued: isQueued)
        deck.advance(wasQueued: false, isQueued: isQueued)
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.upcoming(5, isQueued: isQueued), [])
        XCTAssertEqual(deck.goBack(), "b")
        XCTAssertEqual(deck.goBack(), "a")
        XCTAssertNil(deck.goBack())
    }

    func testUndoTakesBackTheLastDecision() {
        var deck = deck("a", "b", "c", "d")
        XCTAssertNil(deck.undo())
        deck.advance(wasQueued: false, isQueued: isQueued)
        queued = ["b"]
        deck.advance(wasQueued: false, isQueued: isQueued)
        XCTAssertEqual(deck.current, "c")
        // Looking back changes nothing that undo would take back.
        deck.goBack()
        deck.goBack()
        XCTAssertEqual(deck.current, "a")
        XCTAssertEqual(deck.undo()?.id, "b")
        XCTAssertEqual(deck.current, "b")
        queued = []
        XCTAssertEqual(deck.undo()?.id, "a")
        XCTAssertEqual(deck.current, "a")
        XCTAssertFalse(deck.hasMoved)
        // Also after going somewhere else.
        deck.advance(wasQueued: true, isQueued: isQueued)
        deck.jump(to: "d")
        XCTAssertEqual(deck.undo(), Deck.Action(id: "a", wasQueued: true, place: nil))
        XCTAssertEqual(deck.current, "a")
    }

    func testReversedAndFollowingOn() {
        var deck = Deck(scope: .all, ids: ["a", "b", "c"], isReversed: true, isQueued: isQueued)
        XCTAssertEqual(deck.ids, ["c", "b", "a"])
        XCTAssertTrue(deck.followsOn { _ in false }, "Nothing lies before the first item")
        deck.jump(to: "a")
        XCTAssertFalse(deck.followsOn { $0 == "c" }, "b was jumped over")
        XCTAssertTrue(deck.followsOn { _ in true })
    }

    func testUndoSkipsWhatWasDeleted() {
        var deck = deck("a", "b", "c")
        deck.advance(wasQueued: false, isQueued: isQueued)
        deck.advance(wasQueued: false, isQueued: isQueued)
        deck.keepOnly({ $0 != "b" }, isQueued: isQueued)
        XCTAssertEqual(deck.undo()?.id, "a")
        XCTAssertNil(deck.undo())
    }

    func testQueuedItemsAreSkipped() {
        queued = ["a", "c", "d"]
        var deck = deck("a", "b", "c", "d", "e")
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.upcoming(5, isQueued: isQueued), ["b", "e"])
        deck.advance(wasQueued: false, isQueued: isQueued)
        XCTAssertEqual(deck.current, "e")
        XCTAssertEqual(deck.goBack(), "b", "Back is what was last seen, not a skipped item")
        XCTAssertEqual(deck.previous, "a")
    }

    func testAllQueuedStartsAtTheEnd() {
        queued = ["a", "b"]
        XCTAssertNil(deck("a", "b").current)
        XCTAssertEqual(deck("a", "b", from: "b").current, "b")
    }

    func testJumping() {
        queued = ["c"]
        var deck = deck("a", "b", "c", "d")
        deck.advance(wasQueued: false, isQueued: isQueued)
        XCTAssertTrue(deck.jump(to: "b"))
        XCTAssertEqual(deck.previous, "a")
        XCTAssertTrue(deck.hasMoved, "Going to the current item changes nothing")
        XCTAssertTrue(deck.jump(to: "c"), "A queued item can be opened on purpose")
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.previous, "b")
        XCTAssertFalse(deck.jump(to: "unknown"))
        XCTAssertTrue(deck.jump(to: "a"))
        XCTAssertNil(deck.previous)
    }

    func testDeletedPhotosDisappear() {
        queued = ["d"]
        var deck = deck("a", "b", "c", "d", "e")
        deck.advance(wasQueued: false, isQueued: isQueued)
        deck.advance(wasQueued: false, isQueued: isQueued)
        deck.keepOnly({ $0 != "b" }, isQueued: isQueued)
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.previous, "a")
        deck.keepOnly({ $0 != "c" }, isQueued: isQueued)
        XCTAssertEqual(deck.ids, ["a", "d", "e"])
        XCTAssertEqual(deck.current, "e")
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
            infos, sizes: ["a": 10, "b": 30, "c": 5], series: ["b", "c"],
            now: Date(timeIntervalSince1970: 400 * 86_400))
        XCTAssertEqual(stats.groups[.videos], .init(count: 1, bytes: 10))
        XCTAssertEqual(stats.groups[.photos], .init(count: 3, bytes: 35))
        XCTAssertEqual(stats.totalBytes, 45)
        XCTAssertEqual(stats.largest, ["b", "a", "c"])
        XCTAssertEqual(stats.years.map(\.year), [2022, 2023, 2024])
        XCTAssertEqual(stats.years.map(\.total.count), [1, 0, 3])
        XCTAssertEqual(stats.largestMonths.map(\.month), [june, Month(year: 2022, month: 1)])
        XCTAssertEqual(stats.targets[.quickSeries], .init(count: 2, bytes: 35))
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

    func testQuickSeries() {
        func photo(_ id: String, _ time: TimeInterval, kind: MediaInfo.Kind = .photo) -> MediaInfo {
            MediaInfo(id: id, date: Date(timeIntervalSince1970: time), kind: kind)
        }
        let infos = [
            photo("a", 100), photo("b", 98), photo("video", 97, kind: .video), photo("c", 96),
            photo("alone", 50), MediaInfo(id: "undated"), photo("d", 10), photo("e", 7),
        ]
        XCTAssertEqual(QuickSeries.ids(in: infos), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(QuickSeries.ids(in: []), [])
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
        let series = Set(QuickSeries.ids(in: infos))
        let stats = LibraryStats(infos, sizes: sizes, series: series)
        var deck = Deck(scope: .all, ids: infos.map(\.id), isQueued: { _ in false })
        for _ in 0..<500 {
            deck.advance(wasQueued: false, isQueued: { _ in false })
            _ = deck.upcoming(5, isQueued: { _ in false })
        }
        let seconds = Date().timeIntervalSince(start)
        print("50,000 items took \(seconds) s")
        XCTAssertEqual(stats.groups.values.reduce(0) { $0 + $1.count }, 50_000)
        XCTAssertTrue(series.isEmpty)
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
