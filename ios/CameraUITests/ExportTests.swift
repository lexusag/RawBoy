import XCTest

/**
 * The one Export screen from everywhere, the gallery held sideways, and what Keep and Reject lead to. For an erased simulator with
 * a few files of the Mac in it (TEST_RUNNER_RB_SEED, two RAWs at least); it deletes photos, so never on a phone.
 */
final class ExportTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Deletes photos: the simulator only")
        #endif
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private var system: XCUIApplication { XCUIApplication(bundleIdentifier: "com.apple.springboard") }

    func testExportEverywhere() throws {
        launch()
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 30), "No photo in the gallery")
        sleep(3)
        shot("01 viewer")
        app.buttons["gallery.export"].tap()
        let save = app.buttons["export.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        sleep(4)
        shot("02 export one")
        turned { shot("03 export one sideways"); XCTAssertTrue(save.isHittable) }
        app.buttons["export.share"].tap()
        shot("04 sharing")
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 60), "the share sheet")
        shot("05 share sheet")
        // Its own button: a swipe on a small screen only scrolls it.
        let close = app.otherElements["ActivityListView"].buttons["header.closeButton"].firstMatch
        if close.exists { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.117)).tap() }
        sleep(2)
        XCTAssertFalse(app.otherElements["ActivityListView"].exists)

        turned { shot("06 viewer sideways") }
        app.buttons["gallery.grid"].tap()
        sleep(1)
        app.buttons["gallery.select"].tap()
        for i in 0..<3 { cell(i).tap() }
        sleep(1)
        shot("07 Selected")
        turned { shot("08 selected sideways") }
        app.buttons["gallery.exportSelected"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        app.buttons["PNG"].tap()
        sleep(5)
        shot("09 export several")
        turned { shot("10 export several sideways") }
        save.tap()
        let stop = app.buttons["export.stop"]
        _ = stop.waitForExistence(timeout: 5)
        shot("11 progress")
        // The Mac may have been faster.
        if stop.exists {
            stop.tap()
            sleep(1)
            XCTAssertFalse(stop.exists, "Stop comes at once")
        }
        shot("12 stopped")
        sleep(4)

        app.buttons["gallery.exportSelected"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if app.buttons["export.raw"].exists {
            app.buttons["export.raw"].tap()
            sleep(2)
            shot("13 raw and edits")
            save.tap()
            sleep(12)
            shot("14 save to files")
            let cancel = app.buttons["Cancel"].firstMatch
            if cancel.exists { cancel.tap() } else { app.swipeDown(velocity: .fast) }
        }
    }

    func testCullEnds() throws {
        launch()
        try XCTSkipUnless(app.buttons["gallery.edit"].waitForExistence(timeout: 30), "No photo in the gallery")
        sleep(2)
        // A mark of an earlier run would be taken back.
        for name in ["gallery.keep", "gallery.reject"] {
            if app.buttons[name].isSelected { app.swipeLeft() } else { app.buttons[name].tap() }
            sleep(1)
        }
        sleep(1)
        app.buttons["gallery.grid"].tap()
        sleep(1)
        shot("20 culled")
        turned { shot("21 culled sideways") }
        let kept = app.buttons["gallery.selectKept"], rejected = app.buttons["gallery.deleteRejected"]
        XCTAssertTrue(kept.exists && rejected.exists)
        kept.tap()
        XCTAssertTrue(app.staticTexts["1 Selected"].waitForExistence(timeout: 3))
        shot("22 kept selected")
        app.buttons["gallery.select"].tap()
        rejected.tap()
        sleep(2)
        shot("23 delete rejected")
        let yes = system.alerts.buttons["Delete"]
        if yes.waitForExistence(timeout: 5) { yes.tap() } else { app.alerts.buttons["Delete"].tap() }
        sleep(3)
        XCTAssertFalse(rejected.exists)
        shot("24 deleted")
    }

    private func turned(_ body: () -> Void) {
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        body()
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
    }

    private func cell(_ i: Int) -> XCUICoordinate {
        let w = app.windows.firstMatch.frame.width, bar = app.buttons["gallery.filter.all"]
        let top = (bar.exists ? bar.frame.maxY : app.buttons["gallery.select"].frame.maxY) + 16 + w / 6
        return app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: w * (CGFloat(i % 3) + 0.5) / 3, dy: top + w / 3 * CGFloat(i / 3)))
    }

    private func launch() {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        app.launchArguments = ["-AppleLanguages", "(\(ProcessInfo.processInfo.environment["RB_LANGUAGE"] ?? "en"))"] + XCUIApplication.hintSeen
        app.launch()
        for button in ["Allow Full Access", "Allow", "Allow Full Access"] where system.buttons[button].waitForExistence(timeout: 5) { system.buttons[button].tap() }
        guard !app.buttons["gallery.edit"].waitForExistence(timeout: 10), let seed = ProcessInfo.processInfo.environment["RB_SEED"] else { return }
        app.terminate()
        app.launchEnvironment["RAWBOY_SEED_GALLERY"] = seed
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
