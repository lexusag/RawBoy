import Foundation
import XCTest

/** `NightPlan` (PHOTO mode's Night capsule): longer frames at a lower ISO by the hold, never brighter than metered. */
final class NightPlanTests: XCTestCase {
    private let limits = BurstExposureLimits(
        minIso: 32, maxIso: 3200, minDurationNs: 100_000, maxDurationNs: 1_000_000_000, maxStillNs: 66_666_667)
    /** A dark room as the viewfinder meters it: 1/30 s at ISO 1600. */
    private let darkNs: Int64 = 33_333_333
    private let darkIso: Float = 1600

    private func make(_ mode: NightMode, _ state: StabilityState, ns: Int64? = nil, iso: Float? = nil) -> NightPlan? {
        NightPlan.make(mode: mode, state: state, meteredDurationNs: ns ?? darkNs, meteredIso: iso ?? darkIso, limits: limits)
    }

    func testOffHasNoPlan() {
        XCTAssertNil(make(.off, .tripod))
    }

    func testAutoFrameLengthFollowsTheHold() throws {
        let hand = try XCTUnwrap(make(.auto, .handheld))
        let braced = try XCTUnwrap(make(.auto, .braced))
        let tripod = try XCTUnwrap(make(.auto, .tripod))
        XCTAssertEqual(Double(hand.frameDurationNs), 1e9 / 15, accuracy: 1)
        XCTAssertEqual(Double(braced.frameDurationNs), 1e9 / 8, accuracy: 1)
        XCTAssertEqual(tripod.frameDurationNs, 1_000_000_000)
        XCTAssertEqual([hand.frames, braced.frames, tripod.frames], [6, 8, 8])
    }

    func testTheLightPerFrameStaysTheMeteredOne() throws {
        for state in StabilityState.allCases {
            let plan = try XCTUnwrap(make(.auto, state))
            let gain = Double(plan.frameDurationNs) * Double(plan.iso)
            XCTAssertEqual(gain, Double(darkNs) * Double(darkIso), accuracy: Double(darkNs) * Double(darkIso) * 0.001)
        }
    }

    func testNumberedChoiceSpendsItsTimeAsEightFrames() throws {
        for (mode, seconds) in [(NightMode.s2, 2.0), (.s4, 4.0), (.s8, 8.0)] {
            // Any hold: the user chose the time.
            let plan = try XCTUnwrap(make(mode, .handheld, ns: 33_333_333, iso: 3000))
            XCTAssertEqual(plan.frames, 8)
            XCTAssertEqual(plan.captureSeconds, seconds, accuracy: 0.01)
        }
    }

    func testIsoFloorKeepsTheLightFromGrowing() throws {
        // Dim (not dark): 1/30 s at ISO 100 can only grow to 100/32 times as long before the ISO hits its floor.
        let plan = try XCTUnwrap(make(.auto, .tripod, ns: 33_333_333, iso: 100))
        XCTAssertGreaterThanOrEqual(plan.iso, limits.minIso)
        let gain = Double(plan.frameDurationNs) * Double(plan.iso)
        XCTAssertEqual(gain, 33_333_333.0 * 100.0, accuracy: 33_333_333.0 * 100.0 * 0.001)
        XCTAssertLessThanOrEqual(plan.frameDurationNs, 1_000_000_000)
    }

    func testBrightSceneKeepsTheMeteredFrame() throws {
        let plan = try XCTUnwrap(make(.auto, .tripod, ns: 2_000_000, iso: 32))
        XCTAssertEqual(plan.frameDurationNs, 2_000_000)
        XCTAssertEqual(plan.iso, 32, accuracy: 0.01)
    }

    func testNeverShorterThanTheViewfinder() throws {
        // A metered frame already longer than a handheld ceiling is kept, not cut.
        let plan = try XCTUnwrap(make(.auto, .handheld, ns: 250_000_000, iso: 400))
        XCTAssertEqual(plan.frameDurationNs, 250_000_000)
    }

