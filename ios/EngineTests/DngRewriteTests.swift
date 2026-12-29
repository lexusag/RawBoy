import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RawBoyEngine

/**
 * Verifies `DngPreview.rewrite` (`rb_dng_rewrite` -> `dng_transcode.cpp` `rewriteDng`):
 * - Shifts DNG `BaselineExposure` by `+1.0` and `+2.0` EV without requiring a preview JPEG or lossy JXL,
 * - Scales decoded linear pixels accordingly while keeping pixel data valid,
 * - Preserves IFD0 `Orientation` and any appended RawBoy Camera `"RBDP"` depth map trailer,
 * - Returns `nil` when no modification is requested (backlog T1.1),
 * - Compresses as lossy JPEG XL with no preview and no shift asked, keeping the level and the file's own preview,
 * - A compressed raw opens in RawBoy Camera with the original's white, levels and blown highlights: the camera's merged and
 *   linear DNGs, and iPhone raws (those and the merged one need `.raw/jxl`),
 * - Apple's raw decoder (Photos) renders a compressed raw as it does the original.
 */
final class DngRewriteTests: XCTestCase {
    private static let rawDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".raw")

    func testNoOpRewriteReturnsNil() throws {
        let pixels = [UInt16](repeating: 16384, count: 16 * 16 * 3)
        let dng = SyntheticLinearDng.build(width: 16, height: 16, pixels: pixels)
        XCTAssertNil(try DngPreview.rewrite(dng: dng, previewJpeg: nil, baselineExposureDelta: 0))
        XCTAssertNil(try DngPreview.rewrite(dng: dng, previewJpeg: Data(), baselineExposureDelta: 0))
    }

    func testCompressAloneKeepsLevelAndSourcePreview() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let (width, height) = (512, 384)
        let pixels = [UInt16](repeating: UInt16((0.125 * 65535).rounded()), count: width * height * 3)
        let plain = SyntheticLinearDng.build(width: width, height: height, pixels: pixels)

        func level(_ dng: Data) throws -> Float {
            let img = try RawImage.open(data: dng)
            defer { img.close() }
            XCTAssertEqual(img.width, width)
            XCTAssertEqual(img.height, height)
            var px = [UInt16](repeating: 0, count: 3)
            XCTAssertTrue(px.withUnsafeMutableBufferPointer {
                img.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!)
            })
            return px.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3
        }

        let compressed = try XCTUnwrap(DngPreview.rewrite(dng: plain, compress: true))
        XCTAssertLessThan(compressed.count, plain.count / 4)
        let expected = try level(plain)
        XCTAssertEqual(try level(compressed), expected, accuracy: expected * 0.05)

        // A file with a preview of its own: compressing keeps it byte for byte.
        let jpeg = try XCTUnwrap(Self.greyJpeg(width: 64, height: 48))
        let withPreview = try XCTUnwrap(DngPreview.rewrite(dng: plain, previewJpeg: jpeg))
        let kept = try XCTUnwrap(DngPreview.rewrite(dng: withPreview, compress: true))
        XCTAssertNotNil(kept.range(of: jpeg), "the source preview must survive compression")
        XCTAssertLessThan(kept.count, withPreview.count / 4)

        // Also one that names no colour space.
        let untagged = Self.withoutTag(50970, withPreview)
        XCTAssertNotEqual(untagged, withPreview)
        XCTAssertNotNil(try XCTUnwrap(DngPreview.rewrite(dng: untagged, compress: true)).range(of: jpeg), "an untagged preview must survive")
    }

    /** A little-endian DNG without [tag] in IFD0; every offset stays. */
    private static func withoutTag(_ tag: Int, _ dng: Data) -> Data {
        var bytes = [UInt8](dng)
        func read(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        let ifd = read(4, 4), count = read(ifd, 2), end = ifd + 2 + count * 12 + 4
        guard let i = (0..<count).first(where: { read(ifd + 2 + $0 * 12, 2) == tag }) else { return dng }
        let entry = ifd + 2 + i * 12
        bytes.replaceSubrange(entry..<end, with: bytes[(entry + 12)..<end] + [UInt8](repeating: 0, count: 12))
        bytes[ifd] = UInt8((count - 1) & 255)
        bytes[ifd + 1] = UInt8((count - 1) >> 8)
        return Data(bytes)
    }

    func testCompressionKeepsApplesMakerNote() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let url = Self.rawDir.appendingPathComponent("jxl/Bayer-test.dng")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "needs .raw/jxl/Bayer-test.dng")
        func note(_ dng: Data) -> NSDictionary? {
            let source = CGImageSourceCreateWithData(dng as CFData, nil)
            let all = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
            return all?[kCGImagePropertyMakerAppleDictionary] as? NSDictionary
        }
        let original = try Data(contentsOf: url)
        let before = try XCTUnwrap(note(original))
        XCTAssertGreaterThan(before.count, 5)
        XCTAssertEqual(note(try XCTUnwrap(DngPreview.rewrite(dng: original, compress: true))), before)
    }

    /** LibRaw reads the original, the DNG SDK the compressed file: a saved edit has to look the same on both. */
    func testCompressedOpensInCameraAsTheOriginal() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        var files = try ["Bayer-test.dng", "IMG_20261128_183140.dng"].compactMap { name -> (String, Data)? in
            let url = Self.rawDir.appendingPathComponent("jxl/\(name)")
            return FileManager.default.fileExists(atPath: url.path) ? (name, try Data(contentsOf: url)) : nil
        }
        // What a burst merge or a double exposure writes: the frame's samples in a copy of its DNG.
        if let (_, bayer) = files.first(where: { $0.0 == "Bayer-test.dng" }) {
            let frame = try MergedDngWriter.extractStage1(from: bayer)
            files.append(("merged", try MergedDngWriter.writeMergedCfa(
                referenceDng: bayer, pixels: frame.pixels, width: frame.width, height: frame.height, effectiveFrames: 6)))
        }
        // What a video long exposure writes: a ramp up to white, the brighter part blown.
        let (width, height) = (512, 384)
        let ramp = (0..<(width * height * 3)).map { i in UInt16(min(65535, 500 + (i / 3 % width) * 180 + (i % 3) * 200)) }
        files.append(("linear", try LinearDngWriter.write(pixels: ramp, width: width, height: height, baselineExposure: 1.5,
                                                          orientation: 6)))

        for (name, original) in files {
            let compressed = try XCTUnwrap(DngPreview.rewrite(dng: original, compress: true))
            func opened(_ dng: Data) throws -> (params: DevelopParams, clip: Float, picture: PreviewImage) {
                let img = try RawImage.open(data: dng, exactBlack: true, blackPedestal: -1)
                defer { img.close() }
                return (PhotoSession.asShotDefaults(img), img.clipLevel, img.createPreview(maxDimension: 512))
            }
            let a = try opened(original), b = try opened(compressed)
            XCTAssertEqual(b.params.temperature, a.params.temperature, accuracy: 10, "\(name): as-shot temperature")
            XCTAssertEqual(b.params.tint, a.params.tint, accuracy: 0.5, "\(name): as-shot tint")
            XCTAssertEqual(b.clip, a.clip, accuracy: a.clip * 0.02, "\(name): clip level")
            XCTAssertEqual(a.picture.pixels.count, b.picture.pixels.count)
            // Every channel, over the whole picture and where the original is blown.
            for from in [0, a.clip * 0.8] {
                var sums = [(Float, Float)](repeating: (0, 0), count: 3)
                for i in stride(from: 0, to: a.picture.pixels.count, by: 3) where Float(Float16(bitPattern: a.picture.pixels[i + 1])) >= from {
                    for c in 0..<3 {
                        sums[c].0 += Float(Float16(bitPattern: a.picture.pixels[i + c]))
                        sums[c].1 += Float(Float16(bitPattern: b.picture.pixels[i + c]))
                    }
                }
                for c in 0..<3 where sums[c].0 > 0 {
                    XCTAssertEqual(log2(sums[c].1 / sums[c].0), 0, accuracy: 0.05, "\(name): channel \(c) from \(from), EV")
                }
            }
            print("\(name): as shot \(a.params.temperature) K \(a.params.tint), compressed \(b.params.temperature) K \(b.params.tint)")
        }
    }

    /** Photos develops the raw itself when zoomed in: a compressed mosaic once came out dark and green there, right in RawBoy. */
    func testCompressedLooksTheSameInApplesDecoder() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let url = Self.rawDir.appendingPathComponent("jxl/Bayer-test.dng")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "needs .raw/jxl/Bayer-test.dng")
        let bayer = try Data(contentsOf: url)
        let frame = try MergedDngWriter.extractStage1(from: bayer)
        let merged = try MergedDngWriter.writeMergedCfa(
            referenceDng: bayer, pixels: frame.pixels, width: frame.width, height: frame.height, effectiveFrames: 6)
        var files = [("single", bayer), ("merged", merged)]
        let proRaw = Self.rawDir.appendingPathComponent("jxl/IMG_20261128_183140.dng")
        if FileManager.default.fileExists(atPath: proRaw.path) { files.append(("ProRAW", try Data(contentsOf: proRaw))) }
        for (name, original) in files {
            let compressed = try XCTUnwrap(DngPreview.rewrite(dng: original, compress: true))
            if name != "ProRAW" {
                // Apple applies an OpcodeList2 curve before it subtracts the black, a LinearizationTable as the DNG spec says.
                let tags = Self.rawTags(compressed)
                XCTAssertTrue(tags.contains(50712), "\(name): the mosaic's curve must be a LinearizationTable")
                XCTAssertFalse(tags.contains(51009), "\(name): the mosaic must have no OpcodeList2")
            }
            let a = try XCTUnwrap(Self.appleMean(original), "\(name): Core Image can't open the original")
            let b = try XCTUnwrap(Self.appleMean(compressed), "\(name): Core Image can't open the compressed file")
            print("\(name): Apple's decoder \(a), compressed \(b)")
            #if targetEnvironment(simulator)
            // The Simulator's Core Image renders every JPEG XL mosaic black, also those the phone and the Mac show right:
            // tools/dng_decode_test/run.sh compares the pictures on the Mac.
            if b == [0, 0, 0], name != "ProRAW" { continue }
            #endif
            for c in 0..<3 { XCTAssertEqual(b[c], a[c], accuracy: 2, "\(name): channel \(c), of 255") }
        }
    }

    /** The tags of a little-endian DNG's mosaic IFD (PhotometricInterpretation 32803), in IFD0 or one of its SubIFDs. */
    private static func rawTags(_ dng: Data) -> Set<Int> {
        let bytes = [UInt8](dng)
        func read(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        var ifds = [read(4, 4)]
        while let ifd = ifds.popLast() {
            var tags = Set<Int>(), mosaic = false
            for i in 0..<read(ifd, 2) {
                let entry = ifd + 2 + i * 12, tag = read(entry, 2), count = read(entry + 4, 4)
                tags.insert(tag)
                if tag == 262 { mosaic = read(entry + 8, 2) == 32803 }
                if tag == 330 {
                    let list = count == 1 ? entry + 8 : read(entry + 8, 4)
                    ifds += (0..<count).map { read(list + $0 * 4, 4) }
                }
            }
            if mosaic { return tags }
        }
        return []
    }

    /** The mean sRGB colour of Core Image's own development of a raw, 0...255. */
    private static func appleMean(_ dng: Data) -> [Double]? {
        guard let image = CIRAWFilter(imageData: dng, identifierHint: "com.adobe.raw-image")?.outputImage,
              !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        let k = 400 / max(image.extent.width, image.extent.height)
        let small = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let (width, height) = (Int(small.extent.width), Int(small.extent.height))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CIContext().render(small, toBitmap: &pixels, rowBytes: width * 4,
                           bounds: CGRect(x: small.extent.minX, y: small.extent.minY, width: CGFloat(width), height: CGFloat(height)),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return (0..<3).map { c in
            Double(stride(from: c, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }) / Double(width * height)
        }
    }

    private static func greyJpeg(width: Int, height: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    func testBaselineExposureDeltaPlus1AndPlus2() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let width = 32
        let height = 24
        let rawVal = UInt16((0.125 * 65535).rounded())
        let pixels = [UInt16](repeating: rawVal, count: width * height * 3)
        let initialEv: Float = 0.25
        let original = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: initialEv)

        let origImg = try RawImage.open(data: original)
        defer { origImg.close() }
        XCTAssertEqual(origImg.baselineExposure, initialEv, accuracy: 1e-3)
        var origPx = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(origPx.withUnsafeMutableBufferPointer {
            origImg.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!)
        })
        let origMean = origPx.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3

        for delta: Float in [1.0, 2.0] {
            let rewritten = try XCTUnwrap(
                DngPreview.rewrite(dng: original, previewJpeg: nil, baselineExposureDelta: delta),
                "rewrite should return patched DNG for +\(delta) EV"
            )
            let img = try RawImage.open(data: rewritten)
            defer { img.close() }

            XCTAssertFalse(img.displayReferred)
            XCTAssertEqual(img.width, width)
            XCTAssertEqual(img.height, height)
            XCTAssertEqual(img.baselineExposure, initialEv + delta, accuracy: 1e-3, "BaselineExposure +\(delta) EV")

            var px = [UInt16](repeating: 0, count: 3)
            XCTAssertTrue(px.withUnsafeMutableBufferPointer {
                img.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!)
            })
            let gotMean = px.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3
            let expectedMean = origMean * exp2f(delta)
            XCTAssertTrue(gotMean.isFinite && gotMean > 0)
            XCTAssertEqual(gotMean, expectedMean, accuracy: max(0.01, expectedMean * 0.03), "pixel scale at +\(delta) EV")
        }
        // Adobe DNG SDK's dng_negative::SetBaselineExposure quantises to 0.01 EV (Set_real64(ev, 100)).
        let nonHundredth = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: 0.6923)
        let rounded = try XCTUnwrap(DngPreview.rewrite(dng: nonHundredth, previewJpeg: nil, baselineExposureDelta: 1.0))
        let roundedImg = try RawImage.open(data: rounded)
        defer { roundedImg.close() }
        XCTAssertEqual(roundedImg.baselineExposure, 1.6923, accuracy: 0.006, "0.01 EV DNG SDK quantisation")
    }

    func testPreservesOrientationAndDepthTrailer() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let sensorW = 32
        let sensorH = 24
        let pixels = [UInt16](repeating: 12000, count: sensorW * sensorH * 3)
        let baseDng = SyntheticLinearDng.build(
            width: sensorW, height: sensorH, pixels: pixels, baselineExposure: 0, orientation: 6
        )
        let withDepth = SyntheticLinearDng.appendingDepthTrailer(to: baseDng, width: 8, height: 6, focusDepth: 0.4)

        let rewritten = try XCTUnwrap(
            DngPreview.rewrite(dng: withDepth, previewJpeg: nil, baselineExposureDelta: 1.5)
        )
        let img = try RawImage.open(data: rewritten)
        defer { img.close() }

        XCTAssertEqual(img.baselineExposure, 1.5, accuracy: 1e-3)
        XCTAssertEqual(img.lens.orientation, 6, "IFD0 Orientation must survive DNG rewrite")
        XCTAssertEqual(img.width, sensorH, "Orientation 6 swaps width and height")
        XCTAssertEqual(img.height, sensorW)

        let depth = try XCTUnwrap(img.depth, "RBDP depth trailer must be preserved")
        XCTAssertEqual(depth.width, 8)
        XCTAssertEqual(depth.height, 6)
        XCTAssertTrue(depth.hardware)
        XCTAssertTrue(depth.subjectDetected)
        XCTAssertEqual(depth.focusDepth, 0.4, accuracy: 1e-3)
    }

    func testRewritesRealFixtureDngIfPresent() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.rawDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "dng" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        guard let fixture = files.first else {
            throw XCTSkip("no .dng fixtures in \(Self.rawDir.path)")
        }
        let original = try Data(contentsOf: fixture)
        let origImg = try RawImage.open(data: original)
        let origEv = origImg.baselineExposure.isFinite ? origImg.baselineExposure : 0
        let origOrientation = origImg.lens.orientation
        let origW = origImg.width
        let origH = origImg.height
        origImg.close()

        for delta: Float in [1.0, 2.0] {
            let rewritten = try XCTUnwrap(DngPreview.rewrite(dng: original, previewJpeg: nil, baselineExposureDelta: delta))
            let img = try RawImage.open(data: rewritten)
            defer { img.close() }
            XCTAssertEqual(img.width, origW)
            XCTAssertEqual(img.height, origH)
            XCTAssertEqual(img.lens.orientation, origOrientation)
            // DNG SDK stores BaselineExposure quantised to 0.01 EV (max rounding error 0.005 EV).
            XCTAssertEqual(img.baselineExposure, origEv + delta, accuracy: 0.006, "\(fixture.lastPathComponent) +\(delta) EV")
        }
    }
}
