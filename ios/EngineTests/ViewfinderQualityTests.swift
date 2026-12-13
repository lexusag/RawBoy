import XCTest
@testable import RawBoyEngine

/** The viewfinder's GPU governor (`metal/ViewfinderQuality.swift`), fed frames at 30 fps with set GPU times. */
final class ViewfinderQualityTests: XCTestCase {
    /** Feeds [seconds] of frames at 30 fps taking [gpuMs] each, from [from]; returns the end time. */
    @discardableResult
    private func run(_ q: inout ViewfinderQuality, gpuMs: Double, seconds: Double, from: Double) -> Double {
        var t = from
        for _ in 0..<Int(seconds * 30) {
            t += 1.0 / 30
            _ = q.frame(gpuMs: gpuMs, now: t)
        }
        return t
    }

    func testAFastPhoneStaysAtFull() {
        var q = ViewfinderQuality()
        run(&q, gpuMs: 8, seconds: 60, from: 0)
        XCTAssertEqual(q.level, .full)
        XCTAssertEqual(q.meanGpuMs, 8, accuracy: 0.01)
    }

    func testASlowPhoneStepsDownOneLevelAtATime() {
        var q = ViewfinderQuality()
        run(&q, gpuMs: 40, seconds: 2.1, from: 0)
        XCTAssertEqual(q.level, .noColorDenoise)
        XCTAssertTrue(q.level.dropsColorDenoise)
        XCTAssertEqual(q.level.renderScale, 1)
        // Still too slow: the drawable shrinks, never below half.
        run(&q, gpuMs: 40, seconds: 30, from: 2.1)
        XCTAssertEqual(q.level, .scale50)
        XCTAssertEqual(q.level.renderScale, 0.5)
    }

    func testItStepsBackUpOnlyWhenTheDearerLevelFits() {
        var q = ViewfinderQuality()
        var t = run(&q, gpuMs: 40, seconds: 2.1, from: 0)
        XCTAssertEqual(q.level, .noColorDenoise)
        // 12 ms x 2 (colour denoise back) = 24 ms: over 55% of the budget, stays.
        t = run(&q, gpuMs: 12, seconds: 30, from: t)
        XCTAssertEqual(q.level, .noColorDenoise)
        // 8 ms x 2 = 16 ms: fits, back to full after the dwell.
        run(&q, gpuMs: 8, seconds: 15, from: t)
        XCTAssertEqual(q.level, .full)
    }

    func testAStepUpUndoneSoonPinsTheFloor() {
        var q = ViewfinderQuality()
        var t = run(&q, gpuMs: 40, seconds: 2.1, from: 0)
        t = run(&q, gpuMs: 8, seconds: 12, from: t)
        XCTAssertEqual(q.level, .full)
        // The full develop turns out too slow again: one step down (which brings it to 14 ms), and it stays down.
        for _ in 0..<300 where q.level == .full {
            t += 1.0 / 30
            _ = q.frame(gpuMs: 30, now: t)
        }
        t = run(&q, gpuMs: 14, seconds: 4, from: t)
        XCTAssertEqual(q.level, .noColorDenoise)
        XCTAssertEqual(q.floor, .noColorDenoise)
        run(&q, gpuMs: 5, seconds: 60, from: t)
        XCTAssertEqual(q.level, .noColorDenoise)
    }

    func testOnlyTheScalablePartCountsWhenSteppingUp() {
        var q = ViewfinderQuality()
        var t = run(&q, gpuMs: 40, seconds: 30, from: 0)
        XCTAssertEqual(q.level, .scale50)
        // An iPhone 11 Pro at half size: 12 ms, of which the develop (the scalable part) 4 ms. All scalable, 12 x 2.25 =
        // 27 ms didn't fit; 8 + 4 x 2.25 = 17 ms does.
        for _ in 0..<(8 * 30) {
            t += 1.0 / 30
            _ = q.frame(gpuMs: 12, scalableMs: 4, now: t)
        }
        XCTAssertEqual(q.level, .scale75)
        XCTAssertEqual(q.meanScalableMs, 4, accuracy: 0.01)
    }

    func testSkippedFramesDontStepDown() {
        var q = ViewfinderQuality()
        var t = 0.0
        // A shot develops for 3 s: the viewfinder's frames wait for it and are skipped.
        for _ in 0..<(3 * 30) {
            t += 1.0 / 30
            _ = q.frame(gpuMs: 60, now: t)
            q.skip()
        }
        XCTAssertEqual(q.level, .full)
        run(&q, gpuMs: 15, seconds: 10, from: t)
        XCTAssertEqual(q.level, .full)
    }

    func testBadTimesAreIgnored() {
        var q = ViewfinderQuality()
        XCTAssertFalse(q.frame(gpuMs: .nan, now: 0))
        XCTAssertFalse(q.frame(gpuMs: -1, now: 3))
        XCTAssertEqual(q.level, .full)
    }

    func testAFloorIsWhereItStartsAndStays() {
        var q = ViewfinderQuality(floor: .scale75)
        XCTAssertEqual(q.level, .scale75)
        XCTAssertTrue(q.level.dropsColorDenoise)
        for i in 0..<1200 { _ = q.frame(gpuMs: 1, now: Double(i) / 30) }
        XCTAssertEqual(q.level, .scale75)
    }
}
