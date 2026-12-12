import XCTest

/** When the "lens looks smudged" warning shows and goes (`Camera/capture/LensSmudgePolicy.swift`). */
final class LensSmudgePolicyTests: XCTestCase {
    private var policy = LensSmudgePolicy()

    private func feed(_ reading: LensSmudgeReading, at t: TimeInterval, lens: String = "W", enabled: Bool = true) -> LensSmudgeAction {
        policy.update(reading, lens: lens, now: t, enabled: enabled)
    }

    func testOneSmudgedReadingDoesNotShow() {
        XCTAssertEqual(feed(.smudged, at: 0), .none)
        XCTAssertEqual(feed(.clean, at: 15), .none)
        XCTAssertEqual(feed(.smudged, at: 30), .none)
        XCTAssertFalse(policy.isShown)
    }

    func testTwoSmudgedReadingsInARowShow() {
        XCTAssertEqual(feed(.smudged, at: 0), .none)
        XCTAssertEqual(feed(.smudged, at: 15), .show)
        XCTAssertTrue(policy.isShown)
        XCTAssertEqual(feed(.smudged, at: 30), .none)
    }

    func testUnknownChangesNothing() {
        XCTAssertEqual(feed(.smudged, at: 0), .none)
        XCTAssertEqual(feed(.unknown, at: 15), .none)
        XCTAssertEqual(feed(.smudged, at: 30), .show)
        XCTAssertEqual(feed(.unknown, at: 45), .none)
        XCTAssertTrue(policy.isShown)
    }

    func testAnyReadingEndsAWarningThatHasBeenUpAMinute() {
        _ = feed(.smudged, at: 0)
        XCTAssertEqual(feed(.smudged, at: 15), .show)
        XCTAssertEqual(feed(.unknown, at: 60), .none)
        XCTAssertEqual(feed(.unknown, at: 75), .hide)
        XCTAssertFalse(policy.isShown)
    }

    func testCleanHidesAtOnce() {
        _ = feed(.smudged, at: 0)
        _ = feed(.smudged, at: 15)
        XCTAssertEqual(feed(.clean, at: 30), .hide)
        XCTAssertFalse(policy.isShown)
        XCTAssertEqual(feed(.clean, at: 45), .none)
    }

    func testItGoesByItselfAfterAMinuteAndStaysQuietForTheCooldown() {
        _ = feed(.smudged, at: 0)
        XCTAssertEqual(feed(.smudged, at: 15), .show)
        XCTAssertEqual(feed(.smudged, at: 60), .none)
        XCTAssertEqual(feed(.smudged, at: 75), .hide)
        // Still dirty: no new warning until five minutes after it went.
        var t: TimeInterval = 90
        while t < 75 + LensSmudgePolicy.cooldown {
            XCTAssertEqual(feed(.smudged, at: t), .none, "at \(t)")
            t += 15
        }
        XCTAssertEqual(feed(.smudged, at: 75 + LensSmudgePolicy.cooldown), .show)
    }

    func testWipedLensMayWarnAgainAtOnce() {
        _ = feed(.smudged, at: 0)
        _ = feed(.smudged, at: 15)
        XCTAssertEqual(feed(.clean, at: 30), .hide)
        _ = feed(.clean, at: 45)
        _ = feed(.smudged, at: 60)
        XCTAssertEqual(feed(.smudged, at: 75), .show)
    }

    func testOneCleanFlickerDoesNotEndTheCooldown() {
        _ = feed(.smudged, at: 0)
        _ = feed(.smudged, at: 15)
        XCTAssertEqual(feed(.clean, at: 30), .hide)
        _ = feed(.smudged, at: 45)
        XCTAssertEqual(feed(.smudged, at: 60), .none)
    }

    func testTheCooldownIsPerLens() {
        _ = feed(.smudged, at: 0, lens: "W")
        XCTAssertEqual(feed(.smudged, at: 15, lens: "W"), .show)
        XCTAssertEqual(policy.reset(now: 20), .hide)
        _ = feed(.smudged, at: 30, lens: "T")
        XCTAssertEqual(feed(.smudged, at: 45, lens: "T"), .show)
        // Back on W within the cooldown: quiet.
        XCTAssertEqual(policy.reset(now: 50), .hide)
        _ = feed(.smudged, at: 60, lens: "W")
        XCTAssertEqual(feed(.smudged, at: 75, lens: "W"), .none)
    }

    func testResetHidesAndRestartsTheCount() {
        _ = feed(.smudged, at: 0)
        XCTAssertEqual(policy.reset(now: 5), .none)
        XCTAssertEqual(feed(.smudged, at: 15), .none)
        XCTAssertEqual(feed(.smudged, at: 30), .show)
    }

    func testDisabledOrBlockedHidesAndCountsNothing() {
        _ = feed(.smudged, at: 0)
        XCTAssertEqual(feed(.smudged, at: 15), .show)
        XCTAssertEqual(feed(.smudged, at: 30, enabled: false), .hide)
        XCTAssertEqual(feed(.smudged, at: 45, enabled: false), .none)
        XCTAssertFalse(policy.isShown)
        // Back on: the run starts again.
        XCTAssertEqual(feed(.smudged, at: 400), .none)
        XCTAssertEqual(feed(.smudged, at: 415), .show)
    }
}
