import CoreMedia
import XCTest

/** Camera's frame history: the live develop looks up the ISO and time of the very frame it analyses. */
final class FrameHistoryTests: XCTestCase {
    func testFindsTheFramesOwnValue() {
        var h = FrameHistory<Int>(capacity: 3)
        for i in 1...5 { h.append(CMTime(value: CMTimeValue(i), timescale: 30), i) }
        // An ISO change after frame 4: the analysis of frame 4's copy must still get frame 4's values.
        XCTAssertEqual(h.value(at: CMTime(value: 4, timescale: 30)), 4)
        XCTAssertEqual(h.value(at: CMTime(value: 400, timescale: 3000)), 4)  // same instant, another timescale
        XCTAssertNil(h.value(at: CMTime(value: 1, timescale: 30)))  // left the history
        XCTAssertNil(h.value(at: .invalid))
    }

    func testIgnoresInvalidTimesAndClears() {
        var h = FrameHistory<Int>(capacity: 3)
        h.append(CMTime(value: 5, timescale: 30), 5)
        h.append(.invalid, 9)
        XCTAssertEqual(h.value(at: CMTime(value: 5, timescale: 30)), 5)
        h.removeAll()
        XCTAssertNil(h.value(at: CMTime(value: 5, timescale: 30)))
    }
}
