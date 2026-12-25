import XCTest

/// Runs against the simulator's sample photos plus UITests/Media. Tests run in alphabetical order,
/// and only the last one deletes anything.
final class PhotoChuteUITests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
        app.launchArguments = ["-resetProgress"]
        app.launch()
        if app.buttons["welcomeContinue"].waitForExistence(timeout: 5) {
            snapshot("0-welcome")
            app.buttons["welcomeContinue"].tap()
            tapSystemButton(["Allow Full Access", "Allow Access to All Photos"])
        }
        XCTAssertTrue(app.buttons["latestMonth"].waitForExistence(timeout: 30), app.debugDescription)
    }

    func test1Swiping() {
        snapshot("1-review")
        app.swipeUp()
        snapshot("1-review-months")
        app.swipeDown()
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
        photo.swipeLeft()
        expect(2, chute: 0)
        XCTAssertEqual(photo.frame, frame)
        photo.swipeRight()
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, first, "Swiping right brings back the same photo")

        photo.swipeLeft(velocity: .fast)
        photo.swipeUp(velocity: .fast)
        expect(3, chute: 1)
        // Looking back leaves the chute alone, and swiping up again keeps it there.
        photo.swipeRight()
        expect(2, chute: 1)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'In chute'")).firstMatch.exists)
        snapshot("2-deck-queued")
        photo.swipeUp()
        expect(3, chute: 1)
        // Undo does take the last decision back. This one was only confirmed.
        app.buttons["undo"].tap()
        expect(2, chute: 1)
        app.buttons["undo"].tap()
        expect(2, chute: 0)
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
        app.launchArguments = []
        app.launch()
        openDeck("pick-All items")
        expect(1, chute: 1)
        XCTAssertEqual(photo.label, first)
        app.buttons["keep"].tap()
        expect(3, chute: 1)
    }

    func test2MonthAndJumping() {
        // Latest starts with the newest photo. Doing all of it finishes the month.
        app.buttons["latestMonth"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("3-latest")
        let newest = photo.label
        let total = place.total
        XCTAssertGreaterThanOrEqual(total, 3)
        for _ in 0..<total { app.buttons["keep"].tap(); usleep(500_000) }
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(monthRow.label.contains("Finished"), monthRow.label)

        // The same month in the list starts with its first day.
        monthRow.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        let first = photo.label
        XCTAssertNotEqual(first, newest)
        app.buttons["deckTitle"].tap()
        XCTAssertTrue(app.buttons["deckOptions"].waitForExistence(timeout: 10))
        app.buttons["deckOptions"].tap()
        app.buttons["Start Over"].tap()
        expect(1, chute: 0)
        app.buttons["keep"].tap()
        expect(2, chute: 0)

        // The month at the top opens its gallery. Tapping an item there goes to it.
        app.buttons["deckTitle"].tap()
        let cells = app.cells.matching(identifier: "gridItem")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(cells.count, total)
        snapshot("3-jump")
        let target = cells.element(boundBy: total - 1).label
        cells.element(boundBy: total - 1).tap()
        expect(total, chute: 0)
        XCTAssertEqual(photo.label, target)
        XCTAssertEqual(target, newest)
        app.buttons["queue"].tap()
        XCTAssertTrue(app.staticTexts["1 item in the chute"].waitForExistence(timeout: 10))
        snapshot("3-month-end")
        app.buttons["undo"].tap()
        expect(total, chute: 0)

        // Reviewing a month again starts at its first item.
        app.buttons["closeDeck"].tap()
        monthRow.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        expect(1, chute: 0)
        XCTAssertEqual(photo.label, first)

        // Continuing is offered, not forced. The jump to the last item doesn't count as progress.
        snapshot("3-resume")
        XCTAssertEqual(app.buttons["resume"].label, "Continue at 2 of \(total)")
        app.buttons["resume"].tap()
        expect(2, chute: 0)
        app.buttons["deckTitle"].tap()
        XCTAssertTrue(app.buttons["deckOptions"].waitForExistence(timeout: 10))
        app.buttons["deckOptions"].tap()
        XCTAssertTrue(app.buttons["Reverse Order"].waitForExistence(timeout: 10))
        snapshot("3-options")
        app.buttons["Start Over"].tap()
        expect(1, chute: 0)
        XCTAssertFalse(app.buttons["resume"].exists)

        // A month reviewed to the end is marked on the overview.
        for _ in 0..<total { app.buttons["keep"].tap(); usleep(500_000) }
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(monthRow.label.contains("Finished"), monthRow.label)
        snapshot("3-finished-month")
    }

    func test3LibraryAndViewer() {
        // The first row is the latest month, which has several items.
        let browse = app.buttons["browseMonth"].firstMatch
        for _ in 0..<5 where !(browse.exists && browse.frame.maxY < app.frame.height * 0.8) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(browse.waitForExistence(timeout: 10), app.debugDescription)
        browse.tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("5-month-grid")
        app.cells["gridItem"].firstMatch.tap()

        // One chosen photo: look, favourite, info, chute.
        XCTAssertTrue(app.buttons["viewerChute"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(sizeIsShown)
        snapshot("6-viewer")
        app.buttons["info"].tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 10))
        snapshot("6-info", after: 2)
        app.navigationBars["Info"].buttons["Close"].tap()

        let heart = app.buttons["viewerFavourite"]
        XCTAssertEqual(heart.label, "Favourite")
        heart.tap()
        snapshot("6-favourite", after: 2)
        XCTAssertEqual(app.buttons["viewerFavourite"].label, "Remove from favourites")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "Favouriting should not ask")

        app.buttons["viewerChute"].tap()
        XCTAssertEqual(app.buttons["viewerChute"].label, "In chute")
        let before = app.descendants(matching: .any)["viewerDate"].firstMatch.label
        app.swipeLeft()
        sleep(1)
        XCTAssertNotEqual(app.descendants(matching: .any)["viewerDate"].firstMatch.label, before)

        // The date at the top opens its month, to go straight to another item.
        app.buttons["viewerDate"].tap()
        XCTAssertTrue(app.buttons["closeJump"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("6-viewer-month")
        let first = app.cells.matching(identifier: "gridItem").allElementsBoundByIndex.first { $0.isHittable }
        first?.tap()
        XCTAssertTrue(app.buttons["viewerDate"].waitForExistence(timeout: 10))
        sleep(1)
        XCTAssertEqual(app.buttons["viewerDate"].label, before)
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.buttons["chute"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("7-grid-marked")

        // Several at once.
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        let top = app.cells["gridItem"].firstMatch.label
        app.swipeUp(velocity: .fast)
        let handle = app.descendants(matching: .any)["scrubber"].firstMatch
        XCTAssertTrue(handle.exists, "The scroll handle shows while scrolling")
        snapshot("8-all", after: 0)
        // The handle hides soon after scrolling, which a slow simulator can miss.
        for _ in 0..<4 where app.cells["gridItem"].firstMatch.label != top {
            app.swipeUp()
            handle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.02)))
        }
        snapshot("8-all-top")
        XCTAssertEqual(app.cells["gridItem"].firstMatch.label, top)
        XCTAssertTrue(app.cells["gridItem"].firstMatch.isHittable, "Dragging the handle to the top goes there")
        // Zooming never selects anything, in or out of selecting.
        let grid = app.collectionViews.containing(.cell, identifier: "gridItem").firstMatch
        grid.pinch(withScale: 2, velocity: 2)
        grid.pinch(withScale: 0.5, velocity: -2)
        XCTAssertEqual(app.buttons["select"].label, "Select")
        XCTAssertFalse(app.buttons["closeViewer"].exists)
        app.buttons["select"].tap()
        grid.pinch(withScale: 0.5, velocity: -2)
        grid.pinch(withScale: 2, velocity: 2)
        XCTAssertTrue(app.staticTexts["Tap to select"].exists)
        // Zooming may have scrolled, so only tiles clear of the bars are tapped.
        let clear = app.cells.matching(identifier: "gridItem").allElementsBoundByIndex.map(\.frame)
            .filter { $0.minY > 130 && $0.maxY < app.frame.height * 0.8 }
        XCTAssertGreaterThanOrEqual(clear.count, 2)
        for tile in clear.prefix(2) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: tile.midX, dy: tile.midY)).tap()
        }
        snapshot("8-selecting")
        app.buttons["chuteSelected"].tap()
        XCTAssertEqual(number(in: app.buttons["chute"].firstMatch.label), 3)
    }

    func test4AlbumsAndMedia() {
        app.tabBars.buttons["Library"].tap()
        app.segmentedControls.buttons["Albums"].tap()
        XCTAssertTrue(app.buttons["category-videos"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("9-albums")
        app.buttons["category-videos"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        app.cells["gridItem"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("10-video", after: 2)
        XCUIDevice.shared.orientation = .landscapeLeft
        snapshot("10-landscape", after: 2)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "The viewer turns")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.buttons["Turn sound on"].tap()
        XCTAssertTrue(app.buttons["Mute"].exists)
        app.buttons["Pause"].tap()
        XCTAssertTrue(app.buttons["Play"].exists)

        app.buttons["share"].firstMatch.tap()
        snapshot("10-share", after: 4)
        XCTAssertFalse(app.alerts.firstMatch.exists, "Sharing should not fail")
        app.terminate()

        // The same videos in the deck.
        app.launch()
        openDeck("pick-Longest videos")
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
        app.tabBars.buttons["Library"].tap()
        app.segmentedControls.buttons["Albums"].tap()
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
    }

    func test6Insights() {
        app.tabBars.buttons["Insights"].tap()
        XCTAssertTrue(app.staticTexts["Largest files"].waitForExistence(timeout: 30), app.debugDescription)
        snapshot("13-insights")
        for page in 1...4 {
            app.swipeUp()
            snapshot("13-insights-\(page)")
        }
        let bySize = app.buttons["allBySize"]
        for _ in 0..<6 where !(bySize.exists && bySize.isHittable) { app.swipeDown(velocity: .slow) }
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
        app.tabBars.buttons["Library"].tap()
        app.segmentedControls.buttons["Albums"].tap()
        XCTAssertTrue(app.buttons["category-videos"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["category-videos"].tap()
        // The one large test video is three seconds long.
        let clips = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Video, 0:03'"))
        XCTAssertTrue(clips.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(clips.count, 1)
        clips.firstMatch.tap()
        XCTAssertTrue(app.buttons["shrink"].waitForExistence(timeout: 10))
        let before = details()
        XCTAssertTrue(before.contains { $0.uppercased().hasSuffix(".MOV") }, "\(before)")

        app.buttons["shrink"].tap()
        XCTAssertTrue(app.buttons["shrink-balanced"].waitForExistence(timeout: 30), app.debugDescription)
        snapshot("16-shrink")
        app.buttons["shrink-balanced"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["shrinkDone"].firstMatch.waitForExistence(timeout: 120), app.debugDescription)
        snapshot("16-shrink-done")
        app.buttons["closeShrink"].tap()
        XCTAssertEqual(app.buttons["viewerChute"].label, "In chute")
        app.buttons["closeViewer"].tap()

        // The smaller one is a second video with the same details.
        let both = expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: clips)
        wait(for: [both], timeout: 20)
        for index in 0..<2 {
            clips.element(boundBy: index).tap()
            XCTAssertTrue(app.buttons["viewerChute"].waitForExistence(timeout: 10))
            if app.buttons["viewerChute"].label == "Chute" {
                XCTAssertEqual(details(), before)
                snapshot("16-smaller")
                return
            }
            app.buttons["closeViewer"].tap()
            sleep(1)
        }
        XCTFail("The smaller video is missing")
    }

    func test9EmptyingTheChute() {
        openDeck("pick-All items")
        let total = place.total
        app.buttons["queue"].tap()
        app.buttons["queue"].tap()
        expect(3, chute: 2)

        // Tapping looks at a photo. It doesn't put it back.
        chuteButton.tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        snapshot("14-chute")
        app.buttons["chuteItem"].firstMatch.tap()
        XCTAssertTrue(app.buttons["closeViewer"].waitForExistence(timeout: 10))
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        app.buttons["putBack"].firstMatch.tap()
        app.navigationBars["Chute"].buttons["Close"].tap()
        expect(3, chute: 1)
        app.buttons["queue"].tap()
        expect(4, chute: 2)

        // Refusing the system prompt keeps the chute.
        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Don’t Allow", "Don't Allow", "Cancel"])
        app.navigationBars["Chute"].buttons["Close"].tap()
        expect(4, chute: 2)

        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Delete"])
        XCTAssertTrue(app.staticTexts["The chute is empty"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("15-emptied")
        app.navigationBars["Chute"].buttons["Close"].tap()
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

    /// Date, time, name, length and place from the info sheet of the viewer.
    private func details() -> [String] {
        app.buttons["info"].tap()
        XCTAssertTrue(app.navigationBars["Info"].waitForExistence(timeout: 10))
        // The map is below the rows.
        app.navigationBars["Info"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        sleep(2)
        snapshot("16-info")
        let found = ["Date", "Time", "Name", "Length", "Place"].map { name -> String in
            let row = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH[c] %@", name)).firstMatch
            return row.exists ? row.label : "No \(name)"
        }
        app.navigationBars["Info"].buttons["Close"].tap()
        sleep(1)
        XCTAssertFalse(found.contains { $0.hasPrefix("No ") }, "\(found)")
        return found
    }

    /// The latest month in the list, below its large card.
    private var monthRow: XCUIElement {
        let row = app.buttons["month"].firstMatch
        XCTAssertTrue(app.buttons["latestMonth"].waitForExistence(timeout: 10))
        for _ in 0..<5 where !(row.exists && row.frame.maxY < app.frame.height * 0.85) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
        return row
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
        let button = app.buttons[pick]
        XCTAssertTrue(app.buttons["pick-Random"].waitForExistence(timeout: 30), app.debugDescription)
        let row = app.buttons["pick-Random"].frame.midY / app.frame.height
        // Asking whether something off screen can be tapped is an error, so its position is compared.
        for _ in 0..<4 where !button.exists || button.frame.midX > app.frame.maxX - 30 {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: row))
            start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: row)))
        }
        button.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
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
