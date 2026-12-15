import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Minimal self-contained 16-bit Bayer CFA DNG generator (`PhotometricInterpretation = 32803` CFA, 1 sample/px,
 * uncompressed RGGB) used by `MergedDngWriterTests` (T2.2) so CI runs without external `.raw/` fixtures.
 */
enum SyntheticBayerDng {
    static func build(
        width: Int,
        height: Int,
        pixels: [UInt16],
        black: [UInt32] = [512, 512, 512, 512],
        white: UInt32 = 4095,
        cfa: [UInt8] = [0, 1, 1, 2],
        asShotNeutral: [(UInt32, UInt32)] = [(500, 1000), (1000, 1000), (750, 1000)],
        baselineExposure: Float = 0.25,
        orientation: UInt16 = 6,
        noiseProfile: [Double] = [1e-4, 1e-6, 1e-4, 1e-6, 1e-4, 1e-6],
        activeArea: [UInt32]? = nil,
        blackLevelDeltaH: [(Int32, Int32)]? = nil,
        linearizationTable: [UInt16]? = nil,
        rawImageDigest: Data? = nil
    ) -> Data {
        precondition(pixels.count == width * height)
        precondition(black.count == 4 && cfa.count == 4 && asShotNeutral.count == 3)

        struct Entry {
            let tag: UInt16
            let type: UInt16
            let count: UInt32
            let payload: Data
        }

        func le16(_ v: UInt16) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 2) }
        func le32(_ v: UInt32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func leS32(_ v: Int32) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 4) }
        func le64(_ v: UInt64) -> Data { var x = v.littleEndian; return Data(bytes: &x, count: 8) }
        func ascii(_ s: String) -> Data { Data((s + "\0").utf8) }
        func shorts(_ vals: [UInt16]) -> Data { vals.reduce(into: Data()) { $0.append(le16($1)) } }
        func longs(_ vals: [UInt32]) -> Data { vals.reduce(into: Data()) { $0.append(le32($1)) } }
        func doubles(_ vals: [Double]) -> Data { vals.reduce(into: Data()) { $0.append(le64($1.bitPattern)) } }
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
        let model = ascii("SyntheticBayer")
        let uniqueModel = ascii("RawBoy SyntheticBayer")
        // XYZ (D65) -> linear Rec.2020.
        let xyzToRec2020 = srationals([
            (17167, 10000), (-3557, 10000), (-2534, 10000),
            (-6667, 10000), (16165, 10000), (158, 10000),
            (176, 10000), (-428, 10000), (9421, 10000),
        ])
        let blackRat = rationals(black.map { ($0, 1) })
        let neutralRat = rationals(asShotNeutral)
        let baseline = srationals([(Int32((baselineExposure * 10000).rounded()), 10000)])

        var entries: [Entry] = [
            Entry(tag: 254, type: 4, count: 1, payload: le32(0)),                           // NewSubfileType
            Entry(tag: 256, type: 4, count: 1, payload: le32(w)),                           // ImageWidth
            Entry(tag: 257, type: 4, count: 1, payload: le32(h)),                           // ImageLength
            Entry(tag: 258, type: 3, count: 1, payload: le16(16)),                          // BitsPerSample
            Entry(tag: 259, type: 3, count: 1, payload: le16(1)),                           // Compression = none
            Entry(tag: 262, type: 3, count: 1, payload: le16(32803)),                       // Photometric = CFA
            Entry(tag: 271, type: 2, count: UInt32(make.count), payload: make),             // Make
            Entry(tag: 272, type: 2, count: UInt32(model.count), payload: model),           // Model
            Entry(tag: 273, type: 4, count: 1, payload: le32(0)),                           // StripOffsets (patched)
            Entry(tag: 274, type: 3, count: 1, payload: le16(orientation)),                 // Orientation
            Entry(tag: 277, type: 3, count: 1, payload: le16(1)),                           // SamplesPerPixel = 1
            Entry(tag: 278, type: 4, count: 1, payload: le32(h)),                           // RowsPerStrip
            Entry(tag: 279, type: 4, count: 1, payload: le32(pixelByteCount)),              // StripByteCounts
            Entry(tag: 284, type: 3, count: 1, payload: le16(1)),                           // PlanarConfiguration
            Entry(tag: 33421, type: 3, count: 2, payload: shorts([2, 2])),                  // CFARepeatPatternDim
            Entry(tag: 33422, type: 1, count: 4, payload: Data(cfa)),                       // CFAPattern
            Entry(tag: 50706, type: 1, count: 4, payload: Data([1, 4, 0, 0])),              // DNGVersion
            Entry(tag: 50707, type: 1, count: 4, payload: Data([1, 4, 0, 0])),              // DNGBackwardVersion
            Entry(tag: 50708, type: 2, count: UInt32(uniqueModel.count), payload: uniqueModel),
            Entry(tag: 50713, type: 3, count: 2, payload: shorts([2, 2])),                  // BlackLevelRepeatDim
            Entry(tag: 50714, type: 5, count: 4, payload: blackRat),                        // BlackLevel
            Entry(tag: 50717, type: 4, count: 1, payload: le32(white)),                     // WhiteLevel
            Entry(tag: 50719, type: 4, count: 2, payload: longs([0, 0])),                   // DefaultCropOrigin
            Entry(tag: 50720, type: 4, count: 2, payload: longs([w, h])),                   // DefaultCropSize
            Entry(tag: 50721, type: 10, count: 9, payload: xyzToRec2020),                   // ColorMatrix1
            Entry(tag: 50728, type: 5, count: 3, payload: neutralRat),                      // AsShotNeutral
            Entry(tag: 50730, type: 10, count: 1, payload: baseline),                       // BaselineExposure
            Entry(tag: 50778, type: 3, count: 1, payload: le16(21)),                        // CalibrationIlluminant1 = D65
            Entry(tag: 51041, type: 12, count: UInt32(noiseProfile.count), payload: doubles(noiseProfile)), // NoiseProfile
        ]
        if let linearizationTable, !linearizationTable.isEmpty {
            entries.append(Entry(tag: 50712, type: 3, count: UInt32(linearizationTable.count), payload: shorts(linearizationTable)))
        }
        if let blackLevelDeltaH, !blackLevelDeltaH.isEmpty {
            entries.append(Entry(tag: 50715, type: 10, count: UInt32(blackLevelDeltaH.count), payload: srationals(blackLevelDeltaH)))
        }
        if let activeArea, activeArea.count == 4 {
            entries.append(Entry(tag: 50829, type: 4, count: 4, payload: longs(activeArea)))
        }
        if let rawImageDigest, rawImageDigest.count == 16 {
            entries.append(Entry(tag: 50972, type: 1, count: 16, payload: rawImageDigest))
        }
        entries.sort { $0.tag < $1.tag }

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
        out.append(contentsOf: [0x49, 0x49])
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
        out.append(le32(0))
        out.append(extra)
        pixels.withUnsafeBufferPointer { buf in
            for sample in buf {
                var v = sample.littleEndian
                withUnsafeBytes(of: &v) { out.append(contentsOf: $0) }
            }
        }
        return out
    }
}

