import XCTest

final class WatchUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false; app = XCUIApplication() }

    /// One press before the tests, which may do nothing. On GitHub the first press after a watch simulator starts is sometimes lost:
    /// the button lights up, but the app never asks for the text screen. `testMarkDoneAndUndo` presses again if its first press did nothing; the other tests need theirs to work. See issue 64.
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated {
            let app = XCUIApplication()
            app.launchArguments = ["-demo"]
            app.launch()
            let add = app.buttons["Add task"].firstMatch
            if add.waitForExistence(timeout: 60) {
                add.tap()
                print("Warm-up press: \(app.buttons["Done"].firstMatch.waitForExistence(timeout: 20) ? "worked" : "did nothing")")
            } else { print("Warm-up press: the app did not open") }
            app.terminate()
        }
    }

    @MainActor private func start(_ arguments: String...) {
        app.launchArguments = arguments
        app.launch()
    }
    @MainActor private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor private func row(_ title: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch }

    @MainActor func testMarkDoneAndUndo() {
        start("-demo")
        XCTAssertTrue(row("Send the invoice").waitForExistence(timeout: 30))
        shot("1-today")
        app.buttons["Complete Send the invoice"].tap()
        // On GitHub the first tap once did nothing, though the list was showing. Not explained yet: see issue 37.
        if !app.buttons["Undo"].waitForExistence(timeout: 15) { app.buttons["Complete Send the invoice"].tap() }
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 15))
        XCTAssertTrue(row("Send the invoice").waitForNonExistence(timeout: 15))
        shot("2-undo")
        app.buttons["Undo"].tap()
        XCTAssertTrue(row("Send the invoice").waitForExistence(timeout: 15))
        app.swipeUp()
        XCTAssertTrue(row("Return library books").waitForExistence(timeout: 15))
        shot("3-overdue")
    }

    // firstMatch: watchOS 26 lists a toolbar button several times, nested.
    @MainActor func testAddATask() {
        start("-demo")
        XCTAssertTrue(app.buttons["Add task"].firstMatch.waitForExistence(timeout: 30))
        app.buttons["Add task"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 20))
        app.typeText("Buy stamps")
        shot("4-add")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(row("Buy stamps").waitForExistence(timeout: 20))
    }

    @MainActor func testKeepAndDiscardMemories() {
        start("-demo")
        let link = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "memories to check")).firstMatch
        XCTAssertTrue(row("Send the invoice").waitForExistence(timeout: 30))
        for _ in 0..<4 where !(link.exists && link.isHittable) { app.swipeUp() }
        shot("memory-1-link")
        link.tap()
        let keep = app.buttons["Keep Works at the harbour bakery"]
        XCTAssertTrue(keep.waitForExistence(timeout: 10))
        shot("memory-2-waiting")
        if !keep.isHittable { app.swipeUp() }
        keep.tap()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        app.buttons["Discard Is vegetarian but eats fish"].tap()
        XCTAssertTrue(row("Nothing waiting for you").waitForExistence(timeout: 5))
        shot("memory-3-done")
    }

    @MainActor func testAFailedChangeSaysSoAndKeepsTheTask() {
        start("-demo", "-offline")
        XCTAssertTrue(row("Send the invoice").waitForExistence(timeout: 30))
        app.buttons["Complete Send the invoice"].tap()
        XCTAssertTrue(app.staticTexts["That didn't work"].waitForExistence(timeout: 15))
        shot("5-failed")
        app.buttons["OK"].tap()
        XCTAssertTrue(row("Send the invoice").waitForExistence(timeout: 15))
    }

    @MainActor func testAFailedAddIsKept() {
        start("-demo", "-offline")
        XCTAssertTrue(app.buttons["Add task"].firstMatch.waitForExistence(timeout: 30))
        app.buttons["Add task"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 20))
        app.typeText("Buy stamps")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["That didn't work"].waitForExistence(timeout: 20))
        app.buttons["OK"].tap()
        XCTAssertTrue(row("May not have been added").waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Try again"].exists)
        shot("8-not-added")
        app.buttons["Discard"].tap()
        XCTAssertTrue(row("May not have been added").waitForNonExistence(timeout: 15))
    }

    @MainActor func testWithoutAPhoneItExplainsHowToConnect() {
        start()
        // Xcode starts the paired iPhone if there is one. The app then waits up to 34 seconds for an answer, and says none came.
        XCTAssertTrue(app.staticTexts["Connect on your iPhone"].waitForExistence(timeout: 60))
        let problem = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "Can't reach your iPhone", "Your iPhone didn't answer")
        // The app may ask again just then, which hides the message for up to 34 seconds.
        XCTAssertTrue(app.staticTexts.matching(problem).firstMatch.waitForExistence(timeout: 45))
        shot("6-connect")
    }

    /// Scheduled by the watch itself: no iPhone is involved.
    @MainActor func testAReminderGoesOff() {
        start("-demo", "-reminder")
        let system = XCUIApplication(bundleIdentifier: "com.apple.Carousel")
        XCTAssertTrue(row("Stretch").waitForExistence(timeout: 30) || system.buttons["Allow"].exists)
        if system.buttons["Allow"].waitForExistence(timeout: 15) { system.buttons["Allow"].tap() }
        XCTAssertTrue(system.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Stretch")).firstMatch.waitForExistence(timeout: 130))
        sleep(1) // the banner slides in
        shot("7-reminder")
    }
}
