import Foundation
import XCTest

/**
 * Unit tests for `BurstCapturePlan` (backlog T2.3):
 * - Dynamic chunking to `maxBracketCount`,
 * - Single-shot fallback when `maxBracketCount < 2` or only 1 frame requested,
 * - Clamping ISO and duration to `BurstExposureLimits`,
 * - Optional underexposed tail EV offsets (`-2 EV` highlight bracket).
 */
final class BurstCapturePlanTests: XCTestCase {
    private let limits = BurstExposureLimits(
        minIso: 32,
        maxIso: 3200,
        minDurationNs: 100_000,       // 1/10000 s
        maxDurationNs: 1_000_000_000, // 1 s
        maxStillNs: 66_666_667        // 1/15 s
    )

    func testChunksRespectMaxBracketCount() {
        let plan = BurstCapturePlan.build(
            baseFrames: 8,
            maxBracketCount: 4,
            meteredDurationNs: 10_000_000,
            meteredIso: 200,
            limits: limits
        )
        XCTAssertFalse(plan.fallbackSingleShot)
        XCTAssertEqual(plan.totalFrames, 8)
        XCTAssertEqual(plan.chunks.map(\.count), [4, 4])
        for chunk in plan.chunks {
            for spec in chunk {
                XCTAssertEqual(spec.exposureNs, 10_000_000)
                XCTAssertEqual(spec.iso, 200)
                XCTAssertEqual(spec.evOffset, 0)
            }
        }

        // Non-divisible count: 8 frames with maxBracketCount 3 -> [3, 3, 2].
        let uneven = BurstCapturePlan.build(
            baseFrames: 8,
            maxBracketCount: 3,
            meteredDurationNs: 10_000_000,
            meteredIso: 200,
            limits: limits
        )
        XCTAssertEqual(uneven.chunks.map(\.count), [3, 3, 2])
        XCTAssertEqual(uneven.totalFrames, 8)
    }

    func testFallsBackToSingleShotWhenMaxBracketCountBelowTwo() {
        for maxBracket in [0, 1] {
            let plan = BurstCapturePlan.build(
                baseFrames: 8,
                maxBracketCount: maxBracket,
                meteredDurationNs: 10_000_000,
                meteredIso: 400,
                tailEvOffsets: [-2, -2],
                limits: limits
            )
            XCTAssertTrue(plan.fallbackSingleShot, "maxBracketCount=\(maxBracket) must fall back to single shot")
            XCTAssertEqual(plan.chunks.count, 1)
            XCTAssertEqual(plan.chunks[0].count, 1)
            XCTAssertEqual(plan.totalFrames, 1)
        }
    }

    func testClampsOutOfRangeIsoAndDuration() {
        let plan = BurstCapturePlan.build(
            baseFrames: 4,
            maxBracketCount: 4,
            meteredDurationNs: 5_000_000_000, // above 1 s max
            meteredIso: 10_000,               // above 3200 max
            limits: limits
        )
        XCTAssertEqual(plan.baseExposure.exposureNs, 1_000_000_000)
        XCTAssertEqual(plan.baseExposure.iso, 3200)

        let low = BurstCapturePlan.build(
            baseFrames: 4,
            maxBracketCount: 4,
            meteredDurationNs: 10, // below min
            meteredIso: 5,         // below min
            limits: limits
        )
        XCTAssertEqual(low.baseExposure.exposureNs, 100_000)
        XCTAssertEqual(low.baseExposure.iso, 32)
    }

    func testTailEvOffsetsAppendedAndUnderexposed() {
        let plan = BurstCapturePlan.build(
            baseFrames: 6,
            maxBracketCount: 4,
            meteredDurationNs: 20_000_000, // 1/50 s
            meteredIso: 400,
            tailEvOffsets: [-2, -2],
            limits: limits
        )
        XCTAssertFalse(plan.fallbackSingleShot)
        XCTAssertEqual(plan.totalFrames, 8)
        XCTAssertEqual(plan.chunks.map(\.count), [4, 4])

        let flat = plan.chunks.flatMap { $0 }
        for i in 0..<6 {
            XCTAssertEqual(flat[i].evOffset, 0)
            XCTAssertEqual(flat[i].gain, plan.baseExposure.gain, accuracy: 1e-9)
        }
        for i in 6..<8 {
            XCTAssertEqual(flat[i].evOffset, -2)
            // -2 EV = 1/4 of base gain (ISO drops from 400 to 100 first).
            XCTAssertEqual(flat[i].gain, plan.baseExposure.gain * 0.25, accuracy: plan.baseExposure.gain * 0.02)
            XCTAssertGreaterThanOrEqual(flat[i].iso, limits.minIso)
            XCTAssertGreaterThanOrEqual(flat[i].exposureNs, limits.minDurationNs)
        }
    }

