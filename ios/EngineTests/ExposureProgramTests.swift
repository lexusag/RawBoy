import XCTest

/** Camera's Exposure program line (`Camera/capture/ExposureProgram.swift`): the same cases as Android's ExposureProgramTest. */
final class ExposureProgramTests: XCTestCase {
    private func program(_ ev: Float, _ t0: Int64, _ iso0: Float, isoMax: Int = 6400, maxStill: Int64 = 66_666_667) -> ExposureProgram.Exposure {
        ExposureProgram.compute(ev: ev, t0Ns: t0, iso0: iso0, isoMin: 50, isoMax: isoMax, expMin: 10_000,
                                expMax: 1_000_000_000, maxStillNs: maxStill)
    }

    private func ev(_ e: ExposureProgram.Exposure, _ t0: Int64, _ iso0: Float) -> Float {
        ExposureProgram.capturedEv(exposureNs: e.exposureNs, iso: Float(e.iso), meteredGain: Double(t0) / 1e9 * Double(iso0))
    }

    func testZeroKeepsTheMeteredExposure() {
        let e = program(0, 4_000_000, 100)
        XCTAssertEqual(e.exposureNs, 4_000_000)
        XCTAssertEqual(e.iso, 100)
    }

    func testBrighterLengthensTheTimeFirst() {
        // Daylight 1/1000 s ISO 50: +2 EV is 1/250 s at the same ISO.
        let e = program(2, 1_000_000, 50)
        XCTAssertEqual(e.exposureNs, 4_000_000)
        XCTAssertEqual(e.iso, 50)
        XCTAssertEqual(ev(e, 1_000_000, 50), 2, accuracy: 0.01)
    }

    func testBrighterRaisesIsoPastTheHandheldLimit() {
        // Indoors 1/30 s ISO 800: +1 EV stays at 1/30 s, ISO 1600.
        let e = program(1, ExposureProgram.handheldNs, 800)
        XCTAssertEqual(e.exposureNs, ExposureProgram.handheldNs)
        XCTAssertEqual(e.iso, 1600)
    }

    func testBrighterAtTheIsoCeilingLengthensUpToTheStillLimit() {
        // Dark: 1/30 s ISO 3200, ceiling 6400, still limit 1/15 s: +3 EV gets 2 EV in the raw, the rest stays digital.
        let e = program(3, ExposureProgram.handheldNs, 3200)
        XCTAssertEqual(e.iso, 6400)
        XCTAssertEqual(e.exposureNs, 66_666_667)
        XCTAssertEqual(ev(e, ExposureProgram.handheldNs, 3200), 2, accuracy: 0.01)
    }

    func testDarkerLowersIsoThenShortensTheTime() {
        // 1/100 s ISO 200: -3 EV = ISO 50 (-2 EV), then 1/200 s.
        let e = program(-3, 10_000_000, 200)
        XCTAssertEqual(e.iso, 50)
        XCTAssertEqual(e.exposureNs, 5_000_000)
        XCTAssertEqual(ev(e, 10_000_000, 200), -3, accuracy: 0.01)
    }

    func testDarkerAtTheSensorLimitStaysPartlyDigital() {
        // Already at the shortest time and lowest ISO: nothing darker reaches the raw.
        let e = ExposureProgram.compute(ev: -2, t0Ns: 10_000, iso0: 50, isoMin: 50, isoMax: 6400, expMin: 10_000,
                                        expMax: 1_000_000_000, maxStillNs: 66_666_667)
        XCTAssertEqual(e.exposureNs, 10_000)
        XCTAssertEqual(e.iso, 50)
    }

    func testFlickerSafeTimesStayWholePeriods() {
        // 50 Hz room at 1/100 s ISO 400: +1 EV wants 20 ms, two whole periods.
        let e = program(1, 10_000_000, 400)
        XCTAssertEqual(e.exposureNs, 20_000_000)
        XCTAssertEqual(e.iso, 400)
        // +0.67 EV wants ~15.9 ms: one period and the ISO makes up the rest.
        let f = program(2.0 / 3.0, 10_000_000, 400)
        XCTAssertEqual(f.exposureNs, 10_000_000)
        XCTAssertEqual(f.iso, 635)
    }

    func testFlickerPeriods() {
        XCTAssertEqual(ExposureProgram.flickerPeriodNs(10_000_000), 10_000_000)
        XCTAssertEqual(ExposureProgram.flickerPeriodNs(30_000_000), 10_000_000)
        XCTAssertEqual(ExposureProgram.flickerPeriodNs(16_666_667), 8_333_333)
        XCTAssertNil(ExposureProgram.flickerPeriodNs(4_000_000))
        XCTAssertNil(ExposureProgram.flickerPeriodNs(13_000_000))
    }

    func testSettingsSnapToThirds() {
        XCTAssertEqual(ExposureProgram.snap(0.4), 1.0 / 3.0, accuracy: 1e-5)
        XCTAssertEqual(ExposureProgram.snap(5), 3)
        XCTAssertEqual(ExposureProgram.snap(-5), -3)
    }

    // MARK: - Highlight Protection (DR)

