import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Round-trip unit tests for `LinearDngWriter` (T5.1): writes a 16-bit LinearRaw Rec.2020 DNG via Adobe DNG SDK,
 * re-decodes it with `RawImage.open`, and verifies < 0.5% channel error, D65 white point, `BaselineExposure`,
 * TIFF `Orientation`, and EXIF/GPS metadata preservation.
 */
final class LinearDngWriterTests: XCTestCase {
    func testWriteAndDecodeRoundTripWithinHalfPercent() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let width = 64
        let height = 48
        let q00: (Float, Float, Float) = (0.25, 0.25, 0.25)
        let q10: (Float, Float, Float) = (0.50, 0.20, 0.10)
        let q01: (Float, Float, Float) = (0.15, 0.45, 0.15)
        let q11: (Float, Float, Float) = (0.10, 0.20, 0.50)

        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let c = y < height / 2 ? (x < width / 2 ? q00 : q10) : (x < width / 2 ? q01 : q11)
                let i = (y * width + x) * 3
                pixels[i] = UInt16((c.0 * 65535).rounded())
                pixels[i + 1] = UInt16((c.1 * 65535).rounded())
                pixels[i + 2] = UInt16((c.2 * 65535).rounded())
            }
        }

        let dng = try LinearDngWriter.write(pixels: pixels, width: width, height: height, baselineExposure: 0)
        let img = try RawImage.open(data: dng)
        defer { img.close() }

        XCTAssertFalse(img.displayReferred, "Linear RGB DNG must decode as RAW, not display TIFF fallback")
        XCTAssertEqual(img.width, width)
        XCTAssertEqual(img.height, height)
        XCTAssertEqual(img.baselineExposure, 0, accuracy: 0.01)
        XCTAssertEqual(img.asShotWhite[0], 0.3127, accuracy: 0.005, "D65 white x")
        XCTAssertEqual(img.asShotWhite[1], 0.3290, accuracy: 0.005, "D65 white y")

        var tile = [UInt16](repeating: 0, count: width * height * 3)
        XCTAssertTrue(tile.withUnsafeMutableBufferPointer { img.copyTile(x: 0, y: 0, w: width, h: height, out: $0.baseAddress!) })

        func pixelAt(_ x: Int, _ y: Int) -> (Float, Float, Float) {
            let i = (y * width + x) * 3
            return (
                Float(Float16(bitPattern: tile[i])),
                Float(Float16(bitPattern: tile[i + 1])),
                Float(Float16(bitPattern: tile[i + 2]))
            )
        }

        let checks: [(Int, Int, (Float, Float, Float), String)] = [
            (width / 4, height / 4, q00, "neutral grey"),
            (3 * width / 4, height / 4, q10, "warm red"),
            (width / 4, 3 * height / 4, q01, "green"),
            (3 * width / 4, 3 * height / 4, q11, "blue"),
        ]
        for (x, y, expected, label) in checks {
            let got = pixelAt(x, y)
            XCTAssertEqual(got.0, expected.0, accuracy: 0.005, "\(label) R (< 0.5%)")
            XCTAssertEqual(got.1, expected.1, accuracy: 0.005, "\(label) G (< 0.5%)")
            XCTAssertEqual(got.2, expected.2, accuracy: 0.005, "\(label) B (< 0.5%)")
        }
    }

    func testBaselineExposureOrientationAndMetadataRoundTrip() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let width = 40
        let height = 24
        let v = UInt16((0.18 * 65535).rounded())
        let pixels = [UInt16](repeating: v, count: width * height * 3)

        var meta = LinearDngWriter.Metadata()
        meta.make = "Apple"
        meta.model = "iPhone 17 Pro Max"
        meta.lensModel = "Main 24mm f/1.8"
        meta.dateTimeOriginal = "2026:12:16 12:34:56"
        meta.exposureTime = 5.0
        meta.fNumber = 1.78
        meta.focalLength = 6.76
        meta.focalLength35mm = 24
        meta.iso = 55
        meta.setGps(latitude: 50.4501, longitude: 30.5234)

        // Orientation 6 = 90° CW => decoded width and height swap.
        let dng = try LinearDngWriter.write(
            pixels: pixels,
            width: width,
            height: height,
            baselineExposure: 1.5,
            orientation: 6,
            metadata: meta
        )
        let img = try RawImage.open(data: dng)
        defer { img.close() }

        XCTAssertEqual(img.width, height, "Orientation 6 swaps width and height")
        XCTAssertEqual(img.height, width, "Orientation 6 swaps width and height")
        XCTAssertEqual(img.baselineExposure, 1.5, accuracy: 0.015)

        var px = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(px.withUnsafeMutableBufferPointer { img.copyTile(x: img.width / 2, y: img.height / 2, w: 1, h: 1, out: $0.baseAddress!) })
        let expected = Float(0.18 * pow(2.0, 1.5))
        for c in 0..<3 {
            XCTAssertEqual(Float(Float16(bitPattern: px[c])), expected, accuracy: 0.005, "channel \(c) scaled by +1.5 EV")
        }

        XCTAssertEqual(img.metadata.make, "Apple")
        XCTAssertTrue(img.metadata.model.contains("iPhone 17 Pro Max"), "unexpected model: \(img.metadata.model)")
        XCTAssertEqual(img.metadata.dateTimeOriginal, "2026:12:16 12:34:56")
        XCTAssertEqual(img.metadata.exposureTime, 5.0, accuracy: 0.1)
        XCTAssertEqual(img.metadata.fNumber, 1.78, accuracy: 0.02)
        XCTAssertEqual(img.metadata.iso, 55, accuracy: 1)
        let gps = try XCTUnwrap(img.metadata.gps)
        XCTAssertEqual(gps.latitudeRef, "N")
        XCTAssertEqual(gps.longitudeRef, "E")
    }
}
