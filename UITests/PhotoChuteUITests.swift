import XCTest

/// Runs the whole flow against the simulator's own sample photos, including a real deletion.
final class PhotoChuteUITests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() { continueAfterFailure = false }

    func testReviewUndoRelaunchAndEmpty() {
        app.launch()
        tapSystemButton(["Allow Full Access", "Allow Access to All Photos"])
        XCTAssertTrue(app.staticTexts["left"].waitForExistence(timeout: 30), app.debugDescription)
        let total = left
        XCTAssertGreaterThanOrEqual(total, 5, "The simulator needs sample photos")
        XCTAssertFalse(app.buttons["undo"].isEnabled)
        snapshot("1-first-photo")

        // Zoom opens and closes without deciding anything.
        XCTAssertTrue(photo.waitForExistence(timeout: 10), app.debugDescription)
        photo.tap()
        XCTAssertTrue(app.buttons["closeZoom"].waitForExistence(timeout: 10), app.debugDescription)
        snapshot("1b-zoom")
        app.buttons["closeZoom"].tap()
        expect(left: total, chute: 0)

        // A month shows only its own photos.
        app.buttons["months"].tap()
        XCTAssertTrue(app.buttons["month"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        snapshot("1c-months")
        app.buttons["month"].firstMatch.tap()
        XCTAssertTrue(app.buttons["months"].waitForExistence(timeout: 10))
        sleep(1)
        let inMonth = left
        XCTAssertGreaterThan(inMonth, 0)
        XCTAssertLessThan(inMonth, total, "The sample photos should span several months")

        // Finish it with quick taps, then undo everything.
        for _ in 0..<inMonth { app.buttons["keep"].tap() }
        expect(left: 0, chute: 0)
        snapshot("1d-month-done")
        for _ in 0..<inMonth { app.buttons["undo"].tap() }
        expect(left: inMonth, chute: 0)
        app.buttons["months"].tap()
        app.buttons["allPhotos"].tap()
        expect(left: total, chute: 0)

        // Wrong directions do nothing.
        photo.swipeRight()
        photo.swipeDown()
        expect(left: total, chute: 0)

        photo.swipeLeft()
        expect(left: total - 1, chute: 0)
        photo.swipeUp()
        expect(left: total - 2, chute: 1)
        app.buttons["delete"].tap()
        expect(left: total - 3, chute: 2)
        app.buttons["keep"].tap()
        expect(left: total - 4, chute: 2)

        // Undo the keep, then the delete.
        app.buttons["undo"].tap()
        expect(left: total - 3, chute: 2)
        app.buttons["undo"].tap()
        expect(left: total - 2, chute: 1)
        app.buttons["delete"].tap()
        expect(left: total - 3, chute: 2)

        relaunch()
        expect(left: total - 3, chute: 2)

        // Refusing the system prompt keeps the chute.
        app.buttons["chute"].tap()
        XCTAssertTrue(app.buttons["emptyChute"].waitForExistence(timeout: 10))
        snapshot("2-chute")
        app.buttons["emptyChute"].tap()
        snapshot("3-system-prompt", after: 2)
        tapSystemButton(["Don’t Allow", "Don't Allow", "Cancel"])
        app.buttons["Close"].tap()
        expect(left: total - 3, chute: 2)

        app.buttons["chute"].tap()
        app.buttons["emptyChute"].tap()
        tapSystemButton(["Delete"])
        XCTAssertTrue(app.staticTexts["The chute is empty"].waitForExistence(timeout: 20), app.debugDescription)
        app.buttons["Close"].tap()
        expect(left: total - 3, chute: 0)
        snapshot("4-after-emptying")

        // If the photos had not really been deleted, they would be back as unreviewed now.
        relaunch()
        expect(left: total - 3, chute: 0)
    }

    // MARK: Helpers

    /// Matched by name only, because its actions decide which element type iOS reports.
    private var photo: XCUIElement { app.descendants(matching: .any)["photo"].firstMatch }

    private var left: Int { number(in: app.staticTexts["left"].label) }

    private func number(in text: String) -> Int {
        Int(text.filter(\.isNumber)) ?? -1
    }

    private func relaunch() {
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["left"].waitForExistence(timeout: 30), app.debugDescription)
    }

    private func expect(left: Int, chute: Int, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        var seen = (-1, -1)
        repeat {
            seen = (self.left, number(in: app.buttons["chute"].label))
            if seen == (left, chute) { break }
            usleep(200_000)
        } while Date() < deadline
        // Wait out a late change, such as a second swipe being counted.
        usleep(500_000)
        seen = (self.left, number(in: app.buttons["chute"].label))
        XCTAssertEqual(seen.0, left, "photos left", line: line)
        XCTAssertEqual(seen.1, chute, "photos in the chute", line: line)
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
