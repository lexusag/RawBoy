import XCTest
@testable import RawBoyEngine

/** The DR tone curve (`Camera/capture/DrCurve.swift`). */
final class DrCurveTests: XCTestCase {
    func testNoDrLeavesParamsUntouched() {
        var p = DevelopParams()
        p.highlights = 7
        XCTAssertEqual(DrCurve.apply(p, drEv: 0), p)
        XCTAssertEqual(DrCurve.apply(p, drEv: -1), p)
        XCTAssertEqual(DrCurve.apply(p, drEv: .nan), p)
    }

    func testGrowsWithTheLevel() {
        let one = DrCurve.apply(DevelopParams(), drEv: 1)
        let two = DrCurve.apply(DevelopParams(), drEv: 2)
        XCTAssertEqual(one.highlights, -20)
        XCTAssertEqual(two.highlights, -40)
        XCTAssertEqual(one.shadows, -5)
        XCTAssertEqual(two.shadows, -10)
        XCTAssertEqual(one.contrast, 2)
        XCTAssertEqual(two.contrast, 4)
    }

    func testAddsToWhatIsThereAndClamps() {
        var p = DevelopParams()
        p.highlights = -95
        p.shadows = 30
        p.contrast = 99
        let r = DrCurve.apply(p, drEv: 2)
        XCTAssertEqual(r.highlights, -100)
        XCTAssertEqual(r.shadows, 20)
        XCTAssertEqual(r.contrast, 100)
    }

    func testPartialAppliedLevelScalesAndNothingAboveTwoCounts() {
        XCTAssertEqual(DrCurve.apply(DevelopParams(), drEv: 1.4).highlights, -28, accuracy: 1e-4)
        XCTAssertEqual(DrCurve.apply(DevelopParams(), drEv: 5).highlights, -40)
    }

    func testOnlyToneFieldsChange() {
        var p = DevelopParams()
        var r = DrCurve.apply(p, drEv: 2)
        r.highlights = p.highlights; r.shadows = p.shadows; r.contrast = p.contrast
        XCTAssertEqual(r, p)
        p.exposure = 1
        XCTAssertEqual(DrCurve.apply(p, drEv: 2).exposure, 1)
    }
}
