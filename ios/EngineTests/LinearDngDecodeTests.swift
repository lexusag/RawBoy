import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Minimal self-contained 16-bit Linear RGB DNG generator (`PhotometricInterpretation = 34892` LinearRaw, 3 samples/px,
 * uncompressed) used by `LinearDngDecodeTests` (T0.3) and `DngRewriteTests` (T1.1) so unit tests run without external
 * `.raw/` fixtures.
 */
enum SyntheticLinearDng {
    /**
     * Builds a valid DNG 1.4 16-bit Linear RGB file whose camera space is linear Rec.2020 (D65):
     * `ColorMatrix1 = kXyzToRec2020` with `CalibrationIlluminant1 = 21` (D65) and `AsShotNeutral = (1, 1, 1)`.
     * [pixels]: interleaved `width * height * 3` `UInt16` samples in `[0...65535]`.
     */
    static func build(
        width: Int,
        height: Int,
        pixels: [UInt16],
        baselineExposure: Float = 0,
        orientation: UInt16 = 1
    ) -> Data {
        precondition(pixels.count == width * height * 3)

        struct Entry {
            let tag: UInt16
            let type: UInt16
            let count: UInt32
            let payload: Data
        }

        func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
        func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func leS32(_ v: Int32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func ascii(_ s: String) -> Data { Data((s + "\0").utf8) }
        func shorts(_ vals: [UInt16]) -> Data { vals.reduce(into: Data()) { $0.append(le16($1)) } }
        func longs(_ vals: [UInt32]) -> Data { vals.reduce(into: Data()) { $0.append(le32($1)) } }
        func rationals(_ pairs: [(UInt32, UInt32)]) -> Data {
            var d = Data()
            for (n, den) in pairs { d.append(le32(n)); d.append(le32(den)) }
            return d
        }
        func srationals(_ pairs: [(Int32, Int32)]) -> Data {
            var d = Data()
            for (n, den) in pairs { d.append(leS32(n)); d.append(leS32(den)) }
            return d
        }

        let w = UInt32(width)
        let h = UInt32(height)
        let pixelByteCount = UInt32(pixels.count * 2)

        let make = ascii("RawBoy")
        let model = ascii("SyntheticLinear")
        let uniqueModel = ascii("RawBoy SyntheticLinear")
        // XYZ (D65) -> linear Rec.2020 (matches color_math.h's kXyzToRec2020).
        let xyzToRec2020 = srationals([
            (17167, 10000), (-3557, 10000), (-2534, 10000),
            (-6667, 10000), (16165, 10000), (158, 10000),
            (176, 10000), (-428, 10000), (9421, 10000),
        ])
        let neutral = rationals([(1, 1), (1, 1), (1, 1)])
        let baseline = srationals([(Int32((baselineExposure * 10000).rounded()), 10000)])
        let black = rationals([(0, 1), (0, 1), (0, 1)])
        let white = longs([65535, 65535, 65535])

        // Strictly ascending TIFF/DNG tag order.
        var entries: [Entry] = [
            Entry(tag: 254, type: 4, count: 1, payload: le32(0)),                         // NewSubfileType = full image
            Entry(tag: 256, type: 4, count: 1, payload: le32(w)),                         // ImageWidth
            Entry(tag: 257, type: 4, count: 1, payload: le32(h)),                         // ImageLength
            Entry(tag: 258, type: 3, count: 3, payload: shorts([16, 16, 16])),            // BitsPerSample
            Entry(tag: 259, type: 3, count: 1, payload: le16(1)),                         // Compression = uncompressed
            Entry(tag: 262, type: 3, count: 1, payload: le16(34892)),                     // PhotometricInterpretation = LinearRaw
            Entry(tag: 271, type: 2, count: UInt32(make.count), payload: make),           // Make
            Entry(tag: 272, type: 2, count: UInt32(model.count), payload: model),         // Model
            Entry(tag: 273, type: 4, count: 1, payload: le32(0)),                         // StripOffsets (patched below)
            Entry(tag: 274, type: 3, count: 1, payload: le16(orientation)),               // Orientation
            Entry(tag: 277, type: 3, count: 1, payload: le16(3)),                         // SamplesPerPixel = 3
            Entry(tag: 278, type: 4, count: 1, payload: le32(h)),                         // RowsPerStrip
            Entry(tag: 279, type: 4, count: 1, payload: le32(pixelByteCount)),            // StripByteCounts
            Entry(tag: 284, type: 3, count: 1, payload: le16(1)),                         // PlanarConfiguration = chunky
            Entry(tag: 50706, type: 1, count: 4, payload: Data([1, 4, 0, 0])),            // DNGVersion = 1.4.0.0
            Entry(tag: 50707, type: 1, count: 4, payload: Data([1, 4, 0, 0])),            // DNGBackwardVersion = 1.4.0.0
            Entry(tag: 50708, type: 2, count: UInt32(uniqueModel.count), payload: uniqueModel),
            Entry(tag: 50714, type: 5, count: 3, payload: black),                         // BlackLevel
            Entry(tag: 50717, type: 4, count: 3, payload: white),                         // WhiteLevel
            Entry(tag: 50719, type: 4, count: 2, payload: longs([0, 0])),                 // DefaultCropOrigin
            Entry(tag: 50720, type: 4, count: 2, payload: longs([w, h])),                 // DefaultCropSize
            Entry(tag: 50721, type: 10, count: 9, payload: xyzToRec2020),                 // ColorMatrix1
            Entry(tag: 50728, type: 5, count: 3, payload: neutral),                       // AsShotNeutral
            Entry(tag: 50730, type: 10, count: 1, payload: baseline),                     // BaselineExposure
            Entry(tag: 50778, type: 3, count: 1, payload: le16(21)),                      // CalibrationIlluminant1 = D65
        ]

        let ifdStart = 8
        let ifdSize = 2 + entries.count * 12 + 4
        var extra = Data()
        var extraOffsets: [Int: UInt32] = [:]
        for (i, e) in entries.enumerated() where e.payload.count > 4 {
            while extra.count % 4 != 0 { extra.append(0) }
            extraOffsets[i] = UInt32(ifdStart + ifdSize + extra.count)
            extra.append(e.payload)
        }
        while extra.count % 4 != 0 { extra.append(0) }
        let stripOffset = UInt32(ifdStart + ifdSize + extra.count)
        if let idx = entries.firstIndex(where: { $0.tag == 273 }) {
            entries[idx] = Entry(tag: 273, type: 4, count: 1, payload: le32(stripOffset))
        }

        var out = Data()
        out.append(contentsOf: [0x49, 0x49])  // "II" little-endian
        out.append(le16(42))
        out.append(le32(UInt32(ifdStart)))
        out.append(le16(UInt16(entries.count)))
        for (i, e) in entries.enumerated() {
            out.append(le16(e.tag))
            out.append(le16(e.type))
            out.append(le32(e.count))
            if e.payload.count <= 4 {
                out.append(e.payload)
                if e.payload.count < 4 { out.append(Data(count: 4 - e.payload.count)) }
            } else {
                out.append(le32(extraOffsets[i]!))
            }
        }
        out.append(le32(0))  // next IFD offset
        out.append(extra)
        pixels.withUnsafeBufferPointer { buf in
            for sample in buf {
                var v = sample.littleEndian
                withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
            }
        }
        return out
    }

    /** Appends a valid version-1 `"RBDP"` depth map trailer (`decode.cpp`) to a DNG buffer for trailer-preservation tests. */
    static func appendingDepthTrailer(to dng: Data, width: Int = 8, height: Int = 6, focusDepth: Float = 0.4) -> Data {
        var out = dng
        let payload = Data((0..<(width * height)).map { UInt8(($0 * 7) & 0xFF) })
        out.append(payload)
        out.append(contentsOf: "RBDP".utf8)
        out.append(1)  // version 1
        out.append(3)  // flags: hardware | subjectDetected
        func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
        func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        out.append(le16(UInt16(width)))
        out.append(le16(UInt16(height)))
        out.append(le16(UInt16((focusDepth * 65535).rounded())))
        out.append(le32(UInt32(payload.count)))
        out.append(contentsOf: "RBDP".utf8)
        return out
    }
}

/**
 * Verifies that RawBoy's native decoder (`rb_open`) round-trips 16-bit Linear RGB DNGs (`PhotometricInterpretation =
 * 34892`, 3 samples/pixel, `ColorMatrix1`, `AsShotNeutral`, `BaselineExposure`) with accurate linear values, dimensions,
 * and D65 white point (backlog T0.3).
 */
final class LinearDngDecodeTests: XCTestCase {
    func testDecodesSynthetic16BitLinearRgbDng() throws {
        let width = 64
        let height = 48
        // Four quadrants: neutral grey (0.25), warm red (0.50, 0.20, 0.10), green (0.15, 0.45, 0.15), blue (0.10, 0.20, 0.50).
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

        let dng = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: 0)
        let img = try RawImage.open(data: dng)
        defer { img.close() }

