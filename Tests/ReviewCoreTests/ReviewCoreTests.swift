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
        XCTAssertNil(deck.goBack())
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.previous, "a")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.upcoming(5, isSkipped: isQueued), [])
        XCTAssertEqual(deck.goBack(), "b")
        XCTAssertEqual(deck.goBack(), "a")
        XCTAssertNil(deck.goBack())
    }

    func testUndoTakesBackTheLastDecision() {
        var deck = deck("a", "b", "c", "d")
        XCTAssertNil(deck.undo())
        deck.advance(wasQueued: false, isSkipped: isQueued)
        queued = ["b"]
        deck.advance(wasQueued: false, isSkipped: isQueued)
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

    func testUndoSkipsWhatWasDeleted() {
        var deck = deck("a", "b", "c")
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.keepOnly({ $0 != "b" }, isSkipped: isQueued)
        XCTAssertEqual(deck.undo()?.id, "a")
        XCTAssertNil(deck.undo())
    }

    func testQueuedItemsAreSkipped() {
        queued = ["a", "c", "d"]
        var deck = deck("a", "b", "c", "d", "e")
        XCTAssertEqual(deck.current, "b")
        XCTAssertEqual(deck.upcoming(5, isSkipped: isQueued), ["b", "e"])
        deck.advance(wasQueued: false, isSkipped: isQueued)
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
        deck.advance(wasQueued: false, isSkipped: isQueued)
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
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.advance(wasQueued: false, isSkipped: isQueued)
        deck.keepOnly({ $0 != "b" }, isSkipped: isQueued)
        XCTAssertEqual(deck.current, "c")
        XCTAssertEqual(deck.previous, "a")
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
            .init(sharpness: sharpness, faces: faces, beauty: beauty)
        }
        XCTAssertEqual(Similar.best(of: [("a", quality(100)), ("b", quality(20))]), "a")
        XCTAssertNil(Similar.best(of: [("a", quality(100)), ("b", quality(92))]), "Too close to call")
        XCTAssertEqual(Similar.best(of: [("a", quality(100, faces: 0.2)), ("b", quality(90, faces: 0.7))]), "b", "Open eyes matter more")
        XCTAssertEqual(
            Similar.best(of: [("a", quality(100, faces: 0.2)), ("b", quality(40))]), "a", "Faces only count if all have one")
        XCTAssertNil(Similar.best(of: [("a", quality(0)), ("b", quality(0))]))
        XCTAssertNil(Similar.best(of: [("a", quality(5))]))
    }
}
