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
}
