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

    /** Bottom sticks on the first beat, top on the second, a rest, both open again on the fourth; every round alike. */
    func testLayersBeat() {
        let beat = LayersBeat.beat, open = LayersBeat.openGap
        let first = LayersBeat.sheets(after: beat - 1e-6)
        XCTAssertEqual(first[2].offset, LayersBeat.stuckGap, accuracy: 0.01)
        XCTAssertEqual(first[0].offset, -open, accuracy: 0.05)
        let second = LayersBeat.sheets(after: 2 * beat - 1e-6)
        XCTAssertEqual(second[0].offset - second[1].offset, -LayersBeat.stuckGap, accuracy: 0.05)
        // The wind-up goes the other way first; the opening passes its place and comes back.
        XCTAssertGreaterThan(LayersBeat.sheets(after: beat - LayersBeat.flight - 0.01)[2].offset, open + 1)
        XCTAssertGreaterThan(LayersBeat.sheets(after: LayersBeat.openAt + 0.13)[2].offset, open + 0.5)
        for step in 0..<50 {
            let time = LayersBeat.cycle + Double(step) * 0.0317
            let now = LayersBeat.sheets(after: time), later = LayersBeat.sheets(after: time + LayersBeat.cycle)
            for index in 0..<3 {
                XCTAssertEqual(now[index].offset, later[index].offset, accuracy: 1e-6)
                XCTAssertEqual(now[index].height, later[index].height, accuracy: 1e-6)
            }
        }
    }

    /** After the second tick the pile rests, longer than between the ticks, before it opens. */
    func testLayersBeatPauses() {
        let beat = LayersBeat.beat
        XCTAssertEqual(LayersBeat.openAt - 2 * beat, 2 * beat, accuracy: 1e-9)
        for time in stride(from: 2.75 * beat, to: LayersBeat.openAt - 0.11, by: 0.05) {
            let sheets = LayersBeat.sheets(after: time)
            XCTAssertEqual(sheets[2].offset - sheets[0].offset, 2 * LayersBeat.stuckGap, accuracy: 0.25, "\(time)")
        }
    }

    /** No frame jumps: between two frames of 120 a second a sheet moves a little, never leaps. */
    func testLayersBeatIsContinuous() {
        var last = LayersBeat.sheets(after: 0)
        XCTAssertEqual(last, LayersBeat.symbol)
        for frame in 1...600 {
            let now = LayersBeat.sheets(after: Double(frame) / 120)
            for index in 0..<3 { XCTAssertLessThan(abs(now[index].offset - last[index].offset), 1.6, "frame \(frame)") }
            last = now
        }
    }

    /** A pile half made is finished, then the sheets spring back to the symbol, with no jump on the way. */
    func testLayersBeatEnds() {
        let end = LayersBeat.cycle + 1.1 * LayersBeat.beat, rest = LayersBeat.restAt(end)
        XCTAssertEqual(rest, LayersBeat.cycle + 2 * LayersBeat.beat + 0.15, accuracy: 1e-9)
        XCTAssertEqual(LayersBeat.restAt(3.5 * LayersBeat.beat), 3.5 * LayersBeat.beat)
        // A wind-up only just begun, as a two second merge's end finds it, springs back.
        XCTAssertEqual(LayersBeat.restAt(LayersBeat.cycle + 0.2), LayersBeat.cycle + 0.2)
        XCTAssertEqual(LayersBeat.sheets(after: end + 0.05, endedAfter: end), LayersBeat.sheets(after: end + 0.05))
        XCTAssertEqual(LayersBeat.sheets(after: rest + LayersBeat.settle, endedAfter: end), LayersBeat.symbol)
        var last = LayersBeat.sheets(after: end)
        for frame in 1...180 {
            let now = LayersBeat.sheets(after: end + Double(frame) / 120, endedAfter: end)
            for index in 0..<3 { XCTAssertLessThan(abs(now[index].offset - last[index].offset), 1.6, "frame \(frame)") }
            last = now
        }
    }
}
