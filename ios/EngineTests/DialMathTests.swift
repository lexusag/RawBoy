import XCTest

/** The manual dial's and the swipe ruler's geometry (DialMath). */
final class DialMathTests: XCTestCase {
    func testClamp() {
        XCTAssertEqual(DialMath.clamp(-20, to: -9...9), -9)
        XCTAssertEqual(DialMath.clamp(20, to: -9...9), 9)
        XCTAssertEqual(DialMath.clamp(1.4, to: -9...9), 1.4)
    }

    func testTickUnderThePointerStandsAtZeroAndHigherValuesLieBeyondIt() {
        XCTAssertEqual(DialMath.offset(of: 6, position: 6, spacing: 22), 0)
        XCTAssertEqual(DialMath.offset(of: 7, position: 6, spacing: 22), 22)
        XCTAssertEqual(DialMath.offset(of: 6, position: 6.5, spacing: 22), -11)
    }

    func testTicksFollowTheFinger() {
        // A step's spacing of travel towards lower values moves the ticks that far and the next value under the pointer.
        let to = DialMath.position(from: 6, travel: 22, spacing: 22, range: 0...30)
        XCTAssertEqual(to, 7)
        XCTAssertEqual(DialMath.offset(of: 6, position: to, spacing: 22), -22)
        XCTAssertEqual(DialMath.position(from: 6, travel: -33, spacing: 22, range: 0...30), 4.5)
    }

    func testDragStopsAtTheEndsOfTheScale() {
        XCTAssertEqual(DialMath.position(from: 1, travel: -500, spacing: 22, range: 0...30), 0)
        XCTAssertEqual(DialMath.position(from: 29, travel: 500, spacing: 22, range: 0...30), 30)
    }

    func testSnapsToTheNearestStep() {
        XCTAssertEqual(DialMath.snap(4.4, range: 0...30), 4)
        XCTAssertEqual(DialMath.snap(4.6, range: 0...30), 5)
        XCTAssertEqual(DialMath.snap(-2.6, range: -9...9), -3)
        XCTAssertEqual(DialMath.snap(31, range: 0...30), 30)
    }

    func testOnlyTheTicksWithinReachAreDrawn() {
        XCTAssertEqual(DialMath.visible(position: 10, spacing: 20, reach: 100, range: 0...30), 5...15)
        XCTAssertEqual(DialMath.visible(position: 1.5, spacing: 20, reach: 100, range: 0...30), 0...6)
        XCTAssertNil(DialMath.visible(position: 100, spacing: 20, reach: 100, range: 0...30))
    }

    func testPresetsAreThoseTheCameraReaches() {
        let iso = ManualExposure.isoStops
        let range = ManualExposure.indices(of: iso.map(Float.init), in: 25...1000)
        let steps = DialMath.presets(DialMath.isoPresets, range: range) { iso.firstIndex(of: $0) }
        XCTAssertEqual(steps.map { iso[$0] }, [100, 200, 400, 800])
    }

    func testEveryPresetIsAValueOfItsScale() {
        for value in DialMath.isoPresets { XCTAssertTrue(ManualExposure.isoStops.contains(value), "ISO \(value)") }
        for divisor in DialMath.shutterPresets {
            let ns = Int64((1e9 / Double(divisor)).rounded())
            XCTAssertTrue(ManualExposure.shutterStopsNs.contains(ns), "1/\(divisor)")
        }
        for kelvin in DialMath.kelvinPresets { XCTAssertEqual(ManualWhite.snap(Double(kelvin)), Double(kelvin)) }
    }

    func testManualControlIncludesDrOnlyInPhotoMode() {
        XCTAssertTrue(ManualControl.available(videoMode: false).contains(.dr))
        XCTAssertFalse(ManualControl.available(videoMode: true).contains(.dr))
        XCTAssertEqual(ManualControl.available(videoMode: false).last, .frame)
        XCTAssertEqual(ManualControl.available(videoMode: true).last, .frame)
        XCTAssertTrue(ManualControl.tapReturnsToAuto(.dr, selected: .dr))
        XCTAssertFalse(ManualControl.tapReturnsToAuto(.dr, selected: .ev))
    }

    func testHighlightProtectionLabels() {
        Strings.choose(.english)
        defer { Strings.choose(.system) }
        XCTAssertEqual(HighlightProtection.off.shortLabel, "Off")
        XCTAssertEqual(HighlightProtection.ev1.shortLabel, "+1")
        XCTAssertEqual(HighlightProtection.ev2.shortLabel, "+2")
        XCTAssertEqual(HighlightProtection.off.spokenLabel, "Off")
        XCTAssertEqual(HighlightProtection.ev1.spokenLabel, "+1 EV")
        XCTAssertEqual(HighlightProtection.ev2.spokenLabel, "+2 EV")
        XCTAssertEqual(HighlightProtection.auto.shortLabel, "Auto")
        XCTAssertEqual(HighlightProtection.auto.spokenLabel(resolvedEv: 0), "Auto, now Off")
        XCTAssertEqual(HighlightProtection.auto.spokenLabel(resolvedEv: 1), "Auto, now +1 EV")
        XCTAssertEqual(HighlightProtection.auto.spokenLabel(resolvedEv: 2), "Auto, now +2 EV")
        XCTAssertEqual(HighlightProtection.panelOrder, [.off, .auto, .ev1, .ev2])
        XCTAssertEqual(Set(HighlightProtection.panelOrder), Set(HighlightProtection.allCases))
        XCTAssertEqual(HighlightProtection(rawValue: 3), .auto)
        XCTAssertTrue(HighlightProtection.ev1.isHeld)
        XCTAssertFalse(HighlightProtection.auto.isHeld)
    }
}
