import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import RawBoyEngine

/**
 * RawBoy Camera's packed LUTs against the .cube files they are made from. Needs the packed copy first:
 * `python3 ios/luts/pack_luts.py luts ios/build/test-packed-luts`.
 */
final class PackedLutTests: XCTestCase {
    private static let iosDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    private static let cubes = iosDir.deletingLastPathComponent().appendingPathComponent("luts")
    private static let packed = iosDir.appendingPathComponent("build/test-packed-luts")

    private func pairs() throws -> [(String, LutData, LutData)] {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.packed.path), "run ios/luts/pack_luts.py first")
        let names = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.cubes.path))
            .compactMap { $0 as? String }.filter { $0.hasSuffix(".cube") }.sorted()
        XCTAssertGreaterThan(names.count, 40)
        return try names.map { name in
            let text = try Data(contentsOf: Self.cubes.appendingPathComponent(name))
            let small = try Data(contentsOf: Self.packed.appendingPathComponent(name))
            XCTAssertLessThan(small.count, text.count / 3, name)
            return (name, try LutLoader.parseCube(name, text), try LutLoader.unpack(name, small))
        }
    }

    func testValuesMatchTheCubes() throws {
        var worst: Float = 0
        for (name, a, b) in try pairs() {
            XCTAssertEqual(a.size, b.size, name)
            XCTAssertEqual(a.data.count, b.data.count, name)
            for (x, y) in zip(a.data, b.data) { worst = max(worst, abs(x - y)) }
        }
        print("packed LUT worst value difference:", worst)
        XCTAssertLessThan(worst, 1 / 20000)
    }

    /** A colour chart without people, developed with every look LUT from both forms. */
    func testRendersMatchTheCubes() async throws {
        let luts = try pairs()
        let w = 768, h = 512
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                rgba[i] = UInt8(x * 255 / (w - 1))
                rgba[i + 1] = UInt8(y * 255 / (h - 1))
                rgba[i + 2] = UInt8((x / 96 + y / 128 * 8) * 255 / 31)
            }
        }
        let chart = try XCTUnwrap(rgba.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chart.png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, chart, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let image = try RawImage.open(url: url)
        defer { image.close() }
        let preview = image.createPreview(maxDimension: 768)
        let base = image.createPreview(maxDimension: 512)
        let defaults = RenderTests.asShotDefaults(image)
        let renderer = ThumbnailRenderer()
        func pixels(_ lut: LutData) async throws -> [UInt8] {
            var p = defaults
            p.lut = "asset:luts/x.cube"
            p.lutAmount = 100
            let lens = LensTransform(info: image.lens, params: p)
            let params = ShaderParams.from(p, asShot: defaults, lut: lut, lens: lens, base: base, bloomSources: nil,
                                           skinMask: nil)
            let cg = try await renderer.render(params, preview: preview, maxDimension: 768)
            var out = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            out.withUnsafeMutableBytes { buf in
                CGContext(data: buf.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8,
                          bytesPerRow: cg.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                    .draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            }
            return out
        }

        var worst = 0, changed = 0, total = 0
        for (name, a, b) in luts {
            let x = try await pixels(a), y = try await pixels(b)
            XCTAssertEqual(x.count, y.count, name)
            for (p, q) in zip(x, y) where p != q {
                changed += 1
                worst = max(worst, abs(Int(p) - Int(q)))
            }
            total += x.count
        }
        print("packed LUT render: worst", worst, "levels of 255; differing values", changed, "of", total)
        XCTAssertLessThanOrEqual(worst, 1)
    }
}
