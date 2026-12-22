import XCTest

final class StackProgressTests: XCTestCase {
    func testInitialProgressAndFraction() {
        let p = StackProgress.start(total: 8)
        XCTAssertEqual(p.captured, 0)
        XCTAssertEqual(p.total, 8)
        XCTAssertEqual(p.phase, .capturing)
        XCTAssertTrue(p.canStopEarly)
        XCTAssertEqual(p.fraction, 0, accuracy: 1e-6)
        XCTAssertEqual(p.counterText, "0/8")
    }

    func testAdvanceAndElapsedCounterFormatting() {
        var p = StackProgress.start(total: 8)
        p.advance(captured: 3, elapsedSeconds: 0.6)
        XCTAssertEqual(p.fraction, 3.0 / 8.0, accuracy: 1e-6)
        XCTAssertEqual(p.counterText, "3/8")

        p.advance(captured: 5, elapsedSeconds: 2.4)
        XCTAssertEqual(p.fraction, 5.0 / 8.0, accuracy: 1e-6)
        XCTAssertEqual(p.counterText, "5/8 · 2s")
    }

    func testBurstCountsItsSecondsDown() {
        var p = StackProgress.start(total: 8, plannedSeconds: 0.8)
        XCTAssertEqual(p.remainingSeconds ?? 0, 0.8, accuracy: 1e-6)
        p.advance(captured: 6, elapsedSeconds: 1.4)
        XCTAssertEqual(p.remainingSeconds ?? 0, 0.2, accuracy: 1e-6)
        // The badge has the time, so the counter is the frames alone.
        XCTAssertEqual(p.counterText, "6/8")
        p.advance(captured: 8, elapsedSeconds: 1.6)
        XCTAssertEqual(p.remainingSeconds ?? 0, 0.1, accuracy: 1e-6)
        XCTAssertNil(StackProgress.start(total: 90).remainingSeconds)
    }

    /** The same numbers as Android's `CaptureDurationTest`. */
    func testCaptureDurationFormat() {
        let cases: [(Double, String)] = [
            (0.001, "0.01"), (1.0 / 30, "0.03"), (4.0 / 60, "0.07"), (0.094, "0.09"), (0.095, "0.1"), (4.0 / 30, "0.1"),
            (4.0 / 15, "0.3"), (8.0 / 15, "0.5"), (0.94, "0.9"), (0.96, "1"), (4.0 / 3, "1.3"), (2, "2"), (9.94, "9.9"),
            (9.96, "10"), (12, "12"), (0, "0.01"), (.nan, "0.01"),
        ]
        for (seconds, text) in cases { XCTAssertEqual(CaptureDuration.formatSeconds(seconds), text, "\(seconds)") }
    }

    func testEarlyStopAndMergingTransitions() {
        var p = StackProgress.start(total: 8)
        p.advance(captured: 4, elapsedSeconds: 1.2)
        p.requestStop()
        XCTAssertEqual(p.phase, .stopping)
        XCTAssertFalse(p.canStopEarly)
        XCTAssertEqual(p.fraction, 0.5, accuracy: 1e-6)

        p.beginMerging(elapsedSeconds: 1.8)
        XCTAssertEqual(p.phase, .merging)
        XCTAssertFalse(p.canStopEarly)
        XCTAssertEqual(p.fraction, 1.0, accuracy: 1e-6)

        // Requesting stop during merging is a no-op.
        p.requestStop()
        XCTAssertEqual(p.phase, .merging)
    }

    func testClampsOutOfRangeValues() {
        var p = StackProgress(captured: -3, total: 0, elapsedSeconds: -5)
        XCTAssertEqual(p.total, 1)
        XCTAssertEqual(p.captured, 0)
        XCTAssertEqual(p.elapsedSeconds, 0)

        p.advance(captured: 99, total: 4, elapsedSeconds: .nan)
        XCTAssertEqual(p.total, 4)
        XCTAssertEqual(p.captured, 4)
        XCTAssertEqual(p.elapsedSeconds, 0)
        XCTAssertEqual(p.fraction, 1.0, accuracy: 1e-6)
    }

    func testTapStopNeedsAFrameAndAMoment() {
        var p = StackProgress.start(total: 8)
        XCTAssertFalse(p.canStopByTap(sinceStart: 5))
        p.advance(captured: 1, elapsedSeconds: 0.2)
        XCTAssertFalse(p.canStopByTap(sinceStart: 0.3))
        XCTAssertTrue(p.canStopByTap(sinceStart: 1.0))
        p.requestStop()
        XCTAssertFalse(p.canStopByTap(sinceStart: 5))
    }
}