    func testFrameCountIsKnownWithoutTheLimits() {
        XCTAssertEqual(NightPlan.frameCount(mode: .auto, state: .handheld), 6)
        XCTAssertEqual(NightPlan.frameCount(mode: .s4, state: .handheld), 8)
        XCTAssertEqual(NightPlan.frameCount(mode: .off, state: .tripod), 1)
        // Never fewer than the plain burst merge: a hand-held Auto shot with the default 8 frames keeps 8.
        XCTAssertEqual(NightPlan.frameCount(mode: .auto, state: .handheld, baseFrames: 8), 8)
        XCTAssertEqual(NightPlan.frameCount(mode: .s2, state: .tripod, baseFrames: 4), 8)
    }

    func testBadMeteringGivesNoPlan() {
        XCTAssertNil(NightPlan.make(mode: .auto, state: .tripod, meteredDurationNs: 0, meteredIso: 100, limits: limits))
        XCTAssertNil(NightPlan.make(mode: .auto, state: .tripod, meteredDurationNs: 1_000_000, meteredIso: .nan, limits: limits))
    }

    /// The planner's exposure must reach the bracket unchanged: `build` clamps to the lens, and a non-zero EV (Exposure,
    /// DR) goes through `ExposureProgram`, which caps time at `maxStillNs` unless the metered time is longer already.
    func testPropHintOnlyHandheldAndVeryDark() {
        XCTAssertTrue(NightPlan.shouldSuggestProp(state: .handheld, iso: 9000, exposureSeconds: 1.0 / 15, isoCeiling: 12_000))
        XCTAssertFalse(NightPlan.shouldSuggestProp(state: .tripod, iso: 9000, exposureSeconds: 1.0 / 15, isoCeiling: 12_000))
        XCTAssertFalse(NightPlan.shouldSuggestProp(state: .braced, iso: 9000, exposureSeconds: 1.0 / 15, isoCeiling: 12_000))
        XCTAssertFalse(NightPlan.shouldSuggestProp(state: .handheld, iso: 800, exposureSeconds: 1.0 / 15, isoCeiling: 12_000))
        XCTAssertFalse(NightPlan.shouldSuggestProp(state: .handheld, iso: 9000, exposureSeconds: 1.0 / 60, isoCeiling: 12_000))
    }

    func testNightFramesSurviveTheBracketPlan() throws {
        let plan = try XCTUnwrap(make(.auto, .tripod))
        for ev: Float in [0, 1, 2, -1] {
            let built = BurstCapturePlan.build(
                baseFrames: plan.frames, maxBracketCount: 4,
                meteredDurationNs: plan.frameDurationNs, meteredIso: plan.iso,
                baseEv: ev, tailEvOffsets: [], limits: limits)
            XCTAssertEqual(built.totalFrames, plan.frames)
            for frame in built.chunks.joined() where ev >= 0 {
                XCTAssertEqual(frame.exposureNs, plan.frameDurationNs, "ev \(ev)")
            }
            XCTAssertEqual(built.baseExposure.evOffset, 0)
        }
        let neutral = BurstCapturePlan.build(
            baseFrames: plan.frames, maxBracketCount: 4,
            meteredDurationNs: plan.frameDurationNs, meteredIso: plan.iso, limits: limits)
        XCTAssertEqual(neutral.baseExposure.exposureNs, 1_000_000_000)
        XCTAssertEqual(neutral.baseExposure.iso, plan.iso, accuracy: 0.5)
    }

    func testTheCeilingsComeFromTheStabilityAdvisorExceptHandheld() {
        XCTAssertEqual(NightPlan.frameCeilingSeconds(.braced), StabilityAdvisor.advice(for: .braced).maxShutterSeconds)
        XCTAssertEqual(NightPlan.frameCeilingSeconds(.tripod), StabilityAdvisor.advice(for: .tripod).maxShutterSeconds)
        XCTAssertGreaterThan(NightPlan.frameCeilingSeconds(.handheld), StabilityAdvisor.advice(for: .handheld).maxShutterSeconds)
    }
}
