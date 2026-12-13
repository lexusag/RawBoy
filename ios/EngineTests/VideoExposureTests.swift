import XCTest

final class VideoExposureTests: XCTestCase {
    func testAngleAndTimeAgree() {
        XCTAssertEqual(ShutterAngle.ns(180, fps: 25), 20_000_000)
        XCTAssertEqual(ShutterAngle.angle(ns: 20_000_000, fps: 25), 180, accuracy: 0.01)
    }

    func testStopsHoldTheFlickerFreeAngles() {
        let fifty = ShutterAngle.stops(fps: 24, mainsHz: 50)
        XCTAssertTrue(fifty.contains { abs($0 - 172.8) < 0.01 })
        XCTAssertTrue(fifty.contains(360))
        XCTAssertEqual(fifty, fifty.sorted())
        XCTAssertTrue(ShutterAngle.stops(fps: 30, mainsHz: 60).contains { abs($0 - 180) < 0.01 })
        XCTAssertEqual(ShutterAngle.label(172.8), "172.8°")
        XCTAssertEqual(ShutterAngle.label(180), "180°")
    }

    func testAutoIsoMovesAgainstTheOffsetWithinTheRange() {
        XCTAssertNil(AutoIso.next(iso: 400, offset: 0.1, range: 50...6400))
        XCTAssertLessThan(AutoIso.next(iso: 400, offset: 1, range: 50...6400)!, 400)
        XCTAssertGreaterThan(AutoIso.next(iso: 400, offset: -1, range: 50...6400)!, 400)
        XCTAssertNil(AutoIso.next(iso: 6400, offset: -1, range: 50...6400))
    }
}
