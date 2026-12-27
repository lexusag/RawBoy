import XCTest

/**
 * Keep and Reject, the match of a pasted series, the marks of lost light and the presets, on the gallery of a simulator filled
 * with RB_SEED (README.md): three or more RAW photos of one scene, metered apart and not dark: a RAW
 * without a capture record is developed as Auto does it, which evens dark ones out by itself. They never delete a photo.
 */
final class CullAndPresetTests: XCTestCase {
    private var app: XCUIApplication!
    private static var allowed = false

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev (README.md)")
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RB_SEED"] != nil, "Needs photos of its own (RB_SEED)")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var edit: XCUIElement { app.buttons["gallery.edit"] }
    private var keep: XCUIElement { app.buttons["gallery.keep"] }
    private var reject: XCUIElement { app.buttons["gallery.reject"] }
    private var photo: XCUIElement { any("editor.photo") }
    private var exposure: XCUIElement { any("editor.exposure") }
    private var match: XCUIElement { app.switches["editor.match"] }

    func testKeepAndReject() throws {
        launch()
        XCTAssertTrue(keep.waitForExistence(timeout: 20))
        sleep(3)
        shot("viewer")
        let first = text("1 of ")
        XCTAssertTrue(first.exists)
        keep.tap()
        XCTAssertTrue(text("2 of ").waitForExistence(timeout: 3), "on to the next one by itself")
        sleep(1)
        shot("next")
        XCTAssertFalse(keep.isSelected)
        reject.tap()
        XCTAssertTrue(text("3 of ").waitForExistence(timeout: 3))
        sleep(1)
        app.swipeRight()
        sleep(1)
        XCTAssertTrue(reject.isSelected)
        XCTAssertTrue(text("Rejected").exists)
        shot("rejected")
        app.swipeRight()
        sleep(1)
        XCTAssertTrue(keep.isSelected)
        shot("kept")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("sideways")
        XCTAssertTrue(keep.isHittable && reject.isHittable)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        app.terminate()
        launch()
        XCTAssertTrue(keep.waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertTrue(keep.isSelected)
        grid()
        XCTAssertTrue(any("gallery.mark.keep").exists)
        XCTAssertTrue(any("gallery.mark.reject").exists)
        XCTAssertTrue(any("gallery.mark.keep").label.hasPrefix("Photo, "), "the cell says what it is")
        XCTAssertTrue(any("gallery.mark.keep").label.hasSuffix("Kept"))
        shot("grid marks")
        app.buttons["gallery.filter.kept"].tap()
        sleep(1)
        XCTAssertFalse(any("gallery.mark.reject").exists, "only the kept one")
        shot("grid kept")
        app.buttons["gallery.filter.all"].tap()
        sleep(1)
        cell(0).tap()
        sleep(1)
        keep.tap()
        sleep(1)
        XCTAssertTrue(text("1 of ").exists, "the same mark again takes it off and stays")
        shot("mark taken off")
        XCTAssertFalse(keep.isSelected)
        app.swipeLeft()
        sleep(1)
        reject.tap()
        sleep(1)
        XCTAssertFalse(reject.isSelected)
    }

    func testMatchedSeries() throws {
        launch()
        openEditor()
        turn(-110)
        let set = value(exposure)
        more("editor.copyEdits")
        app.swipeLeft()
        let paste = app.buttons["editor.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 20))
        sleep(2)
        paste.tap()
        XCTAssertTrue(match.waitForExistence(timeout: 5), "the card of the match")
        sleep(1)
        shot("matched")
        sideways("matched sideways")
        let matched = value(exposure)
        XCTAssertNotEqual(matched, set)
        match.tap()
        sleep(1)
        shot("match off")
        XCTAssertEqual(value(exposure), set, "as pasted")
        match.tap()
        sleep(1)
        XCTAssertEqual(value(exposure), matched)
        for _ in 0..<3 { app.buttons["Undo"].tap() }
        XCTAssertEqual(value(exposure), "0")
        XCTAssertFalse(match.exists)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        grid()
        app.buttons["gallery.select"].tap()
        for i in 1...2 { cell(i).tap() }
        app.buttons["gallery.pasteSelected"].tap()
        let pill = app.buttons["gallery.matched"]
        XCTAssertTrue(pill.waitForExistence(timeout: 60))
        XCTAssertEqual(pill.label, "Matched: On")
        shot("grid matched")
        pill.tap()
        sleep(1)
        shot("match sheet")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "match.row").count, 2)
        for id in ["match.exposure", "match.white"] { flip(app.switches[id]) }
        shot("match sheet off")
        app.buttons["match.done"].tap()
        let off = app.buttons.matching(NSPredicate(format: "label == 'Matched: Off'")).firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 60))
        sleep(2)
        off.tap()
        sleep(1)
        for id in ["match.exposure", "match.white"] { flip(app.switches[id]) }
        app.buttons["match.done"].tap()
        let undo = app.buttons["gallery.undoPaste"]
        XCTAssertTrue(undo.waitForExistence(timeout: 60))
        sleep(2)
        undo.tap()
        sleep(1)
        cell(1).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(text("Edited").exists, "one Undo for all of it")
        app.swipeRight()
        sleep(1)
        revert()
    }

    func testLostLight() throws {
        launch()
        openEditor()
        turn(-220)
        sleep(1)
        let histogram = any("editor.histogram")
        XCTAssertFalse(histogram.exists, "off until asked for")
        more("editor.showHistogram")
        XCTAssertTrue(histogram.waitForExistence(timeout: 5))
        shot("light")
        histogram.tap()
        sleep(1)
        XCTAssertTrue(histogram.isSelected)
        shot("light marked")
        sideways("light marked sideways")
        photo.press(forDuration: 1.2)
        app.openTone("curve")
        sleep(1)
        shot("curve without marks")
        app.openTone("basic")
        sleep(1)
        app.swipeLeft()
        XCTAssertTrue(histogram.waitForExistence(timeout: 20))
        sleep(1)
        XCTAssertTrue(histogram.isSelected, "on for the next photo too")
        histogram.tap()
        XCTAssertFalse(histogram.isSelected)
        app.swipeRight()
        sleep(3)
        leaveAndRevert()
    }

    func testPresets() throws {
        launch()
        openEditor()
        turn(-110)
        let set = value(exposure)
        app.openLooks()
        sleep(3)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'editor.film.'")).element(boundBy: 2).tap()
        sleep(3)
        shot("film")
        more("editor.presets")
        app.buttons["presets.new"].tap()
        let name = app.textFields["preset.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        sleep(1)
        shot("save preset")
        name.tap()
        name.typeText("Sunset\n")
        shot("save preset named")
        app.buttons["preset.save"].tap()
        XCTAssertTrue(any("editor.photo").waitForExistence(timeout: 5))
        sleep(2)
        shot("preset saved")
        if !app.buttons["presets.close"].exists { more("editor.presets") }
        let card = app.buttons["presets.card"].firstMatch
        XCTAssertTrue(card.exists && card.isSelected)
        shot("my presets")
        app.swipeLeft()
        sleep(3)
        XCTAssertFalse(card.isSelected)
        card.tap()
        sleep(1)
        XCTAssertTrue(card.isSelected)
        shot("my presets put on")
        sideways("my presets sideways")
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertFalse(card.isSelected, "one step")
        app.swipeRight()
        sleep(2)
        if app.buttons["presets.close"].exists { app.buttons["presets.close"].tap() }
        app.openAdjust()
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        grid()
        app.buttons["gallery.select"].tap()
        for i in 1...2 { cell(i).tap() }
        app.buttons["gallery.presets"].tap()
        sleep(1)
        shot("grid presets")
        app.buttons["Sunset"].firstMatch.tap()
        let undo = app.buttons["gallery.undoPaste"]
        XCTAssertTrue(undo.waitForExistence(timeout: 60))
        XCTAssertEqual(undo.label, "Undo preset")
        XCTAssertFalse(app.buttons["gallery.matched"].exists, "a preset isn't a series")
        sleep(2)
        shot("grid preset on")
        cell(1).tap()
        openEditor()
        XCTAssertEqual(value(exposure), set)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        for _ in 0..<3 {
            if text("Edited").exists { revert() }
            app.swipeLeft()
            sleep(1)
        }
        for _ in 0..<3 { app.swipeRight() }
        sleep(1)
        if text("Edited").exists { revert() }
        openEditor()
        more("editor.presets")
        for title in ["Rename", "Delete preset"] {
            card.press(forDuration: 1.2)
            let item = app.buttons[title].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 3))
            shot("preset menu")
            item.tap()
            sleep(1)
            if title == "Rename" {
                let field = app.alerts.textFields.firstMatch
                XCTAssertTrue(field.exists)
                field.typeText(" 2")
                app.alerts.buttons["Save"].tap()
                sleep(1)
                XCTAssertEqual(card.label, "Sunset 2")
            } else {
                XCTAssertTrue(app.alerts.firstMatch.exists)
                app.alerts.buttons["Delete"].tap()
                sleep(1)
            }
        }
        XCTAssertFalse(card.exists)
        shot("preset deleted")
    }

    // MARK: -

    private func any(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    private func text(_ part: String) -> XCUIElement { app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    private func value(_ e: XCUIElement) -> String { e.value as? String ?? "" }

    /** A switch of a row is as wide as the row: only its right end switches. */
    private func flip(_ e: XCUIElement) {
        e.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        usleep(400_000)
    }

    private func openEditor() {
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(2)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 60))
        sleep(3)
        // It opens on the tab used last.
        app.openAdjust()
    }

    private func more(_ id: String) {
        app.buttons["editor.more"].tap()
        let item = app.buttons[id]
        XCTAssertTrue(item.waitForExistence(timeout: 3))
        item.tap()
        sleep(1)
    }

    private func leaveAndRevert() {
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        revert()
    }

    private func revert() {
        app.buttons["gallery.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        XCTAssertFalse(text("Edited").exists)
    }

    private func grid() {
        app.buttons["gallery.grid"].tap()
        sleep(1)
    }

    private func cell(_ i: Int) -> XCUICoordinate {
        let w = app.windows.firstMatch.frame.width
        let bar = app.buttons["gallery.filter.all"]
        let top = (bar.exists ? bar.frame.maxY : app.buttons["gallery.select"].frame.maxY) + 16 + w / 6
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w * (CGFloat(i % 3) + 0.5) / 3, dy: top + w / 3 * CGFloat(i / 3)))
    }

    private func turn(_ dx: CGFloat) {
        let from = any("editor.ruler").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 120, thenHoldForDuration: 0.1)
        usleep(500_000)
    }

    private func launch() {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        app.launchArguments = ["-AppleLanguages", "(en)"] + XCUIApplication.hintSeen
        app.launch()
        defer { leaveRestored() }
        guard !Self.allowed else { return }
        Self.allowed = true
        guard !edit.waitForExistence(timeout: 5), !photo.exists else { return }
        // A new simulator asks twice: to add photos, then to see them.
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for button in ["Allow Full Access", "Allow", "Allow Full Access"] where system.buttons[button].waitForExistence(timeout: 6) { system.buttons[button].tap() }
        // Once per simulator: the same photo twice is no series.
        guard !edit.waitForExistence(timeout: 25), !photo.exists else { return }
        app.terminate()
        app.launchEnvironment["RAWBOY_SEED_GALLERY"] = ProcessInfo.processInfo.environment["RB_SEED"]
        app.launch()
        // Putting photos in is asked for apart from seeing them.
        for button in ["Allow", "Allow Full Access"] where system.buttons[button].waitForExistence(timeout: 5) { system.buttons[button].tap() }
        XCTAssertTrue(edit.waitForExistence(timeout: 60), "the photos of RB_SEED")
        sleep(8)
        app.terminate()
        app.launchEnvironment["RAWBOY_SEED_GALLERY"] = nil
        app.launch()
    }

    /** A test that was cut off in the editor: the app comes back to it. */
    private func leaveRestored() {
        guard !edit.waitForExistence(timeout: 8), photo.exists else { return }
        app.buttons["editor.back"].tap()
        sleep(1)
    }

    private func sideways(_ name: String) {
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot(name)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
