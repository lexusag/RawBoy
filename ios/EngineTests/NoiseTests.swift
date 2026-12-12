import XCTest
@testable import RawBoyEngine

/** The measured auto denoise (AutoTone.measuredNoiseSettings, native estimateNoise); same cases as AutoToneTest.kt. */
final class NoiseTests: XCTestCase {
    func testMeasuredNoiseSetsBothDenoisesAndEasesSharpening() {
        let g9 = AutoTone.measuredNoiseSettings(NoiseLevel(luma: 0.0107, chroma: 0.0141), exposure: 2)
        XCTAssertEqual([g9.0, g9.1, g9.2], [17, 93, 8])
        let pixel = AutoTone.measuredNoiseSettings(NoiseLevel(luma: 0.0023, chroma: 0.0019), exposure: 0)
        XCTAssertEqual([pixel.0, pixel.1, pixel.2], [0, 6, 15])
        XCTAssertEqual(AutoTone.measuredNoiseSettings(NoiseLevel(luma: 0.05, chroma: 0.05), exposure: 0).1, 100)
    }

    /** The same C++ as the web build: IMG_4914.CR2 (Canon G9, ISO 400) measured 0.0107 / 0.0141 there. */
    func testMeasuresTheNoisyCanon() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".raw/IMG_4914.CR2")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: file.path), "no \(file.path)")
        let image = try RawImage.open(url: file)
        defer { image.close() }
        let noise = image.measureNoise()
        XCTAssertEqual(noise.luma, 0.0107, accuracy: 0.0003)
        XCTAssertEqual(noise.chroma, 0.0141, accuracy: 0.0003)
    }

    func testAutoDenoiseFollowsExposureAndPositiveShadows() {
        let noise = NoiseLevel(luma: 0.008, chroma: 0.010)
        let atZero = AutoTone.measuredNoiseSettings(noise, exposure: 0, shadows: 0)
        let atShadows100 = AutoTone.measuredNoiseSettings(noise, exposure: 0, shadows: 100)
        let atPlus1Ev = AutoTone.measuredNoiseSettings(noise, exposure: 1, shadows: 0)
        XCTAssertEqual([atShadows100.0, atShadows100.1, atShadows100.2], [atPlus1Ev.0, atPlus1Ev.1, atPlus1Ev.2])
        let atNegShadows = AutoTone.measuredNoiseSettings(noise, exposure: 0, shadows: -80)
        XCTAssertEqual([atNegShadows.0, atNegShadows.1, atNegShadows.2], [atZero.0, atZero.1, atZero.2])
        XCTAssertGreaterThan(atShadows100.1, atZero.1)
        let iso2Ev = AutoTone.autoDenoise(.none, iso: 400, exposure: 2, shadows: 0)
        XCTAssertEqual(iso2Ev.0, 10)
        XCTAssertEqual(iso2Ev.1, 20)
        let display = AutoTone.autoDenoise(noise, iso: 3200, exposure: 2, shadows: 100, displaySource: true)
        XCTAssertEqual(display.0, 0)
        XCTAssertNil(display.1)
        // Pro's toggle also keeps sharpening: the measured path's, else the shifted ISO table's.
        let measured = AutoTone.measuredNoiseSettings(noise, exposure: 0.5, shadows: 30)
        let viaAuto = AutoTone.autoNoiseSettings(noise, iso: 800, exposure: 0.5, shadows: 30)
        XCTAssertEqual([measured.0, measured.1, measured.2], [viaAuto.0, viaAuto.1!, viaAuto.2])
        let table = AutoTone.noiseSettings(1600)
        let iso = AutoTone.autoNoiseSettings(.none, iso: 400, exposure: 2)
        XCTAssertEqual(iso.0, table.0)
        XCTAssertEqual(iso.1, table.1)
        XCTAssertEqual(iso.2, table.2)
    }
}
