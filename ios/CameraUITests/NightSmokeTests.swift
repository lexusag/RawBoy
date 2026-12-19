import XCTest

/**
 * The Night capsule on a real iPhone (README.md): offered in the dark (RAWBOY_FAKE_LOWLIGHT=1 pretends it is), its
 * choices, and Night going off when the phone is turned. The shutter is never pressed.
 */
final class NightSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Needs a camera: run on an iPhone")
        #else
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests",
                      "Build with RB_ID_SUFFIX=.dev (README.md)")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    func testNightCapsuleChoicesAndLandscape() {
        app = XCUIApplication()
        app.launchEnvironment["RAWBOY_FAKE_LOWLIGHT"] = "1"
        app.launch()
        let pill = app.buttons["cam.night.pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20), "the Night capsule is offered in the dark")
        XCTAssertGreaterThanOrEqual(pill.frame.height, 44, "touch target")
        shot("night-offered")

        pill.tap()
        let off = app.buttons["cam.night.choice.off"]
        XCTAssertTrue(off.waitForExistence(timeout: 3), "the choices open")
        for mode in ["off", "auto", "s2", "s4", "s8"] {
            let chip = app.buttons["cam.night.choice.\(mode)"]
            XCTAssertTrue(chip.exists && chip.isHittable, "choice \(mode)")
            XCTAssertGreaterThanOrEqual(chip.frame.height, 44, "touch target of \(mode)")
        }
        shot("night-choices")

        app.buttons["cam.night.choice.s2"].tap()
        XCTAssertTrue(pill.waitForExistence(timeout: 3), "the capsule is back after a choice")
        XCTAssertTrue(pill.isSelected, "Night is armed")
        shot("night-armed")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        let sideways = app.buttons["cam.night.pill"]
        let win = app.windows.firstMatch.frame
        XCTAssertGreaterThan(win.width, win.height, "the window didn't turn")
        XCTAssertFalse(sideways.exists && sideways.isHittable,
                       "no capsule sideways: \(sideways.frame) in \(win) value \(String(describing: sideways.value))")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        let again = app.buttons["cam.night.pill"]
        XCTAssertTrue(again.waitForExistence(timeout: 5), "offered again upright")
        XCTAssertFalse(again.isSelected, "turning the phone turned Night off")
        shot("night-after-landscape")
    }

    /** The screenshot's bottom strip only (the bar and the capsule): the picture above it is not kept. */
    private func shot(_ name: String) {
        let full = XCUIScreen.main.screenshot()
        guard let cg = full.image.cgImage else { return }
        let h = cg.height
        let strip = cg.cropping(to: CGRect(x: 0, y: h * 6 / 10, width: cg.width, height: h * 4 / 10))
        let attachment = XCTAttachment(image: UIImage(cgImage: strip ?? cg))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/**
 * Pressed shutters, run by hand only (RB_SHOTS=1): one Night shot, one selfie. No screenshots: the checks are the
 * on-screen message text and Documents/debug/shots.txt, read off the phone afterwards.
 */
final class ShotTests: XCTestCase {
    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Needs a camera: run on an iPhone")
        #else
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests", "Build with RB_ID_SUFFIX=.dev")
        try XCTSkipIf(ProcessInfo.processInfo.environment["RB_SHOTS"] != "1", "Presses the shutter: TEST_RUNNER_RB_SHOTS=1")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    func testNightShot() {
        let app = XCUIApplication()
        app.launchEnvironment["RAWBOY_FAKE_LOWLIGHT"] = "1"
        app.launchEnvironment["RAWBOY_RAW_WITH_JPEG"] = "1"
        app.launchArguments += ["-camera.front", "NO"]
        app.launch()
        let pill = app.buttons["cam.night.pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 20))
        pill.tap()
        app.buttons["cam.night.choice.auto"].tap()
        sleep(2)
        app.buttons["cam.shutter"].tap()
        // Frames and merge: up to ~40 s; the message names the result.
        let done = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'frames merged' OR label CONTAINS 'кадрів' OR label CONTAINS 'Saved'")).firstMatch
        _ = done.waitForExistence(timeout: 60)
        sleep(25)
    }

    /** One plain shot (single frame), with DR chosen by RB_DR (Off, +1, +2, Auto) from the viewfinder's DR pill. */
    func testDrShot() {
        let dr = ProcessInfo.processInfo.environment["RB_DR"] ?? "Off"
        let app = XCUIApplication()
        app.launchEnvironment["RAWBOY_RAW_WITH_JPEG"] = "1"
        app.launchArguments += ["-AppleLanguages", "(en)", "-camera.front", "NO", "-camera.burstMode", "off"]
        app.launch()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 20))
        let pill = app.buttons["cam.drquick"]
        XCTAssertTrue(pill.waitForExistence(timeout: 10), "DR pill")
        pill.press(forDuration: 1.2)
        let choice = app.buttons[dr]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "DR choice \(dr)")
        choice.tap()
        sleep(4)
        app.buttons["cam.shutter"].tap()
        sleep(40)
    }

    func testSelfieShot() {
        let mirrored = ProcessInfo.processInfo.environment["RB_MIRROR"] == "1"
        let app = XCUIApplication()
        app.launchEnvironment["RAWBOY_MIRROR_FRONT"] = mirrored ? "1" : "0"
        app.launchArguments += ["-camera.front", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 20))
        sleep(4)
        app.buttons["cam.shutter"].tap()
        sleep(12)
    }

    /** One shot of the A/B on a still scene, chosen by RB_AB: proraw, burst, night_auto, night_4s. */
    func testNoiseAB() {
        let kind = ProcessInfo.processInfo.environment["RB_AB"] ?? "proraw"
        let app = XCUIApplication()
        app.launchEnvironment["RAWBOY_FAKE_LOWLIGHT"] = "1"
        app.launchArguments += ["-camera.front", "NO", "-camera.burstMode", kind == "proraw" ? "off" : (kind == "burst" ? "on" : "off")]
        app.launch()
        XCTAssertTrue(app.buttons["cam.shutter"].waitForExistence(timeout: 20))
        sleep(3)
        if kind.hasPrefix("night") {
            let pill = app.buttons["cam.night.pill"]
            XCTAssertTrue(pill.waitForExistence(timeout: 20))
            pill.tap()
            app.buttons["cam.night.choice." + (kind == "night_4s" ? "s4" : "auto")].tap()
            sleep(1)
        }
        app.buttons["cam.shutter"].tap()
        sleep(kind == "night_4s" ? 40 : 30)
    }
}