    func testBaseEvCompensationAppliedBeforeTailOffsets() {
        let plan = BurstCapturePlan.build(
            baseFrames: 4,
            maxBracketCount: 4,
            meteredDurationNs: 10_000_000,
            meteredIso: 400,
            baseEv: -1,
            tailEvOffsets: [-2],
            limits: limits
        )
        let meteredGain = 0.01 * 400.0
        // Base is -1 EV (0.5x metered); tail is -2 EV below base (0.125x metered).
        XCTAssertEqual(plan.baseExposure.gain, meteredGain * 0.5, accuracy: meteredGain * 0.02)
        let tail = plan.chunks.flatMap { $0 }.last!
        XCTAssertEqual(tail.gain, meteredGain * 0.125, accuracy: meteredGain * 0.02)
        XCTAssertTrue(plan.hasHighlightBracket)
    }

    func testPlannedFrames() {
        XCTAssertEqual(BurstCapturePlan.plannedFrames(base: 4, highlightBracket: false), 4)
        XCTAssertEqual(BurstCapturePlan.plannedFrames(base: 8, highlightBracket: true), 10)
        XCTAssertEqual(BurstCapturePlan.plannedFrames(base: 0, highlightBracket: false), 1)
    }

    func testHighlightBracketDefaults() {
        XCTAssertEqual(BurstCapturePlan.highlightBracketTailOffsets, [-2, -2])
        let plain = BurstCapturePlan.build(
            baseFrames: 4,
            maxBracketCount: 4,
            meteredDurationNs: 10_000_000,
            meteredIso: 200,
            limits: limits
        )
        XCTAssertFalse(plain.hasHighlightBracket)
        let bracketed = BurstCapturePlan.build(
            baseFrames: 4,
            maxBracketCount: 4,
            meteredDurationNs: 10_000_000,
            meteredIso: 200,
            tailEvOffsets: BurstCapturePlan.highlightBracketTailOffsets,
            limits: limits
        )
        XCTAssertTrue(bracketed.hasHighlightBracket)
        XCTAssertEqual(bracketed.totalFrames, 6)
        XCTAssertEqual(bracketed.chunks.map(\.count), [4, 2])
    }

    func testAppliedDrEvForBurst() {
        // AE lock or manual ISO/shutter bypasses DR completely -> 0 EV patched.
        XCTAssertEqual(
            BurstCapturePlan.appliedDrEv(exposureEv: 0, actualCaptureEv: 0, requestedDrEv: 2, manualOrLocked: true),
            0, accuracy: 1e-6
        )
        XCTAssertEqual(
            BurstCapturePlan.appliedDrEv(exposureEv: 1, actualCaptureEv: 0, requestedDrEv: 2, manualOrLocked: true),
            0, accuracy: 1e-6
        )
        // Normal DR +2 EV at 0 user EV: raw captured at -2 EV -> 2 EV applied.
        XCTAssertEqual(
            BurstCapturePlan.appliedDrEv(exposureEv: 0, actualCaptureEv: -2, requestedDrEv: 2, manualOrLocked: false),
            2, accuracy: 1e-6
        )
        // Clamped ISO/duration only achieved -1.25 EV -> only 1.25 EV applied.
        XCTAssertEqual(
            BurstCapturePlan.appliedDrEv(exposureEv: 0, actualCaptureEv: -1.25, requestedDrEv: 2, manualOrLocked: false),
            1.25, accuracy: 1e-6
        )
        // DR Off -> 0 EV.
        XCTAssertEqual(
            BurstCapturePlan.appliedDrEv(exposureEv: -1, actualCaptureEv: -1, requestedDrEv: 0, manualOrLocked: false),
            0, accuracy: 1e-6
        )
    }

