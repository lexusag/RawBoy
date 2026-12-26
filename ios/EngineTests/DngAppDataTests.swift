import ImageIO
import XCTest
@testable import RawBoyEngine

/** The app's own block in a DNG (DngTags.setAppData): everything else in the file stays, for us and for other readers. */
final class DngAppDataTests: XCTestCase {
    private let block = Data(#"{"format":"rawboy-capture","version":1}"#.utf8)

    private func file(_ data: Data) throws -> URL {
        let url = ProcessScratch.temporary.appendingPathComponent("app-\(UUID().uuidString).dng")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func synthetic(baseline: Float = 0.25) -> Data {
        let px = (0..<(48 * 32 * 3)).map { UInt16(truncatingIfNeeded: $0 &* 2654 &+ 900) }
        return SyntheticLinearDng.build(width: 48, height: 32, pixels: px, baselineExposure: baseline, orientation: 6)
    }

    /** The synthetic file (one IFD, one strip) with the other byte order, as an iPhone writes. */
    private func bigEndian(_ d: Data) -> Data {
        var out = d
        func u(_ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(d[at + $1]) << (8 * $1) } }
        func swap(_ at: Int, _ n: Int) { for i in 0..<n { out[at + i] = d[at + n - 1 - i] } }
        out[0] = 0x4d
        out[1] = 0x4d
        swap(2, 2)
        swap(4, 4)
        let ifd = u(4, 4), count = u(ifd, 2)
        swap(ifd, 2)
        var strip = (0, 0)
        for i in 0..<count {
            let e = ifd + 2 + i * 12, type = u(e + 2, 2), n = u(e + 4, 4)
            if u(e, 2) == 273 { strip.0 = u(e + 8, 4) }
            if u(e, 2) == 279 { strip.1 = u(e + 8, 4) }
            swap(e, 2)
            swap(e + 2, 2)
            swap(e + 4, 4)
            let part = [3: 2, 4: 4, 5: 4, 10: 4][type] ?? 1, parts = n * (type == 5 || type == 10 ? 2 : 1)
            let at = part * parts > 4 ? u(e + 8, 4) : e + 8
            if part * parts > 4 { swap(e + 8, 4) }
            for k in 0..<parts { swap(at + k * part, part) }
        }
        swap(ifd + 2 + count * 12, 4)
        for at in stride(from: strip.0, to: strip.0 + strip.1, by: 2) { swap(at, 2) }
        return out
    }

    private func pixels(_ url: URL) throws -> [UInt16] {
        let image = try RawImage.open(data: Data(contentsOf: url))
        defer { image.close() }
        var px = [UInt16](repeating: 0, count: image.width * image.height * 3)
        XCTAssertTrue(px.withUnsafeMutableBufferPointer { image.copyTile(x: 0, y: 0, w: image.width, h: image.height, out: $0.baseAddress!) })
        return px
    }

    /** What ImageIO says of the file, as other apps on the phone read it. */
    private func seen(_ url: URL) throws -> [String] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try (0..<CGImageSourceGetCount(source)).map { i in
            var p = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any])
            p[kCGImagePropertyFileSize as String] = nil
            return String(describing: (p as NSDictionary).description)
        }
    }

    private func check(_ before: Data, _ name: String) throws {
        let url = try file(before)
        XCTAssertNil(DngTags.appData(url), name)
        let px = try pixels(url), saw = try seen(url)
        XCTAssertTrue(try DngTags.setAppData(block, in: url), name)
        XCTAssertEqual(DngTags.appData(url), block, name)
        let after = try Data(contentsOf: url)
        // Only the header's pointer to the first IFD is another.
        XCTAssertEqual(after.prefix(4), before.prefix(4), name)
        XCTAssertEqual(after.subdata(in: 8..<before.count), before.subdata(in: 8..<before.count), name)
        XCTAssertEqual(try pixels(url), px, name)
        XCTAssertEqual(try seen(url), saw, name)
        // Another block takes its place.
        XCTAssertTrue(try DngTags.setAppData(Data("other".utf8), in: url), name)
        XCTAssertEqual(DngTags.appData(url), Data("other".utf8), name)
        XCTAssertEqual(try pixels(url), px, name)
        XCTAssertTrue(DngTags.isLinearRaw(after) == DngTags.isLinearRaw(before), name)
    }

    func testBothByteOrders() throws {
        try check(synthetic(), "little endian")
        let big = bigEndian(synthetic())
        XCTAssertEqual(try pixels(file(big)), try pixels(file(synthetic())), "the test's own swap")
        try check(big, "big endian")
        try check(synthetic() + Data([0]), "odd length")
        try check(Self.ramp(64, 48), "Bayer")
    }

    private static func ramp(_ w: Int, _ h: Int) -> Data {
        let pixels: [UInt16] = (0..<w * h).map { UInt16(600 + $0 % 900) }
        return SyntheticBayerDng.build(width: w, height: h, pixels: pixels, white: 4095)
    }

    /** A file as the camera saves it, with its developed picture inside: other apps still get that picture and what the file says. */
    func testWithAPreview() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        for bayer in [false, true] {
            let raw = bayer ? Self.ramp(640, 480)
                : SyntheticLinearDng.build(width: 640, height: 480, pixels: [UInt16](repeating: 9000, count: 640 * 480 * 3))
            let image = try RawImage.open(data: raw)
            defer { image.close() }
            let copy = WorkingCopy(image, context: RenderContext())
            let preview = try Exporter().exportJpegData(image, params: copy.shaderParams(copy.defaults, lut: nil, film: nil),
                                                        settings: ExportSettings(jpegEncoder: .jpegli), gpu: nil, dngOrientation: 1)
            let dng = try XCTUnwrap(DngPreview.rewrite(dng: raw, previewJpeg: preview, baselineExposureDelta: 1))
            let url = try file(dng)
            func picture() throws -> CGImage {
                let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                XCTAssertGreaterThan(CGImageSourceGetCount(source), 0, "ImageIO reads the camera's file")
                return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            }
            let before = try picture()
            try check(dng, "with a preview")
            XCTAssertTrue(try DngTags.setAppData(block, in: url))
            let after = try picture()
            XCTAssertEqual(after.width, before.width)
            XCTAssertEqual(after.dataProvider?.data as Data?, before.dataProvider?.data as Data?)
            // For looking at them with other programs.
            if let keep = ProcessInfo.processInfo.environment["RAWBOY_KEEP_DNG"] {
                let folder = URL(fileURLWithPath: keep), name = bayer ? "bayer" : "linear"
                try dng.write(to: folder.appendingPathComponent("\(name)-before.dng"))
                try Data(contentsOf: url).write(to: folder.appendingPathComponent("\(name)-after.dng"))
            }
        }
    }

    /** The camera's other changes to its DNGs work on such a file, and keep the block where they keep the file. */
    func testWithTheOtherEditsOfADng() throws {
        let url = try file(synthetic())
        XCTAssertTrue(try DngTags.setAppData(block, in: url))
        let shifted = try file(XCTUnwrap(DngTags.shiftedBaseline(Data(contentsOf: url), by: 1)))
        let image = try RawImage.open(data: Data(contentsOf: shifted))
        XCTAssertEqual(image.baselineExposure, 1.25, accuracy: 1e-3)
        image.close()
        XCTAssertEqual(DngTags.appData(shifted), block)
        XCTAssertTrue(LocationEraser.clear(url))
        XCTAssertEqual(DngTags.appData(url), block)
        if RawImage.hasDngSdk {
            let rewritten = try XCTUnwrap(DngPreview.rewrite(dng: Data(contentsOf: url), previewJpeg: nil, baselineExposureDelta: 1))
            let new = try file(rewritten)
            XCTAssertTrue(try DngTags.setAppData(block, in: new))
            XCTAssertEqual(DngTags.appData(new), block)
            _ = try pixels(new)
        }
    }

    /** Whatever happens to the copy, the shot's own file stays to the last bit, and nothing is left behind. */
    func testAFailureLeavesTheShotAsItWas() throws {
        struct FullDisk: Error {}
        let before = synthetic(), url = try file(before)
        func left() throws -> Int {
            try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path).filter { $0.hasPrefix("rb-dng-") }.count
        }
        let there = try left()
        XCTAssertThrowsError(try DngTags.setAppData(block, in: url) { _ in throw FullDisk() })
        XCTAssertEqual(try Data(contentsOf: url), before)
        func change(_ copy: URL, _ how: (inout Data) -> Void) throws {
            var d = try Data(contentsOf: copy)
            how(&d)
            try d.write(to: copy)
        }
        let damage: [(String, (inout Data) -> Void)] = [
            ("cut short", { $0.removeLast(20) }), ("a raw byte", { $0[before.count - 10] ^= 1 }), ("the header", { $0[4] ^= 0xff }),
            ("the block", { $0[before.count + 4] ^= 1 }), ("the new IFD", { $0[$0.count - 30] ^= 1 }), ("empty", { $0 = Data() }),
        ]
        for (name, how) in damage {
            XCTAssertFalse(try DngTags.setAppData(block, in: url) { try change($0, how) }, name)
            XCTAssertEqual(try Data(contentsOf: url), before, name)
        }
        XCTAssertThrowsError(try DngTags.setAppData(block, in: url) { try FileManager.default.removeItem(at: $0) })
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try left(), there)
        XCTAssertTrue(try DngTags.setAppData(block, in: url))
        XCTAssertEqual(try left(), there)
    }

    func testOtherFilesAreLeftAlone() throws {
        for data in [Data("not a photo at all".utf8), Data([0x49, 0x49, 42, 0, 200, 0, 0, 0, 1, 1]), SyntheticLinearDng.appendingDepthTrailer(to: synthetic())] {
            let url = try file(data)
            XCTAssertFalse(try DngTags.setAppData(block, in: url))
            XCTAssertEqual(try Data(contentsOf: url), data)
            XCTAssertNil(DngTags.appData(url))
        }
    }

    func testRealFiles() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".raw")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "dng" && $0.lastPathComponent.hasPrefix("IMG_") }
        if files.isEmpty { throw XCTSkip("no phone DNGs in .raw") }
        for f in files {
            print("DNG \(f.lastPathComponent)")
            try check(Data(contentsOf: f), f.lastPathComponent)
        }
    }
}
