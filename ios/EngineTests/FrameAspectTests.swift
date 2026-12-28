import XCTest
@testable import RawBoyEngine

/// The same cases as `FrameAspectTest.kt`.
final class FrameAspectTests: XCTestCase {
    private func assertEdges(_ e: (left: Float, top: Float, right: Float, bottom: Float),
                             _ l: Float, _ t: Float, _ r: Float, _ b: Float, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(e.left, l, accuracy: 1e-5, file: file, line: line)
        XCTAssertEqual(e.top, t, accuracy: 1e-5, file: file, line: line)
        XCTAssertEqual(e.right, r, accuracy: 1e-5, file: file, line: line)
        XCTAssertEqual(e.bottom, b, accuracy: 1e-5, file: file, line: line)
    }

    func testFullKeepsTheFrameOrTheZoom() {
        assertEdges(FrameAspect.cropRect(.full, width: 4000, height: 3000), 0, 0, 1, 1)
        assertEdges(FrameAspect.cropRect(.full, width: 4000, height: 3000, digitalZoom: 2), 0.25, 0.25, 0.75, 0.75)
    }

    func testSquareCutsTheLongSide() {
        assertEdges(FrameAspect.cropRect(.square, width: 4000, height: 3000), 0.125, 0, 0.875, 1)
        assertEdges(FrameAspect.cropRect(.square, width: 3000, height: 4000), 0, 0.125, 1, 0.875)
    }

    func testWideRatiosCutTheShortSideAndKeepOrientation() {
        assertEdges(FrameAspect.cropRect(.sixteenNine, width: 4000, height: 3000), 0, 0.125, 1, 0.875)
        assertEdges(FrameAspect.cropRect(.sixteenNine, width: 3000, height: 4000), 0.125, 0, 0.875, 1)
    }

    func testFourFiveOnAPortraitFrame() {
        let e = FrameAspect.cropRect(.fourFive, width: 3000, height: 4000)
        assertEdges(e, 0, (1 - 0.9375) / 2, 1, 1 - (1 - 0.9375) / 2)
        XCTAssertEqual((e.right - e.left) * 3000 / ((e.bottom - e.top) * 4000), 0.8, accuracy: 1e-4)
    }

    func testCombinesWithDigitalZoom() {
        let e = FrameAspect.cropRect(.square, width: 4000, height: 3000, digitalZoom: 2)
        assertEdges(e, 0.3125, 0.25, 0.6875, 0.75)
    }

    func testShownFollowsTheFrame() {
        XCTAssertEqual(FrameAspect.shown(.sixteenNine, frameAspect: 4.0 / 3.0), 16.0 / 9.0, accuracy: 1e-6)
        XCTAssertEqual(FrameAspect.shown(.sixteenNine, frameAspect: 3.0 / 4.0), 9.0 / 16.0, accuracy: 1e-6)
        XCTAssertEqual(FrameAspect.shown(.full, frameAspect: 0.75), 0.75, accuracy: 1e-6)
    }

    /** The viewfinder's shade and grid show the very rectangle the photo is cut to, upright and turned. */
    func testShownRectIsTheCrop() {
        for shape in FrameAspect.allCases {
            for (w, h) in [(3000, 4000), (4000, 3000)] {
                let r = FrameAspect.shownRect(shape, width: Double(w), height: Double(h))
                let c = FrameAspect.cropRect(shape, width: w, height: h)
                XCTAssertEqual(r.x / Double(w), Double(c.left), accuracy: 1e-4, shape.rawValue)
                XCTAssertEqual(r.y / Double(h), Double(c.top), accuracy: 1e-4, shape.rawValue)
                XCTAssertEqual((r.x + r.width) / Double(w), Double(c.right), accuracy: 1e-4, shape.rawValue)
                XCTAssertEqual((r.y + r.height) / Double(h), Double(c.bottom), accuracy: 1e-4, shape.rawValue)
            }
        }
        XCTAssertEqual(Set(FrameAspect.panelOrder), Set(FrameAspect.allCases))
    }

    func testIdsMatchAndroid() {
        XCTAssertEqual(FrameAspect.allCases.map(\.rawValue), ["full", "1:1", "4:5", "3:2", "16:9", "2.39:1", "65:24"])
    }


    /** The editor of a series tells the shape from the crop alone, wherever it was moved. */
    func testShapeOfACrop() {
        for (w, h) in [(4032, 3024), (3024, 4032), (2016, 1512)] {
            for shape in FrameAspect.allCases {
                let c = FrameAspect.cropRect(shape, width: w, height: h)
                XCTAssertEqual(FrameAspect.of(keptWidth: c.right - c.left, keptHeight: c.bottom - c.top, width: w, height: h), shape)
            }
        }
        XCTAssertNil(FrameAspect.of(keptWidth: 0.5, keptHeight: 0.5, width: 4032, height: 3024))
        XCTAssertNil(FrameAspect.of(keptWidth: 1, keptHeight: 1, width: 0, height: 0))
    }
}