    func testBurstModeMergesAndLegacyMigration() {
        XCTAssertFalse(BurstMode.off.merges(lowLight: false))
        XCTAssertFalse(BurstMode.off.merges(lowLight: true))
        XCTAssertFalse(BurstMode.auto.merges(lowLight: false))
        XCTAssertTrue(BurstMode.auto.merges(lowLight: true))
        XCTAssertTrue(BurstMode.on.merges(lowLight: false))
        XCTAssertTrue(BurstMode.on.merges(lowLight: true))

        // Stored burstMode wins over legacy key.
        XCTAssertEqual(BurstMode.migrate(storedRawValue: "auto", legacyMergeBurst: true, baseIsBayer: true), .auto)
        XCTAssertEqual(BurstMode.migrate(storedRawValue: "off", legacyMergeBurst: true, baseIsBayer: true), .off)
        // Legacy mergeBurst == true migrates to .on only when the user was on Bayer RAW; otherwise defaults to .auto.
        XCTAssertEqual(BurstMode.migrate(storedRawValue: nil, legacyMergeBurst: true, baseIsBayer: true), .on)
        XCTAssertEqual(BurstMode.migrate(storedRawValue: nil, legacyMergeBurst: true, baseIsBayer: false), .auto)
        XCTAssertEqual(BurstMode.migrate(storedRawValue: nil, legacyMergeBurst: false, baseIsBayer: true), .auto)
        XCTAssertEqual(BurstMode.migrate(storedRawValue: nil, legacyMergeBurst: nil, baseIsBayer: true), .auto)
    }

    func testLowLightHysteresis() {
        // Sunny day / bright indoors stays false.
        XCTAssertFalse(LowLight.next(previous: false, iso: 50, exposureSeconds: 0.008))
        XCTAssertFalse(LowLight.next(previous: false, iso: 200, exposureSeconds: 1.0 / 60.0)) // 3.33
        // Inside hysteresis band (4.0..6.0): stays off when previously off.
        XCTAssertFalse(LowLight.next(previous: false, iso: 300, exposureSeconds: 1.0 / 60.0)) // 5.0
        // Enters at >= 6.0 (e.g. ISO 400 at 1/60 s = 6.67).
        XCTAssertTrue(LowLight.next(previous: false, iso: 400, exposureSeconds: 1.0 / 60.0))
        // Stays on inside hysteresis band (4.0..6.0).
        XCTAssertTrue(LowLight.next(previous: true, iso: 300, exposureSeconds: 1.0 / 60.0)) // 5.0
        XCTAssertTrue(LowLight.next(previous: true, iso: 240, exposureSeconds: 1.0 / 60.0)) // 4.0
        // Exits below 4.0.
        XCTAssertFalse(LowLight.next(previous: true, iso: 200, exposureSeconds: 1.0 / 60.0)) // 3.33
        // Invalid / unknown exposure preserves previous state.
        XCTAssertTrue(LowLight.next(previous: true, iso: 0, exposureSeconds: 0.05))
        XCTAssertFalse(LowLight.next(previous: false, iso: 800, exposureSeconds: 0))
        XCTAssertTrue(LowLight.next(previous: true, iso: .nan, exposureSeconds: 0.05))
    }

    func testLongFramesGoInChunksOfAtMostTheCap() {
        let plan = BurstCapturePlan.build(
            baseFrames: 8, maxBracketCount: 8,
            meteredDurationNs: 1_000_000_000, meteredIso: 50,
            maxChunkSeconds: 3, limits: limits)
        XCTAssertEqual(plan.chunks.map(\.count), [3, 3, 2])
        XCTAssertEqual(plan.totalFrames, 8)
        XCTAssertFalse(plan.fallbackSingleShot)
    }

    func testShortFramesIgnoreTheChunkCap() {
        let plan = BurstCapturePlan.build(
            baseFrames: 8, maxBracketCount: 4,
            meteredDurationNs: 16_666_667, meteredIso: 400,
            maxChunkSeconds: 3, limits: limits)
        XCTAssertEqual(plan.chunks.map(\.count), [4, 4])
    }

    func testAFrameLongerThanTheCapStillGetsItsOwnChunk() {
        let plan = BurstCapturePlan.build(
            baseFrames: 3, maxBracketCount: 8,
            meteredDurationNs: 1_000_000_000, meteredIso: 50,
            maxChunkSeconds: 0.5, limits: limits)
        XCTAssertEqual(plan.chunks.map(\.count), [1, 1, 1])
    }
}
