import XCTest

/** A picture of every screen of the editor, to hold beside design page 40. Works on the first photo without edits and reverts it (README.md). */
final class EditorTourTests: XCTestCase {
    private var app: XCUIApplication!
    private var prefix = ""

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev (README.md)")
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func value(_ name: String) -> XCUIElement { app.descendants(matching: .any)["editor.\(name)"].firstMatch }

    /** The items of the menu by their words: a phone doesn't give them their identifiers. English only there. */
    private static let menu = ["presets": "Presets…", "showHistogram": "Show histogram",  "revert": "Revert to original"]

    private func tap(_ id: String) {
        if let words = Self.menu[id], !value(id).waitForExistence(timeout: 2), let there = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", String(words.prefix(9)))).allElementsBoundByIndex.first {
            there.tap()
            usleep(600_000)
            return
        }
        XCTAssertTrue(value(id).waitForExistence(timeout: 5), id)
        app.tapInRow(value(id))
        usleep(600_000)
    }

    private func turn(_ dx: CGFloat) {
        let from = value("ruler").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 200, thenHoldForDuration: 0.1)
        usleep(400_000)
    }

    private func shot(_ screen: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = prefix + screen
        a.lifetime = .keepAlways
        add(a)
    }

    func testEveryScreen() throws { try tour(language: "en") }
    func testEveryScreenInUkrainian() throws { try tour(language: "uk") }

    /**
     * A short round on a phone, by hand only (RB_SHOTS=1): a RAW and a video kept only in RawBoy, a JPEG, a video, a long exposure
     * and a RAW. They stay.
     */
    func testPhoneShots() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        let before = gallery("before")
        camera(#"{"film":"portra800","jpeg":false,"inApp":true}"#); shutter(); sleep(7); shot("raw in app")
        app.buttons["cam.mode.video"].tap(); sleep(2); shutter(); sleep(4); shutter(); sleep(5); shot("video in app")
        let inApp = gallery("in app", filter: "onlyInRawBoy")
        XCTAssertGreaterThanOrEqual(inApp, 2)
        camera(#"{"film":"portra800","raw":false,"jpeg":true}"#); shutter(); sleep(7); shot("jpeg")
        app.buttons["cam.mode.video"].tap(); sleep(2); shutter(); sleep(4); shutter(); sleep(5); shot("video")
        app.buttons["cam.mode.photo"].tap(); sleep(2)
        app.buttons["cam.mode.long"].tap(); sleep(2)
        if !app.buttons["cam.longExposure.dur.3"].exists { app.buttons["cam.mode.long"].tap(); sleep(1) }
        if app.buttons["cam.longExposure.dur.3"].exists { app.buttons["cam.longExposure.dur.3"].tap(); sleep(1) }
        shot("long")
        shutter()
        let save = app.buttons["cam.longExposure.result.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 60))
        sleep(2); shot("long result")
        save.tap(); sleep(8)
        camera(#"{"film":"portra800","jpeg":false}"#); shutter(); sleep(9); shot("raw")
        XCTAssertEqual(gallery("after"), before + 6, "all six are there")
    }

    /**
     * The editor on the RAW taken last by testPhoneShots: RB_PHOTOS is how many photos the gallery has then, so that nobody's own
     * photo is opened. Saves one copy and reverts it. RB_REST=1 leaves out the screens before the menu.
     */
    func testPhoneEditor() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipIf(env["RB_SHOTS"] != "1", "Saves a copy: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        guard "\(gallery("editor"))" == env["RB_PHOTOS"] else { return XCTFail("not the photo just taken") }
        app.buttons["gallery.edit"].tap()
        XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
        sleep(3)
        let hint = app.buttons["editor.compareHint.close"]
        if env["RB_REST"] == "1" { if hint.exists { hint.tap() }; app.openAdjust(); menus() } else { screens(first: hint.exists) }
        app.openEffect("halation"); turn(-130); sleep(1); shot("40 halation"); app.openAdjust()
        for i in 0..<4 { turn(i % 2 == 0 ? -130 : 110) }
        for _ in 0..<3 { value("photo").doubleTap(); sleep(5); value("photo").doubleTap(); sleep(3) }
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        prefix = "wide "
        for (tab, name) in [("adjust", "01 adjust"), ("look", "02 look"), ("crop", "03 crop")] { tap("tab.\(tab)"); shot(name) }
        app.openTone("curve"); shot("04 curve"); app.back()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        prefix = ""
        app.openExport(); sleep(2); shot("41 export")
        app.buttons["export.save"].tap()
        let card = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 90)); shot("42 saved")
        sleep(5)
        leave()
        XCTAssertTrue(app.buttons["gallery.edit"].waitForExistence(timeout: 5))
    }

    /** One new RAW and JPEG shot, by hand only (RB_SHOTS=1): the counter and its label, the Noise ruler, Ukrainian, landscape and a saved copy. Both stay. */
    func testPhoneNewShot() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        let before = gallery("before")
        // The one taken a run before serves again: RB_PHOTOS is how many there are with it.
        if "\(before)" != ProcessInfo.processInfo.environment["RB_PHOTOS"] {
            camera(#"{"film":"portra800","raw":true,"jpeg":true,"inApp":false}"#); shutter(); sleep(9)
            guard gallery("after") == before + 1 else { return XCTFail("not one new photo") }
        }
        app.buttons["gallery.edit"].tap()
        XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
        sleep(3)
        shot("opened")
        app.openAdjust(); app.more("noise")
        for i in 0..<6 { turn(i % 2 == 0 ? -170 : 150) }
        turn(-120)
        shot("noise")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2); shot("landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        app.openExport(); sleep(2); shot("export")
        app.buttons["export.save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved to Photos'")).firstMatch.waitForExistence(timeout: 90))
        sleep(4)
        leave()
        sleep(5)
        shot("after the editor")
        app.terminate()
    }

    /**
     * Shots with a light leak and a frame, by hand only (RB_SHOTS=1): what they were shot with is in the editor and can be taken
     * off, but not off a JPEG; the camera is off under the editor and comes back. Six shots stay, reverted: one only in RawBoy.
     */
    func testPhoneEffects() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        let before = gallery("before")
        let shots = [("in app", #"{"film":"portra800","leak":true,"frame":"PENTAX_645","inApp":true}"#),
                     ("jpeg", #"{"film":"portra800","leak":true,"frame":"PENTAX_645","raw":false,"jpeg":true}"#),
                     ("pure", #"{"film":"portra800","leak":true,"frame":"PENTAX_645","pure":true}"#),
                     ("mono", #"{"mono":"trixpush","leak":true,"frame":"DATE_STAMP"}"#),
                     ("date", #"{"film":"portra800","leak":true,"frame":"DATE_STAMP"}"#),
                     ("raw", #"{"film":"portra800","leak":true,"frame":"PENTAX_645"}"#)]
        for (name, settings) in shots { camera(settings); shutter(); sleep(8); shot("0 \(name)") }
        guard gallery("after") == before + shots.count else { return XCTFail("not all of them are there") }
        let edit = app.buttons["gallery.edit"]
        for (name, _) in shots.reversed() {
            prefix = "\(name) "
            shot("1 gallery")
            edit.tap()
            XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
            sleep(3)
            shot("2 editor")
            app.openEffect("leak")
            let leak = value("effect.leak").value as? String, frame = value("effect.frame").value as? String
            print("EFFECTS \(name): leak \(leak ?? "-"), frame \(frame ?? "-")")
            if name == "jpeg" {
                XCTAssertEqual(leak, "In photo")
                XCTAssertEqual(frame, "In photo")
                shot("3 locked")
                app.openLooks()
                tap("back")
            } else {
                XCTAssertNotEqual(leak, "Off", name)
                XCTAssertNotEqual(frame, "Off", name)
                app.buttons["editor.effect.eye"].tap()
                sleep(1)
                XCTAssertEqual(value("effect.leak").value as? String, "Off", name)
                shot("3 no leak")
                app.openEffect("frame")
                app.tapInRow(value("frame.none"))
                sleep(1)
                shot("4 no frame")
                app.openAdjust()
                leave()
            }
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(7)
            app.swipeLeft()
            sleep(2)
        }
    }

    /** The camera under the editor and after it, the photo closed plain, enlarged and denoised, on testPhoneEffects' last RAW (RB_PHOTOS). */
    func testPhoneCameraAndMemory() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipIf(env["RB_SHOTS"] != "1", "By hand only: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        guard "\(gallery("camera"))" == env["RB_PHOTOS"] else { return XCTFail("not the photo just taken") }
        let edit = app.buttons["gallery.edit"]
        for way in ["plain", "enlarged", "denoised"] {
            edit.tap()
            XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
            sleep(3)
            app.openAdjust()
            if way == "denoised" { app.more("noise"); for _ in 0..<4 { turn(-150) } } else { for i in 0..<4 { turn(i % 2 == 0 ? -130 : 110) } }
            if way != "plain" { value("photo").doubleTap(); sleep(5) }
            shot(way)
            if way != "plain" { value("photo").doubleTap(); sleep(1) }
            leave()
            XCTAssertTrue(edit.waitForExistence(timeout: 5))
            sleep(8)
        }
        edit.tap()
        XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
        sleep(2)
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.activate()
        sleep(7)
        shot("back from home")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let corner = system.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.005))
        corner.press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)))
        sleep(2)
        shot("control center")
        let low = system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.995))
        low.press(forDuration: 0.05, thenDragTo: system.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        sleep(2)
        app.activate()
        sleep(7)
        shot("back from control center")
        XCTAssertTrue(value("photo").exists, "still in the editor")
        tap("back")
        sleep(2)
        app.buttons["Close gallery"].firstMatch.tap()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 8))
        sleep(4)
        shot("viewfinder")
        XCTAssertTrue(app.buttons["cam.shutter"].isEnabled)
    }

    /** Three RAWs with the selfie camera, by hand only (RB_SHOTS=1): somebody who agreed to it sits in front of the phone. They stay. */
    func testPhoneSelfie() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = true
        camera(#"{"look":"natural","strength":0}"#)
        app.buttons["cam.switch"].tap()
        sleep(5)
        shot("selfie before")
        for i in 1...3 { shutter(); sleep(6); shot("selfie \(i)") }
        app.terminate()
    }

    private func camera(_ settings: String) {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_TEST_SETTINGS": settings]
        app.launchArguments = ["-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 20), "no camera screen")
        sleep(3)
    }

    private func shutter() { app.buttons["cam.shutter"].tap() }

    /** How many the gallery has, from "1 of 12". Leaves the app there, on the newest one. */
    private func gallery(_ name: String, filter: String = "all") -> Int {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        app.launchArguments = ["-AppleLanguages", "(en)", "-editor.compareHintSeen", "NO"]
        app.launch()
        let place = app.staticTexts["gallery.place"].firstMatch
        // Ended in the editor, it comes back there.
        if value("photo").waitForExistence(timeout: 6) { sleep(1); tap("back") }
        XCTAssertTrue(place.waitForExistence(timeout: 20))
        sleep(3)
        if filter != "all" {
            app.buttons["gallery.grid"].tap(); sleep(1)
            app.buttons["gallery.filter.\(filter)"].tap(); sleep(2)
            shot("gallery \(name)")
            // The grid says nothing of its size; its photos do.
            let photos = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Only in RawBoy'")).count
            app.buttons["gallery.filter.all"].tap(); sleep(1)
            return photos
        }
        shot("gallery \(name)")
        return Int(place.label.components(separatedBy: " of ").last?.prefix { $0.isNumber } ?? "") ?? -1
    }

    /** For a video of the screen: a layer is added and edited, then the whole photo under it. Reverts it. */
    func testLayersForVideo() throws {
        try open(language: "en", hint: false)
        func pause() { usleep(900_000) }
        tap("tab.adjust"); pause()
        tap("layers"); pause()
        tap("layers.add.radial"); pause()
        turn(-80); pause()
        tap("layers"); pause()
        tap("layers.photo"); pause()
        turn(50); pause()
        app.openTone("curve"); pause(); app.back(); pause()
        app.openStrip(); pause(); tap("strip"); pause()
        app.openExport(); pause()
        closeSheet("export.save")
        leave()
    }

    private func tour(language: String) throws {
        try open(language: language, hint: true)
        for (side, o) in [("", UIDeviceOrientation.portrait), ("wide ", .landscapeLeft)] {
            XCUIDevice.shared.orientation = o
            sleep(2)
            prefix = side
            screens(first: side.isEmpty)
        }
        // Turned upright with a sheet open, it can still be closed.
        app.openExport()
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("39 export turned")
        closeSheet("export.save")
        leave()
    }

    /** Closed as a hand would: by the cross on its side, pulled down by its top otherwise. [button] is in the sheet. */
    private func closeSheet(_ button: String) {
        let cross = app.buttons["sheet.close"]
        if cross.exists {
            cross.tap()
        } else {
            // The grabber is the first thing above everything in the sheet: from there down.
            let grabber = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Sheet Grabber'")).firstMatch
            let from = grabber.exists ? grabber.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)) : app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        sleep(1)
        XCTAssertFalse(app.buttons[button].exists, "the sheet is closed: \(button)")
    }

    private func leave() {
        tap("more")
        tap("revert")
        sleep(1)
        app.alerts.buttons.element(boundBy: 1).tap()
        sleep(1)
        tap("back")
    }

    /** [hint]: with the card of the first open. */
    private func open(language: String, hint: Bool) throws {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        if let seed = ProcessInfo.processInfo.environment["RB_SEED"] { app.launchEnvironment["RAWBOY_SEED_GALLERY"] = seed }
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-editor.compareHintSeen", hint ? "NO" : "YES", "-editor.partsTipSeen", hint ? "NO" : "YES"]
        app.launch()
        let edit = app.buttons["gallery.edit"]
        if ProcessInfo.processInfo.environment["RB_ALLOW_PHOTOS"] == "1", !edit.waitForExistence(timeout: 8) {
            let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for b in ["Allow", "Allow Full Access"] where system.buttons[b].waitForExistence(timeout: 8) { system.buttons[b].tap() }
        }
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        // The round ends with Revert: somebody's own edits must not go with it.
        let edited = NSPredicate(format: "label CONTAINS 'Edited' OR label CONTAINS 'Змінено'")
        try XCTSkipIf(app.staticTexts.matching(edited).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
        sleep(3)
    }

    private func screens(first: Bool) {
        let place = value("photo").frame
        app.openLooks(); sleep(2); shot("01 look")
        if first {
            XCTAssertTrue(value("compareHint.close").exists)
            tap("compareHint.close")
        }
        app.openEffects(); shot("02 effects")
        for e in ["bloom", "leak", "frame", "tone"] {
            app.openEffect(e)
            if prefix.isEmpty, e == "bloom" { tap("effect.eye") }
            if prefix.isEmpty, e == "leak" { tap("leak.another") }
            if prefix.isEmpty, e == "frame" { tap("frame.film") }
            sleep(1); shot("03 \(e)")
        }
        tap("curve"); shot("04 tone curve")
        app.openEffects(); shot("05 effects set")
        app.openAdjust(); shot("06 adjust")
        if first {
            XCTAssertTrue(value("partsTip.close").exists)
            tap("partsTip.close")
        }
        if prefix.isEmpty { turn(-60) }
        shot("07 adjust turned")
        if app.buttons["editor.adjust.more"].exists { tap("adjust.more") }
        shot("08 more"); app.tapInRow(value("whites")); shot("09 whites")
        app.more("tint"); shot("10 color")
        tap("white"); shot("11 dropper"); tap("whitePicker")
        app.more("noise"); shot("12 detail")
        app.openTone("curve"); shot("13 curve")
        tap("curves.lab"); tap("channel.a"); shot("14 curve lab")
        app.openTone("levels"); shot("15 levels")
        app.back()
        if app.buttons["editor.strip"].exists { app.openStrip(); shot("16 strip"); tap("strip") }
        app.openAdjust()
        tap("layers"); if app.buttons["editor.layers.new"].exists { tap("layers.new") }
        shot("18 what to change")
        tap("layers.add.sky"); shot("19 gradient tinted"); sleep(2); shot("20 gradient")
        tap("part.mask"); shot("21 gradient mask")
        tap("layers"); tap("layers.new"); tap("layers.add.radial"); sleep(2); turn(-60); shot("22 spot and a pin")
        tap("part.mask"); shot("23 spot mask")
        tap("mask.brush"); shot("24 brush"); app.back()
        tap("part.adjust")
        tap("curve"); shot("26 part curve"); app.back()
        tap("layers"); shot("27 local edits"); tap("layers.close")
        app.leaveLayer()
        XCTAssertEqual(value("photo").frame, place, "the photo stays where it is")
        menus()
    }

    private func menus() {
        let place = value("photo").frame
        tap("more"); shot("30 menu"); tap("presets"); shot("31 presets")
        app.buttons["presets.close"].tap(); sleep(1)
        tap("more"); tap("showHistogram"); shot("32 histogram"); tap("more"); tap("showHistogram")
        tap("tab.crop"); shot("33 crop")
        tap("tab.retouch"); sleep(6); shot("34 retouch"); if value("retouch.area").exists { tap("retouch.area"); sleep(1); shot("35 face area"); tap("retouch.area") }; tap("retouch.heal"); shot("36 heal"); tap("retouch.skin")
        app.openExport(); sleep(3); shot("37 export")
        closeSheet("export.save")
        tap("more"); tap("presets"); app.buttons["presets.new"].tap(); sleep(1); shot("38 save preset")
        XCTAssertTrue(app.buttons["preset.save"].isHittable, "on the screen")
        closeSheet("preset.save")
        app.buttons["presets.close"].tap(); sleep(1)
        app.openAdjust()
        XCTAssertEqual(value("photo").frame, place, "the photo stays where it is")
    }
}
