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
        XCTAssertTrue(app.buttons["continueReview"].waitForExistence(timeout: 30), app.debugDescription)
    }

    func test1Swiping() {
        snapshot("1-review")
        app.swipeUp()
        snapshot("1-review-months")
        app.swipeDown()
        openDeck("pick-All items")
        let total = left
        XCTAssertGreaterThanOrEqual(total, 8)
        snapshot("2-deck")

        // Nothing to go back to, and down means nothing.
        photo.swipeRight()
        photo.swipeDown()
        expect(left: total, chute: 0)

        let first = photo.label
        photo.swipeLeft()
        expect(left: total - 1, chute: 0)
        photo.swipeRight()
        expect(left: total, chute: 0)
        XCTAssertEqual(photo.label, first, "Swiping right brings back the same photo")

        photo.swipeLeft(velocity: .fast)
        photo.swipeUp(velocity: .fast)
        expect(left: total - 2, chute: 1)
        app.buttons["delete"].tap()
        app.buttons["keep"].tap()
        expect(left: total - 4, chute: 2)
        for _ in 0..<4 { app.buttons["undo"].tap() }
        expect(left: total, chute: 0)
        XCTAssertEqual(photo.label, first)

        // A slow, short drag is a change of mind.
        let middle = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: -60, dy: 0)),
                     withVelocity: .slow, thenHoldForDuration: 0.3)
        expect(left: total, chute: 0)

        // Decisions survive a restart, and so does going back.
        app.buttons["delete"].tap()
        expect(left: total - 1, chute: 1)
        app.terminate()
        app.launchArguments = []
        app.launch()
        openDeck("pick-All items")
        expect(left: total - 1, chute: 1)
        app.buttons["undo"].tap()
        expect(left: total, chute: 0)
    }

    func test2MonthsAndFinishing() {
        app.buttons["continueReview"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        let total = left
        for _ in 0..<total { app.buttons["keep"].tap() }
        expect(left: 0, chute: 0)
        snapshot("3-month-done")
        app.buttons["closeDeck"].tap()
        XCTAssertTrue(app.buttons["continueReview"].waitForExistence(timeout: 10))
        snapshot("3-review-after")
    }

    func test3LibraryAndViewer() {
        app.tabBars.buttons["Library"].tap()
        XCTAssertTrue(app.buttons["monthCard"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("4-library")
        app.buttons["monthCard"].firstMatch.tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("5-month-grid")
        app.cells["gridItem"].firstMatch.tap()

        // One chosen photo: look, favourite, info, chute.
        XCTAssertTrue(app.buttons["viewerChute"].waitForExistence(timeout: 10), app.debugDescription)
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
        app.buttons["closeViewer"].tap()
        XCTAssertTrue(app.buttons["chute"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        snapshot("7-grid-marked")

        // Several at once.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.segmentedControls.buttons["All"].tap()
        XCTAssertTrue(app.cells["gridItem"].firstMatch.waitForExistence(timeout: 10))
        snapshot("8-all")
        app.buttons["select"].tap()
        app.cells.matching(identifier: "gridItem").element(boundBy: 2).tap()
        app.cells.matching(identifier: "gridItem").element(boundBy: 3).tap()
        snapshot("8-selecting")
        app.buttons["chuteSelected"].tap()
        XCTAssertEqual(number(in: app.buttons["chute"].firstMatch.label), 3)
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
    }

    func test6Insights() {
        app.tabBars.buttons["Insights"].tap()
        XCTAssertTrue(app.staticTexts["Largest videos"].waitForExistence(timeout: 30), app.debugDescription)
        snapshot("13-insights")
        app.swipeUp()
        snapshot("13-insights-more")
    }

    func test9EmptyingTheChute() {
        openDeck("pick-All items")
        let total = left
        app.buttons["delete"].tap()
        app.buttons["delete"].tap()
        expect(left: total - 2, chute: 2)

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
        expect(left: total - 1, chute: 1)
        app.buttons["delete"].tap()
        expect(left: total - 2, chute: 2)

        // Refusing the system prompt keeps the chute.
        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Don’t Allow", "Don't Allow", "Cancel"])
        app.navigationBars["Chute"].buttons["Close"].tap()
        expect(left: total - 2, chute: 2)

        chuteButton.tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Delete"])
        XCTAssertTrue(app.staticTexts["The chute is empty"].waitForExistence(timeout: 20), app.debugDescription)
        snapshot("15-emptied")
        app.navigationBars["Chute"].buttons["Close"].tap()
        expect(left: total - 2, chute: 0)

        // If they had not really been deleted, they would be back as unreviewed now.
        app.terminate()
        app.launch()
        openDeck("pick-All items")
        expect(left: total - 2, chute: 0)
    }

    // MARK: Helpers

    /// Matched by name only, because its actions decide which element type iOS reports.
    private var photo: XCUIElement { app.descendants(matching: .any)["photo"].firstMatch }
    private var left: Int { number(in: app.staticTexts["left"].label) }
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

    private func expect(left: Int, chute: Int, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, (self.left, number(in: chuteButton.label)) != (left, chute) { usleep(200_000) }
        // Wait out a late change, such as a second swipe being counted.
        usleep(500_000)
        XCTAssertEqual(self.left, left, "photos left", line: line)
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
