import XCTest

/**
 * The photo editor's layers: every kind of mask by finger, the brush, the panel, undo, and copying to another photo with Move all
 * masks. Works on the first two photos of the gallery, which must have no edits, and reverts them (README.md).
 */
final class LayerEditorTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev (README.md)")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var photo: XCUIElement { value("photo") }
    private func value(_ name: String) -> XCUIElement { app.descendants(matching: .any)["editor.\(name)"].firstMatch }
    private func text(_ name: String) -> String { value(name).value as? String ?? "" }
    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { photo.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }

    private func finger(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat), speed: XCUIGestureVelocity = 250) {
        at(a.0, a.1).press(forDuration: 0.05, thenDragTo: at(b.0, b.1), withVelocity: speed, thenHoldForDuration: 0.1)
        usleep(500_000)
    }

    private func turn(_ dx: CGFloat) {
        let from = value("ruler").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 100, thenHoldForDuration: 0.1)
        usleep(500_000)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /** A row of a menu: a phone tells its label alone, in the language of the app. */
    private func item(_ id: String, _ label: String) -> XCUIElement {
        let known = app.buttons[id], ukrainian = ["Presets…": "Пресети…", "Revert to original": "Повернути оригінал"][label]
        if known.waitForExistence(timeout: 2) { return known }
        if let ukrainian, app.buttons[ukrainian].exists { return app.buttons[ukrainian] }
        return app.buttons[label]
    }

    private func open(language: String = "en", skipping: Int = 0, seed: Bool = true) throws {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        let env = ProcessInfo.processInfo.environment
        if seed, let seed = env["RB_SEED"] { app.launchEnvironment["RAWBOY_SEED_GALLERY"] = seed }
        // Metal's own checks of every draw (TEST_RUNNER_RB_METAL_CHECKS=1): a wrong one ends the app.
        if env["RB_METAL_CHECKS"] == "1" { app.launchEnvironment["MTL_DEBUG_LAYER"] = "1" }
        app.launchArguments = ["-AppleLanguages", "(\(language))"] + XCUIApplication.hintSeen
        app.launch()
        let edit = app.buttons["gallery.edit"]
        if env["RB_ALLOW_PHOTOS"] == "1", !edit.waitForExistence(timeout: 8) {
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for name in ["Allow", "Allow Full Access"] where system.buttons[name].waitForExistence(timeout: 8) { system.buttons[name].tap() }
        }
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for _ in 0..<skipping {
            app.swipeLeft()
            sleep(1)
        }
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited' OR label CONTAINS 'Змінено'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        app.openAdjust()
        sleep(1)
    }

    private func revert() {
        if app.edited != "Whole photo", app.edited != "Усе фото" { app.leaveLayer() }
        app.buttons["editor.more"].tap()
        item("editor.revert", "Revert to original").tap()
        sleep(1)
        app.alerts.buttons.element(boundBy: 1).tap()
        sleep(1)
    }

    /** Everything a finger does to a gradient, in both halves of the row, and the way back into it. */
    func testGradientByFinger() throws {
        try open()
        add("ground")
        sleep(2)
        shot("gradient new")
        turn(150)
        shot("gradient darkens")
        // The ground's ends stand 13% of the photo's height from its middle, which is 15% under the photo's; they can be taken at once, without the mask's half.
        finger((0.5, 0.78), (0.5, 0.9))
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        shot("gradient start down")
        finger((0.5, 0.52), (0.4, 0.35))
        shot("gradient end up and aside")
        finger((0.45, 0.625), (0.4, 0.5))
        shot("gradient moved")
        half("mask")
        app.tapInRow(value("mask.bend"))
        turn(-60)
        XCTAssertNotEqual(text("mask.bend"), "0")
        app.leaveLayer()
        app.buttons["editor.layers"].tap()
        sleep(1)
        app.buttons["editor.layers.more"].firstMatch.tap()
        sleep(1)
        shot("menu, edit mask")
        app.buttons["Edit mask"].tap()
        sleep(1)
        shot("gradient mask again")
        XCTAssertTrue(value("mask.bend").exists)
        XCTAssertFalse(app.buttons["editor.layers.close"].exists, "the list is closed")
        app.leaveLayer()
        // Its pin takes back to it.
        app.openAdjust()
        app.buttons["editor.layers"].tap()
        sleep(1)
        shot("list and a pin")
        app.buttons["editor.pin"].firstMatch.tap()
        sleep(1)
        XCTAssertNotEqual(app.edited, "Whole photo")
        app.leaveLayer()
        revert()
    }

    /** A local edit holds the photo, counts on its button, and is left by a tap on another tab; the switches stand on the photo. */
    func testFewerTaps() throws {
        for (language, name) in [("en", "Sky"), ("uk", "Небо")] {
            try open(language: language)
            shot("\(language) adjust")
            let layers = app.buttons["editor.layers"], counter = value("strip").label
            app.buttons["editor.adjust.more"].tap()
            sleep(1)
            shot("\(language) more")
            app.back()
            add("sky")
            XCTAssertEqual(app.edited, name)
            turn(90)
            XCTAssertTrue(photo.frame.contains(app.buttons["editor.part.mask"].frame), "on the photo")
            sleep(2)
            shot("\(language) sky")
            // Beside the handles: the photo doesn't go.
            finger((0.9, 0.9), (0.2, 0.9), speed: 800)
            shot("\(language) stays")
            sleep(1)
            XCTAssertEqual(app.edited, name)
            XCTAssertEqual(value("strip").label, counter)
            app.buttons["editor.tab.look"].tap()
            sleep(2)
            XCTAssertTrue(app.buttons["editor.tab.look"].isSelected, "opens at once")
            XCTAssertFalse(app.buttons["editor.part.mask"].exists)
            shot("\(language) look")
            app.openAdjust()
            XCTAssertEqual(layers.value as? String, "1")
            shot("\(language) one local edit")
            app.buttons["editor.tab.retouch"].tap()
            XCTAssertTrue(app.buttons["editor.retouch.heal"].waitForExistence(timeout: 5))
            sleep(8)
            shot("\(language) retouch")
            app.openAdjust()
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            shot("\(language) sideways")
            XCUIDevice.shared.orientation = .portrait
            sleep(2)
            app.buttons["editor.more"].tap()
            item("editor.presets", "Presets…").tap()
            sleep(1)
            XCTAssertTrue(app.buttons["editor.tab.adjust"].isSelected, "the presets come over the tab that is open")
            shot("\(language) presets")
            app.buttons["presets.close"].tap()
            app.openEffect("tone")
            XCTAssertFalse(app.buttons["editor.finish.reset"].exists, "nothing to reset")
            shot("\(language) effects tone")
            app.openAdjust()
            revert()
            app.buttons["editor.back"].tap()
        }
    }

    private func add(_ kind: String) {
        app.buttons["editor.layers"].tap()
        if app.buttons["editor.layers.new"].waitForExistence(timeout: 2) { app.buttons["editor.layers.new"].tap() }
        XCTAssertTrue(app.buttons["editor.layers.add.\(kind)"].waitForExistence(timeout: 3))
        app.buttons["editor.layers.add.\(kind)"].tap()
        sleep(1)
        XCTAssertNotEqual(app.edited, "Whole photo", "the new layer is what is edited")
        XCTAssertEqual(app.buttons["editor.part.mask"].isSelected, kind == "brush", "a brush paints first, the others have their values")
    }

    /** "adjust" or "mask" of the open part. */
    private func half(_ name: String) {
        app.buttons["editor.part.\(name)"].tap()
        sleep(1)
    }

    func testMasksByFinger() throws {
        try open()
        let place = photo.frame
        app.buttons["editor.layers"].tap()
        sleep(1)
        shot("add layer")
        XCTAssertTrue(app.buttons["editor.layers.add.sky"].exists, "with no local edits yet it asks at once")
        XCTAssertEqual(photo.frame, place, "the photo stays where it is")
        app.buttons["editor.layers.close"].tap()

        add("radial")
        shot("spot")
        XCTAssertEqual(photo.frame, place)
        turn(-72)
        XCTAssertNotEqual(text("layer.exposure"), "0")
        shot("spot brighter")
        XCTAssertEqual(photo.frame, place)
        finger((0.5, 0.5), (0.6, 0.55))
        shot("spot moved")
        half("mask")
        XCTAssertEqual(text("mask.feather"), "45")
        turn(-96)
        XCTAssertEqual(Float(text("mask.feather")) ?? 0, 65, accuracy: 4)
        photo.pinch(withScale: 1.4, velocity: 1)
        sleep(1)
        shot("spot larger, the photo isn't")
        app.buttons["editor.mask.invert"].tap()
        sleep(1)
        shot("spot inverted")
        app.buttons["editor.mask.brush"].tap()
        app.buttons["editor.mask.erase"].tap()
        finger((0.3, 0.3), (0.6, 0.5))
        shot("spot erased")
        app.back()
        half("adjust")
        for s in ["levels", "curve"] {
            app.openTone(s)
            sleep(1)
            turn(-60)
            shot("layer \(s)")
            XCTAssertEqual(photo.frame, place)
        }
        app.openTone("basic")
        app.tapInRow(value("layer.warmth"))
        turn(-96)
        XCTAssertNotEqual(text("layer.warmth"), "0")
        shot("layer color")
        XCTAssertEqual(photo.frame, place)

        add("sky")
        app.tapInRow(value("layer.exposure"))
        turn(72)

        add("brush")
        finger((0.2, 0.3), (0.8, 0.4))
        finger((0.8, 0.4), (0.3, 0.7))
        shot("brush")
        half("adjust")
        turn(-96)
        shot("brush brighter")
        half("mask")
        at(0.5, 0.3).doubleTap()
        sleep(4)
        XCTAssertFalse(app.buttons["editor.part.mask"].exists, "zoomed in, the photo's corner is free")
        finger((0.3, 0.6), (0.7, 0.6))
        shot("brush at 100 percent")
        at(0.5, 0.3).doubleTap()
        sleep(1)
        XCTAssertTrue(app.buttons["editor.part.mask"].exists, "and back with the whole photo")

        add("whole")
        turn(48)
        shot("whole photo")
        app.buttons["editor.layers"].tap()
        sleep(1)
        shot("layers")
        let rows = app.buttons.matching(identifier: "editor.layers.row")
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows.element(boundBy: 0).label.hasPrefix("Everything"), "the newest on top")
        app.buttons.matching(identifier: "editor.layers.eye").element(boundBy: 0).tap()
        app.buttons.matching(identifier: "editor.layers.more").element(boundBy: 0).tap()
        sleep(1)
        shot("layer menu")
        app.buttons["Duplicate"].tap()
        sleep(1)
        XCTAssertEqual(rows.count, 5)
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertEqual(rows.count, 4)
        rows.element(boundBy: 0).press(forDuration: 0.8, thenDragTo: rows.element(boundBy: 2), withVelocity: 150, thenHoldForDuration: 0.5)
        sleep(1)
        XCTAssertFalse(rows.element(boundBy: 0).label.hasPrefix("Everything"), "moved down")
        shot("layers moved")
        rows.element(boundBy: 0).tap()
        sleep(1)
        XCTAssertFalse(app.buttons["editor.layers.close"].exists, "a tap on a row closes the list")
        XCTAssertNotEqual(app.edited, "Whole photo")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("landscape")
        let sideways = photo.frame
        app.buttons["editor.layers"].tap()
        sleep(1)
        shot("landscape layers")
        XCTAssertEqual(photo.frame, sideways)
        XCTAssertTrue(app.buttons["editor.layers.close"].isHittable)
        app.buttons["editor.layers.new"].tap()
        sleep(1)
        shot("landscape add")
        XCTAssertTrue(app.buttons["editor.layers.add.whole"].isHittable)
        app.buttons["editor.layers.close"].tap()
        sleep(1)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.leaveLayer()
        sleep(1)
        XCTAssertEqual(app.edited, "Whole photo")
        XCTAssertFalse(app.buttons["editor.part.mask"].exists)
        shot("whole photo again")

        // Kept: closed, and opened again.
        app.buttons["editor.back"].tap()
        XCTAssertTrue(app.buttons["gallery.edit"].waitForExistence(timeout: 8))
        sleep(3)
        shot("viewer with layers")
        app.buttons["gallery.edit"].tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        shot("opened again")
        app.buttons["editor.layers"].tap()
        XCTAssertEqual(rows.count, 4)
        app.buttons["editor.layers.close"].tap()
        revert()
        app.buttons["editor.back"].tap()
    }

    func testCopyToAnotherPhotoAndMoveAll() throws {
        try open()
        add("radial")
        turn(-96)
        add("brush")
        finger((0.3, 0.3), (0.6, 0.35))
        half("adjust")
        turn(96)
        app.leaveLayer()
        app.buttons["editor.more"].tap()
        item("editor.copyEdits", "Copy edits").tap()
        sleep(1)
        finger((0.85, 0.5), (0.2, 0.5), speed: 500)
        let paste = app.buttons["editor.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 20))
        sleep(3)
        paste.tap()
        let move = app.buttons["editor.layers.move"]
        XCTAssertTrue(move.waitForExistence(timeout: 3))
        sleep(1)
        shot("pasted")
        let place = photo.frame
        move.tap()
        sleep(1)
        shot("move all")
        XCTAssertEqual(photo.frame, place)
        XCTAssertFalse(app.buttons["editor.move.reset"].isEnabled)
        finger((0.5, 0.5), (0.65, 0.65))
        photo.pinch(withScale: 1.5, velocity: 1)
        sleep(1)
        photo.rotate(0.5, withVelocity: 1)
        sleep(1)
        shot("moved")
        XCTAssertTrue(app.buttons["editor.move.reset"].isEnabled)
        app.buttons["editor.move.reset"].tap()
        sleep(1)
        shot("place reset")
        app.buttons["Undo"].tap()
        sleep(1)
        shot("moved again")
        // The layers' button is always there: it ends the moving and opens the list.
        app.buttons["editor.layers"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        XCTAssertFalse(app.buttons["editor.move.done"].exists)
        shot("pasted layers")
        XCTAssertEqual(app.buttons.matching(identifier: "editor.layers.row").count, 2)
        app.buttons["editor.layers.close"].tap()
        revert()
        finger((0.15, 0.5), (0.8, 0.5), speed: 500)
        sleep(3)
        revert()
        app.buttons["editor.back"].tap()
    }

    /** A photo of a series metered apart gets both cards, its match and the layers' Move. Needs a series of RB_SEED's alone in the gallery. */
    func testPasteWithAMatch() throws {
        var both = false
        for skipping in 0..<2 where !both {
            try open(skipping: skipping, seed: skipping == 0)
            add("radial")
            turn(-96)
            add("brush")
            finger((0.3, 0.3), (0.6, 0.35))
            half("adjust")
            turn(96)
            app.leaveLayer()
            app.buttons["editor.more"].tap()
            item("editor.copyEdits", "Copy edits").tap()
            sleep(1)
            finger((0.85, 0.5), (0.2, 0.5), speed: 500)
            let paste = app.buttons["editor.paste"]
            XCTAssertTrue(paste.waitForExistence(timeout: 20))
            sleep(3)
            paste.tap()
            let move = app.buttons["editor.layers.move"], match = app.descendants(matching: .any)["editor.match"].firstMatch
            XCTAssertTrue(move.waitForExistence(timeout: 3), "Move, photo \(skipping)")
            sleep(1)
            shot("pasted \(skipping)")
            both = match.exists
            revert()
            finger((0.15, 0.5), (0.8, 0.5), speed: 500)
            sleep(3)
            revert()
            app.buttons["editor.back"].tap()
            sleep(2)
        }
        try XCTSkipUnless(both, "no neighbours metered apart")
    }

    /** All the layers onto three photos in the grid, taken back by one undo, and onto them again. Needs four photos without edits. */
    func testPasteOntoSeveral() throws {
        try open()
        add("radial")
        turn(-96)
        add("brush")
        finger((0.3, 0.3), (0.6, 0.35))
        half("adjust")
        turn(96)
        app.leaveLayer()
        app.buttons["editor.more"].tap()
        item("editor.copyEdits", "Copy edits").tap()
        sleep(1)
        app.buttons["editor.back"].tap()
        let edit = app.buttons["gallery.edit"], edited = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited' OR label CONTAINS 'Змінено'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        sleep(2)
        let w = app.windows.firstMatch.frame.width
        func grid() -> CGFloat {
            app.buttons["gallery.grid"].tap()
            sleep(1)
            app.buttons["gallery.select"].tap()
            sleep(1)
            return app.buttons["Done"].frame.maxY + (app.buttons["RAW"].exists ? 60 : 8) + w / 6
        }
        var top: CGFloat = 0
        func cell(_ i: Int) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w * (CGFloat(i % 3) + 0.5) / 3, dy: top + w / 3 * CGFloat(i / 3)))
        }
        func paste() {
            for i in 1...3 { cell(i).tap() }
            XCTAssertTrue(app.staticTexts["3 Selected"].waitForExistence(timeout: 2))
            app.buttons["gallery.pasteSelected"].tap()
        }
        top = grid()
        paste()
        let undo = app.buttons["gallery.undoPaste"]
        XCTAssertTrue(undo.waitForExistence(timeout: 60))
        sleep(2)
        shot("pasted onto three")
        undo.tap()
        sleep(3)
        shot("paste undone")
        cell(1).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(edited.exists, "the whole paste taken back")
        top = grid()
        paste()
        XCTAssertTrue(undo.waitForExistence(timeout: 60))
        sleep(6)
        cell(1).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        for i in 0..<3 {
            sleep(2)
            XCTAssertTrue(edited.exists)
            shot("viewer, pasted \(i)")
            if i == 0 {
                edit.tap()
                XCTAssertTrue(photo.waitForExistence(timeout: 30))
                sleep(3)
                app.buttons["editor.layers"].tap()
                sleep(1)
                XCTAssertEqual(app.buttons.matching(identifier: "editor.layers.row").count, 2)
                app.buttons["editor.layers.close"].tap()
                app.buttons["editor.layers.move"].tap()
                XCTAssertTrue(app.buttons["editor.move.done"].waitForExistence(timeout: 3), "the card is there at the first opening")
                finger((0.5, 0.5), (0.65, 0.6))
                shot("grid paste moved")
                app.buttons["editor.move.done"].tap()
                app.buttons["editor.back"].tap()
                XCTAssertTrue(edit.waitForExistence(timeout: 8))
                sleep(2)
            }
            app.buttons["gallery.more"].tap()
            app.buttons["Revert to original"].tap()
            sleep(1)
            app.alerts.buttons["Revert"].tap()
            sleep(1)
            XCTAssertFalse(edited.exists)
            if i < 2 { app.swipeLeft() }
        }
        for _ in 0..<3 { app.swipeRight() }
        sleep(1)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        revert()
        app.buttons["editor.back"].tap()
    }
}
