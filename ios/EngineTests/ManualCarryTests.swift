import XCTest

/** ISO, shutter, WB and AE LOCK carried to another lens or mode, and the manual panel's tap on a name. */
final class ManualCarryTests: XCTestCase {
    private let wide: ClosedRange<Float> = 32...12_800
    private let wideNs: ClosedRange<Int64> = 20_000...1_000_000_000
    private let tele: ClosedRange<Float> = 50...3200
    private let teleNs: ClosedRange<Int64> = 100_000...500_000_000

    private func hand(iso: Int, ns: Int64) throws -> ManualExposure {
        try XCTUnwrap(ManualExposure(shown: .init(exposureNs: ns, iso: iso), meteredGain: 4, autoEv: 0.5, exposureEv: 0,
                                     isoRange: wide, exposureRangeNs: wideNs))
    }

    func testValuesInRangeCarryAsTheyAre() throws {
        let m = try hand(iso: 400, ns: 8_000_000)
        let moved = try XCTUnwrap(m.moved(isoRange: tele, exposureRangeNs: teleNs))
        XCTAssertEqual(moved.iso, 400)
        XCTAssertEqual(moved.exposureNs, 8_000_000)
        XCTAssertFalse(moved.isClamped)
        XCTAssertEqual(moved.developEv, m.developEv, "the develop holds the same exposure on every lens")
    }

    func testOutOfRangeClampsAndComesBack() throws {
        let m = try hand(iso: 6400, ns: 1_000_000_000)
        let moved = try XCTUnwrap(m.moved(isoRange: tele, exposureRangeNs: teleNs))
        XCTAssertEqual(moved.iso, 3200)
        XCTAssertEqual(moved.exposureNs, 500_000_000)
        XCTAssertTrue(moved.isClamped)
        XCTAssertEqual(moved.wantedIso, 6400)
        let back = try XCTUnwrap(moved.moved(isoRange: wide, exposureRangeNs: wideNs))
        XCTAssertEqual(back.iso, 6400)
        XCTAssertEqual(back.exposureNs, 1_000_000_000)
        XCTAssertFalse(back.isClamped)
    }

    func testAChangeOnTheNarrowLensIsTheNewWantedValue() throws {
        var moved = try XCTUnwrap(try hand(iso: 6400, ns: 1_000_000_000).moved(isoRange: tele, exposureRangeNs: teleNs))
        moved.setIso(800)
        let back = try XCTUnwrap(moved.moved(isoRange: wide, exposureRangeNs: wideNs))
        XCTAssertEqual(back.iso, 800)
        XCTAssertEqual(back.exposureNs, 1_000_000_000, "the shutter wasn't touched: still the wanted one")
    }

    func testNoRangesNoMove() throws {
        XCTAssertNil(try hand(iso: 400, ns: 8_000_000).moved(isoRange: 0...0, exposureRangeNs: 0...0))
    }

    func testWhiteOutOfTheCamerasGains() {
        XCTAssertFalse(ManualWhite.isOutOfRange(red: 2, green: 1, blue: 3, maxGain: 4))
        XCTAssertTrue(ManualWhite.isOutOfRange(red: 1, green: 1.2, blue: 5, maxGain: 4))
        XCTAssertTrue(ManualWhite.isOutOfRange(red: 0.5, green: 1, blue: 3, maxGain: 4), "scaled so the smallest is 1")
        XCTAssertFalse(ManualWhite.isOutOfRange(red: 0, green: 1, blue: 1, maxGain: 4))
    }

    func testAeLockComesBackOnTheNewLensOnceSettled() {
        var lock = AeLock()
        lock.longPress(buttonLocked: false, ready: true)
        lock.cameraRestarts()
        XCTAssertFalse(lock.isOn, "off the old camera")
        lock.cameraRestarts()
        lock.cameraStarted(0, now: 10)
        XCTAssertTrue(lock.isWaiting)
        lock.frame(adjusting: false, now: 11)
        XCTAssertTrue(lock.isOn)
    }

    func testRestartWithoutALockStaysUnlocked() {
        var lock = AeLock()
        lock.cameraRestarts()
        lock.cameraStarted(0, now: 10)
        XCTAssertFalse(lock.isWaiting)
        XCTAssertFalse(lock.isOn)
    }

    func testAReleaseDuringTheRestartForgetsTheLock() {
        var lock = AeLock()
        lock.longPress(buttonLocked: false, ready: true)
        lock.cameraRestarts()
        lock.release()
        lock.cameraStarted(0, now: 10)
        XCTAssertFalse(lock.isWaiting)
    }

    func testATapOnTheSelectedNameGoesToAuto() {
        for control in ManualControl.allCases {
            XCTAssertTrue(ManualControl.tapReturnsToAuto(control, selected: control, video: false))
            for other in ManualControl.allCases where other != control {
                XCTAssertFalse(ManualControl.tapReturnsToAuto(other, selected: control, video: false))
            }
        }
    }

    func testInVideoEvIsTheSelectedOneWhereIsoWasPicked() {
        XCTAssertEqual(ManualControl.offered(video: true), [.wb, .ev])
        XCTAssertEqual(ManualControl.current(.iso, video: true), .ev)
        XCTAssertTrue(ManualControl.tapReturnsToAuto(.ev, selected: .iso, video: true))
        XCTAssertFalse(ManualControl.tapReturnsToAuto(.wb, selected: .iso, video: true))
    }
}
