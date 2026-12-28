import XCTest

/// Everything here runs on made-up data (`-demo`).
final class NaviUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false; app = XCUIApplication() }
    override func tearDown() { app.terminate() }

    @MainActor private func start(_ arguments: String...) {
        // Every flag has a value: macOS takes a stray one for a file to open, and then shows no window.
        app.launchArguments = ["-demo", "YES", "-ApplePersistenceIgnoreState", "YES"] + arguments
        app.launch()
        XCTAssertTrue(app.buttons["task-2"].waitForExistence(timeout: 20))
    }
    @MainActor private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor private func title(in place: XCUIElement) -> XCUIElement { place.descendants(matching: .any)["title"].firstMatch }

    @MainActor func testAddCompleteAndUndo() {
        start()
        app.typeKey("n", modifierFlags: .command)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        title(in: sheet).click(); title(in: sheet).typeText("Buy stamps")
        shot("new-task")
        sheet.buttons["Save"].click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        let complete = app.buttons["Complete Buy stamps"]
        XCTAssertTrue(complete.waitForExistence(timeout: 5), "added to Today, because Today was open")

        complete.click()
        XCTAssertTrue(complete.waitForNonExistence(timeout: 5))
        shot("undo")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(complete.waitForExistence(timeout: 5))
    }

    @MainActor func testEditSearchAndProjects() {
        start()
        app.buttons["task-2"].click()
        let field = title(in: app.windows.firstMatch)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click(); field.typeKey(.end, modifierFlags: []); field.typeText(" today")
        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Complete Send the invoice today"].waitForExistence(timeout: 5))

        app.typeKey("f", modifierFlags: .command)
        app.typeText("ferns")
        XCTAssertTrue(app.buttons["task-2"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["task-1"].exists)
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.buttons["task-6"].waitForExistence(timeout: 5))
        app.buttons["place-Studio"].click()
        XCTAssertTrue(app.buttons["task-6"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["task-2"].exists)
    }

    @MainActor func testNotes() {
        start()
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(app.buttons["note-n2"].waitForExistence(timeout: 5))
        app.buttons["note-n2"].click()
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
        app.typeKey("e", modifierFlags: .command)
        let text = app.textViews["Note text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.click(); text.typeKey(.downArrow, modifierFlags: .command); text.typeText(" Blue for the door.")
        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "Blue for the door.")).firstMatch.waitForExistence(timeout: 5))
        app.typeKey("f", modifierFlags: .command)
        app.typeText("lighthouse")
        XCTAssertTrue(app.buttons["note-n2"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["note-n1"].exists)
    }

    @MainActor func testMemory() {
        start()
        app.typeKey("4", modifierFlags: .command)
        let suggestion = app.buttons["memory-m2"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["place-Memory"].label, "Memory, 2")
        suggestion.click()
        let keep = app.windows.firstMatch.buttons["Keep"].firstMatch
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        shot("memory-waiting")
        keep.click()
        XCTAssertTrue(keep.waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["place-Memory"].label, "Memory, 1")

        app.windows.firstMatch.buttons["Edit"].firstMatch.click()
        let sheet = app.sheets.firstMatch, fact = sheet.descendants(matching: .any)["fact"].firstMatch
        XCTAssertTrue(fact.waitForExistence(timeout: 5))
        fact.click(); fact.typeKey(.end, modifierFlags: .command); fact.typeText(" on Fridays")
        shot("memory-edit")
        app.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        app.windows.firstMatch.buttons["Forget"].firstMatch.click()
        XCTAssertTrue(app.windows.firstMatch.buttons["Restore"].firstMatch.waitForExistence(timeout: 5))
        shot("memory-forgotten")
    }

    @MainActor func testAFailedSaveSaysSoAndKeepsTheText() {
        start("-offline", "YES")
        app.typeKey("n", modifierFlags: .command)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        title(in: sheet).click(); title(in: sheet).typeText("Buy stamps")
        sheet.buttons["Save"].click()
        let ok = app.windows.firstMatch.buttons["OK"].firstMatch // not the copy on the Touch Bar
        XCTAssertTrue(ok.waitForExistence(timeout: 5))
        shot("failed-save")
        ok.click()
        XCTAssertEqual(title(in: sheet).value as? String, "Buy stamps")

        // Quitting asks first, and going back keeps the text.
        sheet.buttons["Cancel"].click()
        app.windows.firstMatch.buttons["Discard"].firstMatch.click()
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
        app.buttons["task-2"].click()
        let field = title(in: app.windows.firstMatch)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click(); field.typeText("X")
        app.typeKey("q", modifierFlags: .command)
        let back = app.buttons["Go Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.click()
        XCTAssertTrue(app.staticTexts["Not saved"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor func testQuickAddFromTheMenuBar() {
        start()
        app.menuBars.statusItems.firstMatch.click()
        let field = app.textFields["quick-title"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Call the plumber") // no click first: it must be ready to type
        let small = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        small.name = "quick-add"; small.lifetime = .keepAlways
        add(small)
        field.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["Complete Call the plumber"].waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "")
    }

    @MainActor func testArrowKeysMoveThroughTheColumns() {
        start()
        app.buttons["place-Today"].click()
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.buttons["task-6"].waitForExistence(timeout: 5), "moved to All tasks, which shows the task with no due date")
        app.typeKey(.upArrow, modifierFlags: [])
        XCTAssertTrue(app.buttons["task-6"].waitForNonExistence(timeout: 5))
        app.buttons["task-2"].click()
        XCTAssertTrue(app.buttons["task-2"].isSelected)
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(app.buttons["task-1"].isSelected)
    }

    @MainActor func testNaviKeepsRunningWithoutItsWindow() {
        start()
        app.buttons["task-2"].click()
        let field = title(in: app.windows.firstMatch)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click(); field.typeText("X")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["task-2"].waitForNonExistence(timeout: 5))
        app.menuBars.statusItems.firstMatch.click()
        XCTAssertTrue(app.textFields["quick-title"].waitForExistence(timeout: 5))
        app.buttons["Quit"].firstMatch.click()
        let back = app.buttons["Go Back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.click()
        XCTAssertTrue(app.staticTexts["Not saved"].firstMatch.waitForExistence(timeout: 5), "the window came back with the unsaved text")
    }

    @MainActor func testSignOutAndInAgain() {
        start()
        app.typeKey(",", modifierFlags: .command)
        app.buttons["Sign Out…"].click()
        let confirm = app.sheets.buttons["Sign Out"].firstMatch // the Touch Bar has one too
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        shot("sign-out")
        confirm.click()
        XCTAssertTrue(app.staticTexts["Sign in to Navi"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields.firstMatch.exists || app.secureTextFields.firstMatch.exists, "no address or token to fill in")
        app.typeKey("w", modifierFlags: .command) // Settings
        shot("sign-in")
        app.windows.buttons["Sign In"].firstMatch.click()
        XCTAssertTrue(app.buttons["task-2"].waitForExistence(timeout: 5))
    }
    @MainActor func testAnEndedSessionKeepsTheListAndOffersSignIn() {
        start("-session-ended", "YES")
        app.typeKey("r", modifierFlags: .command)
        XCTAssertTrue(app.windows.buttons["Sign In"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["task-2"].exists)
        shot("session-ended")
        // Sign In is the one filled button, whatever is open beside it.
        app.typeKey("4", modifierFlags: .command)
        app.buttons["memory-m2"].click()
        XCTAssertTrue(app.windows.firstMatch.buttons["Keep"].firstMatch.waitForExistence(timeout: 5))
        shot("session-ended-memory")
        app.typeKey("1", modifierFlags: .command)
        app.buttons["task-2"].click()
        let open = title(in: app.windows.firstMatch)
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click(); open.typeText("x")
        XCTAssertTrue(app.buttons["Undo Changes"].waitForExistence(timeout: 5))
        shot("session-ended-editing")
        app.buttons["Undo Changes"].click()
        // A sheet covers that button, so it has its own.
        app.typeKey("n", modifierFlags: .command)
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        title(in: sheet).click(); title(in: sheet).typeText("Buy stamps")
        XCTAssertTrue(sheet.buttons["Sign In"].exists)
        shot("session-ended-sheet")
        sheet.buttons["Sign In"].click()
        XCTAssertTrue(sheet.buttons["Sign In"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(title(in: sheet).value as? String, "Buy stamps")
    }

    @MainActor func testScreenshotsInLightAndDark() {
        for look in ["light", "dark"] {
            start("-appearance", look)
            app.buttons["task-3"].click()
            XCTAssertTrue(title(in: app.windows.firstMatch).waitForExistence(timeout: 5))
            shot("today-\(look)")
            app.typeKey("3", modifierFlags: .command)
            XCTAssertTrue(app.buttons["note-n1"].waitForExistence(timeout: 5))
            app.buttons["note-n1"].click()
            XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 5))
            shot("notes-\(look)")
            app.typeKey(",", modifierFlags: .command)
            XCTAssertTrue(app.staticTexts["Sample data"].waitForExistence(timeout: 5))
            shot("settings-\(look)")
            app.terminate()
        }
    }
}
