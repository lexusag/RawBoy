import XCTest

/** Unit tests for `LongExposurePreset` and `LongExposurePlan` (Wave 5: T4.2 & T4.3). */
final class LongExposurePresetTests: XCTestCase {
    private let limits = BurstExposureLimits(
        minIso: 50,
        maxIso: 3200,
        minDurationNs: 100_000,         // 1/10000 s
        maxDurationNs: 1_000_000_000,   // 1 s
        maxStillNs: 1_000_000_000
    )

    func testPresetsAndDefaults() {
        XCTAssertEqual(LongExposurePreset.availablePresets, [.water, .sky, .removePeople, .nightSteady, .nightTrails])
        XCTAssertEqual(LongExposurePreset.bayerPresets, [.sky, .removePeople, .nightSteady])
        XCTAssertEqual(LongExposurePreset.videoPresets, [.water, .nightTrails])
        XCTAssertTrue(LongExposurePreset.water.usesVideoPipeline)
        XCTAssertTrue(LongExposurePreset.nightTrails.usesVideoPipeline)
        XCTAssertFalse(LongExposurePreset.sky.usesVideoPipeline)
        XCTAssertEqual(LongExposurePreset.water.defaultLook, .smooth)
        XCTAssertEqual(LongExposurePreset.nightTrails.defaultLook, .hybrid)
        XCTAssertEqual(LongExposurePreset.water.accumulation, .average)
        XCTAssertEqual(LongExposurePreset.sky.accumulation, .average)
        XCTAssertEqual(LongExposurePreset.removePeople.accumulation, .sigmaClip)
        XCTAssertEqual(LongExposurePreset.nightSteady.accumulation, .sigmaClip)
        XCTAssertEqual(LongExposurePreset.nightTrails.accumulation, .triple)
        XCTAssertEqual(LongExposurePreset.water.defaultDurationSeconds, 5)
        XCTAssertEqual(LongExposurePreset.sky.defaultDurationSeconds, 15)
        XCTAssertEqual(LongExposurePreset.removePeople.defaultDurationSeconds, 10)
        XCTAssertEqual(LongExposurePreset.nightSteady.defaultDurationSeconds, 10)
        XCTAssertEqual(LongExposurePreset.nightTrails.defaultDurationSeconds, 15)
    }

