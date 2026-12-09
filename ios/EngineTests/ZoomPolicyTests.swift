import XCTest
@testable import RawBoyEngine

/** Multi-lens zoom policy rules (mirrors ZoomPolicyTest.kt). */
final class ZoomPolicyTests: XCTestCase {
    private let iphone16Pro: [ZoomPolicy.Lens] = [
        .init(id: "UW", factor: 0.5, fNumber: 2.2, maxPixels: 48_000_000, supportsHiResCrop: true),
        .init(id: "W", factor: 1.0, fNumber: 1.78, maxPixels: 48_000_000, supportsHiResCrop: true),
        .init(id: "T", factor: 5.0, fNumber: 2.8, maxPixels: 12_000_000, supportsHiResCrop: false),
    ]

    func testStaysOnWideFrom1xToTeleAndUsesHiResCrop() {
        let at1 = ZoomPolicy.decide(targetZoom: 1.0, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(at1.lensId, "W")
        XCTAssertEqual(at1.digitalZoom, 1.0, accuracy: 1e-4)
        XCTAssertFalse(at1.useHiRes)

        let at2 = ZoomPolicy.decide(targetZoom: 2.0, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(at2.lensId, "W")
        XCTAssertEqual(at2.digitalZoom, 2.0, accuracy: 1e-4)
        XCTAssertTrue(at2.useHiRes)

        let at4 = ZoomPolicy.decide(targetZoom: 4.0, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(at4.lensId, "W")
        XCTAssertEqual(at4.digitalZoom, 4.0, accuracy: 1e-4)
        XCTAssertTrue(at4.useHiRes)

        let at5 = ZoomPolicy.decide(targetZoom: 5.0, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(at5.lensId, "T")
        XCTAssertEqual(at5.digitalZoom, 1.0, accuracy: 1e-4)
        XCTAssertFalse(at5.useHiRes)
    }

    func testLowLightSticksToLowerApertureWideLensUnlessExplicitlyTapped() {
        let auto = ZoomPolicy.decide(targetZoom: 5.0, lenses: iphone16Pro, currentLensId: "W", lowLight: true)
        XCTAssertEqual(auto.lensId, "W")
        XCTAssertEqual(auto.digitalZoom, 5.0, accuracy: 1e-4)

        let explicit = ZoomPolicy.decide(targetZoom: 5.0, lenses: iphone16Pro, currentLensId: "W", lowLight: true, explicitLensId: "T")
        XCTAssertEqual(explicit.lensId, "T")
        XCTAssertEqual(explicit.digitalZoom, 1.0, accuracy: 1e-4)
    }

    func testUltraWideSwitchesToWideAt1xWithDownwardHysteresis() {
        let at07 = ZoomPolicy.decide(targetZoom: 0.7, lenses: iphone16Pro, currentLensId: "UW", lowLight: false)
        XCTAssertEqual(at07.lensId, "UW")
        XCTAssertEqual(at07.digitalZoom, 1.4, accuracy: 1e-4)

        let upTo1 = ZoomPolicy.decide(targetZoom: 1.0, lenses: iphone16Pro, currentLensId: "UW", lowLight: false)
        XCTAssertEqual(upTo1.lensId, "W")

        // Slightly below 1.0x while already on W stays on W (hysteresis)
        let slightDown = ZoomPolicy.decide(targetZoom: 0.96, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(slightDown.lensId, "W")

        let clearDown = ZoomPolicy.decide(targetZoom: 0.90, lenses: iphone16Pro, currentLensId: "W", lowLight: false)
        XCTAssertEqual(clearDown.lensId, "UW")
    }

    func testPresetsInclude2xSensorCropOnHighResWide() {
        let presets = ZoomPolicy.presets(for: iphone16Pro)
        XCTAssertEqual(presets.map(\.label), ["0.5", "1", "2", "5"])
        XCTAssertTrue(presets[2].isSensorCrop)
        XCTAssertEqual(presets[2].lensId, "W")
    }

    func testCropAndMeterZoomMath() {
        let c = ZoomPolicy.cropRect(digitalZoom: 2.0)
        XCTAssertEqual(c.left, 0.25, accuracy: 1e-5)
        XCTAssertEqual(c.top, 0.25, accuracy: 1e-5)
        XCTAssertEqual(c.right, 0.75, accuracy: 1e-5)
        XCTAssertEqual(c.bottom, 0.75, accuracy: 1e-5)

        let m = MeterArea.centre(0.5).zoomed(by: 2.0)
        XCTAssertEqual(m, .centre(0.25))

        let spot = MeterArea.spot(x: 0.0, y: 1.0, size: 0.16).zoomed(by: 2.0)
        if case let .spot(x, y, size) = spot {
            XCTAssertEqual(x, 0.25, accuracy: 1e-5)
            XCTAssertEqual(y, 0.75, accuracy: 1e-5)
            XCTAssertEqual(size, 0.08, accuracy: 1e-5)
        } else {
            XCTFail("expected spot")
        }
    }

    func testNominalPresetSnapsNearStopsTo5xAnd10x() {
        let lenses: [ZoomPolicy.Lens] = [
            .init(id: "UW", factor: 0.52, fNumber: 1.7, maxPixels: 48_000_000),
            .init(id: "W", factor: 1.0, fNumber: 1.68, maxPixels: 50_000_000, supportsHiResCrop: true),
            .init(id: "T", factor: 2.0, fNumber: 1.68, maxPixels: 12_500_000),
            .init(id: "T2", factor: 4.52, fNumber: 2.8, maxPixels: 48_000_000, supportsHiResCrop: true),
            .init(id: "T3", factor: 9.04, fNumber: 2.8, maxPixels: 12_000_000),
        ]
        let presets = ZoomPolicy.presets(for: lenses)
        XCTAssertEqual(presets.map(\.label), ["0.5", "1", "2", "5", "10"])
        XCTAssertEqual(presets.map(\.factor), [0.5, 1.0, 2.0, 5.0, 10.0])

        let tap5 = ZoomPolicy.decide(targetZoom: presets[3].factor, lenses: lenses, currentLensId: "W", lowLight: false, explicitLensId: presets[3].lensId)
        XCTAssertEqual(tap5.lensId, "T2")
        XCTAssertEqual(tap5.displayZoom, 5.0, accuracy: 1e-4)
        XCTAssertEqual(tap5.digitalZoom, 5.0 / 4.52, accuracy: 1e-4)
    }
}