    func testHighlightProtectionEffectiveEvBypassesOnFlashJpegAndManual() {
        XCTAssertEqual(HighlightProtection.effectiveEv(.off, flashOn: false, jpegOnly: false, manualExposure: false), 0)
        XCTAssertEqual(HighlightProtection.effectiveEv(.ev1, flashOn: false, jpegOnly: false, manualExposure: false), 1)
        XCTAssertEqual(HighlightProtection.effectiveEv(.ev2, flashOn: false, jpegOnly: false, manualExposure: false), 2)
        // Auto-bypass when flash is on, lens is JPEG-only, or manual ISO/shutter is held.
        XCTAssertEqual(HighlightProtection.effectiveEv(.ev2, flashOn: true, jpegOnly: false, manualExposure: false), 0)
        XCTAssertEqual(HighlightProtection.effectiveEv(.ev2, flashOn: false, jpegOnly: true, manualExposure: false), 0)
        XCTAssertEqual(HighlightProtection.effectiveEv(.ev2, flashOn: false, jpegOnly: false, manualExposure: true), 0)
    }

    func testHighlightProtectionCaptureTargetAndAppliedDrEv() {
        // DR +2 at EV 0: capture at -2 EV, DNG BaselineExposure delta = +2 EV.
        XCTAssertEqual(HighlightProtection.captureTargetEv(exposureEv: 0, drEv: 2), -2)
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 0, actualCaptureEv: -2, requestedDrEv: 2), 2, accuracy: 1e-5)

        // DR +2 at EV +1: capture at -1 EV, DNG BaselineExposure delta = +2 EV.
        XCTAssertEqual(HighlightProtection.captureTargetEv(exposureEv: 1, drEv: 2), -1)
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 1, actualCaptureEv: -1, requestedDrEv: 2), 2, accuracy: 1e-5)

        // DR +2 at EV +2: cancels to 0 EV at capture; DNG BaselineExposure delta = +2 EV so DNG opens at +2 EV.
        XCTAssertEqual(HighlightProtection.captureTargetEv(exposureEv: 2, drEv: 2), 0)
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 2, actualCaptureEv: 0, requestedDrEv: 2), 2, accuracy: 1e-5)

        // DR +1 at EV -1: capture at -2 EV, DNG BaselineExposure delta = +1 EV.
        XCTAssertEqual(HighlightProtection.captureTargetEv(exposureEv: -1, drEv: 1), -2)
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: -1, actualCaptureEv: -2, requestedDrEv: 1), 1, accuracy: 1e-5)

        // Sensor/bias clamped at -1.4 EV when -2 EV was requested: DNG delta matches actual 1.4 EV underexposure.
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 0, actualCaptureEv: -1.4, requestedDrEv: 2), 1.4, accuracy: 1e-5)

        // Fallback to plain AE (actualCaptureEv = 0) when EV = 0: no false BaselineExposure bump.
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 0, actualCaptureEv: 0, requestedDrEv: 2), 0, accuracy: 1e-5)

        // User EV = -3, DR = +2, sensor clamped at -2.5 (not even reaching user EV): delta stays 0.
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: -3, actualCaptureEv: -2.5, requestedDrEv: 2), 0, accuracy: 1e-5)

        // DR Off always yields 0.
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 1, actualCaptureEv: 1, requestedDrEv: 0), 0, accuracy: 1e-5)
    }

    func testHighlightProtectionDevelopExposurePreservesUserBrightness() {
        // Raw captured at -2 EV (DR +2, user EV 0) develops at autoEv + 2, so raw + develop == autoEv.
        let dev0 = HighlightProtection.developExposureEv(autoEv: 0.4, actualCaptureEv: -2, exposureEv: 0)
        XCTAssertEqual(dev0, 2.4, accuracy: 1e-5)
        XCTAssertEqual(dev0 + (-2), 0.4, accuracy: 1e-5)

        // Raw captured at -1 EV (DR +2, user EV +1) develops at autoEv + 2, so raw + develop == autoEv + 1.
        let devPlus1 = HighlightProtection.developExposureEv(autoEv: 0.3, actualCaptureEv: -1, exposureEv: 1)
        XCTAssertEqual(devPlus1, 2.3, accuracy: 1e-5)
        XCTAssertEqual(devPlus1 + (-1), 1.3, accuracy: 1e-5)

        // Raw captured at -2 EV (DR +1, user EV -1) develops at autoEv + 1, so raw + develop == autoEv - 1.
        let devMinus1 = HighlightProtection.developExposureEv(autoEv: 0.0, actualCaptureEv: -2, exposureEv: -1)
        XCTAssertEqual(devMinus1, 1.0, accuracy: 1e-5)
        XCTAssertEqual(devMinus1 + (-2), -1.0, accuracy: 1e-5)

        // Bayer path: ExposureProgram at targetEv = -2 lowers ISO first then shutter, and actual capturedEv matches.
        let bayer = program(HighlightProtection.captureTargetEv(exposureEv: 0, drEv: 2), 4_000_000, 200)
        XCTAssertEqual(bayer.iso, 50)
        XCTAssertEqual(bayer.exposureNs, 4_000_000)
        let actual = ev(bayer, 4_000_000, 200)
        XCTAssertEqual(actual, -2, accuracy: 0.01)
        XCTAssertEqual(HighlightProtection.appliedDrEv(exposureEv: 0, actualCaptureEv: actual, requestedDrEv: 2), 2, accuracy: 0.01)
    }
}
