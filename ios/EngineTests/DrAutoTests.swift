import XCTest
@testable import RawBoyEngine

/** DR Auto's level picker (`Camera/capture/DrAuto.swift`): thresholds, hysteresis, dwell, low light. */
final class DrAutoTests: XCTestCase {
    private func spot(_ share: Float, dim: Float, range: Float = 4, low: Bool = false) -> DrAuto.Scene {
        DrAuto.Scene(brightShare: share, rangeEv: range, lowLight: low, dimShare: dim)
    }

    private func scene(_ share: Float, _ range: Float, low: Bool = false) -> DrAuto.Scene {
        DrAuto.Scene(brightShare: share, rangeEv: range, lowLight: low)
    }

    private func run(_ auto: inout DrAuto, _ s: DrAuto.Scene, frames: Int) {
        for _ in 0..<frames { auto.update(s) }
    }

    func testStartsOffAndFlatSceneStaysOff() {
        var auto = DrAuto()
        XCTAssertEqual(auto.level, 0)
        run(&auto, scene(0, 4), frames: 20)
        XCTAssertEqual(auto.level, 0)
    }

    func testTargetNeedsBothShareAndRange() {
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.02, 6)), 1)
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.02, 4)), 0, "bright patch in a flat scene")
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.005, 9)), 0, "wide scene, nothing near white")
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.07, 7.5)), 2)
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.07, 6)), 1, "big bright area, range short of +2")
    }

    func testHysteresisKeepsALevelJustBelowItsEntry() {
        // 0.012 share is under the +1 entry (0.015) but over 60% of it.
        XCTAssertEqual(DrAuto.target(current: 0, scene: scene(0.012, 6)), 0)
        XCTAssertEqual(DrAuto.target(current: 1, scene: scene(0.012, 6)), 1)
        XCTAssertEqual(DrAuto.target(current: 1, scene: scene(0.012, 5.2)), 1, "range slack 0.5 EV")
        XCTAssertEqual(DrAuto.target(current: 1, scene: scene(0.012, 4.9)), 0)
        XCTAssertEqual(DrAuto.target(current: 1, scene: scene(0.008, 6)), 0)
        // +2 is kept down to 60% of 0.06 and range 6.5.
        XCTAssertEqual(DrAuto.target(current: 2, scene: scene(0.04, 6.6)), 2)
        XCTAssertEqual(DrAuto.target(current: 1, scene: scene(0.04, 6.6)), 1)
    }

    func testDwellBeforeAStepAndOneLevelAtATime() {
        var auto = DrAuto()
        let hard = scene(0.1, 9)
        run(&auto, hard, frames: DrAuto.dwell - 1)
        XCTAssertEqual(auto.level, 0, "not yet")
        auto.update(hard)
        XCTAssertEqual(auto.level, 1, "one step after the dwell, not straight to +2")
        run(&auto, hard, frames: DrAuto.dwell)
        XCTAssertEqual(auto.level, 2)
        run(&auto, hard, frames: 20)
        XCTAssertEqual(auto.level, 2)
    }

    func testAGlitchFrameDoesNotMoveIt() {
        var auto = DrAuto()
        run(&auto, scene(0.1, 9), frames: DrAuto.dwell - 1)
        auto.update(scene(0, 4))
        run(&auto, scene(0.1, 9), frames: DrAuto.dwell - 1)
        XCTAssertEqual(auto.level, 0)
    }

    func testStepsBackDownWhenTheSceneCalms() {
        var auto = DrAuto()
        run(&auto, scene(0.1, 9), frames: DrAuto.dwell * 2)
        XCTAssertEqual(auto.level, 2)
        run(&auto, scene(0.02, 6), frames: DrAuto.dwell)
        XCTAssertEqual(auto.level, 1)
        run(&auto, scene(0, 4), frames: DrAuto.dwell)
        XCTAssertEqual(auto.level, 0)
    }

    func testLowLightDropsToOffAtOnce() {
        var auto = DrAuto()
        run(&auto, scene(0.1, 9), frames: DrAuto.dwell * 2)
        XCTAssertEqual(auto.level, 2)
        auto.update(scene(0.1, 9, low: true))
        XCTAssertEqual(auto.level, 0)
        // And stays off while it is dim, whatever the frame shows.
        run(&auto, scene(0.1, 9, low: true), frames: 20)
        XCTAssertEqual(auto.level, 0)
    }

    func testResetGoesBackToOff() {
        var auto = DrAuto()
        run(&auto, scene(0.1, 9), frames: DrAuto.dwell * 2)
        auto.reset()
        XCTAssertEqual(auto, DrAuto())
    }

    func testBrightThresholdFollowsScaleAndCompensation() {
        XCTAssertEqual(DrAuto.brightThresholdLog2(scale: 1, captureEv: 0), DrAuto.nearWhiteLog2, accuracy: 1e-6)
        XCTAssertEqual(DrAuto.brightThresholdLog2(scale: 4, captureEv: 0), DrAuto.nearWhiteLog2 + 2, accuracy: 1e-5)
        XCTAssertEqual(DrAuto.brightThresholdLog2(scale: 1, captureEv: -1), DrAuto.nearWhiteLog2 - 1, accuracy: 1e-6)
        XCTAssertTrue(DrAuto.brightThresholdLog2(scale: 0, captureEv: 0).isFinite)
    }

    func testSmallBrightSpotInADarkSceneAsksForPlusOneOnly() {
        // A lamp: 0.3% of the frame near white, the rest dark, p99 - p1 still short of the usual entry.
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.003, dim: 0.9)), 1)
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.00015, dim: 0.88)), 1, "the chandelier measured in a dark room")
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.003, dim: 0.5)), 0, "bright scene overall: no spot rule")
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.00004, dim: 0.95)), 0, "a few pixels: noise cost, not worth it")
    }

    func testSpotIsAllowedInLowLightButNeverMoreThanPlusOne() {
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.01, dim: 0.9, low: true)), 1)
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.00004, dim: 0.9, low: true)), 0)
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.00015, dim: 0.88, low: true)), 1, "chandelier in a dim room")
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.3, dim: 0.2, low: true)), 0, "wide bright area in dim light: Off")
        var auto = DrAuto()
        run(&auto, spot(0.01, dim: 0.9, low: true), frames: DrAuto.dwell * 3)
        XCTAssertEqual(auto.level, 1)
        auto.update(spot(0.0, dim: 0.9, low: true))
        XCTAssertEqual(auto.level, 0, "no spot, dim: Off at once")
    }

    func testSpotLevelIsHeldWithSlack() {
        XCTAssertEqual(DrAuto.target(current: 1, scene: spot(0.00007, dim: 0.7)), 1)
        XCTAssertEqual(DrAuto.target(current: 0, scene: spot(0.00007, dim: 0.7)), 0)
    }
}
