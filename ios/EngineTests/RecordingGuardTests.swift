import XCTest

/** Camera's free space and battery rules for a recording (`Camera/capture/RecordingGuard.swift`). */
final class RecordingGuardTests: XCTestCase {
    private let mb: Int64 = 1024 * 1024
    private let plenty: Int64 = 50 * 1024 * 1024 * 1024

    func testStartRefusedBelowHalfAGigabyte() {
        XCTAssertEqual(RecordingGuard.refusal(freeBytes: 499 * mb, battery: 0.9, charging: false), .storage)
        XCTAssertNil(RecordingGuard.refusal(freeBytes: 500 * mb, battery: 0.9, charging: false))
    }

    func testStartRefusedAtFivePercentOnBattery() {
        XCTAssertEqual(RecordingGuard.refusal(freeBytes: plenty, battery: 0.05, charging: false), .battery)
        XCTAssertEqual(RecordingGuard.refusal(freeBytes: plenty, battery: 0.0, charging: false), .battery)
        XCTAssertNil(RecordingGuard.refusal(freeBytes: plenty, battery: 0.06, charging: false))
    }

    func testChargingIgnoresTheBattery() {
        XCTAssertNil(RecordingGuard.refusal(freeBytes: plenty, battery: 0.01, charging: true))
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.08, charging: true), .none)
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.01, charging: true), .none)
    }

    func testUnknownBatteryIsIgnored() {
        XCTAssertNil(RecordingGuard.refusal(freeBytes: plenty, battery: -1, charging: false))
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: -1, charging: false), .none)
    }

    func testStorageWarnsOnceBelowOneGigabyte() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: 2048 * mb, battery: 0.8, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: 1000 * mb, battery: 0.8, charging: false), .warn(.storage))
        XCTAssertEqual(g.evaluate(freeBytes: 900 * mb, battery: 0.8, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: 700 * mb, battery: 0.8, charging: false), .none)
    }

    func testBatteryWarnsOnceAtTenPercent() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.11, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.10, charging: false), .warn(.battery))
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.09, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.07, charging: false), .none)
    }

    func testStopSentOnceThenSilent() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: 400 * mb, battery: 0.8, charging: false), .stop(.storage))
        XCTAssertEqual(g.evaluate(freeBytes: 300 * mb, battery: 0.8, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: 2048 * mb, battery: 0.02, charging: false), .none)
    }

    func testStopForBatteryWinsOverAWarning() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.05, charging: false), .stop(.battery))
    }

    func testWarningDoesNotRepeatAroundTheThreshold() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: 1000 * mb, battery: 0.8, charging: false), .warn(.storage))
        // Wobbling just over and under the 1 GB line: still the same warning.
        XCTAssertEqual(g.evaluate(freeBytes: 1030 * mb, battery: 0.8, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: 1010 * mb, battery: 0.8, charging: false), .none)
        // Space freed well past the line arms it again.
        XCTAssertEqual(g.evaluate(freeBytes: 2048 * mb, battery: 0.8, charging: false), .none)
        XCTAssertEqual(g.evaluate(freeBytes: 900 * mb, battery: 0.8, charging: false), .warn(.storage))
    }

    func testBatteryWarningRearmsWhenPluggedIn() {
        var g = RecordingGuard()
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.09, charging: false), .warn(.battery))
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.09, charging: true), .none)
        XCTAssertEqual(g.evaluate(freeBytes: plenty, battery: 0.09, charging: false), .warn(.battery))
    }
}
