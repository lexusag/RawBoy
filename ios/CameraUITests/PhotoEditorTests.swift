import XCTest

/**
 * The photo editor on a real iPhone, over a photo that is already in the gallery (README.md). It edits the first photo that
 * has no edits, reverts it at the end, and never shares, deletes or shoots (`testLookAtCapture`, by hand only, takes four photos). Measurements: Documents/debug/shots.txt.
 */
final class PhotoEditorTests: XCTestCase {
    private var app: XCUIApplication!
    private static var allowed = false

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests",
                      "Build with RB_ID_SUFFIX=.dev (README.md)")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var exposure: XCUIElement { app.descendants(matching: .any)["editor.exposure"].firstMatch }
    private var contrast: XCUIElement { app.descendants(matching: .any)["editor.contrast"].firstMatch }
    private var ruler: XCUIElement { app.descendants(matching: .any)["editor.ruler"].firstMatch }
    private var photo: XCUIElement { app.descendants(matching: .any)["editor.photo"].firstMatch }

    func testEditRestoreAndRevert() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        guard edit.waitForExistence(timeout: 20) else {
            shot("no photo")
            throw XCTSkip("No photo in the gallery, or no access to Photos")
        }
        sleep(2)
        pickPhoto()
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "a photo without edits")
        shot("viewer")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "the photo opens")
        sleep(3)
        // It opens on the tab used last.
        app.openAdjust()
        sleep(1)
        shot("opened")
        XCTAssertEqual(exposure.value as? String, "0")

        for i in 0..<8 { turn(i % 2 == 0 ? -110 : 60) }
        let set = exposure.value as? String
        XCTAssertNotEqual(set, "0")
        app.tapInRow(contrast)
        turn(-60)
        XCTAssertNotEqual(contrast.value as? String, "0")
        XCTAssertEqual(exposure.value as? String, set, "one value at a time")
        shot("edited")

        photo.press(forDuration: 1.5)
        photo.doubleTap()
        sleep(8)
        shot("100 percent")
        photo.doubleTap()
        sleep(2)
        photo.twoFingerTap()
        sleep(1)
        photo.twoFingerTap()

        for (name, o) in [("landscape left", UIDeviceOrientation.landscapeLeft), ("landscape right", .landscapeRight)] {
            XCUIDevice.shared.orientation = o
            sleep(2)
            let size = app.windows.firstMatch.frame.size
            XCTAssertGreaterThan(size.width, size.height, "\(name): the screen didn't turn (the phone's rotation lock?)")
            let before = contrast.value as? String
            turn(-40)
            XCTAssertNotEqual(contrast.value as? String, before, name)
            shot(name)
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        let kept = contrast.value as? String
        app.terminate()
        launch([:])
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "back in the editor after the app was ended")
        sleep(2)
        shot("restored")
        XCTAssertEqual(exposure.value as? String, set)
        XCTAssertEqual(contrast.value as? String, kept)

        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        XCTAssertEqual(exposure.value as? String, "0")
        XCTAssertEqual(contrast.value as? String, "0")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "left as it was found")
        shot("reverted")
        app.buttons["Close gallery"].tap()
        XCTAssertTrue(app.buttons["cam.manual"].waitForExistence(timeout: 10), "the camera is back")
        sleep(4)
    }

    /**
     * The color dials of a RAW+JPEG photo, edited as its RAW, and a finished copy, which stays in Photos. Needs a pair among the
     * first 45 photos; its edits are reverted at the end.
     */
    func testColorPairAndCopy() throws {
        if ProcessInfo.processInfo.environment["RB_SHOTS"] == "1" {
            // A phone: one RAW+JPEG photo of its own, one asset in Photos, which the simulator can't keep.
            launch(["RAWBOY_TEST_SETTINGS": #"{"look":"velvia50","jpeg":true}"#])
            let shutter = app.buttons["cam.shutter"]
            XCTAssertTrue(shutter.waitForExistence(timeout: 20), "no camera screen")
            sleep(12)
            shutter.tap()
            sleep(9)
        }
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for _ in 0..<45 where !app.staticTexts["JPEG + RAW"].exists {
            app.swipeLeft()
            sleep(1)
        }
        try XCTSkipUnless(app.staticTexts["JPEG + RAW"].exists, "no RAW+JPEG photo")
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        app.buttons["gallery.export"].tap()
        saved("viewer copy without edits")
        XCTAssertTrue(app.staticTexts["JPEG + RAW"].exists, "still the pair")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        XCTAssertEqual(app.file, "RAW", "a pair is edited as its RAW")
        app.openAdjust()
        let temperature = value("temperature"), saturation = value("saturation"), warmth = value("warmth")
        XCTAssertTrue(temperature.waitForExistence(timeout: 3))
        XCTAssertFalse(warmth.exists)
        app.tapInRow(temperature)
        let shotAt = temperature.value as? String
        XCTAssertTrue(shotAt?.hasSuffix("K") == true)
        shot("color as shot")
        turn(-110)
        XCTAssertNotEqual(temperature.value as? String, shotAt)
        // Slow turns there and back: the frames of a drag (Documents/debug/shots.txt).
        for i in 0..<4 { turn(i % 2 == 0 ? -140 : 140, speed: 120) }
        let set = temperature.value as? String
        XCTAssertNotEqual(set, shotAt)
        app.tapInRow(saturation)
        for i in 0..<4 { turn(i % 2 == 0 ? -140 : 140, speed: 120) }
        turn(-60)
        let vivid = saturation.value as? String
        XCTAssertNotEqual(vivid, "0")
        shot("raw warmer")

        copy("raw copy")
        app.tapInRow(temperature)
        app.buttons["editor.auto"].tap()
        sleep(1)
        XCTAssertEqual(temperature.value as? String, shotAt, "the camera's own white")
        XCTAssertEqual(saturation.value as? String, vivid, "Auto is the light and the white balance alone")
        app.buttons["Undo"].tap()
        XCTAssertEqual(temperature.value as? String, set)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertTrue(app.staticTexts["RAW + JPEG"].exists, "the edited RAW, not its copy")
        shot("viewer edited")
        app.buttons["gallery.export"].tap()
        saved("viewer copy with edits")
        app.buttons["gallery.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(2)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "both files reverted")
        shot("viewer reverted")
    }

    /** Levels and Curve of the Light tab: the graph by finger, the ruler, the dropper, undo, both ways up. Reverts at the end. */
    func testLevelsAndCurve() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        pickPhoto()
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        app.openAdjust()
        sleep(1)
        rooms("basic")
        shot("tone basic")
        let graph = value("graph")
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { graph.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        /** Of the handle last touched; a point of the curve has both its numbers on the graph. */
        func number(_ name: String) -> Float { toneNumber(name) }

        app.openTone("levels")
        XCTAssertTrue(graph.waitForExistence(timeout: 3))
        sleep(1)
        rooms("levels")
        shot("levels")
        XCTAssertEqual(number("black"), 0)
        turn(-96)
        XCTAssertEqual(number("black"), 20, accuracy: 3)
        // The white handle under the histogram and the output's over it, by finger.
        at(1, 0.88).press(forDuration: 0.05, thenDragTo: at(0.85, 0.88), withVelocity: 120, thenHoldForDuration: 0.1)
        XCTAssertEqual(number("white"), 217, accuracy: 6)
        at(0, 0.08).press(forDuration: 0.05, thenDragTo: at(0.1, 0.08), withVelocity: 120, thenHoldForDuration: 0.1)
        XCTAssertEqual(number("outBlack"), 25, accuracy: 6)
        at(0.46, 0.88).tap()
        turn(-60)
        XCTAssertGreaterThan(number("mid"), 1.2)
        shot("levels edited")
        at(0.1, 0.08).tap()
        XCTAssertEqual(number("outBlack"), 25, accuracy: 6)
        app.buttons["editor.value.reset"].tap()
        XCTAssertEqual(number("outBlack"), 0)
        app.buttons["Undo"].tap()
        XCTAssertEqual(number("outBlack"), 25, accuracy: 6)
        app.buttons["editor.tone.reset"].tap()
        at(1, 0.88).tap()
        XCTAssertEqual(number("white"), 255)
        app.buttons["Auto levels"].tap()
        sleep(1)
        shot("levels auto")
        app.tapInRow(app.buttons["editor.channel.luma"])
        turn(-48)
        shot("levels luma")

        app.openTone("curve")
        sleep(1)
        rooms("curve")
        shot("curve")
        // A tap on the line makes a point; it is dragged; a double tap takes it away.
        at(0.5, 0.5).tap()
        XCTAssertEqual(number("input"), 128, accuracy: 6)
        at(0.5, 0.5).press(forDuration: 0.05, thenDragTo: at(0.5, 0.3), withVelocity: 120, thenHoldForDuration: 0.1)
        XCTAssertEqual(number("output"), 178, accuracy: 10)
        shot("curve point")
        turn(-48)
        XCTAssertEqual(number("output"), 188, accuracy: 10)
        sleep(1)
        let y = 1 - CGFloat(number("output")) / 255
        at(0.5, y).doubleTap()
        XCTAssertEqual(number("input"), 0, "the point is gone, the one before it is picked")
        XCTAssertFalse(app.buttons["editor.curve.remove"].exists)
        app.buttons["Undo"].tap()
        app.tapInRow(app.buttons["editor.channel.blue"])
        turn(-86)
        XCTAssertEqual(number("output"), 18, accuracy: 4)
        XCTAssertEqual(app.buttons["editor.channel.blue"].value as? String, "Edited", "the dot follows the ruler")
        sleep(1)
        shot("curve blue")
        app.tapInRow(app.buttons["editor.channel.rgb"])
        app.buttons["editor.dropper"].tap()
        shot("dropper on")
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.35)).tap()
        sleep(1)
        XCTAssertFalse(app.buttons["editor.dropper"].isSelected, "one tap, one tone")
        shot("dropper point")
        // Beside RGB and Lab, which stand there on a wide photo, and not on the counter at the left.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.3)).press(forDuration: 1.2)

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("curve landscape")
        let room = photo.frame
        at(0.75, 0.25).tap()
        app.openTone("levels")
        sleep(1)
        XCTAssertEqual(photo.frame, room, "the photo stays where it is")
        shot("levels landscape")
        app.tapInRow(value("tone.black"))
        XCTAssertTrue(value("tone.black").isSelected, "all the values beside the photo")
        app.openTone("basic")
        sleep(1)
        XCTAssertEqual(photo.frame, room, "the photo stays where it is")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.openTone("curve")
        app.tapInRow(app.buttons["editor.channel.blue"])
        let kept = number("output")
        app.terminate()
        launch([:])
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "back in the editor after the app was ended")
        sleep(3)
        XCTAssertEqual(number("output"), kept, "the same part, channel and value")
        shot("tone restored")

        // Frames of slow turns (Documents/debug/shots.txt).
        for i in 0..<4 { turn(i % 2 == 0 ? -140 : 140, speed: 200) }
        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        XCTAssertEqual(number("output"), 0)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "left as it was found")
    }

    /**
     * A series: from photo to photo in the editor, edits copied and pasted there and over several photos in the grid, all taken
     * back by one Undo. Needs four photos without edits at the start of the gallery; leaves them as they were.
     */
    func testSeries() throws {
        if ProcessInfo.processInfo.environment["RB_SHOTS"] == "1" {
            launch(["RAWBOY_TEST_SETTINGS": #"{"look":"velvia50","jpeg":false}"#])
            let shutter = app.buttons["cam.shutter"]
            XCTAssertTrue(shutter.waitForExistence(timeout: 20), "no camera screen")
            sleep(8)
            for _ in 0..<8 {
                shutter.tap()
                sleep(3)
            }
            sleep(6)
        }
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(5)
        let edited = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch
        for _ in 0..<4 {
            try XCTSkipIf(edited.exists, "One of the first photos has edits")
            app.swipeLeft()
            sleep(1)
        }
        for _ in 0..<4 { app.swipeRight() }
        sleep(1)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        shot("series opened")
        XCTAssertFalse(value("strip.photo").exists, "away until asked for")
        XCTAssertFalse(app.buttons["editor.paste"].exists)
        turn(-110)
        let set = exposure.value as? String
        XCTAssertNotEqual(set, "0")
        app.buttons["editor.more"].tap()
        shot("series menu")
        item("editor.copyEdits", "Copy edits").tap()
        // As a hand does it, slowly enough to see (a recording of the screen).
        across(-0.6)
        let paste = app.buttons["editor.paste"]
        XCTAssertTrue(paste.waitForExistence(timeout: 20), "the next photo, with the edits ready to paste")
        XCTAssertEqual(exposure.value as? String, "0")
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "an undo of its own")
        sleep(3)
        shot("series next")
        paste.tap()
        XCTAssertEqual(exposure.value as? String, set)
        XCTAssertFalse(paste.exists)
        app.buttons["editor.pasted.parts"].tap()
        let light = app.buttons["copyParts.light"], color = app.buttons["copyParts.color"]
        XCTAssertTrue(light.waitForExistence(timeout: 3))
        sleep(1)
        shot("series parts")
        XCTAssertTrue(light.isSelected && color.isSelected)
        XCTAssertFalse(app.buttons["copyParts.crop"].isSelected, "the cut belongs to the one photo")
        light.tap()
        app.buttons["copyParts.copy"].tap()
        sleep(1)
        XCTAssertEqual(exposure.value as? String, "0", "all but the light")
        XCTAssertFalse(paste.exists, "it isn't offered again")
        app.buttons["Undo"].tap()
        XCTAssertEqual(exposure.value as? String, set)
        app.buttons["Undo"].tap()
        XCTAssertEqual(exposure.value as? String, "0")

        across(0.6)
        sleep(2)
        XCTAssertEqual(exposure.value as? String, set, "back on the first one")
        XCTAssertTrue(app.buttons["Undo"].isEnabled)
        // Fast through the series and back.
        for _ in 0..<3 { app.windows.firstMatch.swipeLeft(velocity: .fast) }
        for _ in 0..<3 { app.windows.firstMatch.swipeRight(velocity: .fast) }
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertEqual(exposure.value as? String, set)
        app.openStrip()
        shot("series strip")
        app.descendants(matching: .any).matching(identifier: "editor.strip.photo").element(boundBy: 2).tap()
        sleep(3)
        XCTAssertEqual(exposure.value as? String, "0")
        shot("series third")
        app.openStrip()
        app.descendants(matching: .any).matching(identifier: "editor.strip.photo").element(boundBy: 0).tap()
        sleep(2)

        app.buttons["editor.more"].tap()
        item("editor.copyEdits", "Copy edits").tap()
        sleep(1)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertTrue(edited.exists)

        app.buttons["gallery.grid"].tap()
        sleep(1)
        app.buttons["Select"].tap()
        let w = app.windows.firstMatch.frame.width
        let y = app.buttons["Done"].frame.maxY + (app.buttons["RAW"].exists ? 60 : 8) + w / 6
        func cell(_ i: Int) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w * (CGFloat(i % 3) + 0.5) / 3, dy: y + w / 3 * CGFloat(i / 3)))
        }
        for i in 1...3 { cell(i).tap() }
        XCTAssertTrue(app.staticTexts["3 Selected"].waitForExistence(timeout: 2))
        shot("series selected")
        app.buttons["gallery.pasteSelected"].tap()
        let undo = app.buttons["gallery.undoPaste"]
        usleep(400_000)
        shot("series pasting")
        XCTAssertTrue(undo.waitForExistence(timeout: 60))
        XCTAssertTrue(notice("Pasted to 3 photos").exists)
        sleep(1)
        shot("series pasted")
        undo.tap()
        sleep(2)
        shot("series undone")
        app.buttons["gallery.select"].tap()
        for i in 1...2 { cell(i).tap() }
        app.buttons["gallery.exportSelected"].tap()
        // With settings used before there is no sheet, and the card may come and go within seconds.
        let save = app.buttons["export.save"], copies = notice("Saved to Photos"), again = notice("Already in Photos")
        for _ in 0..<120 where !save.exists && !copies.exists && !again.exists { usleep(300_000) }
        if save.exists {
            sleep(5)
            shot("series export")
            save.tap()
        }
        for _ in 0..<120 where !copies.exists && !again.exists { usleep(500_000) }
        XCTAssertTrue(copies.exists || again.exists, "the picked photos are saved")
        shot("series saved")
        sleep(5)
        cell(1).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(edited.exists, "the whole paste taken back")
        app.swipeRight()
        sleep(1)
        XCTAssertTrue(edited.exists, "the first photo keeps its own")
        app.buttons["gallery.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        XCTAssertFalse(edited.exists)
    }

    /** What stands in place of a photo whose original has to come from iCloud, with originals that only pretend (DEBUG). */
    func testCloudStates() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1", "RAWBOY_PRETEND_CLOUD": "8"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(notice("Downloading from iCloud").waitForExistence(timeout: 5))
        sleep(2)
        shot("cloud downloading")
        // A single photo has no strip.
        if app.buttons["editor.strip"].exists {
            app.openStrip()
            app.descendants(matching: .any).matching(identifier: "editor.strip.photo").element(boundBy: 1).tap()
            sleep(1)
            shot("cloud another photo")
        }
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "opens once it is here")
        app.buttons["editor.back"].tap()
        sleep(2)
        app.terminate()
        app.launchEnvironment["RAWBOY_PRETEND_CLOUD"] = "offline"
        app.launchEnvironment["RAWBOY_SEED_GALLERY"] = nil
        app.launch()
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        edit.tap()
        XCTAssertTrue(app.buttons["editor.wait"].waitForExistence(timeout: 10))
        shot("cloud offline")
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "goes on by itself with the connection")
        // Left properly, or the next start would come back here.
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
        app.terminate()

        // A slow one: the ruler turns before the photo is open, and what it was turned to stays.
        app.launchEnvironment["RAWBOY_PRETEND_CLOUD"] = "slow"
        app.launch()
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(2)
        for _ in 0..<3 { app.swipeLeft() }
        sleep(1)
        edit.tap()
        sleep(1)
        XCTAssertFalse(photo.exists)
        shot("slow opening")
        turn(-50, speed: 150)
        let early = exposure.value as? String
        XCTAssertNotEqual(early, "0")
        XCTAssertFalse(photo.exists, "turned before it was open")
        XCTAssertTrue(photo.waitForExistence(timeout: 20))
        sleep(1)
        XCTAssertEqual(exposure.value as? String, early)
        shot("slow opened")
        app.buttons["Undo"].tap()
        XCTAssertEqual(exposure.value as? String, "0")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
    }

    /** The curves of Lab, on the photo and on a layer, in both ways of holding the phone, and back after the app was ended. */
    func testLabCurves() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        pickPhoto()
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        app.openAdjust()
        sleep(1)
        rooms("basic")
        let graph = value("graph"), lab = app.buttons["editor.curves.lab"], rgb = app.buttons["editor.curves.rgb"]
        func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { graph.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        func text(_ name: String) -> String { toneText(name) }
        func number(_ name: String) -> Float { Float(text(name)) ?? -999 }

        app.openTone("curve")
        XCTAssertTrue(lab.waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["editor.channel.luma"].exists, "the lightness is one of Lab's")
        lab.tap()
        sleep(1)
        rooms("lab")
        shot("lab L")
        // In 0...100, as Lab has it.
        at(0.5, 0.5).tap()
        XCTAssertEqual(number("input"), 50, accuracy: 3)
        turn(-48)
        XCTAssertGreaterThan(number("output"), 52)
        shot("lab L point")
        rgb.tap()
        XCTAssertTrue(app.buttons["editor.channel.rgb"].isSelected)
        XCTAssertEqual(lab.value as? String, "Edited", "out of sight, and at work")
        lab.tap()
        app.buttons["editor.tone.reset"].tap()

        app.tapInRow(app.buttons["editor.channel.a"])
        sleep(1)
        shot("lab a")
        XCTAssertEqual(text("output"), "0")
        turn(-80)
        XCTAssertEqual(text("output"), "0", "grey is locked")
        XCTAssertFalse(app.buttons["editor.curve.remove"].exists)
        // Enlarged: a quarter of the graph from the middle is 20 of 100.
        at(0.75, 0.25).tap()
        XCTAssertEqual(number("input"), 20, accuracy: 2)
        at(0.75, 0.25).press(forDuration: 0.05, thenDragTo: at(0.75, 0.1), withVelocity: 120, thenHoldForDuration: 0.1)
        XCTAssertEqual(number("output"), 33, accuracy: 5)
        sleep(1)
        shot("lab a point")
        app.buttons["editor.curve.zoom"].tap()
        sleep(1)
        shot("lab a whole")
        app.buttons["editor.curve.zoom"].tap()

        app.tapInRow(app.buttons["editor.channel.b"])
        sleep(1)
        at(0.5, 0.5).tap()
        XCTAssertTrue(notice("Grey can shift now").waitForExistence(timeout: 3))
        shot("lab b open")
        turn(58)
        XCTAssertLessThan(number("output"), -3)
        XCTAssertEqual(text("input"), "0")
        sleep(1)
        shot("lab b grey moved")
        app.buttons["editor.tone.reset"].tap()
        XCTAssertEqual(text("output"), "0")
        turn(58)
        XCTAssertEqual(text("output"), "0", "Reset locks it again")
        app.buttons["Undo"].tap()
        XCTAssertLessThan(number("output"), -3)

        app.buttons["editor.dropper"].tap()
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        sleep(1)
        shot("lab b dropper")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("lab landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        rooms("portrait again")
        app.tapInRow(app.buttons["editor.channel.a"])
        app.terminate()
        launch([:])
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "back in the editor after the app was ended")
        sleep(3)
        XCTAssertTrue(app.buttons["editor.channel.a"].isSelected, "the same curve")
        shot("lab restored")

        // A local edit has its own.
        app.buttons["editor.layers"].tap()
        sleep(1)
        app.buttons["editor.layers.new"].tap()
        sleep(1)
        app.buttons["editor.layers.add.whole"].tap()
        sleep(2)
        app.openTone("curve")
        sleep(1)
        app.tapInRow(app.buttons["editor.channel.b"])
        sleep(1)
        XCTAssertEqual(app.buttons["editor.channel.b"].value as? String, "", "its own curve")
        at(0.75, 0.25).press(forDuration: 0.05, thenDragTo: at(0.75, 0.1), withVelocity: 120, thenHoldForDuration: 0.1)
        sleep(1)
        shot("lab layer")
        for i in 0..<4 { turn(i % 2 == 0 ? -140 : 140, speed: 200) }
        app.leaveLayer()
        sleep(1)

        // Grey opened here is locked again after another photo, also when that was picked from another tab.
        app.openTone("curve")
        app.tapInRow(app.buttons["editor.channel.a"])
        at(0.5, 0.5).tap()
        turn(-40)
        XCTAssertGreaterThan(number("output"), 0, "open")
        app.buttons["Undo"].tap()
        app.buttons["editor.tab.look"].tap()
        sleep(1)
        let place = photo.label
        photo.swipeRight()
        sleep(4)
        photo.swipeLeft()
        sleep(4)
        XCTAssertEqual(photo.label, place)
        app.buttons["editor.tab.adjust"].tap()
        sleep(1)
        XCTAssertFalse(graph.exists, "a tab opens with its first row")
        app.openTone("curve")
        app.tapInRow(app.buttons["editor.channel.a"])
        turn(-40)
        XCTAssertEqual(text("output"), "0", "locked")

        // So has the Tone of the effects.
        app.openEffect("tone")
        app.buttons["editor.curve"].tap()
        sleep(1)
        XCTAssertTrue(rgb.isSelected)
        lab.tap()
        app.tapInRow(app.buttons["editor.channel.a"])
        sleep(1)
        XCTAssertEqual(app.buttons["editor.channel.a"].value as? String, "", "Tone's own curve")
        at(0.25, 0.75).press(forDuration: 0.05, thenDragTo: at(0.25, 0.9), withVelocity: 120, thenHoldForDuration: 0.1)
        XCTAssertLessThan(number("output"), -25)
        sleep(1)
        shot("lab tone")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("lab tone landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "left as it was found")
    }

    /** No channel is under the pills beside them, on a narrow phone and with long words too. */
    func testToneChannelsFit() throws {
        for language in ["en", "uk"] {
            launch(["RAWBOY_OPEN_GALLERY": "1"], language: language, seed: language == "en")
            let edit = app.buttons["gallery.edit"]
            try XCTSkipUnless(edit.waitForExistence(timeout: 30), "No photo in the gallery, or no access to Photos")
            sleep(3)
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(2)
            app.openAdjust()
            func fits(_ names: [String], _ beside: [String]) {
                sleep(1)
                shot("\(language) \(names.joined())")
                let row = names.map { app.buttons["editor.channel.\($0)"] } + beside.map { app.buttons[$0] }
                for (a, b) in zip(row, row.dropFirst()) {
                    XCTAssertTrue(a.exists && b.exists)
                    XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX + 1, "\(language) \(a.identifier)")
                }
                for name in names { XCTAssertGreaterThanOrEqual(app.buttons["editor.channel.\(name)"].frame.width, 32, name) }
                XCTAssertGreaterThanOrEqual(row[0].frame.minX, app.buttons["editor.row.back"].frame.maxX - 1)
                XCTAssertLessThanOrEqual(row.last!.frame.maxX, app.frame.maxX)
            }
            app.openTone("levels")
            fits(["rgb", "luma", "red", "green", "blue"], ["editor.auto", "editor.tone.reset"])
            app.openTone("curve")
            fits(["rgb", "red", "green", "blue"], ["editor.dropper", "editor.tone.reset"])
            app.buttons["editor.curves.lab"].tap()
            fits(["luma", "a", "b"], ["editor.dropper", "editor.tone.reset"])
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
        }
    }

    /** Pictures of what the tour (EditorTourTests) has not, in Ukrainian, whose words are longer. What it edits it reverts. */
    func testUkrainianFits() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"], language: "uk")
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        shot("uk viewer")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        app.openAdjust()
        app.openExport()
        sleep(8)
        shot("uk export")
        app.buttons["PNG"].tap()
        sleep(4)
        shot("uk export png")
        app.swipeDown(velocity: .fast)
        sleep(2)
        app.tapInRow(exposure)
        turn(-40)
        app.buttons["editor.more"].tap()
        sleep(1)
        shot("uk menu")
        item("editor.copyEdits", "Copy edits").tap()
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        app.openStrip()
        sleep(1)
        shot("uk strip")
        app.descendants(matching: .any).matching(identifier: "editor.strip.photo").element(boundBy: 1).tap()
        XCTAssertTrue(app.buttons["editor.paste"].waitForExistence(timeout: 20))
        if value("strip.photo").exists { app.buttons["editor.strip"].tap() }
        sleep(2)
        app.buttons["editor.paste"].tap()
        sleep(1)
        shot("uk pasted")
        app.buttons["editor.pasted.parts"].tap()
        sleep(1)
        shot("uk parts")
        XCTAssertTrue(app.buttons["copyParts.copy"].isHittable, "on the screen")
        app.buttons["sheet.close"].tap()
        sleep(1)
        app.buttons["Скасувати"].firstMatch.tap()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        photo.swipeRight()
        sleep(2)
        app.buttons["editor.more"].tap()
        item("editor.revert", "Revert to original").tap()
        sleep(1)
        app.alerts.buttons["Повернути"].tap()
        sleep(1)
        XCTAssertEqual(exposure.value as? String, "0")
        photo.swipeLeft()
        sleep(3)
        shot("uk reverted left")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        app.buttons["gallery.more"].tap()
        sleep(1)
        shot("uk viewer menu")
        // Beside the menu, to close it: it lies over the button.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)).tap()
        sleep(1)
        app.buttons["gallery.grid"].tap()
        sleep(1)
        app.buttons["gallery.select"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).tap()
        sleep(1)
        shot("uk select")
        app.terminate()
        app.launchEnvironment["RAWBOY_PRETEND_CLOUD"] = "offline"
        app.launchEnvironment["RAWBOY_SEED_GALLERY"] = nil
        app.launch()
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        for _ in 0..<5 { app.swipeLeft() }
        sleep(1)
        edit.tap()
        sleep(2)
        shot("uk offline")
        app.buttons["editor.back"].tap()
        sleep(1)
    }

    /** The open photo goes from Photos and comes back, or another takes its place; only pretended (DEBUG). */
    func testDeletedWhileOpen() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1", "RAWBOY_PRETEND_DELETED": "7"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for again in [true, false] {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            if again { turn(-50, speed: 150) }
            let set = exposure.value as? String
            XCTAssertTrue(notice("Photo was deleted").waitForExistence(timeout: 12))
            if again {
                shot("deleted")
                XCTAssertTrue(photo.waitForExistence(timeout: 15), "recovered: the editor goes on")
                sleep(1)
                XCTAssertEqual(exposure.value as? String, set, "with its edits")
                app.buttons["Undo"].tap()
            } else {
                app.buttons["editor.wait"].tap()
                XCTAssertTrue(photo.waitForExistence(timeout: 10), "the next photo")
                shot("after deleted")
            }
            sleep(1)
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(8)
        }
    }

    /**
     * For a video of the screen: goes through the tabs and the parts of Light on the first photos (RB_PHOTOS, else 6), with the
     * time of each tap in the log. Only looks: nothing is edited.
     */
    func testTabsForVideo() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        func tap(_ id: String, _ name: String) {
            guard app.buttons[id].exists else { return }
            print("MARK \(Date().timeIntervalSince1970) \(name) \(id) \(photo.frame)")
            app.buttons[id].tap()
            usleep(1_200_000)
        }
        for i in 0..<(Int(ProcessInfo.processInfo.environment["RB_PHOTOS"] ?? "") ?? 6) {
            edit.tap()
            guard photo.waitForExistence(timeout: 30) else { continue }
            sleep(3)
            let place = photo.frame, badge = app.file
            for id in ["tab.look", "effects", "row.back", "tab.adjust", "adjust.more", "whites", "curve", "section.levels", "row.back", "tab.retouch", "tab.adjust"] {
                tap("editor.\(id)", "photo \(i) \(badge)")
                XCTAssertEqual(photo.frame, place, "photo \(i), \(id)")
            }
            print("MARK \(Date().timeIntervalSince1970) end")
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(1)
            app.swipeLeft()
            sleep(1)
        }
    }

    /** More puts the rest of Adjust in the row's place and leaves the photo alone; beside the photo everything is in one list. Any iPhone, the small ones too. */
    func testMoreIsARow() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        let screen = app.windows.firstMatch.frame, place = photo.frame
        let rest = ["whites", "blacks", "localContrast", "tint", "white", "sharpening", "noise", "colorNoise"]
        let more = app.buttons["editor.adjust.more"], curve = app.buttons["editor.curve"], back = app.buttons["editor.row.back"]
        func inside(_ e: XCUIElement, _ name: String) {
            XCTAssertTrue(e.exists && e.isHittable, name)
            XCTAssertTrue(screen.insetBy(dx: -0.5, dy: -0.5).contains(e.frame), "\(name) \(e.frame)")
        }
        XCTAssertFalse(back.exists)
        XCTAssertFalse(curve.exists)
        for id in rest { XCTAssertFalse(value(id).exists, "\(id) is behind More") }
        inside(more, "More")
        shot("adjust")

        more.tap()
        sleep(1)
        XCTAssertEqual(photo.frame, place, "More leaves the photo where it is")
        XCTAssertTrue(value("whites").isSelected, "nothing changed yet: Whites")
        XCTAssertFalse(exposure.exists)
        XCTAssertFalse(more.exists)
        XCTAssertFalse(app.buttons["editor.auto"].exists)
        for (e, name) in [(back, "Adjust"), (curve, "Curve"), (ruler, "ruler")] { inside(e, name) }
        // Between the two pills there are three dials on the smallest iPhone too, the third running out at the edge.
        for (i, id) in rest.prefix(3).enumerated() {
            let f = value(id).frame
            XCTAssertTrue(f.minX >= back.frame.maxX - 1 && (i < 2 ? f.maxX : f.minX + 30) <= curve.frame.minX + 1, "\(id) \(f)")
        }
        shot("more")
        var x = -CGFloat.infinity
        for id in rest {
            XCTAssertTrue(value(id).exists, id)
            XCTAssertGreaterThan(value(id).frame.minX, x, "\(id) in its place")
            x = value(id).frame.minX
        }
        XCTAssertEqual(value("white").value as? String, "Pick")
        app.tapInRow(value("noise"))
        turn(-60)
        let noise = value("noise").value as? String
        XCTAssertEqual(photo.frame, place)
        shot("more end")

        // The dropper has its two values, then the row is the same again.
        app.tapInRow(value("white"))
        sleep(1)
        XCTAssertTrue(app.buttons["editor.whitePicker"].isSelected)
        XCTAssertTrue(value("tint").exists && (value("temperature").exists || value("warmth").exists))
        XCTAssertFalse(value("noise").exists)
        XCTAssertEqual(photo.frame, place)
        shot("white")
        app.buttons["editor.whitePicker"].tap()
        sleep(1)
        XCTAssertTrue(value("tint").isSelected)
        XCTAssertTrue(value("noise").exists)

        curve.tap()
        sleep(1)
        XCTAssertTrue(app.buttons["editor.section.levels"].exists)
        XCTAssertEqual(back.label, "Back to Adjust")
        XCTAssertEqual(photo.frame, place)
        shot("curve")
        back.tap()
        sleep(1)
        XCTAssertTrue(exposure.isSelected, "the first six dials")
        XCTAssertFalse(back.exists)
        XCTAssertEqual(more.value as? String, "Edited", "the dot")
        shot("dot")
        more.tap()
        sleep(1)
        XCTAssertTrue(value("noise").isSelected, "the first one changed")
        XCTAssertTrue(value("noise").isHittable, "scrolled to it")

        for (name, turned) in [("left", UIDeviceOrientation.landscapeLeft), ("right", .landscapeRight)] {
            XCUIDevice.shared.orientation = turned
            sleep(2)
            XCTAssertFalse(more.exists)
            XCTAssertFalse(back.exists, "one list, nowhere to go back to")
            XCTAssertTrue(value("noise").isSelected, name)
            XCTAssertEqual(value("noise").value as? String, noise)
            shot("sideways \(name)")
            var y = -CGFloat.infinity
            for e in [exposure, contrast, app.staticTexts["More light"], value("whites"), value("blacks"), value("localContrast"), app.staticTexts["Color"],
                      value("tint"), value("white"), app.staticTexts["Detail"], value("sharpening"), value("noise"), value("colorNoise")] {
                XCTAssertTrue(e.exists, name)
                XCTAssertGreaterThan(e.frame.minY, y, "\(e.identifier) \(e.label)")
                y = e.frame.minY
            }
            let wide = app.windows.firstMatch.frame, still = photo.frame
            for id in ["editor.curve", "editor.auto"] { XCTAssertTrue(app.buttons[id].isHittable && wide.contains(app.buttons[id].frame), id) }
            app.tapInRow(value("blacks"))
            XCTAssertTrue(value("blacks").isSelected)
            XCTAssertEqual(photo.frame, still)
            shot("sideways \(name) blacks")
            app.tapInRow(value("noise"))
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        XCTAssertTrue(value("noise").isSelected, "upright the row that has it")
        XCTAssertTrue(back.exists)
        XCTAssertEqual(photo.frame, place)
        back.tap()
        XCTAssertTrue(exposure.waitForExistence(timeout: 3))
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertNotEqual(more.value as? String, "Edited")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    /** The photo stands still whatever the panel under it shows. */
    func testPhotoStaysPut() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        for (name, turned) in [("upright", UIDeviceOrientation.portrait), ("sideways", .landscapeLeft)] {
            XCUIDevice.shared.orientation = turned
            sleep(2)
            let place = photo.frame
            for tab in ["look", "retouch", "crop", "adjust"] {
                app.buttons["editor.tab.\(tab)"].tap()
                sleep(1)
                XCTAssertEqual(photo.frame, place, "\(name), \(tab)")
                shot("still \(name) \(tab)")
            }
            for section in ["levels", "curve", "basic"] {
                app.openTone(section)
                sleep(1)
                XCTAssertEqual(photo.frame, place, "\(name), \(section)")
            }
            let strip = app.buttons["editor.strip"]
            if strip.exists {
                strip.tap()
                sleep(1)
                XCTAssertEqual(photo.frame, place, "\(name), strip")
                shot("still \(name) strip")
                strip.tap()
            }
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    /** Another film and its strength, the effects and their Tone, the cut and the detail, upright and on both sides; everything is reverted at the end. */
    func testLookFinishCropDetail() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        pickPhoto()
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        let undo = app.buttons["Undo"]
        app.buttons["editor.tab.look"].tap()
        sleep(4)
        shot("film")
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'editor.film.' AND identifier != 'editor.film.shot'"))
        cards.element(boundBy: 2).tap()
        sleep(2)
        let was = ruler.value as? String
        turn(60)
        XCTAssertNotEqual(ruler.value as? String, was, "the strength")
        shot("film picked")
        XCTAssertTrue(undo.isEnabled)

        app.openEffect("tone")
        XCTAssertEqual(app.edited, "Effects")
        shot("tone")
        turn(-60)
        XCTAssertNotEqual(value("finish.exposure").value as? String, "0")
        app.tapInRow(value("finish.warmth"))
        turn(-90)
        XCTAssertNotEqual(value("finish.warmth").value as? String, "0")
        app.buttons["editor.curve"].tap()
        sleep(1)
        let graph = value("graph")
        graph.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: graph.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        sleep(1)
        shot("tone curve")
        app.back()
        app.back()
        let eye = app.buttons["editor.effect.eye"]
        XCTAssertEqual(value("effect.tone").value as? String, "On")
        eye.tap()
        sleep(1)
        XCTAssertEqual(value("effect.tone").value as? String, "Off")
        eye.tap()

        for e in ["grain", "bloom", "halation", "leak"] {
            app.tapInRow(value("effect.\(e)"))
            let was = value("effect.\(e)").value as? String
            turn(-120)
            XCTAssertNotEqual(value("effect.\(e)").value as? String, was, e)
        }
        shot("effects")
        // Off keeps the value, and turning switches on.
        app.tapInRow(value("effect.bloom"))
        let bloom = value("effect.bloom").value as? String
        eye.tap()
        XCTAssertEqual(value("effect.bloom").value as? String, "Off")
        eye.tap()
        XCTAssertEqual(value("effect.bloom").value as? String, bloom)
        app.buttons["editor.value.reset"].tap()
        XCTAssertEqual(value("effect.bloom").value as? String, "Off")
        sleep(1)
        XCTAssertFalse(app.buttons["editor.value.reset"].exists, "only for a value that was changed")
        undo.tap()
        XCTAssertEqual(value("effect.bloom").value as? String, bloom)
        app.tapInRow(value("effect.frame"))
        for f in ["film", "none", "film"] {
            value("frame.\(f)").tap()
            sleep(3)
            XCTAssertTrue(value("frame.\(f)").isSelected, f)
        }
        shot("frame")
        app.back()
        XCTAssertEqual(value("effect.frame").value as? String, "Film")

        app.more("noise")
        turn(-60)
        shot("detail")
        app.more("localContrast")
        turn(-120)
        XCTAssertNotEqual(value("localContrast").value as? String, "0")

        app.more("tint")
        let dropper = app.buttons["editor.whitePicker"], tint = value("tint"), white = value("white")
        let tintWas = tint.value as? String
        for (name, from, to) in [("across", CGVector(dx: 0.2, dy: 0.5), CGVector(dx: 0.75, dy: 0.45)), ("corner", CGVector(dx: 0.5, dy: 0.5), CGVector(dx: 0.96, dy: 0.12))] {
            if !dropper.exists { app.tapInRow(white); XCTAssertTrue(dropper.waitForExistence(timeout: 3)) }
            let seen = expectation(description: name)
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                a.name = "loupe \(name)"
                a.lifetime = .keepAlways
                self.add(a)
                seen.fulfill()
            }
            photo.coordinate(withNormalizedOffset: from).press(forDuration: 0.6, thenDragTo: photo.coordinate(withNormalizedOffset: to), withVelocity: 300, thenHoldForDuration: 4)
            wait(for: [seen], timeout: 10)
            sleep(1)
            XCTAssertTrue(photo.exists)
            shot("loupe \(name) let go")
            if !dropper.exists {
                // One drag is one step.
                undo.tap()
                XCTAssertEqual(tint.value as? String, tintWas, name)
            }
        }
        if !dropper.exists { app.tapInRow(white); XCTAssertTrue(dropper.waitForExistence(timeout: 3)) }
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        shot("white picked")

        app.buttons["editor.tab.crop"].tap()
        sleep(1)
        let frame = value("cropFrame")
        XCTAssertTrue(frame.exists)
        let whole = frame.value as? String
        frame.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: 4, dy: 4))
            .press(forDuration: 0.1, thenDragTo: frame.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.2)))
        sleep(1)
        XCTAssertNotEqual(frame.value as? String, whole)
        turn(-40)
        XCTAssertNotEqual(value("crop.straighten").value as? String, "0.0°")
        shot("crop")
        app.tapInRow(app.buttons["editor.crop.rotate"])
        app.tapInRow(app.buttons["editor.crop.flip"])
        sleep(1)
        shot("crop turned")
        app.tapInRow(app.buttons["editor.crop.rotate"])
        app.tapInRow(app.buttons["editor.crop.rotate"])
        app.tapInRow(app.buttons["editor.crop.rotate"])

        for (name, o) in [("left", UIDeviceOrientation.landscapeLeft), ("right", .landscapeRight)] {
            XCUIDevice.shared.orientation = o
            sleep(2)
            shot("crop \(name)")
            for tab in ["look", "adjust"] {
                if tab == "look" { app.openLooks() } else { app.openAdjust() }
                sleep(1)
                shot("\(tab) \(name)")
                XCTAssertTrue(ruler.isHittable, "\(tab) \(name)")
                guard tab == "adjust" else { continue }
                for part in ["levels", "curve"] {
                    app.openTone(part)
                    XCTAssertTrue(ruler.isHittable, "\(part) \(name)")
                    shot("\(part) \(name)")
                }
                app.openTone("basic")
            }
            app.buttons["editor.tab.crop"].tap()
        }
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.openAdjust()
        sleep(1)
        shot("cropped")
        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(2)
        app.openLooks()
        sleep(1)
        XCTAssertTrue(app.buttons["editor.film.shot"].isSelected, "the film it was shot with")
        shot("reverted")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    /** A film tapped before the photo is analysed is picked as soon as it is. */
    func testFilmTappedAtOnce() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(app.buttons["editor.tab.look"].waitForExistence(timeout: 30))
        app.openLooks()
        // Not the one the photo was shot with: that is As shot.
        let film = app.buttons["editor.film.film:portra800"]
        XCTAssertTrue(film.waitForExistence(timeout: 30))
        // The panel is off while the photo opens.
        let on = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: film)
        wait(for: [on], timeout: 60)
        film.tap()
        let picked = expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: film)
        wait(for: [picked], timeout: 20)
        sleep(1)
        shot("film at once")
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertTrue(app.buttons["editor.film.shot"].isSelected)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    /** A JPEG has its look in the picture: a film comes on top, and As shot takes it off. Needs one among the first photos. */
    func testLookOnAJpeg() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        // One just put into the gallery (RB_SEED) stands before the photo that was first.
        for i in 0..<10 where app.file != "JPEG" {
            if i < 3 { photo.swipeRight() } else { photo.swipeLeft() }
            sleep(2)
        }
        try XCTSkipUnless(app.file == "JPEG", "no JPEG")
        app.openLooks()
        // Words, or a mark on the card where the file itself says so.
        let marked = app.buttons["editor.film.shot"].value as? String == "In photo"
        XCTAssertTrue(marked || app.staticTexts["The film look is already in this JPEG"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Choose a look to set its strength"].exists)
        XCTAssertFalse(ruler.exists, "no strength to set")
        sleep(4)
        shot("jpeg film")
        let asShot = app.buttons["editor.film.shot"]
        XCTAssertTrue(asShot.isSelected)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'editor.film.film:'")).element(boundBy: 2).tap()
        sleep(2)
        XCTAssertFalse(asShot.isSelected)
        XCTAssertTrue(ruler.exists)
        turn(80)
        shot("jpeg film picked")
        app.openEffects()
        // Known to be in the file: the film picked doesn't bring it again.
        if marked { XCTAssertEqual(value("effect.grain").value as? String, "In photo") }
        app.openEffect("tone")
        app.tapInRow(value("finish.saturation"))
        turn(-80)
        XCTAssertNotEqual(value("finish.saturation").value as? String, "0")
        shot("jpeg tone")
        app.openEffect("bloom")
        turn(-160)
        XCTAssertNotEqual(value("effect.bloom").value as? String, "Off")
        shot("jpeg effects")
        app.more("white")
        XCTAssertTrue(app.staticTexts["Tap something grey or white"].waitForExistence(timeout: 3))
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45)).tap()
        sleep(2)
        shot("jpeg white")
        let warmth = Float((value("warmth").value as? String ?? "").replacingOccurrences(of: "\u{2212}", with: "-")) ?? 999
        XCTAssertLessThanOrEqual(abs(warmth), 100, "on the ruler")
        app.buttons["editor.tab.crop"].tap()
        sleep(1)
        app.tapInRow(app.buttons["editor.crop.aspect"])
        app.buttons["1:1"].tap()
        sleep(1)
        shot("jpeg square")
        app.buttons["Undo"].tap()
        sleep(1)
        XCTAssertEqual(value("cropFrame").value as? String, "100% of the width, 100% of the height")
        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(1)
        app.openEffect("tone")
        XCTAssertEqual(value("finish.saturation").value as? String, "0", "no Tone left")
        app.openLooks()
        XCTAssertTrue(app.staticTexts["Choose a look to set its strength"].waitForExistence(timeout: 3), "as it was")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    private func item(_ id: String, _ label: String) -> XCUIElement {
        let known = app.buttons[id]
        return known.waitForExistence(timeout: 2) ? known : app.buttons[label]
    }

    private func notice(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func across(_ share: CGFloat) {
        let from = photo.coordinate(withNormalizedOffset: CGVector(dx: share < 0 ? 0.85 : 0.15, dy: 0.5))
        from.press(forDuration: 0.03, thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: (share < 0 ? 0.85 : 0.15) + share, dy: 0.5)),
                   withVelocity: 500, thenHoldForDuration: 0)
    }

    /** A number of Levels or the curve, wherever it is shown: in the list beside the photo, on the graph (a point's two), or on the ruler. */
    private func toneText(_ name: String) -> String {
        let cell = value("tone.\(name)")
        var text = (cell.exists ? cell : ruler).value as? String ?? ""
        if !cell.exists, name == "input" || name == "output", let both = value("graph").value as? String {
            let word = name == "input" ? "Input " : "Output "
            text = both.components(separatedBy: ", ").first { $0.hasPrefix(word) }.map { String($0.dropFirst(word.count)) } ?? ""
        }
        return text.replacingOccurrences(of: "\u{2212}", with: "-")
    }
    private func toneNumber(_ name: String) -> Float { Float(toneText(name)) ?? -1 }

    private func value(_ name: String) -> XCUIElement { app.descendants(matching: .any)["editor.\(name)"].firstMatch }

    /** Where the photo has its room in this part of the editor. */
    /** The photo's place, the same whatever is open under it. */
    private var room: CGRect?
    private func rooms(_ name: String) {
        if let room { XCTAssertEqual(photo.frame, room, "the photo stays where it is, \(name)") } else { room = photo.frame }
    }

    private func copy(_ name: String) {
        app.buttons["editor.export"].tap()
        saved(name)
    }

    /** The first copy asks how: as it is. */
    private func saved(_ name: String) {
        let save = app.buttons["export.save"]
        // Without the export screen a small photo is saved, and its card gone, within seconds: look for both.
        var there = false
        for _ in 0..<15 where !save.exists && !there { there = card.exists }
        if save.exists { save.tap() }
        XCTAssertTrue(there || card.waitForExistence(timeout: 90), name)
        shot(name)
        sleep(5)
    }

    /**
     * The export screen, a copy in one tap, the same one again, and both ways of holding the phone. The copies stay in Photos;
     * edits are reverted.
     */
    func testExport() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        pickPhoto()
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        turn(-110)
        let frame = photo.frame
        app.openExport()
        let save = app.buttons["export.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        let size = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '≈'")).firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 60), "the file's size")
        shot("export jpeg")
        for format in ["HEIC", "PNG", "TIFF"] {
            app.buttons[format].tap()
            sleep(3)
            XCTAssertEqual(app.staticTexts["Lossless"].exists, format != "HEIC")
            shot("export \(format)")
        }
        app.buttons["JPEG"].tap()
        app.buttons["export.side"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Medium'")).firstMatch.tap()
        app.buttons["export.color"].tap()
        app.buttons["sRGB"].tap()
        sleep(3)
        shot("export medium")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("export landscape")
        XCTAssertTrue(save.isHittable)
        save.tap()
        XCTAssertTrue(app.staticTexts["Saved to Photos"].waitForExistence(timeout: 60))
        shot("saved landscape")
        for name in ["editor.back", "editor.export", "editor.more", "editor.tab.adjust"] { XCTAssertTrue(app.buttons[name].isHittable, name) }
        XCUIDevice.shared.orientation = .portrait
        sleep(5)
        app.openExport()
        save.tap()
        XCTAssertTrue(app.staticTexts["Already in Photos"].waitForExistence(timeout: 20))
        XCTAssertEqual(photo.frame, frame, "the card doesn't move the photo")
        shot("already there")
        for name in ["editor.back", "editor.export", "editor.more", "editor.tab.adjust"] { XCTAssertTrue(app.buttons[name].isHittable, name) }
        app.buttons["export.settings"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the card leads to the settings")
        app.swipeDown(velocity: .fast)
        sleep(2)
        app.buttons["Undo"].tap()
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        shot("viewer after")
    }

    /** Several photos at once: edits the first two and saves both, picked in the grid. */
    func testExportSeries() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        for i in 0..<2 {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(2)
            turn(i == 0 ? -110 : 90)
            if i == 0 {
                app.buttons["editor.back"].tap()
                XCTAssertTrue(edit.waitForExistence(timeout: 5))
                sleep(1)
                app.swipeLeft()
                sleep(1)
            }
        }
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        exportPicked("TIFF", shots: true)
        // Two small photos are saved, and their card gone, within seconds: look for both.
        var saving = false, there = false
        for _ in 0..<600 where !there {
            saving = saving || app.buttons["export.stop"].exists
            there = done.exists
        }
        XCTAssertTrue(there, "saved, seen on its way: \(saving)")
        shot("series saved")
        sleep(1)
    }

    /**
     * A series goes on after the app was ended and after it was left, without saving a photo twice, and Stop ends it. Two edited
     * photos at least; the copies stay in Photos.
     */
    func testExportGoesOn() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for i in 0..<2 {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(2)
            turn(i == 0 ? -70 : 50)
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(2)
            if i == 0 { app.swipeLeft() }
            sleep(1)
        }
        let start = count()
        let photos = 2
        exportPicked("TIFF")
        XCTAssertTrue(app.buttons["export.stop"].waitForExistence(timeout: 5))
        app.terminate()
        launch(["RAWBOY_OPEN_GALLERY": "1"], seed: false)
        shot("after the app was ended")
        XCTAssertTrue(savedAll(), "it goes on by itself")
        shot("went on")

        exportPicked("PNG")
        XCTAssertTrue(app.buttons["export.stop"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        XCTAssertTrue(savedAll(), "back from the home screen")

        exportPicked("HEIC")
        app.buttons["export.stop"].tap()
        sleep(15)
        XCTAssertFalse(app.buttons["export.stop"].exists)
        endSelecting()
        cell(0).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(3)
        let end = count()
        shot("all of it")
        // Stop comes at once: at most the copy Photos was taking already.
        XCTAssertGreaterThanOrEqual(end, start + 2 * photos)
        XCTAssertLessThanOrEqual(end, start + 2 * photos + 1)
    }

    /** Adjust is what opens, whatever tab the editor was left in, and when it comes back after the app was ended. */
    func testOpensOnAdjust() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for left in ["retouch", "look", "crop"] {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(2)
            XCTAssertTrue(app.buttons["editor.tab.adjust"].isSelected, "before \(left)")
            XCTAssertTrue(exposure.isSelected)
            app.buttons["editor.tab.\(left)"].tap()
            sleep(1)
            XCTAssertTrue(app.buttons["editor.tab.\(left)"].isSelected)
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(1)
        }
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        app.openEffect("tone")
        app.buttons["editor.curve"].tap()
        sleep(2)
        app.terminate()
        launch(["RAWBOY_OPEN_GALLERY": "1"], seed: false)
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "back in the editor")
        sleep(3)
        XCTAssertTrue(app.buttons["editor.tab.adjust"].isSelected, "back after the app was ended")
        XCTAssertTrue(exposure.isSelected, "not the curve of the effects' Tone")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
    }

    /** The app was ended in the editor: it comes back there, and the gallery gets the picture with the edits once the editor closes. */
    func testBackAfterBeingEnded() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        app.openAdjust()
        turn(-120)
        sleep(2)
        app.terminate()
        launch(["RAWBOY_OPEN_GALLERY": "1"], seed: false)
        XCTAssertTrue(photo.waitForExistence(timeout: 30), "back in the editor")
        sleep(4)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(6)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists)
        shot("edited in the gallery")
        // Opened by hand, for its line in shots.txt beside the one that came back.
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(6)
        app.swipeLeft()
        sleep(1)
    }

    /** The frame and the date from the Effects, the app left and opened again with the editor up, then out to the camera's screen. */
    func testFrameAndBackToTheCamera() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        app.openEffect("frame")
        for kind in ["film", "date", "none", "film"] {
            app.tapInRow(value("frame.\(kind)"))
            sleep(1)
            // A file without a date says so.
            let undated = kind == "date" && app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'date of this photo'")).firstMatch.exists
            if !undated { XCTAssertEqual(value("frame.\(kind)").value as? String, "On", kind) }
            shot("frame \(kind)")
        }
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "still in the editor")
        sleep(2)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(5)
        shot("framed in the gallery")
        app.buttons["Close gallery"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 8))
        sleep(2)
        shot("camera")
    }

    /** Photos opened one after another while a series is being saved: both decode full-size photos, neither may wait for the other for good. */
    func testOpenPhotosWhileSaving() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for i in 0..<2 {
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(2)
            turn(i == 0 ? -90 : 80)
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(1)
            if i == 0 { app.swipeLeft() }
            sleep(1)
        }
        var during = 0
        for (i, format) in ["TIFF", "PNG", "HEIC"].enumerated() {
            sleep(1)
            exportPicked(format)
            // Pulled down, the progress goes on in its small card.
            usleep(700_000)
            if app.buttons["export.stop"].exists {
                let title = app.staticTexts["export.title"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                title.press(forDuration: 0.05, thenDragTo: title.withOffset(CGVector(dx: 0, dy: 300)))
                sleep(1)
                shot("progress pulled down \(format)")
            }
            endSelecting()
            cell(i % 2).tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            edit.tap()
            if app.buttons["export.stop"].exists { during += 1 }
            XCTAssertTrue(photo.waitForExistence(timeout: 30), "opened while \(format) is saved")
            photo.doubleTap() // 100%: the full-size photo beside the export's
            XCTAssertTrue(savedAll(), format)
            photo.doubleTap()
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
        }
        print("bench editor opened while saving: \(during) of 3")
        try XCTSkipIf(during == 0, "every copy was saved before the next photo opened: seed larger photos")
    }

    /** The queue has come to its end. Small photos may be saved, and their card gone, before the test looks: the count at the end tells. */
    private func savedAll() -> Bool {
        sleep(3)
        for _ in 0..<180 where !done.exists && app.buttons["export.stop"].exists { sleep(1) }
        return done.exists || !app.buttons["export.stop"].exists
    }

    /** Either card: a photo with the same edits and settings as before isn't saved again. */
    private var card: XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos' OR label == 'Already in Photos'")).firstMatch
    }
    private var done: XCUIElement { app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos'")).firstMatch }

    /** The photos in the gallery, from the viewer's "3 of 12". */
    private func count() -> Int {
        let label = app.staticTexts.matching(NSPredicate(format: "label MATCHES '[0-9]+ of [0-9]+.*'")).firstMatch.label
        return Int(label.components(separatedBy: " of ").last?.prefix { $0.isNumber } ?? "") ?? -1
    }

    /** The photos stay picked after an export. */
    private func endSelecting() {
        let select = app.buttons["gallery.select"]
        if select.exists, select.label == "Done" { select.tap() }
    }

    private func cell(_ i: Int) -> XCUICoordinate {
        let w = app.windows.firstMatch.frame.width, bar = app.buttons["gallery.filter.all"]
        let top = (bar.exists ? bar.frame.maxY : app.buttons["gallery.select"].frame.maxY) + 16 + w / 6
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w * (CGFloat(i % 3) + 0.5) / 3, dy: top + w / 3 * CGFloat(i / 3)))
    }

    /** Exports the first two photos of the gallery as [format], picked in the grid. */
    private func exportPicked(_ format: String, shots: Bool = false) {
        if app.buttons["gallery.grid"].exists { app.buttons["gallery.grid"].tap() }
        XCTAssertTrue(app.buttons["gallery.select"].waitForExistence(timeout: 5))
        endSelecting()
        app.buttons["gallery.select"].tap()
        cell(0).tap()
        cell(1).tap()
        XCTAssertTrue(app.staticTexts["2 Selected"].waitForExistence(timeout: 3))
        app.buttons["gallery.exportSelected"].tap()
        XCTAssertTrue(app.buttons["export.save"].waitForExistence(timeout: 5))
        app.buttons[format].tap()
        if shots {
            sleep(6)
            shot("export several")
        }
        app.buttons["export.save"].tap()
    }

    /** A RAW+JPEG pair without edits goes out as its JPEG, as the gallery shows it. Needs one as the newest photo. */
    func testCopyOfAPairIsItsJpeg() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        try XCTSkipUnless(app.buttons["gallery.edit"].waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        for _ in 0..<15 where !app.staticTexts["JPEG + RAW"].exists || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists {
            app.swipeLeft()
            sleep(1)
        }
        try XCTSkipUnless(app.staticTexts["JPEG + RAW"].exists, "no RAW+JPEG photo")
        app.buttons["gallery.export"].tap()
        let save = app.buttons["export.save"]
        var saved = false
        for _ in 0..<25 where !save.exists && !saved { saved = card.exists }
        XCTAssertTrue(app.buttons["export.raw"].exists, "its RAW too")
        shot("pair export")
        if save.exists { save.tap() }
        saved = saved || card.waitForExistence(timeout: 60)
        shot("pair copy")
        XCTAssertTrue(saved)
    }

    /** Frames of quick turns and of slow ones: the `drag of` lines of shots.txt. */
    func testDragFrames() throws {
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(2)
        pickPhoto()
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        // The same turns for both, so that their frames can be compared.
        for dial in [contrast, exposure] {
            app.tapInRow(dial)
            for i in 0..<4 { turn(i % 2 == 0 ? -140 : 140, speed: 200) }
            for i in 0..<2 { turn(i % 2 == 0 ? -80 : 80) }
            dial.doubleTap()
            sleep(1)
            XCTAssertEqual(dial.value as? String, "0")
        }
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(1)
    }

    /**
     * Run by hand only (RB_SPEED=1), for the numbers of the phone: Noise, Exposure with Local contrast, Share, Stop and closing, on the
     * newest RAW without edits. The results are the `editor` lines of shots.txt and the `bench` lines here. It is reverted, nothing is
     * saved to Photos, and no pictures of the screen are kept: they would show the photos of whoever the phone belongs to.
     */
    func testPhoneSpeed() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SPEED"] != "1", "By hand only: TEST_RUNNER_RB_SPEED=1")
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        func revert() {
            app.buttons["editor.more"].tap()
            app.buttons["Revert to original"].tap()
            sleep(1)
            app.alerts.buttons["Revert"].tap()
            sleep(2)
        }
        // It comes back to the editor when it was ended there. RB_REVERT=1: by a run of this test that failed and left its edits.
        if photo.waitForExistence(timeout: 6) {
            sleep(2)
            if ProcessInfo.processInfo.environment["RB_REVERT"] == "1" { revert() }
            app.buttons["editor.back"].tap()
        } else if ProcessInfo.processInfo.environment["RB_REVERT"] == "1" {
            return XCTFail("the editor didn't come back: nothing was touched")
        }
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(3)
        pickPhoto()
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        func drags(_ n: Int = 4) { for i in 0..<n { turn(i % 2 == 0 ? -130 : 110, speed: 200) } }
        app.openAdjust()
        app.tapInRow(exposure)
        drags()
        app.more("noise")
        drags(6)
        turn(-120)
        app.more("localContrast")
        turn(-120)
        app.openAdjust()
        app.tapInRow(exposure)
        drags()

        let sheet = app.otherElements["ActivityListView"], share = app.buttons["export.share"], stop = app.buttons["export.stop"]
        app.openExport()
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        sleep(5)
        var start = Date()
        share.tap()
        XCTAssertTrue(sheet.waitForExistence(timeout: 60))
        print(String(format: "bench phone share: %.1f s to the share sheet", Date().timeIntervalSince(start)))
        let close = sheet.buttons["header.closeButton"].firstMatch
        if close.exists { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.12)).tap() }
        sleep(2)
        turn(-60)
        app.openExport()
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        // By its place: a phone may be done before a tap on the button itself arrives.
        if stop.waitForExistence(timeout: 2) {
            let place = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: stop.frame.midX, dy: stop.frame.midY))
            start = Date()
            place.tap()
            _ = stop.waitForNonExistence(timeout: 10)
            print(String(format: "bench phone stop: %.1f s until it was gone", Date().timeIntervalSince(start)))
        }
        sleep(3)
        print("bench phone stop: share sheet came anyway \(sheet.exists)")
        if sheet.exists {
            if close.exists { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.12)).tap() }
            sleep(2)
        }
        // Closed right after a drag, with the work of the photo at its most.
        turn(-60)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(7)

        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        revert()
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        sleep(6)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "reverted")
    }

    /**
     * Run by hand only (RB_SHOTS=1): four photos with four looks (RAW, RAW with DR, RAW+JPEG, Pure RAW), then the camera set to a
     * fifth and each photo opened, changed and reverted. The results are the `editor look` lines of shots.txt. The copy's
     * settings stay as they were (RAWBOY_TEST_SETTINGS); the four photos stay in Photos.
     */
    func testLookAtCapture() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        for (i, settings) in [#"{"film":"kodachrome64"}"#, #"{"mono":"trixpush","dr":1}"#, #"{"look":"velvia50","jpeg":true}"#,
                              #"{"film":"velvia100","pure":true}"#].enumerated() {
            launch(["RAWBOY_TEST_SETTINGS": settings])
            let shutter = app.buttons["cam.shutter"]
            XCTAssertTrue(shutter.waitForExistence(timeout: 20), "no camera screen")
            sleep(3)
            shutter.tap()
            sleep(9)
            shot("shot \(i + 1)")
        }
        launch(["RAWBOY_TEST_SETTINGS": #"{"film":"portra800","strength":50}"#, "RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(3)
        for n in stride(from: 4, through: 1, by: -1) {
            shot("viewer \(n)")
            edit.tap()
            XCTAssertTrue(photo.waitForExistence(timeout: 30))
            sleep(3)
            shot("editor \(n)")
            XCTAssertEqual(exposure.value as? String, "0")
            for i in 0..<4 { turn(i % 2 == 0 ? -140 : 110, speed: 200) }
            XCTAssertNotEqual(exposure.value as? String, "0")
            app.buttons["editor.more"].tap()
            app.buttons["Revert to original"].tap()
            sleep(1)
            app.alerts.buttons["Revert"].tap()
            sleep(2)
            XCTAssertEqual(exposure.value as? String, "0")
            shot("reverted \(n)")
            app.buttons["editor.back"].tap()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(1)
            if n > 1 { app.swipeLeft() }
            sleep(2)
        }
    }

    /**
     * Run by hand only (RB_SHOTS=1), for the numbers of the phone: one RAW photo is taken, then the slow tools are used on it, 16
     * layers last. The results are the `editor drag` lines of shots.txt. It is reverted; it and one copy of it stay in Photos.
     */
    func testHeavyTools() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        launch(["RAWBOY_TEST_SETTINGS": #"{"film":"portra800","jpeg":false}"#])
        let shutter = app.buttons["cam.shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 20), "no camera screen")
        sleep(3)
        shutter.tap()
        sleep(9)
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(3)
        try XCTSkipIf(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "not the photo just taken")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(3)
        func drags(_ n: Int = 4) { for i in 0..<n { turn(i % 2 == 0 ? -130 : 110, speed: 200) } }
        app.openAdjust()
        app.tapInRow(exposure)
        drags()
        app.more("localContrast")
        drags()
        turn(-120)
        app.openAdjust()
        app.tapInRow(exposure)
        drags()
        app.openTone("curve")
        app.buttons["editor.curves.lab"].tap()
        app.tapInRow(app.buttons["editor.channel.a"])
        let graph = value("graph")
        graph.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.25)).tap()
        drags()
        shot("lab")
        app.buttons["editor.tab.retouch"].tap()
        sleep(8)
        shot("retouch")
        app.buttons["editor.tab.adjust"].tap()
        sleep(12)
        app.openAdjust()
        app.tapInRow(exposure)
        drags(2)
        app.buttons["editor.tab.crop"].tap()
        sleep(1)
        drags(2)
        shot("crop")
        app.openEffect("tone")
        drags(2)
        shot("tone")
        app.buttons["editor.export"].tap()
        saved("copy")
        app.openAdjust()
        for i in 0..<16 {
            app.buttons["editor.layers"].tap()
            if app.buttons["editor.layers.new"].waitForExistence(timeout: 2) { app.buttons["editor.layers.new"].tap() }
            let add = app.buttons["editor.layers.add.radial"]
            guard add.waitForExistence(timeout: 3) else { break }
            add.tap()
            XCTAssertTrue(app.buttons["editor.part.mask"].waitForExistence(timeout: 3))
            turn(i % 2 == 0 ? -40 : 40, speed: 200)
            if [0, 3, 7, 15].contains(i) { drags() }
        }
        shot("16 local edits")
        app.leaveLayer()
        sleep(1)
        app.tapInRow(exposure)
        drags()
        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(2)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        sleep(2)
        shot("reverted")
    }

    /** Run by hand only (RB_SHOTS=1): every tab on the first JPEG of the newest five, and a copy at full size in Display P3, which stays in Photos. */
    func testTabsOnAJpeg() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Saves a copy: TEST_RUNNER_RB_SHOTS=1")
        launch(["RAWBOY_OPEN_GALLERY": "1"])
        let edit = app.buttons["gallery.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 20))
        sleep(3)
        let raw = app.staticTexts.matching(NSPredicate(format: "label MATCHES '(RAW|[A-Z]+ [+] RAW).*'")).firstMatch
        for _ in 0..<4 where raw.exists {
            app.swipeLeft()
            sleep(1)
        }
        try XCTSkipIf(raw.exists || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "no JPEG without edits")
        edit.tap()
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        sleep(2)
        for tab in ["look", "adjust", "retouch", "crop"] {
            app.buttons["editor.tab.\(tab)"].tap()
            sleep(tab == "retouch" ? 6 : 1)
            shot("jpeg \(tab)")
            if tab == "adjust" { turn(-100, speed: 200) }
        }
        app.openExport()
        let save = app.buttons["export.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        app.buttons["export.side"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Full'")).firstMatch.tap()
        sleep(1)
        app.buttons["export.color"].tap()
        app.buttons["Display P3"].tap()
        sleep(2)
        shot("jpeg export")
        save.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 60))
        shot("jpeg saved")
        sleep(5)
        app.buttons["editor.more"].tap()
        app.buttons["Revert to original"].tap()
        sleep(1)
        app.alerts.buttons["Revert"].tap()
        sleep(2)
        app.buttons["editor.back"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
    }

    private func pickPhoto() {
        // A RAW if there is one among the first photos: TEST_RUNNER_RB_ANY_PHOTO=1 takes the first of any kind.
        let any = ProcessInfo.processInfo.environment["RB_ANY_PHOTO"] == "1"
        for _ in 0..<15 {
            let edited = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists
            let raw = app.staticTexts.matching(NSPredicate(format: "label MATCHES '(RAW|[A-Z]+ [+] RAW).*'")).firstMatch.exists
            if !edited && (any || raw) { break }
            app.swipeLeft()
            sleep(1)
        }
    }

    private func launch(_ environment: [String: String], language: String = "en", seed: Bool = true) {
        app = XCUIApplication()
        app.launchEnvironment = environment
        // The simulator's gallery is empty: files of the Mac to put into it (RAWBOY_SEED_GALLERY).
        if seed, let seed = ProcessInfo.processInfo.environment["RB_SEED"] { app.launchEnvironment["RAWBOY_SEED_GALLERY"] = seed }
        app.launchArguments = ["-AppleLanguages", "(\(language))"] + XCUIApplication.hintSeen
        app.launch()
        // A fresh copy on the simulator asks for the camera and for Photos first, once.
        guard ProcessInfo.processInfo.environment["RB_ALLOW_PHOTOS"] == "1", !Self.allowed else { return }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if system.buttons["Allow"].waitForExistence(timeout: 12) { system.buttons["Allow"].tap() }
        if system.buttons["Allow Full Access"].waitForExistence(timeout: 12) { system.buttons["Allow Full Access"].tap() }
        Self.allowed = true
    }

    /** Turns the ruler by [dx] points, by default about as fast as a careful finger. */
    private func turn(_ dx: CGFloat, speed: XCUIGestureVelocity = 60) {
        let from = ruler.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: speed, thenHoldForDuration: 0.1)
        usleep(500_000)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