/**
 * Verifies `MergedDngWriter.extractStage1` and `MergedDngWriter.writeMergedCfa` (backlog T2.2):
 * - Extracts 16-bit Bayer pixels, black/white levels, CFA pattern, neutral WB, and noise profile,
 * - Clones reference DNG with replaced pixels, updated levels, `+1.5 EV` `extraBaselineEv`, scaled `NoiseProfile`,
 * - Re-decodes through `RawImage.open` asserting dimensions, WB, orientation, `baselineExposure`, pixel brightness,
 *   and `"RBDP"` depth trailer preservation.
 */
final class MergedDngWriterTests: XCTestCase {
    func testExtractStage1AndRoundTripMergedCfaDng() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let sensorW = 64
        let sensorH = 48
        let black: [UInt32] = [512, 514, 516, 518]
        let white: UInt32 = 4095
        let initialEv: Float = 0.25

        // Build a neutral-grey Bayer pattern matching AsShotNeutral = (0.5, 1.0, 0.75) so R = 0.5*G, B = 0.75*G.
        let greenSignal = 400.0
        var origPixels = [UInt16](repeating: 0, count: sensorW * sensorH)
        for y in 0..<sensorH {
            for x in 0..<sensorW {
                let site = (y & 1) * 2 + (x & 1)
                let mult: Double = switch site {
                case 0: 0.5   // R
                case 3: 0.75  // B
                default: 1.0  // G
                }
                origPixels[y * sensorW + x] = UInt16(Double(black[site]) + greenSignal * mult)
            }
        }

