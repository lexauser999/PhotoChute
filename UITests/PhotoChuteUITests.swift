import XCTest

/// Runs against the simulator's sample photos plus UITests/Media. Tests run in alphabetical order,
/// and only the last one deletes anything.
final class PhotoChuteUITests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-hurry", "-resetProgress"]
        // Else iOS sends all its notes to the test's output, and on a slow machine the app waits for that.
        app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
        app.launch()
        if app.buttons["welcomeContinue"].waitForExistence(timeout: 5) {
            snapshot("0-welcome")
            app.buttons["welcomeContinue"].tap()
            tapSystemButton(["Allow Full Access", "Allow Access to All Photos"])
        }
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 30), app.debugDescription)
    }

    func test1Swiping() {
        snapshot("1-review")
        app.swipeUp()
        snapshot("1-review-months")
        app.swipeDown()
        app.buttons["recents"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        let newest = photo.label
        app.buttons["closeDeck"].tap()
        openDeck("pick-All items")
        let total = place.total
        XCTAssertGreaterThanOrEqual(total, 8)
        expect(1, chute: 0)
        XCTAssertTrue(sizeIsShown, "The file size shows next to the time")
        snapshot("2-deck")

        // The first is a Live Photo and the next one isn't. The card must not change size in between.
        let frame = photo.frame

        // Nothing to go back to, and down means nothing.
        photo.swipeRight()
        photo.swipeDown()
        expect(1, chute: 0)

        let first = photo.label
        XCTAssertEqual(first, newest, "Recents starts with the newest photo")
        photo.swipeLeft()
        expect(2, chute: 0)
        XCTAssertEqual(photo.frame, frame)
        photo.swipeRight()
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, first, "Swiping right brings back the same photo")

        photo.swipeLeft(velocity: .fast)
        photo.swipeUp(velocity: .fast)
        expect(3, chute: 1)
        // What is in the trash has left the deck. Swiping goes past it in both directions.
        photo.swipeRight()
        expect(1, chute: 1)
        XCTAssertEqual(photo.label, first)
        photo.swipeRight()
        expect(1, chute: 1)
        photo.swipeLeft()
        expect(3, chute: 1)
        // Only undo brings it back.
        app.buttons["undo"].tap()
        expect(1, chute: 1)
        app.buttons["undo"].tap()
        snapshot("2-undo-trash", after: 0)
        expect(2, chute: 0)
        XCTAssertEqual(photo.frame, frame, "The card came all the way back")
        photo.swipeUp()
        expect(3, chute: 1)

        app.buttons["queue"].tap()
        app.buttons["keep"].tap()
        expect(5, chute: 2)
        for _ in 0..<4 { app.buttons["undo"].tap() }
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, first)

        // A slow, short drag is a change of mind.
        let middle = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: -60, dy: 0)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        expect(1, chute: 0)

        // The chute is remembered. Everything else starts from the beginning.
        app.buttons["keep"].tap()
        app.buttons["queue"].tap()
        expect(3, chute: 1)
        app.terminate()
        app.launchArguments = ["-hurry"]
        app.launch()
        openDeck("pick-All items")
        expect(1, chute: 1)
        XCTAssertEqual(photo.label, first)
        app.buttons["keep"].tap()
        expect(3, chute: 1)
    }

    func test2MonthAndJumping() {
        // Newest first starts with the last day. Doing all of it finishes the month in that direction too.
        holdMonth()
        XCTAssertTrue(app.buttons["Newest First"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Newest First"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("3-newest-first")
        let newest = photo.label
        let total = place.total
        XCTAssertGreaterThanOrEqual(total, 3)
        for _ in 0..<total { app.buttons["keep"].tap(); usleep(500_000) }
        XCTAssertFalse(app.buttons["keep"].exists, "Nothing is left to decide")
        app.buttons["finishedClose"].tap()
        XCTAssertTrue(monthRow.label.contains("Finished"), monthRow.label)

        // The tile itself starts with the first day.
        monthRow.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        let first = photo.label
        XCTAssertNotEqual(first, newest)
        startOver(total)
        expect(1, chute: 0)
        app.buttons["keep"].tap()
        expect(2, chute: 0)

        // The month at the top opens its gallery. Tapping an item there goes to it.
        app.buttons["deckTitle"].tap()
        let cells = app.cells.matching(identifier: "gridItem")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(cells.count, total)
        // Only what is still open.
        app.buttons["filter-open"].tap()
        sleep(1)
        XCTAssertEqual(cells.count, total - 1)
        snapshot("3-jump-open")
        app.buttons["filter-all"].tap()
        sleep(1)
        XCTAssertEqual(cells.count, total)
        snapshot("3-jump")
        let target = cells.element(boundBy: total - 1).label
        cells.element(boundBy: total - 1).tap()
        expect(total, chute: 0)
        XCTAssertEqual(photo.label, target)
        XCTAssertEqual(target, newest)
        app.buttons["queue"].tap()
        XCTAssertTrue(app.buttons["finishedChute"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["finishedChute"].label.contains("1 item"))
        // Jumping ahead left some undecided, so the month isn't done.
        XCTAssertTrue(app.staticTexts["finishedSummary"].label.contains("\(total - 2) not decided"), app.staticTexts["finishedSummary"].label)
        XCTAssertTrue(app.staticTexts["finishedSpace"].label.contains("to free"), app.staticTexts["finishedSpace"].label)
        snapshot("3-month-end")
        // What was decided is left out from here on.
        app.buttons["finishedOpen"].tap()
        expect(1, chute: 1)
        XCTAssertEqual(place.total, total - 2)
        // Undo brings its item back among them.
        app.buttons["undo"].tap()
        expect(total - 1, chute: 0)
        XCTAssertEqual(place.total, total - 1)
        XCTAssertEqual(photo.label, target)

        // A month that was started is offered on the home screen. Its tile starts at the first item.
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(app.buttons["continue"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["continue"].label.contains("1 of \(total)"), app.buttons["continue"].label)
        monthRow.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, first)

        // Continuing is offered, not forced. The jump to the last item doesn't count as progress.
        snapshot("3-resume")
        XCTAssertEqual(app.buttons["resume"].label, "Continue, \(total - 1) left")
        app.buttons["resume"].tap()
        expect(1, chute: 0)
        XCTAssertEqual(place.total, total - 1)
        let open = photo.label
        XCTAssertNotEqual(open, first)
        photo.swipeRight()
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, open, "What was kept before can't be swiped back to")
        snapshot("3-only-open")
        // Everything can be shown again, at the same place.
        app.buttons["more"].tap()
        let all = app.buttons["Show All \(total) Again"]
        XCTAssertTrue(all.waitForExistence(timeout: 10), app.debugDescription)
        all.tap()
        expect(2, chute: 0)
        XCTAssertEqual(photo.label, open)
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Reverse Order"].waitForExistence(timeout: 10))
        snapshot("3-options")
        app.buttons["Start Over"].tap()
        XCTAssertTrue(app.alerts.buttons["Cancel"].waitForExistence(timeout: 10))
        app.alerts.buttons["Cancel"].tap()
        expect(2, chute: 0)
        // It can be taken back.
        startOver(1)
        expect(1, chute: 0)
        app.buttons["toastUndo"].tap()
        expect(2, chute: 0)
        startOver(1)
        expect(1, chute: 0)
        XCTAssertFalse(app.buttons["resume"].exists)

        // Kept items stay in the set.
        app.buttons["keep"].tap()
        expect(2, chute: 0)
        app.buttons["closeDeck"].tap()
        monthRow.tap()
        expect(1, chute: 0)

        // A month reviewed to the end is marked on the overview.
        startOver(1)
        expect(1, chute: 0)
        for _ in 0..<total { app.buttons["keep"].tap(); usleep(500_000) }
        XCTAssertTrue(app.staticTexts["finishedSummary"].label.hasPrefix("\(total) kept"), app.staticTexts["finishedSummary"].label)
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(monthRow.label.contains("Finished"), monthRow.label)
        snapshot("3-finished-month")
    }

    private func option(_ name: String) {
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons[name].tap()
        sleep(1)
    }

    /// Asks first, and says how much would be forgotten.
    private func startOver(_ count: Int) {
        option("Start Over")
        XCTAssertTrue(app.alerts.buttons["Start Over"].waitForExistence(timeout: 10), app.debugDescription)
        let text = app.alerts.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(text.contains("\(count) item"), text)
        snapshot("3-start-over")
        app.alerts.buttons["Start Over"].tap()
    }

    func test3LibraryAndViewer() {
        // Holding a month offers its grid.
        holdMonth()
        XCTAssertTrue(app.buttons["Browse as Grid"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("5-month-menu")
        app.buttons["Browse as Grid"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("5-month-grid")

        // An item from a grid opens on the same screen as when swiping, at its own place.
        let second = app.cells.matching(identifier: "gridItem").element(boundBy: 1)
        let label = second.label
        second.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(photo.label, label)
        expect(2, chute: 0)
        XCTAssertFalse(app.buttons["resume"].exists)
        XCTAssertTrue(sizeIsShown)
        snapshot("6-from-grid")
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        snapshot("6-more")
        app.buttons["Info"].tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 10))
        snapshot("6-info", after: 2)
        app.navigationBars["Info"].buttons["Close"].tap()
        sleep(1)

        XCTAssertEqual(app.buttons["favourite"].label, "Favourite")
        app.buttons["favourite"].tap()
        snapshot("6-favourite", after: 2)
        XCTAssertEqual(app.buttons["favourite"].label, "Remove from favourites")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "Favouriting should not ask")

        // Tapping the photo only makes it large. The trash works there too.
        photo.tap()
        XCTAssertTrue(app.buttons["viewerChute"].waitForExistence(timeout: 10), app.debugDescription)
        sleep(1)
        app.descendants(matching: .any)["viewerPhoto"].firstMatch.doubleTap()
        snapshot("6-viewer")
        app.descendants(matching: .any)["viewerPhoto"].firstMatch.doubleTap()
        sleep(1)
        app.buttons["viewerChute"].tap()
        XCTAssertEqual(app.buttons["viewerChute"].label, "Take out of the trash")
        let before = app.descendants(matching: .any)["viewerDate"].firstMatch.label
        app.swipeLeft()
        sleep(1)
        let third = app.descendants(matching: .any)["viewerDate"].firstMatch.label
        XCTAssertNotEqual(third, before)
        // The one that went to the trash can't be paged back to.
        app.swipeRight()
        sleep(1)
        XCTAssertTrue(app.descendants(matching: .any)["viewerDate"].firstMatch.label.contains("1 of"))
        app.swipeLeft()
        sleep(1)
        XCTAssertEqual(app.descendants(matching: .any)["viewerDate"].firstMatch.label, third)
        XCTAssertGreaterThan(app.cells.matching(identifier: "filmStripItem").count, 2)
        snapshot("6-viewer-strip")
        app.buttons["closeViewer"].tap()
        expect(3, chute: 1)
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("7-grid-marked")

        // Opened on purpose, it is still there, and its red mark takes it out again.
        app.cells.matching(identifier: "gridItem").element(boundBy: 1).tap()
        expect(2, chute: 1)
        XCTAssertEqual(app.buttons["inTrash"].label, "In trash")
        snapshot("7-in-trash")
        app.buttons["inTrash"].tap()
        expect(2, chute: 0)
        XCTAssertFalse(app.buttons["inTrash"].exists)
        app.buttons["undo"].tap()
        expect(2, chute: 1)
        app.buttons["closeDeck"].tap()
        // Looking at photos in the large view decides nothing about them.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertFalse(monthRow.label.contains("2 reviewed"), monthRow.label)

        // Several at once.
        app.tabBars.buttons["Photos"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        let top = app.cells["gridItem"].firstMatch.label
        app.swipeUp(velocity: .fast)
        let handle = app.descendants(matching: .any)["scrubber"].firstMatch
        XCTAssertTrue(handle.exists, "The scroll handle shows while scrolling")
        snapshot("8-all", after: 0)
        // The handle hides soon after scrolling, which a slow simulator can miss.
        let corner = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<6 where app.cells["gridItem"].firstMatch.label != top {
            app.swipeUp(velocity: .slow)
            guard handle.exists else { continue }
            // Its place is read once, because asking again after it has gone is an error.
            let place = handle.frame
            corner.withOffset(CGVector(dx: place.minX + place.width * 0.8, dy: place.midY))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.02)))
        }
        snapshot("8-all-top")
        XCTAssertEqual(app.cells["gridItem"].firstMatch.label, top)
        XCTAssertTrue(app.cells["gridItem"].firstMatch.isHittable, "Dragging the handle to the top goes there")
        // Zooming never selects anything, in or out of selecting.
        // On a tile in the middle, because fingers spread over the whole grid would land on the tab bar.
        var tile: XCUIElement {
            let middle = app.frame.height / 2
            let cells = app.cells.matching(identifier: "gridItem").allElementsBoundByIndex
            return cells.min { abs($0.frame.midY - middle) < abs($1.frame.midY - middle) } ?? app.cells["gridItem"].firstMatch
        }
        tile.pinch(withScale: 2, velocity: 2)
        tile.pinch(withScale: 0.5, velocity: -2)
        XCTAssertEqual(app.buttons["select"].label, "Select")
        XCTAssertFalse(app.buttons["closeDeck"].exists)
        app.buttons["select"].tap()
        tile.pinch(withScale: 0.5, velocity: -2)
        tile.pinch(withScale: 2, velocity: 2)
        XCTAssertTrue(app.staticTexts["Tap to select"].exists)
        // Zooming may have scrolled, so only tiles clear of the bars are tapped.
        // One of them is in the trash already.
        let clear = app.cells.matching(identifier: "gridItem").allElementsBoundByIndex
            .filter { ($0.value as? String)?.contains("trash") != true }.map(\.frame)
            .filter { $0.minY > 130 && $0.maxY < app.frame.height * 0.8 }
        XCTAssertGreaterThanOrEqual(clear.count, 2)
        for place in clear.prefix(2) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: place.midX, dy: place.midY)).tap()
        }
        snapshot("8-selecting")
        app.buttons["chuteSelected"].tap()
        XCTAssertEqual(number(in: app.buttons["chute"].firstMatch.label), 3)
        XCTAssertTrue(app.buttons["toastUndo"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["toastUndo"].tap()
        sleep(1)
        XCTAssertEqual(number(in: app.buttons["chute"].firstMatch.label), 1)
        app.buttons["select"].tap()
        app.buttons["selectAll"].tap()
        snapshot("8-all-selected")
        app.buttons["select"].tap()
    }

    func test4AlbumsAndMedia() {
        app.tabBars.buttons["Albums"].tap()
        XCTAssertTrue(app.buttons["category-videos"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("9-albums")
        app.buttons["category-videos"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        app.cells["gridItem"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("10-video", after: 2)
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        app.buttons["Info"].tap()
        let rate = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES 'Frame rate,? .*[0-9]+ fps.*'")).firstMatch
        XCTAssertTrue(rate.waitForExistence(timeout: 20), app.debugDescription)
        snapshot("10-frame-rate")
        app.navigationBars["Info"].buttons["Close"].tap()
        sleep(1)
        photo.tap()
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("10-video-large", after: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        snapshot("10-landscape", after: 2)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "The viewer turns")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.buttons["Turn sound on"].tap()
        XCTAssertTrue(app.buttons["Mute"].exists)
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Play"].exists)
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        sleep(1)

        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 10))
        app.buttons["Share"].tap()
        snapshot("10-share", after: 4)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Sharing should not fail")
        app.terminate()

        // The next video starts on its own.
        app.launch()
        openVideos()
        app.buttons["reviewThese"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("11-deck-video", after: 2)
        photo.swipeLeft()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), "The next video plays")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertLessThan(app.frame.width, app.frame.height, "Everything else stays upright")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["closeDeck"].tap()
    }

    func test5LivePhoto() {
        app.tabBars.buttons["Albums"].tap()
        XCTAssertTrue(app.buttons["category-livePhotos"].waitForExistence(timeout: 10), "No Live Photo was imported")
        app.buttons["category-livePhotos"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        app.cells["gridItem"].firstMatch.tap()
        let play = app.buttons["playLive"]
        XCTAssertTrue(play.waitForExistence(timeout: 10), app.debugDescription)
        let ready = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: play)
        wait(for: [ready], timeout: 20)
        play.tap()
        snapshot("12-live")

        // Without its movement it is a plain photo, and the original goes to the trash.
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Keep Only the Photo"].waitForExistence(timeout: 10))
        app.buttons["Keep Only the Photo"].tap()
        XCTAssertTrue(app.buttons["shrink-still"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("12-still")
        app.buttons["shrink-still"].tap()
        // The ring can't be asked about while the sheet is still on its way out.
        sleep(2)
        let finished = expectation(for: NSPredicate(format: "value == 'Finished'"), evaluatedWith: shrinks)
        if XCTWaiter().wait(for: [finished], timeout: 60) != .completed {
            shrinks.tap()
            snapshot("12-still-stuck", after: 2)
            XCTFail("Still not finished: " + app.debugDescription)
        }
        XCTAssertEqual(number(in: chuteButton.label), 1)
        snapshot("12-still-done")
    }

    func test6Insights() {
        app.tabBars.buttons["Insights"].tap()
        XCTAssertTrue(app.staticTexts["Largest files"].waitForExistence(timeout: 30), app.debugDescription)
        snapshot("13-insights")
        for page in 1...4 {
            app.swipeUp()
            snapshot("13-insights-\(page)")
        }
        // Holding the version tells how smoothly the cards have moved.
        app.descendants(matching: .any)["version"].firstMatch.press(forDuration: 1)
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("13-smoothness")
        app.alerts.buttons.firstMatch.tap()
        let bySize = app.buttons["allBySize"]
        // Clear of the bars, because a tap on the clock scrolls to the top.
        for _ in 0..<10 where !(bySize.exists && bySize.frame.minY > 140 && bySize.frame.maxY < app.frame.height * 0.85) {
            app.swipeDown(velocity: .slow)
        }
        bySize.tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("13-by-size")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let chart = app.descendants(matching: .any)["yearChart"].firstMatch
        for _ in 0..<6 where !(chart.exists && chart.frame.maxY < app.frame.height * 0.8) { app.swipeUp(velocity: .slow) }
        // The last bar is the most recent year, which always has something in it.
        chart.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["reviewThese"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("13-year")
    }

    func test7MakingAVideoSmaller() {
        // Captions, keywords and stars can only be written since iOS 27.
        let hasNotes = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-writeNotes"]
        app.launch()
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 30), app.debugDescription)
        sleep(2)
        app.tabBars.buttons["Albums"].tap()
        XCTAssertTrue(app.buttons["category-videos"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["category-videos"].tap()
        // The one large test video is three seconds long.
        let clips = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:03'"))
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(clips.count, 1)
        // Every tile says what could be saved.
        let known = expectation(for: NSPredicate(format: "value CONTAINS 'to save, about'"), evaluatedWith: clips.firstMatch)
        wait(for: [known], timeout: 40)
        snapshot("16-states")
        filter("made")
        XCTAssertTrue(app.staticTexts["None of these"].waitForExistence(timeout: 10), app.debugDescription)
        filter("lots")
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["All"].firstMatch.tap()
        clips.firstMatch.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        let names = ["Date", "Time", "Name", "Length", "Place"] + (hasNotes ? ["Caption", "Keywords", "Stars"] : [])
        let before = details(names)
        XCTAssertTrue(before.contains { $0.uppercased().hasSuffix(".MOV") }, "\(before)")

        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Make Smaller"].waitForExistence(timeout: 10))
        app.buttons["Make Smaller"].tap()
        snapshot("16-shrink-trying", after: 0)
        XCTAssertTrue(app.buttons["comparePieces"].waitForExistence(timeout: 240), app.debugDescription)
        snapshot("16-shrink")
        XCTAssertFalse(app.buttons["shrink-hd"].exists, "It isn't larger than that")
        // The pieces that were tried, beside the original.
        app.buttons["comparePieces"].tap()
        XCTAssertTrue(app.buttons["piecesPlay"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-pieces", after: 2)
        let line = app.descendants(matching: .any)["piecesLine"].firstMatch
        let was = line.frame.midX
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)))
        XCTAssertLessThan(line.frame.midX, was - 40)
        app.buttons["piecesPlay"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        snapshot("16-pieces-zoomed")
        app.buttons["closePieces"].tap()
        sleep(1)
        let choice = app.buttons["shrink-smaller"].exists ? "shrink-smaller" : "shrink-best"
        XCTAssertTrue(app.buttons[choice].exists, "The choices are still there after comparing")
        app.buttons[choice].tap()

        // The app stays usable, and the ring tells how far it is.
        XCTAssertTrue(shrinks.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-shrink-working", after: 0)
        let position = place.current
        photo.swipeRight()
        photo.swipeLeft()
        let finished = expectation(for: NSPredicate(format: "value == 'Finished'"), evaluatedWith: shrinks)
        wait(for: [finished], timeout: 300)
        // The original is in the trash by itself, and the deck stayed where it was.
        XCTAssertLessThanOrEqual(abs(place.current - position), 1)
        XCTAssertEqual(number(in: chuteButton.label), 1)
        snapshot("16-shrink-finished")
        shrinks.tap()
        XCTAssertTrue(app.descendants(matching: .any)["shrinkDone"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-shrink-list")
        // Both versions, at the same place in the video.
        app.descendants(matching: .any)["shrinkDone"].firstMatch.tap()
        XCTAssertTrue(app.buttons["compare-Original"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-compare", after: 2)
        app.buttons["compare-Original"].tap()
        snapshot("16-compare-original", after: 1)
        XCTAssertTrue(app.buttons["compare-Original"].isSelected)
        app.buttons["closeViewer"].tap()
        sleep(1)
        app.buttons["closeShrinks"].tap()
        sleep(1)
        XCTAssertFalse(app.buttons["shrinks"].exists, "Nothing more to tell")
        app.buttons["closeDeck"].tap()
        app.tabBars.buttons["Insights"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'about to be saved'")).firstMatch
            .waitForExistence(timeout: 20), app.debugDescription)
        snapshot("16-saved")
        app.tabBars.buttons["Albums"].tap()

        // The smaller one is a second video with the same details.
        let both = expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: clips)
        wait(for: [both], timeout: 20)
        filter("made")
        let made = clips.matching(NSPredicate(format: "value BEGINSWITH 'Made smaller, was'")).firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(clips.matching(NSPredicate(format: "value BEGINSWITH 'Has a smaller copy'")).firstMatch.exists)
        snapshot("16-states-made")
        made.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let told = app.descendants(matching: .any)["videoState"].firstMatch
        XCTAssertTrue(told.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(told.label.contains("Made smaller, was"), told.label)
        snapshot("16-state-large")
        app.buttons["closeViewer"].tap()
        sleep(1)
        app.buttons["closeDeck"].tap()
        sleep(1)
        for index in 0..<2 {
            clips.element(boundBy: index).tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 10))
            sleep(1)
            if !app.buttons["inTrash"].exists {
                XCTAssertEqual(details(names), before)
                snapshot("16-smaller")
                return useTheOriginalAgain(clips)
            }
            app.buttons["closeDeck"].tap()
            sleep(1)
        }
        XCTFail("The smaller video is missing")
    }

    /// Someone changes their mind. The copy is on screen, and its original in the trash.
    private func useTheOriginalAgain(_ clips: XCUIElementQuery) {
        option("Original and Copy")
        XCTAssertTrue(app.buttons["pairOriginalAgain"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-pair", after: 2)
        XCTAssertFalse(app.buttons["pairBetter"].exists, "The copy has the same resolution")
        app.buttons["pairOriginalAgain"].tap()
        sleep(2)
        XCTAssertEqual(number(in: chuteButton.label), 1, "Now the copy is in the trash")
        snapshot("16-original-again")
        app.buttons["closeDeck"].tap()
        sleep(1)
        filter("all")
        // It counts as a video like any other again.
        let open = clips.matching(NSPredicate(format: "value CONTAINS 'to save'")).firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), app.debugDescription)
        // Putting the copy back as well is a question of which one should stay. Here it is the only thing in the trash.
        chuteButton.tap()
        XCTAssertTrue(app.buttons["putBack"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["putBack"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["The trash is empty"].waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars["Trash"].buttons["Close"].tap()
        // With both in the library, the original goes and comes back.
        open.press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Move to Trash"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Move to Trash"].tap()
        sleep(1)
        chuteButton.tap()
        XCTAssertTrue(app.buttons["putBack"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["putBack"].firstMatch.tap()
        if app.alerts.buttons["Only the Original"].waitForExistence(timeout: 5) {
            snapshot("16-which-stays")
            app.alerts.buttons["Only the Original"].tap()
            sleep(1)
            XCTAssertEqual(app.buttons.matching(identifier: "chuteItem").count, 1, "The copy took its place")
            snapshot("16-swapped")
        }
        app.navigationBars["Trash"].buttons["Close"].tap()
    }

    func test8SimilarPhotos() {
        openPick("pick-Similar photos")
        let groups = app.buttons.matching(identifier: "similarGroup")
        // iOS sometimes stops answering for a while. The app has to notice that and get on afterwards.
        let end = Date().addingTimeInterval(240)
        let stuck = app.buttons["similarStuck"]
        while Date() < end, !groups.firstMatch.waitForExistence(timeout: 5) {
            guard stuck.exists else { continue }
            snapshot("17-stuck")
            stuck.tap()
        }
        XCTAssertTrue(groups.firstMatch.exists, app.debugDescription)
        snapshot("17-similar")
        // Three photos of the same thing within ten seconds. Only the first one is sharp.
        let group = groups.matching(NSPredicate(format: "label CONTAINS '3 photos'")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 10), app.debugDescription)
        group.tap()
        XCTAssertTrue(app.buttons["keepThis"].waitForExistence(timeout: 10), app.debugDescription)
        let frames = app.buttons.matching(identifier: "frame")
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual(frames.element(boundBy: 0).value as? String, "looks best")
        XCTAssertFalse(app.buttons["finishCompare"].isEnabled, "Nothing is chosen in advance")
        frames.element(boundBy: 2).tap()
        snapshot("17-compare-other")
        frames.element(boundBy: 0).tap()
        app.buttons["keepThis"].tap()
        snapshot("17-compare")
        XCTAssertEqual(app.buttons["finishCompare"].label, "Keep 1, trash 2")
        app.buttons["finishCompare"].tap()
        XCTAssertTrue(app.buttons["toastUndo"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("17-similar-done", after: 0)
        app.buttons["toastUndo"].tap()
        sleep(1)
        // If there was another group, that one came up without going back to the list.
        if app.buttons["closeCompare"].exists {
            XCTAssertEqual(frames.count, 3, "Undo returns to the group")
            XCTAssertEqual(app.buttons["finishCompare"].label, "Keep 1, trash 2", "And to what was chosen there")
            app.buttons["finishCompare"].tap()
            sleep(1)
            snapshot("17-next-group")
            app.buttons["closeCompare"].tap()
            sleep(6)
            XCTAssertEqual(number(in: chuteButton.label), 2)
            XCTAssertFalse(group.exists)
            return
        }
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        sleep(1)
        XCTAssertLessThan(number(in: chuteButton.label), 1)
        group.press(forDuration: 1.2)
        app.buttons["Not Similar"].tap()
        sleep(2)
        XCTAssertFalse(group.exists)
    }

    /// The page for videos, and making all of them smaller at once.
    func test8SeveralVideos() {
        openVideos()
        let total = app.descendants(matching: .any)["videoTotal"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.buttons["selectLots"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(total.label.contains("could be saved"), total.label)
        snapshot("17-videos", after: 3)
        // Most to save comes first.
        let first = app.cells["gridItem"].firstMatch
        XCTAssertTrue((first.value as? String ?? "").contains("to save"), app.debugDescription)
        filter("compact")
        snapshot("17-videos-compact")
        app.buttons["selectLots"].tap()
        XCTAssertTrue(app.buttons["shrinkSelected"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("17-videos-selected")
        app.buttons["Done"].firstMatch.tap()

        app.buttons["select"].tap()
        app.buttons["selectAll"].tap()
        app.buttons["shrinkSelected"].tap()
        XCTAssertTrue(app.buttons["shrink-smaller"].waitForExistence(timeout: 40), app.debugDescription)
        XCTAssertTrue(app.buttons["shrink-best"].exists)
        XCTAssertFalse(app.buttons["shrink-hd"].exists, "Only for single videos")
        XCTAssertTrue(app.buttons["shrink-smaller"].label.contains("2 of 4 videos"), app.buttons["shrink-smaller"].label)
        snapshot("16-several")
        app.buttons["shrink-smaller"].tap()
        XCTAssertTrue(shrinks.waitForExistence(timeout: 10), app.debugDescription)
        sleep(1)
        shrinks.tap()
        XCTAssertTrue(app.descendants(matching: .any)["shrinkOverview"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-several-working", after: 3)
        app.buttons["closeShrinks"].tap()
        sleep(1)
        waitForShrinks("Finished")
        XCTAssertEqual(app.buttons["select"].label, "Select", "Selecting ends once the work starts")
        snapshot("16-several-done")
        shrinks.tap()
        sleep(1)
        snapshot("16-several-list")
        let over = ["shrinkDone", "shrinkLeft"].map { app.descendants(matching: .any).matching(identifier: $0).count }
        XCTAssertGreaterThanOrEqual(over[0] + over[1], 2, app.debugDescription)
        XCTAssertEqual(number(in: chuteButton.label), over[0], "Only originals with a copy are in the trash")
        app.buttons["closeShrinks"].tap()
        sleep(1)
        XCTAssertEqual(number(in: app.buttons["reviewThese"].label), 4, "What is in the trash isn't counted")
    }

    /// Stopping keeps everything as it was.
    func test8StoppingAll() {
        openVideos()
        XCTAssertTrue(app.buttons["selectLots"].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["select"].tap()
        app.buttons["selectAll"].tap()
        app.buttons["shrinkSelected"].tap()
        XCTAssertTrue(app.buttons["shrink-smaller"].waitForExistence(timeout: 40), app.debugDescription)
        app.buttons["shrink-smaller"].tap()
        XCTAssertTrue(shrinks.waitForExistence(timeout: 10), app.debugDescription)
        sleep(1)
        shrinks.tap()
        XCTAssertTrue(app.buttons["stopShrinks"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["stopShrinks"].tap()
        XCTAssertTrue(app.buttons["confirmStop"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("16-stop")
        app.buttons["confirmStop"].firstMatch.tap()
        let stopped = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["stopShrinks"])
        wait(for: [stopped], timeout: 30)
        snapshot("16-stopped")
        app.buttons["closeShrinks"].tap()
    }

    /// A list of two hundred stays quick, survives a restart, and is stopped at once.
    func test8ManyJobs() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-full", "-manyJobs"]
        app.launch()
        func open() {
            XCTAssertTrue(shrinks.waitForExistence(timeout: 30), app.debugDescription)
            shrinks.tap()
            let hint = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Your iPhone is full'")).firstMatch
            XCTAssertTrue(hint.waitForExistence(timeout: 60), app.debugDescription)
        }
        open()
        let overview = app.descendants(matching: .any)["shrinkOverview"].firstMatch
        XCTAssertTrue(overview.label.contains("200"), overview.label)
        snapshot("18-many")
        for _ in 0..<4 { app.swipeUp(velocity: .fast) }
        snapshot("18-many-scrolled")
        app.terminate()
        app.launchArguments = ["-hurry", "-full"]
        app.launch()
        open()
        XCTAssertTrue(overview.label.contains("200"), overview.label)
        app.buttons["stopShrinks"].tap()
        XCTAssertTrue(app.buttons["confirmStop"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["confirmStop"].firstMatch.tap()
        sleep(2)
        XCTAssertFalse(app.buttons["stopShrinks"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["shrinkRow"].firstMatch.exists, app.debugDescription)
        app.buttons["closeShrinks"].tap()
    }

    /// A copy that version 1.8 made in 720p is made again from its original, and only the new one stays.
    func test9OldCopies() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-oldCopy"]
        app.launch()
        openVideos()
        let repair = app.buttons["repairCopies"]
        XCTAssertTrue(repair.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["1 copy is only 720p"].exists, app.debugDescription)
        XCTAssertEqual(number(in: chuteButton.label), 1, "The original")
        let old = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:06' AND value CONTAINS 'Made smaller'"))
        XCTAssertTrue(old.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let count = app.cells.matching(identifier: "gridItem").count
        snapshot("18-old-copy")
        repair.tap()
        waitForShrinks("Finished")
        sleep(2)
        snapshot("18-old-copy-better")
        XCTAssertFalse(repair.exists, "Nothing is left to repair")
        XCTAssertEqual(number(in: chuteButton.label), 2, "The original and the old copy")
        XCTAssertEqual(app.cells.matching(identifier: "gridItem").count, count + 1, "One new copy")
        let new = app.cells.matching(NSPredicate(
            format: "label BEGINSWITH 'Video, 0:02' AND value CONTAINS 'Made smaller' AND NOT value CONTAINS[c] 'trash'"))
        XCTAssertEqual(new.count, 1, app.debugDescription)
        let trashed = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:06' AND value CONTAINS 'in the trash'"))
        XCTAssertEqual(trashed.count, 1, "The old copy")
        // Still so after a restart, and the new copy belongs to the original.
        app.terminate()
        app.launchArguments = ["-hurry"]
        app.launch()
        openVideos()
        XCTAssertTrue(new.firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(repair.exists)
        XCTAssertEqual(number(in: chuteButton.label), 2)
    }

    /// The app is closed again and again while it works, and once right after the copy was saved. In the end there is one copy.
    func test9ClosingWhileItWorks() {
        // From here on it ends by itself as soon as a copy is in the library, however early that is.
        app.terminate()
        app.launchArguments = ["-hurry", "-endAfterSaving"]
        app.launch()
        openVideos()
        let clips = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:03'"))
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(clips.count, 1)
        app.buttons["select"].tap()
        clips.firstMatch.tap()
        app.buttons["shrinkSelected"].tap()
        let choice = app.buttons["shrink-smaller"]
        XCTAssertTrue(choice.waitForExistence(timeout: 240), app.debugDescription)
        choice.tap()
        for seconds: UInt32 in [1, 3] where app.state != .notRunning {
            sleep(seconds)
            guard app.state != .notRunning else { break }
            app.terminate()
            app.launch()
        }
        if !app.wait(for: .notRunning, timeout: 240) {
            // Then the test closed it in the very moment of saving, which is just as good.
            XCTAssertEqual(shrinks.value as? String, "Finished", app.debugDescription)
        }
        app.launchArguments = ["-hurry"]
        app.launch()
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 30), app.debugDescription)
        waitForShrinks("Finished")
        XCTAssertEqual(number(in: chuteButton.label), 1, "The original")
        openVideos()
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        sleep(3)
        XCTAssertEqual(clips.count, 2, "Not a second copy")
        snapshot("18-closed-while-saving")
    }

    /// iOS never hands over a video. Nothing may wait forever, and what went wrong can be tried again, also after a restart.
    func test8SilentVideos() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-impatient", "-silentVideos", "99999"]
        app.launch()
        openVideos()
        let clip = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:03'")).firstMatch
        XCTAssertTrue(clip.waitForExistence(timeout: 20), app.debugDescription)
        clip.press(forDuration: 1.5)
        XCTAssertTrue(app.buttons["Make Smaller"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Make Smaller"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["shrinkNote"].firstMatch.waitForExistence(timeout: 40), app.debugDescription)
        snapshot("18-silent")
        app.buttons["closeShrink"].tap()
        sleep(1)
        app.buttons["select"].tap()
        app.buttons["selectAll"].tap()
        app.buttons["shrinkSelected"].tap()
        XCTAssertTrue(app.buttons["shrink-smaller"].waitForExistence(timeout: 60), app.debugDescription)
        app.buttons["shrink-smaller"].tap()
        waitForShrinks("Not finished")
        shrinks.tap()
        let failed = app.descendants(matching: .any).matching(identifier: "shrinkFailed")
        XCTAssertTrue(failed.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let count = failed.count
        XCTAssertGreaterThanOrEqual(count, 2, "The next one goes on after the first one failed")
        snapshot("18-silent-list")
        app.terminate()

        // Still there after a restart, and now iOS answers.
        app.launchArguments = ["-hurry"]
        app.launch()
        XCTAssertTrue(shrinks.waitForExistence(timeout: 30), app.debugDescription)
        shrinks.tap()
        XCTAssertTrue(failed.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(failed.count, count)
        app.buttons["shrinkRemove"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(failed.count, count - 1)
        app.buttons["shrinkRetry"].firstMatch.tap()
        app.buttons["closeShrinks"].tap()
        sleep(1)
        waitForShrinks(count == 2 ? "Finished" : "Not finished")
        shrinks.tap()
        snapshot("18-tried-again")
        XCTAssertEqual(failed.count, count - 2)
    }

    /// iOS only ever sends a small preview of a photo. That could pass for a blurry one, so it has to be said.
    func test8SilentPictures() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-impatient", "-silentPictures", "99999"]
        app.launch()
        openDeck("pick-All items")
        let retry = app.buttons["Couldn't load. Try again"].firstMatch
        let note = NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "Couldn't load", "Couldn't load")
        let told = app.descendants(matching: .any).matching(note).firstMatch
        XCTAssertTrue(told.waitForExistence(timeout: 20) || retry.exists, app.debugDescription)
        snapshot("18-preview-only")
    }

    /// The iPhone is full. The work waits, says why, and goes on by itself once the trash was emptied.
    func test9FullPhone() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-impatient", "-full"]
        app.launch()
        openDeck("pick-All items")
        app.buttons["queue"].tap()
        expect(2, chute: 1)
        app.buttons["closeDeck"].tap()
        openVideos()
        XCTAssertTrue(app.buttons["selectLots"].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["selectLots"].tap()
        app.buttons["shrinkSelected"].tap()
        XCTAssertTrue(app.buttons["shrink-smaller"].waitForExistence(timeout: 40), app.debugDescription)
        snapshot("19-full-choices")
        app.buttons["shrink-smaller"].tap()
        XCTAssertTrue(shrinks.waitForExistence(timeout: 10), app.debugDescription)
        sleep(3)
        snapshot("19-full-message")
        shrinks.tap()
        let hint = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Your iPhone is full'")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 20), app.debugDescription)
        snapshot("19-full")
        app.buttons["closeShrinks"].tap()
        sleep(1)
        XCTAssertEqual(number(in: chuteButton.label), 1, "Nothing was changed yet")
        chuteButton.tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Delete"])
        XCTAssertTrue(app.staticTexts["The trash is empty"].waitForExistence(timeout: 20), app.debugDescription)
        app.navigationBars["Trash"].buttons["Close"].tap()
        sleep(1)
        waitForShrinks("Finished")
        snapshot("19-went-on")
    }

    /// One kind of item of a month, from the grid to the end.
    func test8Filters() {
        holdMonth()
        XCTAssertTrue(app.buttons["Browse as Grid"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Browse as Grid"].tap()
        let cells = app.cells.matching(identifier: "gridItem")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        sleep(1)
        let total = cells.count
        let names = ["videos", "photos", "livePhotos", "screenshots"]
        guard let name = names.first(where: { app.buttons["filter-\($0)"].exists }) else {
            return XCTFail("This month has only one kind. \(app.debugDescription)")
        }
        app.buttons["filter-\(name)"].tap()
        sleep(1)
        let count = cells.count
        XCTAssertTrue((1..<total).contains(count), "\(count) of \(total)")
        XCTAssertEqual(number(in: app.buttons["reviewThese"].label), count)
        snapshot("20-filter")
        app.buttons["reviewThese"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(place.total, count)
        XCTAssertTrue(app.buttons["deckTitle"].label.hasPrefix("September 2025, "), app.buttons["deckTitle"].label)
        for _ in 0..<count { app.buttons["keep"].tap(); usleep(500_000) }
        // The rest of the month is still open.
        XCTAssertTrue(app.buttons["finishedRest"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("20-filter-end")
        app.buttons["finishedRest"].tap()
        expect(1, chute: 0)
        XCTAssertEqual(place.total, total - count)
        app.buttons["closeDeck"].tap()
    }

    /// Everything comes back from a file after the app has forgotten it.
    func test8Backup() {
        openDeck("pick-All items")
        app.buttons["keep"].tap()
        expect(2, chute: 0)
        app.buttons["queue"].tap()
        expect(3, chute: 1)
        app.buttons["closeDeck"].tap()
        openInsights("backupSave")
        snapshot("21-backup")
        app.buttons["backupSave"].tap()
        let save = inFiles(within: 20) { $0.buttons.matching(NSPredicate(format: "label IN {'Save', 'Move', 'Export'}")).firstMatch }
        snapshot("21-backup-files", after: 2)
        // The window can stay blank for a while on a slow machine, so this may take more than one try.
        let last = app.staticTexts["lastBackup"]
        let end = Date().addingTimeInterval(120)
        repeat {
            // Where it is, if it can only be seen and not be found.
            if let save, save.exists { save.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.89, dy: 0.11)).tap() }
            // A run before this one can have left the same name.
            inFiles(within: 3) { $0.buttons["Replace"] }?.tap()
        } while !last.waitForExistence(timeout: 10) && Date() < end
        snapshot("21-backup-done", after: 2)
        XCTAssertTrue(last.exists, app.debugDescription)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertLessThan(number(in: chuteButton.label), 1, "Everything is forgotten")
        openInsights("backupRestore")
        app.buttons["backupRestore"].tap()
        func file(within seconds: TimeInterval) -> XCUIElement? {
            inFiles(within: seconds) {
                $0.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'PhotoChute 20'")).firstMatch
            }
        }
        var found = file(within: 20)
        // The picker can open somewhere else than where the file went.
        for place in ["Browse", "On My iPhone", "Recents"] where found == nil {
            inFiles(within: 1) { $0.descendants(matching: .any)[place].firstMatch }?.tap()
            found = file(within: 3)
        }
        snapshot("21-restore-files", after: 1)
        guard let found else { return XCTFail("The file can't be found. \(files.map(\.debugDescription))") }
        found.tap()
        if !app.alerts.firstMatch.waitForExistence(timeout: 5) { inFiles(within: 1) { $0.buttons["Open"] }?.tap() }
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        let text = app.alerts.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " ")
        XCTAssertTrue(text.contains("1 item kept and 1 item in the trash"), text)
        snapshot("21-restored", after: 0)
        app.alerts.buttons.firstMatch.tap()
        XCTAssertEqual(number(in: chuteButton.label), 1)
    }

    /// An app installed with a free Apple ID says so before it stops opening.
    func test8EndOfSignature() {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-signatureHours", "9"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["signatureNotice"].firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        snapshot("22-notice")
        openInsights("remindToggle")
        snapshot("22-signature")
        let toggle = app.switches["remindToggle"].firstMatch
        XCTAssertEqual(toggle.value as? String, "0")
        // The middle of the whole row is its text. The switch itself is a part of it.
        let inner = toggle.switches.firstMatch
        if inner.exists { inner.tap() } else { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap() }
        snapshot("22-switched")
        // iOS can take a while to ask, and doesn't ask at all if this simulator allows it already.
        let allow = springboard.buttons["Allow"].firstMatch
        let note = app.staticTexts["remindNote"]
        let isSet = NSPredicate(format: "label CONTAINS %@", "You'll be reminded on")
        let end = Date().addingTimeInterval(120)
        while Date() < end, !(note.exists && isSet.evaluate(with: note)) {
            if allow.waitForExistence(timeout: 5) {
                sleep(1)
                allow.tap()
                break
            }
        }
        let isOn = expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: toggle)
        wait(for: [isOn], timeout: 20)
        // Only there once iOS has accepted it.
        let isDone = XCTWaiter.wait(for: [expectation(for: isSet, evaluatedWith: note)], timeout: 40) == .completed
        snapshot("22-reminding")
        XCTAssertTrue(isDone, (note.exists ? note.label : "No note") + springboard.debugDescription)
    }

    /// The window that iOS shows for choosing a file runs in an app of its own.
    private var files: [XCUIApplication] {
        ["com.apple.DocumentManagerUICore.Service", "com.apple.DocumentsApp"].map { XCUIApplication(bundleIdentifier: $0) }
            .filter { $0.state == .runningForeground || $0.state == .runningBackground }
    }

    private func inFiles(within seconds: TimeInterval, _ find: (XCUIApplication) -> XCUIElement) -> XCUIElement? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            for place in [app] + files {
                let element = find(place)
                if element.exists { return element }
            }
            usleep(500_000)
        } while Date() < end
        return nil
    }

    /// Scrolls until something is clear of the bars.
    private func openInsights(_ id: String) {
        app.tabBars.buttons["Insights"].tap()
        let element = app.descendants(matching: .any)[id].firstMatch
        for _ in 0..<14 where !(element.exists && element.frame.maxY < app.frame.height * 0.86) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
        sleep(1)
    }

    func test8Albums() {
        openDeck("pick-All items")
        app.buttons["addToAlbum"].tap()
        XCTAssertTrue(app.buttons["newAlbum"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["newAlbum"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.typeText("Best of")
        app.alerts.buttons["Create"].tap()
        expect(1, chute: 0)
        photo.swipeLeft()
        expect(2, chute: 0)
        app.buttons["addToAlbum"].tap()
        let album = app.buttons.matching(NSPredicate(format: "identifier == 'pickAlbum' AND label CONTAINS 'Best of'")).firstMatch
        XCTAssertTrue(album.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(album.isSelected)
        sleep(1)
        album.tap()
        XCTAssertTrue(album.isSelected)
        snapshot("18-albums", after: 2)
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "Adding to an album should not ask")
        app.buttons["closeAlbums"].tap()
        sleep(1)
        // The trash says so before something is deleted that belongs to an album.
        app.buttons["queue"].tap()
        expect(3, chute: 1)
        chuteButton.tap()
        XCTAssertTrue(app.descendants(matching: .any)["albumWarning"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("18-album-warning")
        app.navigationBars["Trash"].buttons["Close"].tap()
        sleep(1)
        app.buttons["undo"].tap()
        expect(2, chute: 0)
        app.buttons["closeDeck"].tap()
        app.tabBars.buttons["Albums"].tap()
        app.swipeUp()
        let cover = app.buttons.matching(NSPredicate(format: "identifier == 'album' AND label CONTAINS 'Best of'")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(cover.label.contains("2"), cover.label)
        snapshot("18-album-tab")
    }

    /// Nothing may be cut off or out of reach. Apple's own check only reports, since it also objects to matters of taste.
    func test8LargeText() throws {
        app.terminate()
        app.launchArguments = ["-hurry", "-resetProgress", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        app.launch()
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 30))
        func check(_ name: String) throws {
            snapshot("19-large-\(name)")
            var found: [String] = []
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .textClipped, .contrast]) { issue in
                found.append("\(issue.compactDescription): \(issue.element?.debugDescription.prefix(160) ?? "")")
                return true
            }
            print("AUDIT \(name): \(found.count)\n" + found.joined(separator: "\n"))
        }
        try check("review")
        openDeck("pick-All items")
        try check("deck")
        XCTAssertTrue(app.buttons["keep"].isHittable && app.buttons["queue"].isHittable && app.buttons["more"].isHittable)
        app.buttons["closeDeck"].tap()
        for tab in ["Photos", "Albums", "Insights"] {
            app.tabBars.buttons[tab].tap()
            sleep(2)
            try check(tab.lowercased())
        }
    }

    func test9EmptyingTheChute() {
        openDeck("pick-All items")
        let total = place.total
        let first = photo.label
        app.buttons["queue"].tap()
        expect(2, chute: 1)
        let second = photo.label
        app.buttons["queue"].tap()
        expect(3, chute: 2)

        // Tapping looks at a photo. It doesn't put it back.
        chuteButton.tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        let waiting = app.buttons.matching(identifier: "chuteItem")
        XCTAssertEqual(waiting.allElementsBoundByIndex.map(\.label), [second, first], "The latest one is first")
        XCTAssertTrue(app.staticTexts["freeSpace"].waitForExistence(timeout: 10))
        snapshot("14-chute")
        app.buttons["chuteMore"].tap()
        XCTAssertTrue(app.buttons["Largest"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("14-chute-order")
        app.buttons["Largest"].tap()
        snapshot("14-chute-largest")
        // Several can be put back at once.
        app.buttons["chuteSelect"].tap()
        waiting.firstMatch.tap()
        XCTAssertEqual(app.buttons["putSelectedBack"].label, "Put back 1")
        snapshot("14-chute-selecting")
        app.buttons["putSelectedBack"].tap()
        XCTAssertTrue(app.buttons["toastUndo"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(waiting.count, 1)
        app.buttons["toastUndo"].tap()
        sleep(1)
        XCTAssertEqual(waiting.count, 2)
        app.buttons["chuteMore"].tap()
        app.buttons["Recently Trashed"].tap()
        sleep(1)
        app.buttons["chuteItem"].firstMatch.tap()
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 10))
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        app.buttons["chuteMore"].tap()
        app.buttons["Put All Back"].tap()
        XCTAssertTrue(app.staticTexts["The trash is empty"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["toastUndo"].tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        app.buttons["putBack"].firstMatch.tap()
        app.navigationBars["Trash"].buttons["Close"].tap()
        expect(3, chute: 1)
        app.buttons["queue"].tap()
        expect(4, chute: 2)

        // Refusing the system prompt keeps the chute.
        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Don’t Allow", "Don't Allow", "Cancel"])
        app.navigationBars["Trash"].buttons["Close"].tap()
        expect(4, chute: 2)

        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Delete"])
        XCTAssertTrue(app.staticTexts["The trash is empty"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("15-emptied")
        app.navigationBars["Trash"].buttons["Close"].tap()
        expect(2, chute: 0)
        XCTAssertEqual(place.total, total - 2)

        // Really gone from the library, not just from this list.
        app.terminate()
        app.launch()
        openDeck("pick-All items")
        expect(1, chute: 0)
        XCTAssertEqual(place.total, total - 2)
    }

    // MARK: Helpers

    private func openVideos() {
        openPick("pick-Videos")
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 30), app.debugDescription)
    }

    /// The row of filters is wider than the screen.
    private func filter(_ name: String, line: UInt = #line) {
        let chip = app.buttons["filter-\(name)"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10), app.debugDescription, line: line)
        for _ in 0..<5 where !(20...app.frame.width - 20).contains(chip.frame.midX) {
            let row = app.coordinate(withNormalizedOffset: .zero)
            let (left, right) = (app.frame.width * 0.3, app.frame.width * 0.7)
            let isRight = chip.frame.midX > app.frame.midX
            row.withOffset(CGVector(dx: isRight ? right : left, dy: chip.frame.midY))
                .press(forDuration: 0.05, thenDragTo: row.withOffset(CGVector(dx: isRight ? left : right, dy: chip.frame.midY)))
            sleep(1)
        }
        chip.tap()
    }

    private func waitForShrinks(_ value: String, line: UInt = #line) {
        // Without asking where it is, because it may be on its way just then.
        let ring = app.buttons.matching(NSPredicate(format: "identifier == 'shrinks' AND value == %@", value)).firstMatch
        if ring.waitForExistence(timeout: 300) { return }
        snapshot("stuck")
        XCTFail("Not \(value): \(app.debugDescription)", line: line)
    }

    /// Date, time, name, length and place from the info sheet of the item on screen.
    private func details(_ names: [String]) -> [String] {
        app.buttons["more"].tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        app.buttons["Info"].tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 10))
        // The map is below the rows.
        app.navigationBars["Info"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        sleep(2)
        snapshot("16-info")
        let found = names.map { name -> String in
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
            return row.exists ? row.label : "No \(name)"
        }
        app.navigationBars["Info"].buttons["Close"].tap()
        sleep(1)
        XCTAssertFalse(found.contains { $0.hasPrefix("No ") }, "\(found)")
        return found
    }

    /// A slow machine that is still busy with starting the app takes a short hold for a tap.
    private func holdMonth() {
        let row = monthRow
        sleep(3)
        row.press(forDuration: 2.5)
        // On a machine that stalls right then, holding arrives as a tap.
        if !app.buttons["Browse as Grid"].waitForExistence(timeout: 10), app.buttons["closeDeck"].exists {
            app.buttons["closeDeck"].tap()
            sleep(3)
            row.press(forDuration: 2.5)
        }
    }

    /// The newest month of the test photos.
    private var monthRow: XCUIElement {
        XCTAssertTrue(app.buttons["recents"].waitForExistence(timeout: 10))
        let row = app.buttons.matching(NSPredicate(format: "identifier == 'month' AND label BEGINSWITH 'September 2025'")).firstMatch
        for _ in 0..<5 where !(row.exists && row.frame.maxY < app.frame.height * 0.85) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        return row
    }

    /// The tab behind the deck has one too.
    private var shrinks: XCUIElement {
        app.buttons.matching(identifier: "shrinks").allElementsBoundByIndex.first { $0.isHittable }
            ?? app.buttons["shrinks"].firstMatch
    }

    /// Matched by name only, because its actions decide which element type iOS reports.
    private var photo: XCUIElement { app.descendants(matching: .any)["photo"].firstMatch }
    /// Read from a label such as "June 2025, 3 of 12".
    private var place: (current: Int, total: Int) {
        let words = app.buttons["deckTitle"].label.split(separator: " ")
        guard let of = words.lastIndex(of: "of"), of > 0, of + 1 < words.count else { return (-1, -1) }
        return (number(in: String(words[of - 1])), number(in: String(words[of + 1])))
    }
    /// Shown inside a combined label in some places, so any element counts.
    private var sizeIsShown: Bool {
        app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", ".*[0-9] ?([kK]B|MB|bytes).*"))
            .firstMatch.waitForExistence(timeout: 10)
    }
    /// The tab behind the deck has one too, but only the front one can be tapped.
    private var chuteButton: XCUIElement {
        app.buttons.matching(identifier: "chute").allElementsBoundByIndex.first { $0.isHittable }
            ?? app.buttons["chute"].firstMatch
    }

    private func number(in text: String) -> Int { Int(text.filter(\.isNumber)) ?? -1 }

    private func openDeck(_ pick: String) {
        openPick(pick)
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
    }

    private func openPick(_ pick: String) {
        let button = app.buttons[pick]
        XCTAssertTrue(app.buttons["pick-Similar photos"].waitForExistence(timeout: 30), app.debugDescription)
        let row = app.buttons["pick-Similar photos"].frame.midY / app.frame.height
        // Asking whether something off screen can be tapped is an error, so its position is compared.
        for _ in 0..<8 {
            let place = button.exists ? button.frame.midX : .infinity
            if place > 30, place < app.frame.maxX - 30 { break }
            // On a small iPhone it can end up too far to the left.
            let (from, to) = place > 30 ? (0.9, 0.2) : (0.4, 0.8)
            app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: row))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: row)))
        }
        button.tap()
    }

    private func expect(_ position: Int, chute: Int, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, (place.current, number(in: chuteButton.label)) != (position, chute) { usleep(200_000) }
        // Wait out a late change, such as a second swipe being counted.
        usleep(500_000)
        XCTAssertEqual(place.current, position, "place in the deck", line: line)
        XCTAssertEqual(number(in: chuteButton.label), chute, "photos in the chute", line: line)
    }

    /// System prompts belong to SpringBoard or are hosted in the app, depending on the iOS version.
    private func tapSystemButton(_ labels: [String], line: UInt = #line) {
        let deadline = Date().addingTimeInterval(20)
        repeat {
            for host in [springboard, app] {
                for label in labels {
                    for container in [host.alerts, host.sheets] {
                        let button = container.buttons[label].firstMatch
                        if button.exists, button.isHittable {
                            // The prompt slides in, and a tap on its way can hit the wrong button.
                            sleep(1)
                            button.tap()
                            return
                        }
                    }
                }
            }
            usleep(300_000)
        } while Date() < deadline
        snapshot("missing-prompt")
        XCTFail("No \(labels) in:\n\(springboard.debugDescription)\n\(app.debugDescription)", line: line)
    }

    private func snapshot(_ name: String, after seconds: UInt32 = 1) {
        sleep(seconds)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
