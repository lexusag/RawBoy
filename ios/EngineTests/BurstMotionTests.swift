import XCTest

final class BurstMotionTests: XCTestCase {
    private let limits = BurstExposureLimits(minIso: 50, maxIso: 6400, minDurationNs: 100_000, maxDurationNs: 1_000_000_000)
    private let focal = 2900.0

    func testBlurPxIsRateTimesExposureTimesFocal() {
        var log = MotionLog()
        for i in 0..<40 { log.append(time: 10 + Double(i) * 0.01, rx: 0.1, ry: 0, rz: 0) }
        let blur = log.blurPx(start: 10.1, exposureSeconds: 1.0 / 30, focalPx: focal)
        XCTAssertEqual(blur ?? 0, 0.1 / 30 * focal, accuracy: 0.5)
        XCTAssertNil(log.blurPx(start: 50, exposureSeconds: 0.03, focalPx: focal))
    }

    func testRollSmearsLessThanPitch() {
        var a = MotionLog(), b = MotionLog()
        for i in 0..<10 {
            a.append(time: Double(i) * 0.01, rx: 0.1, ry: 0, rz: 0)
            b.append(time: Double(i) * 0.01, rx: 0, ry: 0, rz: 0.1)
        }
        XCTAssertLessThan(b.meanRate(from: 0, to: 1)!, a.meanRate(from: 0, to: 1)!)
    }

    func testSteadyHandsKeepThePlan() {
        let a = BurstMotionMeter.advice(rate: 0.005, focalPx: focal, meteredNs: 33_000_000, meteredIso: 800, baseFrames: 4, limits: limits)
        XCTAssertNil(a)
        XCTAssertNil(BurstMotionMeter.advice(rate: nil, focalPx: focal, meteredNs: 33_000_000, meteredIso: 800, baseFrames: 4, limits: limits))
    }

    func testShakeShortensAndAddsFramesKeepingGain() throws {
        let a = try XCTUnwrap(BurstMotionMeter.advice(rate: 0.1, focalPx: focal, meteredNs: 100_000_000, meteredIso: 400, baseFrames: 4, limits: limits))
        XCTAssertLessThan(a.exposureNs, 100_000_000)
        XCTAssertGreaterThan(a.baseFrames, 4)
        XCTAssertLessThanOrEqual(a.baseFrames, BurstMotionMeter.maxFrames)
        let gainBefore = 0.1 * 400
        let gainAfter = Double(a.exposureNs) / 1e9 * Double(a.iso)
        XCTAssertEqual(gainAfter, gainBefore, accuracy: gainBefore * 0.02)
    }

    func testIsoCeilingBoundsHowShortAFrameGoes() throws {
        let tight = BurstExposureLimits(minIso: 50, maxIso: 800, minDurationNs: 100_000, maxDurationNs: 1_000_000_000)
        // Already at the ISO ceiling: a shorter frame would only be darker, so the plan stays.
        XCTAssertNil(BurstMotionMeter.advice(rate: 0.5, focalPx: focal, meteredNs: 33_000_000, meteredIso: 800, baseFrames: 4, limits: tight))
        // Room to rise to 800: the cut stops where ISO gets there.
        let a = try XCTUnwrap(BurstMotionMeter.advice(rate: 0.5, focalPx: focal, meteredNs: 33_000_000, meteredIso: 200, baseFrames: 4, limits: tight))
        XCTAssertLessThanOrEqual(a.iso, 800)
        XCTAssertEqual(Double(a.exposureNs) / 1e9 * Double(a.iso), 0.033 * 200, accuracy: 0.033 * 200 * 0.02)
    }

    func testNightMayGoDarkerAtTheIsoCeiling() throws {
        // Dark: 1/15 s at the highest ISO. Plain advice can't shorten it (the picture would darken); Night may, by 1 EV.
        let ns: Int64 = 66_000_000
        XCTAssertNil(BurstMotionMeter.advice(rate: 0.04, focalPx: focal, meteredNs: ns, meteredIso: 6400, baseFrames: 8, limits: limits))
        let a = try XCTUnwrap(BurstMotionMeter.advice(
            rate: 0.04, focalPx: focal, meteredNs: ns, meteredIso: 6400, baseFrames: 8, limits: limits,
            maxDarkerEv: BurstMotionMeter.nightMaxDarkerEv, maxFrames: BurstMotionMeter.nightMaxFrames))
        XCTAssertEqual(Double(a.exposureNs), Double(ns) / 2, accuracy: 1_000_000)
        XCTAssertEqual(a.iso, 6400, accuracy: 1)
        XCTAssertEqual(a.baseFrames, 16)
    }

    func testRejectKeepsEnoughAndOnlyTheSmeared() {
        XCTAssertFalse(BurstFrameFilter.shouldReject(blurPx: 10, referenceBlurPx: 1, kept: 2))
        XCTAssertFalse(BurstFrameFilter.shouldReject(blurPx: 2, referenceBlurPx: 0.2, kept: 5))
        XCTAssertFalse(BurstFrameFilter.shouldReject(blurPx: 10, referenceBlurPx: 8, kept: 5))
        XCTAssertTrue(BurstFrameFilter.shouldReject(blurPx: 10, referenceBlurPx: 1, kept: 3))
        XCTAssertFalse(BurstFrameFilter.shouldReject(blurPx: nil, referenceBlurPx: 1, kept: 5))
    }
}