        XCTAssertFalse(img.displayReferred, "Linear RGB DNG must decode as RAW, not display TIFF fallback")
        XCTAssertEqual(img.width, width)
        XCTAssertEqual(img.height, height)
        XCTAssertEqual(img.baselineExposure, 0, accuracy: 1e-3)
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
            XCTAssertEqual(got.0, expected.0, accuracy: 0.01, "\(label) R")
            XCTAssertEqual(got.1, expected.1, accuracy: 0.01, "\(label) G")
            XCTAssertEqual(got.2, expected.2, accuracy: 0.01, "\(label) B")
        }
    }

    func testBaselineExposureScalesDecodedLinearPixels() throws {
        let width = 32
        let height = 32
        let v = UInt16((0.18 * 65535).rounded())
        let pixels = [UInt16](repeating: v, count: width * height * 3)

        let dng = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: 1.0)
        let img = try RawImage.open(data: dng)
        defer { img.close() }

        XCTAssertEqual(img.baselineExposure, 1.0, accuracy: 1e-3)
        var px = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(px.withUnsafeMutableBufferPointer { img.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!) })
        for c in 0..<3 {
            XCTAssertEqual(Float(Float16(bitPattern: px[c])), 0.36, accuracy: 0.01, "channel \(c) doubled by +1 EV")
        }
    }
}
