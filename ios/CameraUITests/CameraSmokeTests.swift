import XCTest

/**
 * RawBoy Camera's viewfinder gestures on a real iPhone (README.md). Queries go by accessibility identifier and values are
 * only compared with each other, so the app's language doesn't matter. The shutter, the record button and the volume
 * keys (a shutter too) are never pressed.
 */
final class CameraSmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Needs a camera: run on an iPhone")
        #else
        // Without RB_ID_SUFFIX these would drive the real app and change its settings.
        try XCTSkipIf(Bundle(for: Self.self).bundleIdentifier == "app.rawboy.camera.uitests",
                      "Build with RB_ID_SUFFIX=.dev (README.md)")
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        #endif
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - Tests

    /** The panel stays usable in all three orientations; sideways the picture beside it takes taps and swipes. */
    func testPanelInAllOrientations() {
        launch()
        let orientations: [UIDeviceOrientation] = [.portrait, .landscapeLeft, .landscapeRight]
        for orientation in orientations {
            XCUIDevice.shared.orientation = orientation
            pause(3)
            setPanel(true)
            XCTAssertTrue(ev.isHittable, "EV in the panel, orientation \(orientation.rawValue)")
            guard orientation != .portrait else { continue }

            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height, "the window didn't turn")
            let row = ["iso", "shutter", "wb", "ev"].map { app.buttons["cam.value.\($0)"].frame }
                .reduce(ev.frame) { $0.union($1) }
            // The panel is at most 430 pt wide, centred on its values row.
            let shutter = app.buttons["cam.shutter"].frame
            for x in [row.midX - 245, row.midX + 245] {
                // On a narrow phone this lands in the shutter's column: never touch there.
                guard x < shutter.minX - 30 || x > shutter.maxX + 30 else { continue }
                releaseFocus()
                let y = window.height * 0.6
                point(x, y).tap()
                XCTAssertTrue(lockChip.waitForExistence(timeout: 3), "tap beside the panel at x \(x)")
                releaseFocus()

                resetExposure()
                let before = value(ev)
                drag(CGPoint(x: x, y: y), CGPoint(x: x, y: y - 90))
                pause(2)
                XCTAssertNotEqual(value(ev), before, "swipe beside the panel at x \(x)")
                resetExposure()
            }
        }
    }

    /** Up and down is exposure, sideways is the film. */
    func testSwipes() {
        launch()
        setPanel(true)
        resetExposure()
        let auto = value(ev)
        setPanel(false)
        let centre = pictureCentre
        drag(centre, CGPoint(x: centre.x, y: centre.y - 90))
        pause(2)
        setPanel(true)
        XCTAssertNotEqual(value(ev), auto, "swipe up")
        resetExposure()
        setPanel(false)

        let stock = app.buttons["cam.stock"]
        let film = value(stock)
        drag(CGPoint(x: centre.x + 90, y: centre.y), CGPoint(x: centre.x - 90, y: centre.y))
        pause(2)
        XCTAssertNotEqual(value(stock), film, "swipe left")
        drag(CGPoint(x: centre.x - 90, y: centre.y), CGPoint(x: centre.x + 90, y: centre.y))
        pause(2)
        XCTAssertEqual(value(stock), film, "swipe right")
    }

    /** A pinch with one finger on the focus ring zooms, and isn't taken for an exposure swipe. */
    func testPinchStartingOnTheFocusRing() throws {
        launch()
        let one = app.buttons["cam.zoom.1"]
        try XCTSkipUnless(one.waitForExistence(timeout: 3), "Zoom mode is off in Settings, or one lens only")
        one.tap()
        setPanel(true)
        resetExposure()
        let auto = value(ev)
        setPanel(false)
        let zoom = zoomState

        let p = pictureCentre
        point(p.x, p.y).tap()
        XCTAssertTrue(lockChip.waitForExistence(timeout: 3), "tap to focus")
        // Both fingers move: a finger that is perfectly still (no real one is) doesn't start the pinch.
        if let error = RBPinch(p, CGPoint(x: p.x, y: p.y - 80), CGPoint(x: p.x, y: p.y + 70),
                               CGPoint(x: p.x, y: p.y + 150), 0.8) {
            throw XCTSkip("Two-finger events aren't available: \(error)")
        }
        pause(2)
        XCTAssertNotEqual(zoomState, zoom, "pinch")
        setPanel(true)
        XCTAssertEqual(value(ev), auto, "the pinch moved the exposure")
        setPanel(false)
        one.tap()
        releaseFocus()
    }

    /**
     * Slow (3 min), off unless the runner has RB_SLOW_UI_TESTS=1. The phone lies still with Keep screen on; needs a
     * Debug build (RAWBOY_FAKE_CHARGING, so a cable doesn't hold the camera awake).
     */
    func testIdleSlow() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RB_SLOW_UI_TESTS"] == "1", "Slow: RB_SLOW_UI_TESTS=1")
        launch(["RAWBOY_FAKE_CHARGING": "0"])
        let cover = app.staticTexts["cam.tapToContinue"]
        setPanel(true)
        pause(100)
        XCTAssertFalse(cover.exists, "slept with the manual panel open")
        setPanel(false)
        pause(100)
        XCTAssertEqual(app.state, .runningForeground, "the phone locked: turn Keep screen on")
        XCTAssertTrue(cover.exists, "didn't sleep")
        point(pictureCentre.x, pictureCentre.y).tap()
        pause(3)
        XCTAssertFalse(cover.exists, "a touch didn't wake it")
    }

    // MARK: - Helpers

    private func launch(_ environment: [String: String] = [:]) {
        app = XCUIApplication()
        app.launchEnvironment = environment
        app.launch()
        XCTAssertTrue(app.buttons["cam.manual"].waitForExistence(timeout: 20), "no camera screen (permission?)")
        pause(4)
    }

    private func pause(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private var ev: XCUIElement { app.buttons["cam.value.ev"] }
    private var lockChip: XCUIElement { app.buttons["cam.lockchip"] }

    private func value(_ element: XCUIElement) -> String {
        XCTAssertTrue(element.waitForExistence(timeout: 3), "\(element) missing")
        return element.value as? String ?? ""
    }

    private func setPanel(_ open: Bool) {
        if ev.exists != open {
            app.buttons["cam.manual"].tap()
            pause(1.5)
        }
    }

    /** EV back to 0 and unlocked, as a second tap on its name does. The panel must be open. */
    private func resetExposure() {
        if !ev.isSelected { ev.tap() }
        ev.tap()
        pause(1)
    }

    private func releaseFocus() {
        if lockChip.exists {
            lockChip.tap()
            pause(1)
        }
    }

    private var zoomState: [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cam.zoom.'")).allElementsBoundByIndex.map(\.label)
    }

    /** Portrait: the middle of the picture, clear of the buttons over it. */
    private var pictureCentre: CGPoint {
        let window = app.windows.firstMatch.frame
        return CGPoint(x: window.midX, y: window.height * 0.35)
    }

    private func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    private func drag(_ from: CGPoint, _ to: CGPoint) {
        point(from.x, from.y).press(forDuration: 0.05, thenDragTo: point(to.x, to.y), withVelocity: .default,
                                    thenHoldForDuration: 0.1)
    }
}
