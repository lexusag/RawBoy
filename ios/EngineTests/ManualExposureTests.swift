import XCTest

/** ISO and shutter by hand (`Camera/capture/ManualExposure.swift`): the develop must not meter them away. */
final class ManualExposureTests: XCTestCase {
    /** AE's metered exposure of the tests: 1/100 s at ISO 200. */
    private let metered = ExposureProgram.Exposure(exposureNs: 10_000_000, iso: 200)

    private func takeOver(shown: ExposureProgram.Exposure? = nil, autoEv: Float = 0.5, exposureEv: Float = 0) -> ManualExposure {
        ManualExposure(shown: shown ?? metered, meteredGain: metered.gain, autoEv: autoEv, exposureEv: exposureEv,
                       isoRange: 50...6400, exposureRangeNs: 10_000...1_000_000_000)!
    }

    func testTakingOverKeepsThePicture() {
        let m = takeOver()
        XCTAssertEqual(m.capturedEv, 0, accuracy: 0.001)
        XCTAssertEqual(m.developEv, 0.5, accuracy: 0.001)
        // With Exposure +1: the shown values are the program's, and what the raw doesn't carry stays in the develop.
        let shown = ExposureProgram.Exposure(exposureNs: 20_000_000, iso: 200)
        let brighter = takeOver(shown: shown, exposureEv: 1.5)
        XCTAssertEqual(brighter.capturedEv, 1, accuracy: 0.001)
        XCTAssertEqual(brighter.capturedEv + brighter.developEv, 0.5 + 1.5, accuracy: 0.001)
    }

    func testSettingOneFreezesTheOther() {
        var m = takeOver()
        m.setIso(800)
        XCTAssertEqual(m.exposureNs, metered.exposureNs)
        XCTAssertEqual(m.iso, 800)
        m.setShutter(2_000_000)
        XCTAssertEqual(m.iso, 800)
        XCTAssertEqual(m.exposureNs, 2_000_000)
    }

    func testADarkFrameStaysDark() {
        var m = takeOver()
        m.setShutter(metered.exposureNs / 4)
        XCTAssertEqual(m.capturedEv, -2, accuracy: 0.001)
        // The photo: developShot takes the compensation out of the held value, leaving the takeover's exposure, not
        // +2 EV back to the metered brightness.
        let compensation = m.capturedEv
        XCTAssertEqual(m.lockedEv(compensationEv: compensation) - compensation, 0.5, accuracy: 0.001)
        // The viewfinder: the same, its frames carry the darker light themselves.
        XCTAssertEqual(m.liveEv, 0.5, accuracy: 0.001)
    }

    func testABrightFrameStaysBright() {
        var m = takeOver()
        m.setIso(1600)
        XCTAssertEqual(m.capturedEv, 3, accuracy: 0.001)
        XCTAssertEqual(m.liveEv, m.developEv, accuracy: 0.001)
    }

    /**
     * Regression (iPhone 15 Pro Max, 2026-12-12): lowering ISO darkened the viewfinder, then it brightened back by
     * itself. The develop darkened ahead of the camera and took the frames' compensation from the completion handler,
     * which during a drag stays at the old value: frames and develop both darker, twice the change, then back.
     * Now the viewfinder (develop EV + frame light) only ever moves towards the photo's brightness and ends at it.
     */
    func testLoweringIsoDarkensOnceAndStays() {
        var m = takeOver()
        let photoBefore = m.lockedEv(compensationEv: m.capturedEv)
        m.setIso(50)  // two stops down from ISO 200, dragged a third at a time
        let compensation = m.capturedEv
        XCTAssertEqual(compensation, -2, accuracy: 0.001)
        // What the photo gets: the raw's light plus its develop.
        let photo = m.lockedEv(compensationEv: compensation) - compensation + compensation
        XCTAssertEqual(photo, photoBefore - 2, accuracy: 0.001)
        // The frames as the camera delivers them: old ones first, then a third of a stop at a time, the completion
        // handler (state.compensationEv) never told. The develop doesn't look at it.
        let frameLight: [Float] = [0, 0, -1.0 / 3, -2.0 / 3, -1, -4.0 / 3, -5.0 / 3, -2, -2, -2]
        var last = Float.infinity
        for light in frameLight {
            let shown = m.liveEv + light
            XCTAssertLessThanOrEqual(shown, last + 0.001, "the viewfinder brightened back")
            XCTAssertGreaterThanOrEqual(shown, photo - 0.001, "the viewfinder went darker than the photo")
            last = shown
        }
        XCTAssertEqual(last, photo, accuracy: 0.001)
    }

    func testFrameEvIsTheFramesLightOverTheMetering() {
        var m = takeOver()
        m.setIso(50)
        XCTAssertEqual(m.frameEv(exposureSeconds: 0.01, iso: 200)!, 0, accuracy: 0.001)
        XCTAssertEqual(m.frameEv(exposureSeconds: 0.01, iso: 50)!, -2, accuracy: 0.001)
        XCTAssertNil(m.frameEv(exposureSeconds: 0, iso: 50))
    }

    func testValuesStayWithinTheSensor() {
        var m = takeOver()
        m.setIso(100_000)
        XCTAssertEqual(m.iso, 6400)
        m.setIso(1)
        XCTAssertEqual(m.iso, 50)
        m.setShutter(1)
        XCTAssertEqual(m.exposureNs, 10_000)
        m.setShutter(.max)
        XCTAssertEqual(m.exposureNs, 1_000_000_000)
    }

    func testNothingToTakeOverBeforeTheCameraMeters() {
        XCTAssertNil(ManualExposure(shown: metered, meteredGain: 0, autoEv: 0, exposureEv: 0,
                                    isoRange: 50...6400, exposureRangeNs: 10_000...1_000_000_000))
        XCTAssertNil(ManualExposure(shown: metered, meteredGain: metered.gain, autoEv: 0, exposureEv: 0,
                                    isoRange: 0...0, exposureRangeNs: 0...0))
    }

    func testScalesAreThirdStopsAndCoverTheRange() {
        // Every third stop is a full one.
        XCTAssertEqual(ManualExposure.isoStops[6], 100)
        XCTAssertEqual(ManualExposure.isoStops[9], 200)
        XCTAssertEqual(ManualExposure.shutterStopsNs[24], 33_333_333)
        XCTAssertEqual(ManualExposure.shutterStopsNs[39], 1_000_000_000)
        XCTAssertEqual(ManualExposure.shutterStopsNs, ManualExposure.shutterStopsNs.sorted())
        // ISO 54...12000: from 50 (clamped to 54) to 12800 (clamped to 12000).
        let iso = ManualExposure.indices(of: ManualExposure.isoStops, in: 54...12_000)
        XCTAssertEqual(ManualExposure.isoStops[iso.lowerBound], 50)
        XCTAssertEqual(ManualExposure.isoStops[iso.upperBound], 12_800)
    }
}
