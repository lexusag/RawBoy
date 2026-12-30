import XCTest

/** The Color Editor (design page 47): picks, turns, checks the range, undoes and leaves. Works on the first photo without edits and reverts it (README.md). */
final class ColorEditorTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev (README.md)")
        XCUIDevice.shared.orientation = .portrait
        continueAfterFailure = true
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func value(_ name: String) -> XCUIElement { app.descendants(matching: .any)["editor.\(name)"].firstMatch }
    private func text(_ name: String) -> String { value(name).value as? String ?? "" }
    private func chip(_ n: Int) -> XCUIElement { value("colors.chip.\(n)") }

    private func tap(_ id: String) {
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
        a.name = screen
        a.lifetime = .keepAlways
        add(a)
    }

    /** Tries places of the photo until one has a colour: which photo this is isn't known. */
    private func pick(_ n: Int, from places: [CGVector]) -> Bool {
        for p in places {
            let at = value("photo").coordinate(withNormalizedOffset: p)
            at.press(forDuration: 0.4, thenDragTo: at.withOffset(CGVector(dx: 14, dy: 10)), withVelocity: 60, thenHoldForDuration: 0.3)
            if chip(n).waitForExistence(timeout: 2) { return true }
        }
        return false
    }

    private static let places = [CGVector(dx: 0.3, dy: 0.45), CGVector(dx: 0.7, dy: 0.45), CGVector(dx: 0.5, dy: 0.6), CGVector(dx: 0.25, dy: 0.35),
                                 CGVector(dx: 0.75, dy: 0.62), CGVector(dx: 0.5, dy: 0.35), CGVector(dx: 0.4, dy: 0.52), CGVector(dx: 0.62, dy: 0.4)]

    func testColors() throws {
        try open()
        app.more("colors")
        XCTAssertTrue(value("colors.dropper").exists)
        shot("01 dropper")
        guard pick(1, from: Self.places) else {
            leave()
            throw XCTSkip("No colour in the photo where the test looks")
        }
        shot("02 picked")
        for (dial, by) in [("hue", -90), ("saturation", -70), ("lightness", 60), ("range", -60), ("feather", 40)] as [(String, CGFloat)] {
            tap("colors.\(dial)")
            let before = text("colors.\(dial)")
            turn(by)
            XCTAssertNotEqual(text("colors.\(dial)"), before, dial)
            shot("03 \(dial)")
        }
        tap("colors.eye"); shot("04 range shown"); tap("colors.eye")

        tap("colors.menu")
        let off = app.buttons["Turn off"].firstMatch
        XCTAssertTrue(off.waitForExistence(timeout: 3))
        shot("05 menu")
        off.tap(); sleep(1)
        XCTAssertTrue((chip(1).value as? String ?? "").contains("Turned off"), "the chip says it at once")
        shot("06 off")
        app.buttons["Undo"].tap(); sleep(1)
        XCTAssertFalse((chip(1).value as? String ?? "").contains("Turned off"))

        tap("colors.dropper")
        if pick(2, from: Self.places.reversed()) { shot("07 two") }
        // As many as a photo can have: how fast it draws is in Documents/debug/shots.txt.
        for n in 3...8 {
            tap("colors.dropper")
            guard pick(n, from: Array(Self.places[(n - 1)...] + Self.places)) else { break }
            turn(n % 2 == 0 ? -40 : 40)
        }
        tap("colors.saturation")
        for i in 0..<6 { turn(i % 2 == 0 ? -140 : 140) }
        shot("07 full")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2); shot("08 landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(2); shot("08 upright again")

        // The chip in hand goes; the last one gone, the dropper is on again.
        for _ in 0..<8 where value("colors.menu").exists {
            tap("colors.menu")
            // The gallery under the editor has a Delete too.
            app.buttons.matching(identifier: "Delete").allElementsBoundByIndex.first { $0.isHittable }?.tap()
            sleep(1)
        }
        XCTAssertFalse(chip(1).exists)
        shot("09 empty again")
        app.buttons["Undo"].tap(); sleep(1)
        XCTAssertTrue(chip(1).exists, "undo brings it back")
        app.back()
        XCTAssertFalse(value("colors.dropper").exists)
        XCTAssertEqual(text("colors"), "1")
        shot("10 row")

        // Of a part of the photo.
        app.openAdjust()
        tap("layers"); if app.buttons["editor.layers.new"].exists { tap("layers.new") }
        tap("layers.add.radial"); sleep(2)
        app.tapInRow(value("colors")); sleep(1)
        if pick(1, from: Self.places) { turn(-90); shot("11 part") }
        app.back()
        leave()
    }

    private func leave() {
        for id in ["more", "revert"] {
            if id == "revert", !value(id).waitForExistence(timeout: 2) {
                app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Revert to'")).firstMatch.tap()
            } else {
                value(id).tap()
            }
            sleep(1)
        }
        app.alerts.buttons.element(boundBy: 1).tap()
        sleep(1)
        value("back").tap()
    }

    private func open() throws {
        app = XCUIApplication()
        app.launchEnvironment = ["RAWBOY_OPEN_GALLERY": "1"]
        app.launchArguments = ["-AppleLanguages", "(en)"] + XCUIApplication.hintSeen
        app.launch()
        let edit = app.buttons["gallery.edit"]
        try XCTSkipUnless(edit.waitForExistence(timeout: 20), "No photo in the gallery, or no access to Photos")
        sleep(3)
        // The round ends with Revert: somebody's own edits must not go with it.
        try XCTSkipIf(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Edited'")).firstMatch.exists, "The photo has edits")
        edit.tap()
        XCTAssertTrue(value("photo").waitForExistence(timeout: 30))
        sleep(3)
    }
}
