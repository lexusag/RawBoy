import XCTest

/**
 * The editor's Retouch tab over photos put into the simulator's gallery: TEST_RUNNER_RB_FACES=<raw with several faces>,
 * TEST_RUNNER_RB_NO_FACES=<jpg without any>, both files of the Mac. They are test portraits: neither they nor the screenshots go to git.
 */
final class RetouchTests: XCTestCase {
    private var app: XCUIApplication!
    private static var allowed = false

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev (README.md)")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var photo: XCUIElement { app.descendants(matching: .any)["editor.photo"].firstMatch }
    private var ruler: XCUIElement { app.descendants(matching: .any)["editor.ruler"].firstMatch }
    private func value(_ name: String) -> XCUIElement { app.descendants(matching: .any)["editor.retouch.\(name)"].firstMatch }
    private func text(_ name: String) -> String { value(name).value as? String ?? "" }

    /** Every face has its own values, All changes everybody, a photo opened again has them still, and looking alone changes nothing. */
    func testFaces() throws {
        try open("RB_FACES")
        let room = photo.frame
        app.buttons["editor.tab.retouch"].tap()
        shot("looking")
        XCTAssertTrue(app.buttons["editor.face.2"].waitForExistence(timeout: 30), "several faces")
        XCTAssertEqual(photo.frame, room, "the photo stays where it is")
        sleep(1)
        shot("found")
        app.openAdjust()
        XCTAssertFalse(revertEnabled(), "looked at, not edited")
        app.buttons["editor.tab.retouch"].tap()
        app.buttons["editor.retouch.auto"].tap()
        sleep(2)
        XCTAssertEqual(text("amount"), "50")
        shot("auto for all")
        app.buttons["editor.face.2"].tap()
        app.tapInRow(value("blemishes"))
        turn(-120)
        let own = text("blemishes")
        XCTAssertNotEqual(own, "0")
        sleep(1)
        shot("one face")
        app.buttons["editor.face.1"].tap()
        XCTAssertEqual(text("blemishes"), "0", "the other face keeps its own")
        app.buttons["editor.face.all"].tap()
        XCTAssertEqual(text("blemishes"), "Mixed")
        shot("mixed")
        app.buttons["editor.face.2"].tap()
        app.buttons["editor.face.2"].tap()
        sleep(3)
        shot("close up")
        app.buttons["editor.retouch.area"].tap()
        sleep(4)
        shot("face area")
        app.buttons["editor.retouch.area"].tap()
        group("eyes")
        app.buttons["editor.retouch.auto"].tap()
        sleep(2)
        XCTAssertEqual(text("teeth"), "+30")
        shot("eyes and teeth close up")
        app.buttons["editor.face.2"].tap()
        sleep(1)
        photo.press(forDuration: 1.2)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("landscape")
        group("heal")
        sleep(1)
        shot("landscape heal")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        let edits = own
        app.terminate()
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        app.buttons["gallery.edit"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(4)
        shot("opened again, its retouch without the tab")
        app.buttons["editor.tab.retouch"].tap()
        XCTAssertTrue(app.buttons["editor.face.2"].waitForExistence(timeout: 30))
        sleep(1)
        app.buttons["editor.face.2"].tap()
        XCTAssertEqual(text("blemishes"), edits, "the same face, the same value")
        XCTAssertEqual(text("amount"), "50")
        revert()
        XCTAssertEqual(text("amount"), "0")
        app.buttons["editor.back"].tap()
    }

    func testHealAndNoFaces() throws {
        try open("RB_NO_FACES")
        app.buttons["editor.tab.retouch"].tap()
        let heal = app.buttons["editor.retouch.heal"]
        expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: heal)
        waitForExpectations(timeout: 30)
        shot("no face here: Heal")
        app.buttons["editor.retouch.skin"].tap()
        XCTAssertTrue(app.buttons["editor.retouch.select"].waitForExistence(timeout: 5), "a missed face can still be shown")
        app.openAdjust()
        app.buttons["editor.tab.retouch"].tap()
        sleep(1)
        XCTAssertTrue(heal.isSelected, "Heal each time the tab opens")
        XCTAssertTrue(app.buttons["editor.heal.clone"].exists)
        app.buttons["editor.retouch.skin"].tap()
        sleep(1)
        shot("nobody")
        app.buttons["editor.retouch.select"].tap()
        XCTAssertTrue(app.staticTexts["Tap the face that was missed"].waitForExistence(timeout: 3))
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        XCTAssertTrue(app.buttons["editor.retouch.openHeal"].waitForExistence(timeout: 40))
        shot("still nobody")
        app.buttons["editor.retouch.openHeal"].tap()
        sleep(1)
        XCTAssertFalse(app.buttons["editor.retouch.delete"].exists, "no spot is picked")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        XCTAssertTrue(app.buttons["editor.retouch.delete"].exists, "a tap heals a spot")
        shot("a spot")
        // At 100% the photo's own pixels are healed; held, the spot is there again, and after an undo too.
        app.openAdjust()
        photo.doubleTap()
        sleep(12)
        shot("full size, healed")
        let held = expectation(description: "held")
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
            let s = XCUIScreen.main.screenshot()
            DispatchQueue.main.async { self.attach(s, "full size, held"); held.fulfill() }
        }
        photo.press(forDuration: 5)
        wait(for: [held], timeout: 10)
        XCTAssertTrue(app.buttons["Undo"].isEnabled, "a spot of this run")
        app.buttons["Undo"].tap()
        sleep(3)
        shot("full size, undone")
        XCTAssertTrue(app.buttons["Redo"].isEnabled)
        app.buttons["Redo"].tap()
        photo.doubleTap()
        sleep(1)
        app.buttons["editor.tab.retouch"].tap()
        sleep(1)
        let from = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        // The finger rests first: that is no reason to only show the photo as shot.
        from.press(forDuration: 0.6, thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.42)), withVelocity: 150, thenHoldForDuration: 0.1)
        sleep(2)
        shot("a stroke")
        app.tapInRow(value("size"))
        turn(-40)
        sleep(1)
        shot("larger")
        app.buttons["editor.heal.clone"].tap()
        sleep(1)
        shot("clone")
        app.buttons["editor.retouch.delete"].tap()
        app.buttons["editor.retouch.delete"].tap()
        sleep(1)
        XCTAssertFalse(app.buttons["editor.retouch.delete"].exists, "no spot is picked")
        XCTAssertFalse(revertEnabled(), "all spots deleted: as shot")
        app.buttons["editor.back"].tap()
    }

    /** Two copies of the photo in Photos, as shot and with its retouch, to be compared by hand. They stay there. */
    func testSaveCopy() throws {
        try open("RB_FACES")
        save("copy as shot")
        app.buttons["editor.tab.retouch"].tap()
        XCTAssertTrue(app.buttons["editor.face.2"].waitForExistence(timeout: 30))
        app.buttons["editor.retouch.auto"].tap()
        sleep(2)
        group("eyes")
        app.buttons["editor.retouch.auto"].tap()
        sleep(2)
        save("copy with retouch")
        revert()
        app.buttons["editor.back"].tap()
    }

    /** A local edit around the face that is found by itself. */
    func testFaceAsALocalEdit() throws {
        try open("RB_FACES")
        app.openAdjust()
        app.buttons["editor.layers"].tap()
        let face = app.buttons["editor.layers.add.face"]
        XCTAssertTrue(face.waitForExistence(timeout: 3))
        sleep(1)
        face.tap()
        let part = app.buttons["editor.part.mask"]
        XCTAssertTrue(part.waitForExistence(timeout: 40), "a face is found")
        usleep(300_000)
        shot("face tinted")
        sleep(2)
        shot("face edited")
        app.leaveLayer()
        revert()
        app.buttons["editor.back"].tap()
    }

    /**
     * Every value of a face at its most, one after another, on the newest three photos of a phone, by hand only (RB_SHOTS=1).
     * What AUTO gives stays on the oldest of them; the others are as they were.
     */
    func testPhoneFace() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "On somebody's own phone: TEST_RUNNER_RB_SHOTS=1")
        Self.allowed = true
        launch(["RAWBOY_OPEN_GALLERY": "1", "RAWBOY_KEEP_ORIGINAL": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        sleep(4)
        func pull(_ dx: CGFloat) {
            let from = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 350, thenHoldForDuration: 0.1)
        }
        for i in 1...3 {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 40))
            sleep(2)
            app.buttons["editor.tab.retouch"].tap()
            XCTAssertTrue(app.buttons["editor.retouch.auto"].waitForExistence(timeout: 30), "a face \(i)")
            sleep(2)
            shot("\(i) none")
            photo.doubleTap()
            sleep(4)
            shot("\(i) none near")
            photo.doubleTap()
            sleep(1)
            if i == 2 {
                app.buttons["editor.retouch.area"].tap()
                sleep(4)
                shot("area")
                app.buttons["editor.retouch.area"].tap()
                for name in ["amount", "blemishes", "skinEven", "redness", "underEyes", "lines", "shine", "whites", "irisLight", "irisColor", "sharpness", "teeth"] {
                    if name == "whites" { group("eyes") }
                    app.tapInRow(value(name))
                    for _ in 0..<4 where text(name).filter(\.isNumber) != "100" { pull(-190) }
                    sleep(1)
                    print("FACE \(name) \(text(name))")
                    shot("max \(name)")
                    for _ in 0..<4 where text(name) != "0" { pull(190) }
                }
                group("skin")
            }
            app.buttons["editor.retouch.auto"].tap()
            sleep(1)
            group("eyes")
            app.buttons["editor.retouch.auto"].tap()
            sleep(2)
            shot("\(i) auto")
            if i < 3 {
                app.buttons["editor.more"].tap()
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Revert to'")).firstMatch.tap()
                sleep(1)
                app.alerts.buttons["Revert"].tap()
                sleep(1)
            }
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(6)
            if i < 3 { app.swipeLeft(); sleep(2) }
        }
        app.terminate()
    }

    /** The face made ready on opening the tab, its area and Auto, on the photo before the newest, by hand only (RB_SHOTS=1). Left unedited. */
    func testPhoneFaceReady() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "On somebody's own phone: TEST_RUNNER_RB_SHOTS=1")
        Self.allowed = true
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        sleep(4)
        app.swipeLeft()
        sleep(2)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 40))
        sleep(2)
        app.buttons["editor.tab.retouch"].tap()
        for i in 1...4 { shot("opening \(i)") }
        XCTAssertTrue(app.buttons["editor.retouch.auto"].waitForExistence(timeout: 30))
        sleep(6)
        photo.doubleTap()
        sleep(4)
        shot("none")
        app.buttons["editor.retouch.area"].tap()
        sleep(2)
        shot("area")
        app.buttons["editor.retouch.area"].tap()
        for i in 0..<6 { turn(i % 2 == 0 ? -190 : 170) }
        app.buttons["editor.retouch.auto"].tap()
        group("eyes")
        app.buttons["editor.retouch.auto"].tap()
        sleep(3)
        shot("auto")
        photo.doubleTap()
        app.buttons["editor.more"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Revert to'")).firstMatch.tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        app.buttons["editor.back"].tap()
        sleep(3)
        app.terminate()
    }

    /** How soon the first value of a photo shows, and the photos themselves put into Documents/debug, by hand only (RB_SHOTS=1). */
    func testPhoneFaceFirst() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "On somebody's own phone: TEST_RUNNER_RB_SHOTS=1")
        Self.allowed = true
        launch(["RAWBOY_OPEN_GALLERY": "1", "RAWBOY_KEEP_ORIGINAL": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        sleep(4)
        for i in 1...3 {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 40))
            sleep(3)
            if i == 2 {
                app.buttons["editor.tab.retouch"].tap()
                XCTAssertTrue(app.buttons["editor.retouch.auto"].waitForExistence(timeout: 30))
                sleep(2)
                shot("first none")
                let from = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)), start = Date()
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: -190, dy: 0)), withVelocity: 350, thenHoldForDuration: 0.1)
                for _ in 0..<8 { shot(String(format: "first %05.2f", Date().timeIntervalSince(start))); usleep(300_000) }
                print("FACE amount \(text("amount"))")
                app.buttons["editor.more"].tap()
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Revert to'")).firstMatch.tap()
                sleep(1)
                app.alerts.buttons["Revert"].tap()
                sleep(1)
            }
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(5)
            if i < 3 { app.swipeLeft(); sleep(2) }
        }
        app.terminate()
    }

    private func save(_ name: String) {
        app.buttons["editor.export"].tap()
        // The first copy asks how: as it is.
        let save = app.buttons["export.save"]
        let card = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos'")).firstMatch
        var there = false
        for _ in 0..<15 where !save.exists && !there { there = card.exists }
        if save.exists { save.tap() }
        XCTAssertTrue(there || card.waitForExistence(timeout: 90), name)
        shot(name)
        sleep(5)
    }

    /** Small screens and long words. Runs before the picture without faces is in the gallery: that one is newer and would open. */
    func testFacesInUkrainian() throws {
        try open("RB_FACES", language: "uk")
        app.buttons["editor.tab.retouch"].tap()
        shot("uk looking")
        XCTAssertTrue(app.buttons["editor.face.2"].waitForExistence(timeout: 30))
        sleep(1)
        shot("uk skin")
        group("eyes")
        sleep(1)
        shot("uk eyes")
        group("heal")
        sleep(1)
        shot("uk heal")
        app.buttons["editor.back"].tap()
    }

    // MARK: -

    private func open(_ file: String, language: String = "en") throws {
        guard let path = ProcessInfo.processInfo.environment[file] else { throw XCTSkip("\(file) not set") }
        launch(["RAWBOY_OPEN_GALLERY": "1", "RAWBOY_SEED_GALLERY": path], language: language)
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 30))
        sleep(6)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 40))
        sleep(2)
    }

    private func launch(_ environment: [String: String], language: String = "en") {
        app = XCUIApplication()
        app.launchEnvironment = environment
        app.launchArguments = ["-AppleLanguages", "(\(language))"] + XCUIApplication.hintSeen
        app.launch()
        guard !Self.allowed else { return }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.buttons["Allow"].waitForExistence(timeout: 8) { system.buttons["Allow"].tap() }
        if system.buttons["Allow Full Access"].waitForExistence(timeout: 8) { system.buttons["Allow Full Access"].tap() }
        Self.allowed = true
    }

    /** Skin, Eyes & teeth or Heal: the switch at the row's start. */
    private func group(_ name: String) {
        let item = app.buttons["editor.retouch.\(name)"]
        XCTAssertTrue(item.waitForExistence(timeout: 3), name)
        item.tap()
        sleep(1)
    }

    private func revertEnabled() -> Bool {
        app.buttons["editor.more"].tap()
        let on = app.buttons["editor.revert"].waitForExistence(timeout: 3) && app.buttons["editor.revert"].isEnabled
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
        sleep(1)
        return on
    }

    private func revert() {
        app.buttons["editor.more"].tap()
        app.buttons["editor.revert"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(2)
    }

    private func turn(_ dx: CGFloat) {
        let from = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 60, thenHoldForDuration: 0.1)
        usleep(500_000)
    }

    private func shot(_ name: String) {
        attach(XCUIScreen.main.screenshot(), name)
    }

    private func attach(_ screenshot: XCUIScreenshot, _ name: String) {
        let a = XCTAttachment(screenshot: screenshot)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