    func testLinearDngOrientationMappings() {
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 0, isFront: false, mirrorSelfie: false), 1)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 90, isFront: false, mirrorSelfie: false), 6)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 180, isFront: false, mirrorSelfie: false), 3)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 270, isFront: false, mirrorSelfie: false), 8)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 0, isFront: true, mirrorSelfie: false), 2)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 90, isFront: true, mirrorSelfie: false), 5)
        XCTAssertEqual(LinearDngOrientation.exif(deviceDegrees: 0, isFront: true, mirrorSelfie: true), 1)
    }

    func testNightSteadyUsesBaseIsoUpToOneSecondInDarkScene() {
        // Metered 1/30 s at ISO 1500 => gain = 50 => at base ISO 50, ideal duration = 1.0 s.
        let plan = LongExposurePlan.build(
            preset: .nightSteady,
            durationSeconds: 10,
            maxBracketCount: 8,
            meteredDurationNs: 33_333_333,
            meteredIso: 1500,
            limits: limits
        )
        XCTAssertEqual(plan.frameSpec.iso, 50, accuracy: 0.5)
        XCTAssertEqual(Double(plan.frameSpec.exposureNs) / 1e9, 1.0, accuracy: 0.02)
        XCTAssertEqual(plan.targetFrames, 10)
        XCTAssertEqual(plan.chunkSize, 8)
        XCTAssertEqual(plan.nextNormalChunk(capturedFrames: 0).count, 8)
        XCTAssertEqual(plan.nextNormalChunk(capturedFrames: 8).count, 2)
        XCTAssertTrue(plan.nextNormalChunk(capturedFrames: 10).isEmpty)
        XCTAssertTrue(plan.alignMicroShake)
    }

    func testWaterAppliesBelowClipHeadroomWhenHighlightBracketIsOff() {
        let meteredDurNs: Int64 = 10_000_000  // 1/100 s
        let meteredIso: Float = 100
        let plan = LongExposurePlan.build(
            preset: .water,
            durationSeconds: 5,
            maxBracketCount: 4,
            meteredDurationNs: meteredDurNs,
            meteredIso: meteredIso,
            highlightBracket: false,
            limits: limits
        )
        XCTAssertEqual(plan.requestedHeadroomEv, 0.5, accuracy: 0.001)
        // Base ISO 50 with -0.5 EV headroom: gain = 0.01 * 100 * 2^-0.5 = 0.707 -> 0.01414 s at ISO 50.
        XCTAssertEqual(plan.frameSpec.iso, 50, accuracy: 0.5)
        XCTAssertEqual(Double(plan.frameSpec.exposureNs) / 1e9, 0.01414, accuracy: 0.001)
        XCTAssertTrue(plan.highlightTailSpecs.isEmpty)
    }

    func testHighlightBracketAppendsTwoMinusTwoEvTailFrames() {
        let plan = LongExposurePlan.build(
            preset: .water,
            durationSeconds: 5,
            maxBracketCount: 8,
            meteredDurationNs: 20_000_000,
            meteredIso: 200,
            highlightBracket: true,
            limits: limits
        )
        XCTAssertEqual(plan.requestedHeadroomEv, 0, accuracy: 0.001)
        XCTAssertEqual(plan.highlightTailSpecs.count, 2)
        for tail in plan.highlightTailSpecs {
            XCTAssertEqual(tail.evOffset, -2, accuracy: 0.001)
            XCTAssertLessThan(tail.gain, plan.frameSpec.gain * 0.35)
        }
        XCTAssertEqual(plan.totalPlannedFrames, plan.targetFrames + 2)
    }

    func testManualOrLockedExposureIsNeverOverridden() {
        let plan = LongExposurePlan.build(
            preset: .sky,
            durationSeconds: 15,
            maxBracketCount: 8,
            meteredDurationNs: 4_000_000,
            meteredIso: 400,
            exposureEv: 1.0,
            drEv: 2.0,
            manualOrLocked: true,
            limits: limits
        )
        XCTAssertEqual(plan.frameSpec.exposureNs, 4_000_000)
        XCTAssertEqual(plan.frameSpec.iso, 400)
        XCTAssertEqual(plan.requestedHeadroomEv, 0)
    }

    func testDurationIsClampedAndFallsBackWhenMaxBracketIsOne() {
        let plan = LongExposurePlan.build(
            preset: .removePeople,
            durationSeconds: 1,
            maxBracketCount: 1,
            meteredDurationNs: 10_000_000,
            meteredIso: 100,
            limits: limits
        )
        XCTAssertEqual(plan.durationSeconds, LongExposurePreset.minDurationSeconds)
        XCTAssertEqual(plan.chunkSize, 1)
        XCTAssertEqual(plan.nextNormalChunk(capturedFrames: 0).count, 1)
    }

    // MARK: - Video long exposure shutter

    func testBrightSceneGetsALongerShutterWithTheSameBrightness() throws {
        // Bright sun: already at the lowest ISO, so a longer shutter would overexpose: no change (that takes an ND filter).
        XCTAssertNil(LongExposureShutter.plan(seconds: 1.0 / 2000, iso: 32, minIso: 32, maxIso: 3200,
                                              minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 30))
        // Shade: 1/500 s at ISO 200 would need ISO 16 at 1/40 s, under the lowest 32, so the time is 1/80 s at ISO 32.
        let shade = try XCTUnwrap(LongExposureShutter.plan(seconds: 1.0 / 500, iso: 200, minIso: 32, maxIso: 3200,
                                                           minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 30))
        XCTAssertEqual(shade.seconds * Double(shade.iso), 0.4, accuracy: 1e-6)
        XCTAssertEqual(shade.iso, 32, accuracy: 1e-3)
        // Overcast: 1/200 s at ISO 800 reaches the target at ISO 160 and keeps its brightness.
        let overcast = try XCTUnwrap(LongExposureShutter.plan(seconds: 1.0 / 200, iso: 800, minIso: 32, maxIso: 3200,
                                                              minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 30))
        XCTAssertEqual(overcast.seconds, LongExposureShutter.target, accuracy: 1e-9)
        XCTAssertEqual(overcast.seconds * Double(overcast.iso), 4.0, accuracy: 1e-5)
    }

    func testDimSceneKeepsItsOwnShutter() {
        XCTAssertNil(LongExposureShutter.plan(seconds: 1.0 / 40, iso: 800, minIso: 32, maxIso: 3200,
                                              minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 30))
        XCTAssertNil(LongExposureShutter.plan(seconds: 1.0 / 30, iso: 1600, minIso: 32, maxIso: 3200,
                                              minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 30))
    }

    func testShutterNeverPassesTheFrameTime() throws {
        let plan = try XCTUnwrap(LongExposureShutter.plan(seconds: 1.0 / 400, iso: 800, minIso: 32, maxIso: 3200,
                                                          minSeconds: 1.0 / 20000, maxSeconds: 1.0 / 60))
        XCTAssertEqual(plan.seconds, 1.0 / 60, accuracy: 1e-9)
    }
}
