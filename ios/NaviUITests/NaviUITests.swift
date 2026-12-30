import XCTest

final class NaviUITests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() { continueAfterFailure = false; app = XCUIApplication() }

    private func start(_ arguments: String...) { app.launchArguments = arguments; app.launch() }
    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testTasks() {
        start("-demo")
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Return library books"].exists)
        shot("1-today")

        app.buttons["Add task"].tap()
        let title = app.descendants(matching: .any)["title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText("Buy stamps")
        // Typing scrolls the form, and a tap while it moves only stops it.
        let remind = app.switches["Remind me"].switches.firstMatch
        remind.tap()
        if !app.staticTexts["When"].waitForExistence(timeout: 3) { remind.tap() }
        XCTAssertTrue(app.staticTexts["When"].waitForExistence(timeout: 5), "The reminder is on")
        shot("2-new-task")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Buy stamps"].waitForExistence(timeout: 5))
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Buy stamps,")).firstMatch
        XCTAssertNotNil(row.label.range(of: #"\d:00"#, options: .regularExpression), "The reminder was saved: \(row.label)")

        app.buttons["Complete Buy stamps"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Buy stamps"].waitForNonExistence(timeout: 5))
        shot("3-undo")
        app.buttons["Undo"].tap()
        XCTAssertTrue(app.staticTexts["Buy stamps"].waitForExistence(timeout: 5))

        tab("Tasks").tap()
        XCTAssertTrue(app.staticTexts["Studio"].waitForExistence(timeout: 5))
        shot("4-projects")
        app.staticTexts["Studio"].tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 5))
    }

    @MainActor func testNotesAndSettings() {
        start("-demo")
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        shot("5-notes")
        app.staticTexts["Trip ideas"].tap()
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
        shot("6-note")
        tab("Settings").tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sample data")).firstMatch.waitForExistence(timeout: 5))
        shot("7-settings")
    }

    /// The system's own greys are too pale on Navi's background, so this measures what is really drawn.
    @MainActor func testSmallTextIsEasyToReadInLightAndDark() throws {
        continueAfterFailure = true // report every pale text at once
        for name in ["light", "dark"] {
            start("-demo", "-look", name)
            XCTAssertTrue(app.staticTexts["Due today"].waitForExistence(timeout: 20))
            try waitUntilDrawn(dark: name == "dark")
            try readable("Due today", name)
            tab("Tasks").tap()
            XCTAssertTrue(app.staticTexts["Projects"].waitForExistence(timeout: 5))
            try readable("Projects", name)
            try readable("6", name) // how many tasks there are
            tab("Settings").tap()
            XCTAssertTrue(app.staticTexts["Connection"].waitForExistence(timeout: 5))
            try readable("Connection", name)
            try readable("A reminder made on another device", name)
            try isTeal(app.buttons["Sync now"], name)
            shot("10-settings-\(name)")
            tab("Notes").tap()
            app.buttons["Add note"].firstMatch.tap()
            XCTAssertTrue(app.textViews["Note text"].waitForExistence(timeout: 5))
            try waitUntilDrawn(dark: name == "dark") // still, after moving around
            try isTeal(app.buttons["Cancel"], name) // forms open in their own layer
            shot("11-note-editor-\(name)")
        }
    }
    @MainActor private func readable(_ words: String, _ mode: String) throws {
        let text = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
        XCTAssertTrue(text.exists, words)
        let light = try brightness(text.screenshot().image)
        let contrast = ((light.max() ?? 0) + 0.05) / ((light.min() ?? 0) + 0.05)
        XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(words), \(mode)")
    }
    /// iOS 26 once drew every button in the system's blue. Teal has no more blue than green in either mode.
    @MainActor private func isTeal(_ button: XCUIElement, _ mode: String) throws {
        let pixels: [UInt8] = try self.pixels(of: button.screenshot().image)
        var strongest = 0, blueOverGreen = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
            let color = max(red, green, blue) - min(red, green, blue)
            if color > strongest { strongest = color; blueOverGreen = blue - green }
        }
        XCTAssertGreaterThan(strongest, 40, "The button has a colour, \(mode)")
        XCTAssertLessThan(blueOverGreen, 20, "The button is teal, not blue, \(mode)")
    }
    /// Without this check, the dark half could measure a light screen and pass.
    @MainActor private func waitUntilDrawn(dark: Bool) throws {
        for _ in 1...10 {
            let light = try brightness(app.screenshot().image).sorted()
            if (light[light.count / 2] < 0.2) == dark { return }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("The screen never turned \(dark ? "dark" : "light")")
    }
    /// How light each pixel is, from 0 to 1, as WCAG measures it.
    private func brightness(_ picture: UIImage) throws -> [Double] {
        let pixels: [UInt8] = try self.pixels(of: picture)
        // Small typed steps: older Xcode versions give up on this as one expression.
        let curve: [Double] = (0...255).map { (value: Int) -> Double in
            let c = Double(value) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return stride(from: 0, to: pixels.count, by: 4).map { (i: Int) -> Double in
            let red: Double = 0.2126 * curve[Int(pixels[i])]
            let green: Double = 0.7152 * curve[Int(pixels[i + 1])]
            let blue: Double = 0.0722 * curve[Int(pixels[i + 2])]
            return red + green + blue
        }
    }
    /// Red, green, blue and alpha of each pixel, from 0 to 255.
    private func pixels(of picture: UIImage) throws -> [UInt8] {
        let image = try XCTUnwrap(picture.cgImage)
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    @MainActor func testAFailedSaveSaysSoAndKeepsTheText() {
        start("-demo", "-offline")
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 20))
        app.buttons["Add task"].tap()
        let title = app.descendants(matching: .any)["title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText("Buy stamps")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.alerts["That didn't work"].waitForExistence(timeout: 5))
        shot("9-failed-save")
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(title.value as? String, "Buy stamps")
        app.buttons["Cancel"].tap()
        app.buttons["Discard"].firstMatch.tap()

        app.buttons["Complete Send the invoice"].tap()
        XCTAssertTrue(app.alerts["That didn't work"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].exists)
    }

    /// Unlike a lost connection, this does not fix itself, so the old text can't be left up as if it were current.
    @MainActor func testAnOpenNoteSaysWhenItWasDeletedElsewhere() {
        start("-demo", "-lose-note")
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        app.staticTexts["Trip ideas"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
        tab("Tasks").tap()
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["This note was deleted."].waitForExistence(timeout: 5))
    }

    /// Coming back to a note, or folding the phone, loads it again. That failing is not something the person did.
    @MainActor func testAnOpenNoteStaysQuietWhenNaviCannotBeReached() throws {
        start("-demo", "-lose-connection")
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        app.staticTexts["Trip ideas"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
        tab("Tasks").tap()
        tab("Notes").tap()
        let alert = app.alerts["That didn't work"]
        XCTAssertFalse(alert.waitForExistence(timeout: 3), "after changing tabs")
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].exists)

        app.buttons["Edit"].tap()
        let text = app.textViews["Note text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap(); text.typeText("Saved anyway ")
        typed("Saved anyway", in: text)
        if (try? fold(to: 180)) != nil { try fold(to: 0) } // where it can
        app.buttons["Save"].tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        XCTAssertFalse(alert.waitForExistence(timeout: 3), "after a save that worked")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.95)))
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Pulling to refresh was asked for, so it says why it failed")
        alert.buttons["OK"].tap()
    }

    /// "-tap-reminder" acts as a reminder tapped just after an editor opens. A real notification can't be tapped from here.
    @MainActor func testNothingInterruptsAnOpenEditor() {
        start("-demo", "-tap-reminder")
        XCTAssertTrue(app.buttons["Add task"].waitForExistence(timeout: 20))
        app.buttons["Add task"].tap()
        let title = app.descendants(matching: .any)["title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText("Buy stamps")
        Thread.sleep(forTimeInterval: 6) // the reminder is tapped during this
        XCTAssertEqual(title.value as? String, "Buy stamps")
        app.buttons["Cancel"].tap()
        app.buttons["Discard"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Edit task"].waitForExistence(timeout: 10), "Then the reminder's task opens")
        XCTAssertEqual(title.value as? String, "Return library books")
    }

    /// Runs only on a phone that folds, such as iPhone Duo.
    @MainActor func testFoldingKeepsYourPlaceAndWhatYouTyped() throws {
        try fold(to: 180)
        start("-demo")
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        app.staticTexts["Trip ideas"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Add note"].isHittable, "The list stays beside the note")
        shot("duo-1-note-open")
        try fold(to: 110); shot("duo-2-note-half-folded")
        try fold(to: 0)
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5), "The note is still open")
        let covered = expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: app.buttons["Add note"])
        let result = XCTWaiter().wait(for: [covered], timeout: 10) // a busy Mac takes longer to finish the change of screen
        shot("duo-3-note-closed") // before checking, so a failure shows what was there
        XCTAssertEqual(result, .completed, "Only the note fits")
        goBack()
        XCTAssertTrue(app.staticTexts["Paint colors"].waitForExistence(timeout: 5), "There is a way back to the list")
        XCTAssertTrue(app.buttons["Add note"].isHittable)
        shot("duo-3b-list-closed")
        // Folding while a note is open used to lose the back button now and then, so once is not enough.
        for _ in 1...4 {
            try fold(to: 180)
            app.staticTexts["Trip ideas"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
            try fold(to: 0)
            goBack()
            XCTAssertTrue(app.staticTexts["Paint colors"].waitForExistence(timeout: 5))
        }
        app.staticTexts["Trip ideas"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))

        app.buttons["Edit"].tap()
        let text = app.textViews["Note text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        text.tap(); text.typeText("Typed while folding ")
        typed("Typed while folding", in: text)
        try fold(to: 180)
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        XCTAssertTrue((text.value as? String ?? "").contains("Typed while folding"))
        shot("duo-4-editing-open")
        try fold(to: 0)
        XCTAssertTrue((text.value as? String ?? "").contains("Typed while folding"))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Typed while folding")).firstMatch.waitForExistence(timeout: 5))

        try fold(to: 180)
        tab("Tasks").tap()
        XCTAssertTrue(app.staticTexts["Studio"].waitForExistence(timeout: 5))
        app.staticTexts["Studio"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Add task").count, 1)
        shot("duo-5-tasks-open")
        app.buttons["Add task"].tap()
        let title = app.descendants(matching: .any)["title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.typeText("Buy stamps")
        typed("Buy stamps", in: title) // a slow simulator can still be typing, which is not text lost by folding
        try fold(to: 0)
        XCTAssertEqual(title.value as? String, "Buy stamps")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Buy stamps"].waitForExistence(timeout: 5), "Added to the project that was open")
        shot("duo-6-tasks-closed")
        goBack()
        XCTAssertTrue(app.staticTexts["Errands"].waitForExistence(timeout: 5), "There is a way back to the projects")
        tab("Today").tap(); shot("duo-7-today-closed")
        try fold(to: 180); shot("duo-8-today-open")
    }
    /// Search has to fit in the narrow list beside what is open.
    @MainActor func testSearchFitsWhenTheDuoIsOpen() throws {
        try fold(to: 180)
        defer { try? fold(to: 0) }
        start("-demo")
        for (place, words, found) in [("Notes", "ferns", "No results"), ("Tasks", "stars", "No results"), ("Notes", "Sage", "Paint colors")] {
            tab(place).tap()
            let field = app.searchFields.firstMatch
            if !field.waitForExistence(timeout: 5) { app.buttons["Search"].firstMatch.tap() }
            XCTAssertTrue(field.waitForExistence(timeout: 5), place)
            shot("duo-search-\(place)")
            XCTAssertGreaterThanOrEqual(field.frame.minX, 0, place)
            XCTAssertTrue(field.isHittable, place)
            field.tap()
            if place == "Notes", let old = field.value as? String, old == "ferns" { app.buttons["Clear text"].firstMatch.tap() }
            field.typeText(words)
            typed(words, in: field)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", found)).firstMatch.waitForExistence(timeout: 5), words)
            field.typeText("\n") // puts away the keyboard, which can cover the tabs
        }
        app.staticTexts["Paint colors"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sage for the kitchen")).firstMatch.waitForExistence(timeout: 5))
        shot("duo-search-open-note")
        try fold(to: 0)
        goBack()
        XCTAssertTrue(app.staticTexts["Paint colors"].waitForExistence(timeout: 5), "Back to what was found")
        shot("duo-search-closed")
    }
    /// Beside an open note the list takes half of the upright screen, so it can be put away.
    @MainActor func testHidingTheListWhenTheDuoIsOpen() throws {
        try fold(to: 180)
        defer { XCUIDevice.shared.orientation = .portrait; try? fold(to: 0) }
        start("-demo")
        XCTAssertTrue(tab("Notes").waitForExistence(timeout: 20))
        for way in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] where app.windows.firstMatch.frame.height < app.windows.firstMatch.frame.width {
            XCUIDevice.shared.orientation = way
            Thread.sleep(forTimeInterval: 2)
        }
        XCTAssertGreaterThan(app.windows.firstMatch.frame.height, app.windows.firstMatch.frame.width, "Held upright")
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Hide list"].isEnabled, "With no note open the list is all there is")
        let field = app.searchFields.firstMatch
        field.tap(); field.typeText("i"); typed("i", in: field)
        app.staticTexts["Trip ideas"].firstMatch.tap()
        let words = app.staticTexts["Lighthouse walk"].firstMatch, other = app.staticTexts["Paint colors"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        let beside = words.frame.minX
        shot("duo-hide-1-list")
        app.buttons["Hide list"].tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        gone(other)
        shot("duo-hide-2-hidden")
        XCTAssertLessThan(words.frame.minX, 60, "The note has the whole screen, not \(beside)")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "The hidden search field isn't still being typed in")
        XCTAssertTrue(app.buttons["Edit"].isHittable)

        // Closed, it is the usual single screen with a way back. Going back to the list means it shows when opened again.
        try fold(to: 0)
        XCTAssertTrue(words.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Show list"].exists)
        try fold(to: 180)
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5), "Folding doesn't bring the list back")
        app.buttons["Show list"].tap()
        XCTAssertTrue(app.buttons["Hide list"].waitForExistence(timeout: 5))
        shot("duo-hide-3-back")
        XCTAssertTrue(other.isHittable)
        XCTAssertEqual(field.value as? String, "i", "The search is still there")
        XCTAssertTrue(app.cells.containing(.staticText, identifier: "Trip ideas").firstMatch.isSelected, "And what is open is still marked")
        app.buttons["Hide list"].tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        try fold(to: 0)
        goBack()
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        try fold(to: 180)
        XCTAssertTrue(app.buttons["Hide list"].waitForExistence(timeout: 5), "With no note open there is always a list")
        XCTAssertTrue(other.isHittable)

        tab("Tasks").tap()
        XCTAssertTrue(app.staticTexts["Studio"].waitForExistence(timeout: 5))
        app.staticTexts["Studio"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 5))
        app.buttons["Hide list"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
        gone(app.staticTexts["Errands"].firstMatch)
        XCTAssertTrue(app.buttons["Add task"].isHittable)
        shot("duo-hide-4-tasks")
    }
    /// The largest iPhones show two columns sideways, with room kept clear beside the camera, where a hidden list must not show.
    @MainActor func testHidingTheListOnALargePhoneSideways() throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        start("-demo", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL") // big enough for two notes to scroll
        tab("Notes").tap()
        XCTAssertTrue(app.staticTexts["Trip ideas"].waitForExistence(timeout: 20))
        for (name, way) in [("left", UIDeviceOrientation.landscapeLeft), ("right", .landscapeRight)] {
            XCUIDevice.shared.orientation = way
            guard app.buttons["Hide list"].waitForExistence(timeout: 5) else { throw XCTSkip("One column on this phone") }
            let list = app.collectionViews.firstMatch, row = app.staticTexts["Paint colors"].firstMatch
            app.staticTexts["Trip ideas"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Lighthouse walk"].waitForExistence(timeout: 5))
            list.swipeUp()
            Thread.sleep(forTimeInterval: 1)
            let place = row.frame
            shot("large-\(name)-1-list")
            app.buttons["Hide list"].tap()
            XCTAssertTrue(app.buttons["Show list"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 1)
            shot("large-\(name)-2-hidden")
            XCTAssertLessThanOrEqual(list.frame.maxX, 0, "Nothing of the list is left at the edge")
            XCTAssertLessThanOrEqual(app.scrollViews.containing(.staticText, identifier: "Lighthouse walk").firstMatch.frame.minX, 1, "The note reaches the edge")
            app.buttons["Show list"].tap()
            XCTAssertTrue(app.buttons["Hide list"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 1)
            XCTAssertEqual(row.frame.minY, place.minY, accuracy: 1, "The list is where it was scrolled to")
            XCTAssertEqual(row.frame.minX, place.minX, accuracy: 1)
        }
    }
    /// In degrees; 180 is open. By name, because older versions of Xcode that also build this don't have the hinge.
    @MainActor private func fold(to angle: Double) throws {
        let device = XCUIDevice.shared
        guard device.responds(to: NSSelectorFromString("hinge")), let hinge = device.value(forKey: "hinge") as? NSObject else { throw XCTSkip("This phone does not fold") }
        hinge.setValue(angle * .pi / 180, forKey: "angle") // it takes radians
        Thread.sleep(forTimeInterval: 2) // the screens change over
    }
    @MainActor private func typed(_ words: String, in field: XCUIElement) {
        let arrived = expectation(for: NSPredicate(format: "value CONTAINS %@", words), evaluatedWith: field)
        wait(for: [arrived], timeout: 15)
    }
    /// Off the screen. The test still finds it there, even with its view hidden, so existing says nothing.
    @MainActor private func gone(_ element: XCUIElement) {
        wait(for: [expectation(for: NSPredicate(format: "isHittable == false"), evaluatedWith: element)], timeout: 10)
    }
    @MainActor private func goBack() {
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "There is a back button")
        back.tap()
    }
    @MainActor private func tab(_ name: String) -> XCUIElement {
        let bar = app.tabBars.buttons[name].firstMatch
        return bar.waitForExistence(timeout: 5) ? bar : app.buttons[name].firstMatch
    }

    @MainActor func testMemory() {
        start("-demo", "-look", "light")
        tab("Memory").tap()
        XCTAssertTrue(app.staticTexts["Is vegetarian but eats fish"].waitForExistence(timeout: 20))
        shot("memory-1-waiting")
        app.buttons["Edit Is vegetarian but eats fish"].tap()
        let fact = app.descendants(matching: .any)["fact"].firstMatch
        XCTAssertTrue(fact.waitForExistence(timeout: 5))
        fact.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.3)).tap(); fact.typeText(" too") // after the last word
        shot("memory-2-edit")
        app.navigationBars.buttons["Keep"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Keep Is vegetarian but eats fish"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Is vegetarian but eats fish too"].waitForExistence(timeout: 5))
        app.buttons["Discard Works at the harbour bakery"].tap()
        XCTAssertTrue(app.buttons["Discard Works at the harbour bakery"].waitForNonExistence(timeout: 5))
        app.buttons["Still true: Works at a bookshop"].tap()
        XCTAssertTrue(app.buttons["Still true: Works at a bookshop"].waitForNonExistence(timeout: 5))
        shot("memory-3-kept")
        app.swipeUp()
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Forgotten (")).firstMatch.tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["Restore Works at the harbour bakery"].waitForExistence(timeout: 5))
        shot("memory-4-forgotten")
        app.buttons["Restore Works at the harbour bakery"].tap()
        app.swipeDown()
        XCTAssertTrue(app.buttons["Keep Works at the harbour bakery"].waitForExistence(timeout: 5), "a restored suggestion waits again")
    }
    @MainActor func testMemoryInDarkModeAndOffline() {
        start("-demo", "-offline", "-look", "dark")
        tab("Memory").tap()
        XCTAssertTrue(app.buttons["Keep Works at the harbour bakery"].waitForExistence(timeout: 20))
        shot("memory-5-dark")
        app.buttons["Keep Works at the harbour bakery"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5), "a failure is shown")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["Keep Works at the harbour bakery"].exists)
        app.buttons["Add memory"].tap()
        let fact = app.descendants(matching: .any)["fact"].firstMatch
        XCTAssertTrue(fact.waitForExistence(timeout: 5))
        fact.typeText("Lives in Leeds")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(fact.value as? String, "Lives in Leeds")
    }

    @MainActor func testSigningInIsOneButton() {
        start()
        let button = app.buttons["Sign in"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        XCTAssertEqual(app.buttons.count, 1)
        XCTAssertEqual(app.textFields.count + app.secureTextFields.count, 0)
        for word in ["token", "pnpm", "Camera"] { XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", word)).firstMatch.exists, word) }
        shot("8-sign-in")
    }

    @MainActor func testAnEndedSessionOffersSignInAndKeepsTheTasks() {
        start("-demo", "-session-ended")
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 20))
        tab("Settings").tap()
        app.buttons["Sync now"].tap()
        XCTAssertTrue(app.buttons["Sign in"].waitForExistence(timeout: 10))
        tab("Today").tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Sign in"].exists)
        shot("session-ended")
        tab("Memory").tap()
        XCTAssertTrue(app.buttons["Sign in"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Keep Works at the harbour bakery"].exists)
        shot("session-ended-memory")
    }

    @MainActor func testSigningOut() {
        start("-demo")
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 20))
        tab("Settings").tap()
        app.buttons["Sign out of this phone"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Your data in Navi stays")).firstMatch.waitForExistence(timeout: 5))
        shot("sign-out")
        app.buttons["Sign out"].firstMatch.tap()
        let again = app.buttons["Sign in"]
        XCTAssertTrue(again.waitForExistence(timeout: 10))
        again.tap()
        XCTAssertTrue(app.staticTexts["Send the invoice"].waitForExistence(timeout: 10), "Signing in opens Today, not where the last person left off")
    }
}
