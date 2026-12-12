import RawBoyEngine
import XCTest

/** The WB scale's kelvin (`Camera/capture/ManualWhite.swift`): what is set must be what the readout then shows. */
final class ManualWhiteTests: XCTestCase {
    func testChromaticityStaysWithinWhatTheCameraTakes() {
        XCTAssertNil(ManualWhite.chromaticity([.nan, 0.3]))
        XCTAssertNil(ManualWhite.chromaticity([0.3, .infinity]))
        XCTAssertNil(ManualWhite.chromaticity([0.3]))
        let c = ManualWhite.chromaticity([-0.1, 1.4])
        XCTAssertEqual(c?.x, 0)
        XCTAssertEqual(c?.y, 1)
    }

    func testTheReadoutShowsTheSetKelvin() {
        for kelvin in [2000.0, 2500, 3200, 4000, 5200, 6500, 8000, 10_000] {
            for tint in [-40.0, 0, 25] {
                let white = ManualWhite(kelvin: kelvin, tint: tint)
                let back = WhiteBalance.tempTintFromXY(white.xy[0], white.xy[1])
                XCTAssertEqual(back[0], kelvin, accuracy: kelvin * 0.005, "\(kelvin) K, tint \(tint)")
                XCTAssertEqual(back[1], tint, accuracy: 1, "\(kelvin) K, tint \(tint)")
            }
        }
    }

    func testKelvinSnapsToTheScale() {
        XCTAssertEqual(ManualWhite(kelvin: 5249, tint: 0).kelvin, 5200)
        XCTAssertEqual(ManualWhite(kelvin: 100, tint: 0).kelvin, ManualWhite.minKelvin)
        XCTAssertEqual(ManualWhite(kelvin: 50_000, tint: 0).kelvin, ManualWhite.maxKelvin)
        XCTAssertEqual(ManualWhite.snap(.nan), 5000)
    }

    func testGainsAreAlwaysLockable() {
        // Below 1 (a white the sensor would need less than unity for): scaled up, ratios kept.
        let low = ManualWhite.lockable(red: 0.8, green: 1, blue: 2, maxGain: 4)
        XCTAssertEqual(low.red, 1)
        XCTAssertEqual(low.green, 1.25)
        XCTAssertEqual(low.blue, 2.5)
        // Above the device's ceiling: capped.
        let high = ManualWhite.lockable(red: 6, green: 1, blue: 1, maxGain: 4)
        XCTAssertEqual(high.red, 4)
        let broken = ManualWhite.lockable(red: .nan, green: 0, blue: -1, maxGain: 4)
        for g in [broken.red, broken.green, broken.blue] { XCTAssertTrue(g >= 1 && g <= 4) }
    }
}
