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
