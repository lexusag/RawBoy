import ImageIO
import XCTest
@testable import RawBoyEngine

/** What RawBoy Camera's editor keeps of a photo: every value of an edit, how the file renders, and the copy on disk. */
final class WorkingCopyTests: XCTestCase {
    /** A noisy Bayer raw as the camera writes one: a bright spot, colour and deep shadows. */
    private func bayer() -> Data {
        let w = 640, h = 480
        var seed: UInt64 = 7
        var px = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let u = Float(x) / Float(w), v = Float(y) / Float(h)
                var c = 20 + 1500 * u * v
                if (x + y) % 2 == 0 { c *= x % 2 == 0 ? 0.5 : 0.8 }
                if hypot(u - 0.7, v - 0.3) < 0.05 { c = 3600 }
                let noise = (Float(seed >> 40) / 16_777_216 - 0.5) * 30
                px[y * w + x] = UInt16(min(max(512 + c + noise, 0), 4095))
            }
        }
        return SyntheticBayerDng.build(width: w, height: h, pixels: px, white: 4095)
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rb-work-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /** Layer ids are made anew when read; everything else must come back. */
    private func withoutIds(_ p: DevelopParams) -> DevelopParams {
        var q = p
        for i in q.masks.indices { q.masks[i].id = "" }
        for i in q.leaks.indices { q.leaks[i].id = "" }
        for i in q.filmLeaks.indices { q.filmLeaks[i].id = "" }
        for i in q.flares.indices { q.flares[i].id = "" }
        for i in q.fx.indices { q.fx[i].id = "" }
        for i in q.censor.indices { q.censor[i].id = "" }
        for i in q.healSpots.indices { q.healSpots[i].id = "" }
        return q
    }

    func testFullStateKeepsEveryField() throws {
        DevelopFieldChanges.assertCoversEveryField()
        var file = DevelopParams()
        file.temperature = 4873.21
        file.tint = -3.7
        for (name, change) in DevelopFieldChanges.all where !["displaySource", "clipLevel"].contains(name) {
            var p = file
            p.film = "gold200"
            p.lut = "whatever"
            change(&p)
            let text = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: text) as? [String: Any])
            // Over other defaults than it was made from: nothing may lean on them.
            let back = try XCTUnwrap(Edits.decodeFull(json, defaults: DevelopParams()))
            XCTAssertEqual(withoutIds(back), withoutIds(p), name)
        }
    }

    func testBaselineShiftGivesTheOriginalPicture() throws {
        for little in [true, false] {
            // IFD0 with one tag, BaselineExposure = 1.25.
            func n(_ v: Int, _ bytes: Int) -> [UInt8] {
                let b = (0..<bytes).map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) }
                return little ? b : b.reversed()
            }
            let dng = Data((little ? [0x49, 0x49] : [0x4D, 0x4D]) + n(42, 2) + n(8, 4) + n(1, 2) + n(50730, 2) + n(10, 2) + n(1, 4)
                           + n(26, 4) + n(0, 4) + n(125, 4) + n(100, 4))
            let out = try XCTUnwrap(DngTags.shiftedBaseline(dng, by: -1))
            XCTAssertEqual(Array(out.suffix(8)), n(2500, 4) + n(10000, 4))
            XCTAssertEqual(out.prefix(26), dng.prefix(26))
        }
        XCTAssertNil(DngTags.shiftedBaseline(Data(repeating: 1, count: 40), by: 1))

        try XCTSkipUnless(RawImage.hasDngSdk, "built without the DNG SDK")
        let dng = bayer()
        XCTAssertFalse(DngTags.isLinearRaw(dng))
        XCTAssertFalse(DngTags.isLinearRaw(Data("not a raw".utf8)))
        let raised = try XCTUnwrap(DngPreview.rewrite(dng: dng, baselineExposureDelta: 1))
        let dir = folder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("raised.dng")
        try raised.write(to: url)
        var context = RenderContext()
        context.addedBaselineEv = 1
        let back = try context.open(url)
        defer { back.close() }
        let was = try RawImage.open(data: dng)
        defer { was.close() }
        XCTAssertEqual(back.baselineExposure, was.baselineExposure, accuracy: 0.0002)
    }

    /**
     * The gate for "as shot": a raw developed the way the camera's own develop does it (its decode, grain and local tone)
     * is the picture the editor's path exports from the saved file and the recorded params: the same bytes from the raw
     * itself, and within a hair from the DNG the camera rewrites for DR (BaselineExposure raised; the DNG SDK rounds the
     * colour tags as it writes).
     */
    @MainActor func testEditorExportsWhatTheCameraSaved() async throws {
        let raw = bayer()
        let dir = folder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var context = RenderContext()
        context.exactBlack = true
        context.blackPedestal = -1
        context.shadowGreyLow = 0.5
        context.shadowGreyHigh = 8
        context.grainSizeScale = 0.5
        context.grainStrength = 1.34
        context.localTone = 1

        // As CameraViewModel.developShot.
        let img = try RawImage.open(data: raw, exactBlack: true, blackPedestal: -1)
        img.desaturateShadows(low: 0.5, high: 8)
        let a = AutoAnalysis.analyze(img, label: "shot", noiseIsoScale: 4, fallbackIso: 100, detectSkin: false, meter: .centre(0.5), phoneAe: true)
        var params = StagedDevelopTests.cameraLike(a.autoBase)
        params.cropLeft = 0.1
        params.cropRight = 0.9
        let stock = try XCTUnwrap(FilmStocks.byId("portra400"))
        let shader = ShaderParams.from(params, asShot: a.defaults, lut: nil, lens: LensTransform(info: img.lens, params: params), base: a.base,
                                       bloomSources: a.bloom, skinMask: a.skin, grainSizeScale: 0.5, grainStrength: 1.34, film: try FilmStocks.load(stock))
        shader.localTone = LocalToneMap.build(base: a.base, strength: 1)
        XCTAssertNotNil(shader.localTone)
        let settings = ExportSettings(format: .tiff)
        let shot = try Exporter().export(img, sourceName: "shot", params: shader, settings: settings, naming: OutputNaming(suffix: "a"), directory: dir)
        img.close()
        let recorded = Edits.encodeFull(params)

        func edited(_ dng: Data, _ context: RenderContext, _ name: String) async throws -> URL {
            let file = dir.appendingPathComponent("\(name).dng")
            try dng.write(to: file)
            let session = PhotoSession(filmLoader: { _ in try FilmStocks.load(stock) }) { XCTFail($0) }
            defer { session.close() }
            let opened = try await session.open(file, context: context) { Edits.decodeFull(recorded, defaults: $0) ?? $0 }
            return try await session.export(opened.params, defaults: opened.defaults, sourceName: name, settings: settings,
                                            naming: OutputNaming(suffix: "b"), directory: dir) { _ in }
        }
        let same = try await edited(raw, context, "same")
        XCTAssertTrue(try Data(contentsOf: shot) == Data(contentsOf: same), "the editor's picture isn't the camera's")

        try XCTSkipUnless(RawImage.hasDngSdk, "built without the DNG SDK")
        context.addedBaselineEv = 1.5
        let raised = try await edited(XCTUnwrap(DngPreview.rewrite(dng: raw, baselineExposureDelta: 1.5)), context, "raised")
        let (x, y) = (try pixels(shot), try pixels(raised))
        XCTAssertEqual(x.count, y.count)
        let off = zip(x, y).map { abs(Int($0) - Int($1)) }
        // 8-bit levels; single pixels on the hard edge of the bright spot move by a few.
        XCTAssertLessThanOrEqual(off.max() ?? 0, 6)
        XCTAssertLessThan(Double(off.reduce(0, +)) / Double(off.count), 0.05)
    }

    private func pixels(_ file: URL) throws -> [UInt8] {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &out, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        try XCTUnwrap(context).draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return out
    }

    func testCacheRoundTripAndLimit() throws {
        let copy = StagedDevelopTests.photo(width: 200, height: 150)
        let size = 200 * 150 * 6
        let cache = WorkingCopyCache(dir: folder(), maxBytes: 5 * (size + 700_000))
        cache.put("a|1", copy)
        let back = try XCTUnwrap(cache.get("a|1", context: copy.context))
        XCTAssertEqual(back.preview.pixels, copy.preview.pixels)
        XCTAssertEqual(back.snapshot.base.pixels, copy.snapshot.base.pixels)
        XCTAssertEqual(back.defaults, copy.defaults)
        XCTAssertNil(cache.get("a|2", context: copy.context), "another version of the photo")
        var other = copy.context
        other.exactBlack = true
        XCTAssertNil(cache.get("a|1", context: other), "decoded another way")
        other = copy.context
        other.grainStrength = 3
        XCTAssertEqual(cache.get("a|1", context: other)?.context.grainStrength, 3, "grain doesn't touch the pixels")
        for i in 0..<12 { cache.put("b|\(i)", copy) }
        XCTAssertNil(cache.get("a|1", context: copy.context), "the oldest goes")
        XCTAssertNotNil(cache.get("b|11", context: copy.context))
    }
}