        let baseDng = SyntheticBayerDng.build(
            width: sensorW, height: sensorH, pixels: origPixels,
            black: black, white: white, cfa: [0, 1, 1, 2],
            asShotNeutral: [(500, 1000), (1000, 1000), (750, 1000)],
            baselineExposure: initialEv, orientation: 6,
            noiseProfile: [1e-4, 1e-6, 1e-4, 1e-6, 1e-4, 1e-6]
        )
        let refDng = SyntheticLinearDng.appendingDepthTrailer(to: baseDng, width: 8, height: 6, focusDepth: 0.35)

        // 1. Verify stage-1 extraction.
        let s1 = try MergedDngWriter.extractStage1(from: refDng)
        XCTAssertEqual(s1.width, sensorW)
        XCTAssertEqual(s1.height, sensorH)
        XCTAssertEqual(s1.black, [512, 514, 516, 518])
        XCTAssertEqual(s1.white, 4095, accuracy: 0.5)
        XCTAssertEqual(s1.cfa, [0, 1, 1, 2])
        XCTAssertEqual(s1.asShotNeutral[0], 0.5, accuracy: 1e-3)
        XCTAssertEqual(s1.asShotNeutral[1], 1.0, accuracy: 1e-3)
        XCTAssertEqual(s1.asShotNeutral[2], 0.75, accuracy: 1e-3)
        XCTAssertEqual(s1.noiseScale, 1e-4, accuracy: 1e-6)
        XCTAssertEqual(s1.noiseOffset, 1e-6, accuracy: 1e-8)
        XCTAssertEqual(s1.pixels, origPixels)

        // Decode reference image to capture baseline pixel brightness and as-shot WB.
        let origImg = try RawImage.open(data: refDng)
        defer { origImg.close() }
        var origCenter = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(origCenter.withUnsafeMutableBufferPointer {
            origImg.copyTile(x: origImg.width / 2, y: origImg.height / 2, w: 1, h: 1, out: $0.baseAddress!)
        })
        let origMean = origCenter.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3

        // 2. Write a merged 16-bit extended-range CFA DNG (+1.5 EV extraBaselineEv, new black 256, white 65535).
        let extraEv: Float = 1.5
        let headroom = exp2(Double(extraEv))
        let newBlack: [Float] = [256, 256, 256, 256]
        let newWhite: Float = 65535
        let oldRange = Double(white) - 512.0
        let newRange = Double(newWhite) - 256.0
        // Double the scene signal in the replaced pixels AND pack with headroom so decoded brightness is 2x origMean.
        var mergedPixels = [UInt16](repeating: 0, count: sensorW * sensorH)
        for y in 0..<sensorH {
            for x in 0..<sensorW {
                let site = (y & 1) * 2 + (x & 1)
                let origNorm = (Double(origPixels[y * sensorW + x]) - Double(black[site])) / oldRange
                let scaledNorm = (origNorm * 2.0) / headroom
                let dn = 256.0 + scaledNorm * newRange
                mergedPixels[y * sensorW + x] = UInt16(min(max(dn.rounded(), 0), 65535))
            }
        }

        let mergedDng = try MergedDngWriter.writeMergedCfa(
            referenceDng: refDng,
            pixels: mergedPixels,
            width: sensorW,
            height: sensorH,
            black: newBlack,
            white: newWhite,
            extraBaselineEv: extraEv,
            effectiveFrames: 4
        )

        // 3. Re-extract stage-1 and confirm replaced pixels, levels, and scaled NoiseProfile.
        let s1Out = try MergedDngWriter.extractStage1(from: mergedDng)
        XCTAssertEqual(s1Out.width, sensorW)
        XCTAssertEqual(s1Out.height, sensorH)
        XCTAssertEqual(s1Out.black, newBlack)
        XCTAssertEqual(s1Out.white, newWhite, accuracy: 0.5)
        XCTAssertEqual(s1Out.cfa, [0, 1, 1, 2])
        XCTAssertEqual(s1Out.pixels, mergedPixels)
        // NoiseProfile scaled by headroom * effectiveFrames (scale) and headroom^2 * effectiveFrames (offset).
        XCTAssertEqual(Double(s1Out.noiseScale), 1e-4 / (headroom * 4.0), accuracy: 1e-6)
        XCTAssertEqual(Double(s1Out.noiseOffset), 1e-6 / (headroom * headroom * 4.0), accuracy: 1e-8)

        // 4. Re-decode with RawImage.open and verify geometry, WB, orientation, baselineExposure, brightness, depth.
        let img = try RawImage.open(data: mergedDng)
        defer { img.close() }
        XCTAssertFalse(img.displayReferred)
        XCTAssertEqual(img.lens.orientation, 6)
        XCTAssertEqual(img.width, sensorH, "Orientation 6 swaps width and height")
        XCTAssertEqual(img.height, sensorW)
        XCTAssertEqual(img.baselineExposure, initialEv + extraEv, accuracy: 0.01)
        XCTAssertEqual(img.asShotWhite[0], origImg.asShotWhite[0], accuracy: 0.005)
        XCTAssertEqual(img.asShotWhite[1], origImg.asShotWhite[1], accuracy: 0.005)

        var outCenter = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(outCenter.withUnsafeMutableBufferPointer {
            img.copyTile(x: img.width / 2, y: img.height / 2, w: 1, h: 1, out: $0.baseAddress!)
        })
        let outMean = outCenter.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3
        // Replaced pixels had 2x scene signal; BaselineExposure (+extraEv) undoes the /headroom packing -> ~2x origMean.
        XCTAssertEqual(outMean, origMean * 2.0, accuracy: max(0.01, origMean * 0.08))

        let depth = try XCTUnwrap(img.depth, "RBDP depth trailer must survive merged CFA write")
        XCTAssertEqual(depth.width, 8)
        XCTAssertEqual(depth.height, 6)
        XCTAssertEqual(depth.focusDepth, 0.35, accuracy: 1e-3)
    }

    func testRejectsOddActiveAreaAndBlackLevelDeltaAndLinearizationTable() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let w = 32
        let h = 24
        let pixels = [UInt16](repeating: 1000, count: w * h)

        // Odd ActiveArea top (1) would shift CFA/BlackLevel parity.
        let oddActive = SyntheticBayerDng.build(
            width: w, height: h, pixels: pixels,
            activeArea: [1, 0, UInt32(h), UInt32(w)]
        )
        XCTAssertThrowsError(try MergedDngWriter.extractStage1(from: oddActive))
        XCTAssertThrowsError(try MergedDngWriter.writeMergedCfa(referenceDng: oddActive, pixels: pixels, width: w, height: h))

        // BlackLevelDeltaH present.
        let withDeltaH = SyntheticBayerDng.build(
            width: w, height: h, pixels: pixels,
            blackLevelDeltaH: Array(repeating: (2, 1), count: w)
        )
        XCTAssertThrowsError(try MergedDngWriter.extractStage1(from: withDeltaH))

        // LinearizationTable present.
        let withLinTable = SyntheticBayerDng.build(
            width: w, height: h, pixels: pixels,
            linearizationTable: (0..<256).map { UInt16($0 * 16) }
        )
        XCTAssertThrowsError(try MergedDngWriter.extractStage1(from: withLinTable))
    }

    func testClearsStaleRawImageDigestOnMergedWrite() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let w = 32
        let h = 24
        let origPixels = [UInt16](repeating: 1000, count: w * h)
        let staleDigest = Data((0..<16).map { UInt8(0xA0 + $0) })
        let refWithDigest = SyntheticBayerDng.build(
            width: w, height: h, pixels: origPixels,
            rawImageDigest: staleDigest
        )
        XCTAssertNotNil(refWithDigest.range(of: staleDigest), "fixture should carry the dummy digest")

        let modifiedPixels = [UInt16](repeating: 2000, count: w * h)
        let merged = try MergedDngWriter.writeMergedCfa(
            referenceDng: refWithDigest,
            pixels: modifiedPixels,
            width: w,
            height: h
        )
        XCTAssertNil(merged.range(of: staleDigest), "stale reference RawImageDigest must be cleared on merged write")

        let s1 = try MergedDngWriter.extractStage1(from: merged)
        XCTAssertEqual(s1.pixels, modifiedPixels)
        let img = try RawImage.open(data: merged)
        img.close()
    }
}
