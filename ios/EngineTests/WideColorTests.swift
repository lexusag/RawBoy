import CoreGraphics
import CryptoKit
import ImageIO
import Metal
import XCTest
@testable import RawBoyEngine

/**
 * Wide colour (`DevelopParams.wideColor`, shaders/film_form.glsl): photos without the mark must look as they always did, and
 * those with it must keep the colours sRGB can't hold, through looks and effects, into the file.
 */
final class WideColorTests: XCTestCase {
    /** A made-up photo in linear Rec.2020: rows of colours from grey to the edge of Rec.2020, each from dark to bright. */
    static func chart(width: Int = 384, height: Int = 288) -> WorkingCopy {
        let hues: [SIMD3<Float>] = [
            [1, 1, 1], [1, 0, 0], [1, 0.35, 0], [1, 0.8, 0], [0.3, 1, 0], [0, 1, 0.1], [0, 1, 0.9], [0, 0.3, 1], [0.1, 0, 1], [1, 0, 0.8],
        ]
        func image(_ w: Int, _ h: Int) -> PreviewImage {
            var px = [UInt16](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let row = min(y * hues.count / h, hues.count - 1), u = Float(x) / Float(w)
                    let purity = Float(Int(u * 4)) / 3, light = exp2(-5 + 6 * (u * 4).truncatingRemainder(dividingBy: 1))
                    let c = (SIMD3<Float>(repeating: 1 - purity) + hues[row] * purity) * light * 0.35
                    for k in 0..<3 { px[(y * w + x) * 3 + k] = Float16(c[k]).bitPattern }
                }
            }
            return PreviewImage(width: w, height: h, pixels: px, fullWidth: width, fullHeight: height)
        }
        let lens = LensInfo(lensName: "", width: width, height: height, sensorWidth: width, sensorHeight: height,
                            orientation: 1, warp: nil, vignette: nil, shading: nil, gainMapsApplied: 0)
        let snapshot = AnalysisSnapshot(base: image(256, 192), halo: image(256, 192), tail: BloomTail.scatter(image(64, 48)), lens: lens,
                                        iso: 100, temperature: 5500, tint: 0, displaySource: false, clipLevel: 1, cameraMetered: true,
                                        noise: .none, skin: nil, skinDone: false)
        return WorkingCopy(preview: image(width, height), snapshot: snapshot, context: RenderContext())
    }

    static func rendered(_ copy: WorkingCopy, _ p: DevelopParams, width: Int = 384, height: Int = 288) throws -> [UInt16] {
        let lut = try p.lut.map { try LutLoader.load($0) }
        let film = try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
        var out = [UInt16](repeating: 0, count: width * height * 4)
        try out.withUnsafeMutableBufferPointer {
            try OffscreenDeveloper(imageWidth: copy.preview.fullWidth, imageHeight: copy.preview.fullHeight)
                .renderPreview(copy.shaderParams(p, lut: lut, film: film), preview: copy.preview, width: width, height: height, output: $0.baseAddress!)
        }
        return out
    }

    static func lut(_ look: Look) -> String? {
        LookApplier.apply(DevelopParams(), look: look, strength: 100, adjust: .none, hasFace: false).lut
    }

    /** Looks, tone mappers, curves and effects a photo may be saved with. */
    static func looks(_ defaults: DevelopParams) -> [(name: String, params: DevelopParams)] {
        func with(_ change: (inout DevelopParams) -> Void) -> DevelopParams {
            var p = defaults
            change(&p)
            return p
        }
        var out: [(String, DevelopParams)] = [("plain", defaults), ("camera", StagedDevelopTests.cameraLike(defaults))]
        for look in Looks.all {
            guard let id = lut(look), !out.contains(where: { $0.1.lut == id }) else { continue }
            out.append((look.id, with { $0.lut = id; $0.lutAmount = 100 }))
        }
        out.append(("half lut", with { $0.lut = lut(Looks.redscale); $0.lutAmount = 50; $0.saturation = 20 }))
        out.append(("half film", with { $0.film = "velvia100"; $0.filmAmount = 50; $0.filmGrain = 0 }))
        for t in ToneMapper.allCases { out.append((t.key, with { $0.toneMapper = t; $0.saturation = 30 })) }
        out.append(("curves", with {
            $0.curves = ToneCurves.parse(["rgb": [[0, 0], [0.3, 0.2], [1, 1]], "b": [[0, 0.1], [1, 0.9]]] as [String: Any]) ?? .none
        }))
        out.append(("leak", with { $0.filmLeaks = [FilmLeaks.randomForCamera(aspect: 4 / 3, seed: 7, shortSideSprockets: false)] }))
        out.append(("mono", with { $0.monoFx = true; $0.lut = lut(Looks.trixSoft) }))
        out.append(("display", with { $0.whites = 10; $0.blacks = -10; $0.saturation = -100 }))
        return out
    }

    /** RAWBOY_GOLDEN=<folder>: writes the renders when the folder is empty, else compares with them (a change of the shader). */
    func testOldPhotosLookTheSame() throws {
        guard let path = ProcessInfo.processInfo.environment["RAWBOY_GOLDEN"] else { throw XCTSkip("no golden folder") }
        let dir = URL(fileURLWithPath: path)
        for (i, copy) in [Self.chart(), StagedDevelopTests.photo(width: 384, height: 288)].enumerated() {
            // Unmarked photos, and those with the marks of wide colour (stages 1b and 2 of the editor).
            let marked = Self.looks(copy.defaults).map { (name: "wide " + $0.name, params: Self.marked($0.params)) }
            for (name, p) in Self.looks(copy.defaults) + marked + Self.toned(copy.defaults) {
                let got = try Self.rendered(copy, p).withUnsafeBytes { Data($0) }
                let file = dir.appendingPathComponent("\(i)-" + name.replacingOccurrences(of: "/", with: "_") + ".raw")
                if let want = try? Data(contentsOf: file) {
                    if got != want {
                        let a = got.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, b = want.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
                        let most = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
                        // The compiler may order the arithmetic differently: a thousandth of the range is a quarter of an 8-bit level.
                        XCTAssertLessThanOrEqual(most, 65, "\(name): \(most) of 65535")
                        print("bench editor golden \(i) \(name): most \(most) of 65535")
                    }
                } else {
                    try got.write(to: file)
                    print("bench editor golden \(i) \(name): written")
                }
            }
        }
    }

    /** Edits made with the editor's levels and curves before it had the curves of Lab, on the photo and on layers. */
    private static func toned(_ p: DevelopParams) -> [(name: String, params: DevelopParams)] {
        let bend = [CurvePoint(0, 0.02), CurvePoint(0.3, 0.2), CurvePoint(0.7, 0.8), CurvePoint(1, 1)]
        var colors = Tone(), light = Tone(), all = Tone()
        colors[levels: .rgb] = LevelsSetting(black: 12, mid: 1.3, white: 235)
        colors[curve: .blue] = bend
        light[curve: .luma] = bend
        all[levels: .red] = LevelsSetting(outBlack: 10)
        all[levels: .luma] = LevelsSetting(black: 8, mid: 0.8)
        all[curve: .rgb] = bend
        all[curve: .luma] = [CurvePoint(0, 0.05), CurvePoint(1, 0.9)]
        var out: [(name: String, params: DevelopParams)] = []
        for (name, t) in [("colors", colors), ("light", light), ("all", all)] {
            for wide in [false, true] {
                var q = wide ? marked(p) : p
                q.tone = t
                out.append(("tone \(name)\(wide ? " wide" : "")", q))
                q.masks = [MaskLayer(id: "a", name: "a", shape: .radial(cx: 0.45, cy: 0.5, rx: 0.25, ry: 0.18, angle: 20, feather: 60), adjust: LayerAdjust(tone: all)),
                           MaskLayer(id: "b", name: "b", shape: .linear(x0: 0.5, y0: 0.2, x1: 0.5, y1: 0.7, curve: 20), adjust: LayerAdjust(exposure: 0.5, tone: light))]
                out.append(("layers \(name)\(wide ? " wide" : "")", q))
            }
        }
        return out
    }

    private static func marked(_ p: DevelopParams) -> DevelopParams {
        var w = wide(p, film: true)
        w.labSaturation = true
        return w
    }

    // MARK: - With the mark on

    private static let srgbToP3: [SIMD3<Double>] = [[0.8224619687, 0.0331941989, 0.0170826307], [0.1775380313, 0.9668058011, 0.0723974407], [0, 0, 0.9105199286]]
    private static let p3ToSrgb: [SIMD3<Double>] = [[1.2249401763, -0.0420569547, -0.0196375546], [-0.2249401763, 1.0420569547, -0.0786360456], [0, 0, 1.0982736001]]
    private static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private static func encode(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    private static func mul(_ m: [SIMD3<Double>], _ c: SIMD3<Double>) -> SIMD3<Double> { m[0] * c.x + m[1] * c.y + m[2] * c.z }
    private static func pixel(_ a: [UInt16], _ i: Int) -> SIMD3<Double> {
        func value(_ c: Int) -> Double { decode(Double(a[i * 4 + c]) / 65535) }
        return SIMD3<Double>(value(0), value(1), value(2))
    }

    private static func wide(_ p: DevelopParams, film: Bool = false) -> DevelopParams {
        var w = p
        w.wideColor = true
        w.wideFilm = film
        return w
    }

    func testColoursSrgbHoldsLookTheSame() throws {
        let copy = Self.chart()
        let before = try Self.rendered(copy, copy.defaults)
        // What the narrowing left alone: at most 0.7 of the way from grey to sRGB's edge.
        let inside = (0..<before.count / 4).filter {
            let c = Self.pixel(before, $0)
            return c.max() > 0 && (c.max() - c.min()) / c.max() < 0.7
        }
        XCTAssertGreaterThan(inside.count, before.count / 4 / 5)
        for (name, p) in Self.looks(copy.defaults) where !["half film", "curves", "leak", "camera"].contains(name) && p.saturation == 0 && p.toneMapper == .agx {
            let old = try Self.rendered(copy, p), new = try Self.rendered(copy, Self.wide(p))
            if ShaderParams.isMono(p) { XCTAssertEqual(old, new, name); continue }
            var most = 0.0
            for i in inside {
                let want = Self.mul(Self.srgbToP3, Self.pixel(old, i))
                for k in 0..<3 { most = max(most, abs(Self.encode(want[k]) - Double(new[i * 4 + k]) / 65535)) }
            }
            print(String(format: "bench editor wide %@: colours inside sRGB moved at most %.2f of 255", name, most * 255))
            XCTAssertLessThan(most * 255, 1.5, name)
        }
    }

    /** Share of the pixels outside sRGB, and how the picture changed on the whole. */
    private func outside(_ px: [UInt16]) -> Double {
        let n = px.count / 4
        return Double((0..<n).filter { Self.mul(Self.p3ToSrgb, Self.pixel(px, $0)).min() < -0.004 }.count) / Double(n)
    }

    func testColoursOutsideSrgbSurviveLooksCurvesAndEffects() throws {
        let copy = Self.chart()
        let plain = try Self.rendered(copy, copy.defaults)
        for (name, p) in Self.looks(copy.defaults) where !ShaderParams.isMono(p) && p.saturation > -100 && name != "camera" && p.film == nil {
            let old = try Self.rendered(copy, p), new = try Self.rendered(copy, Self.wide(p))
            let share = outside(new)
            // How much colour the pixels have that sRGB had narrowed, against the old picture (some looks mute every colour).
            var was = 0.0, now = 0.0, turn = 0.0
            for i in 0..<old.count / 4 {
                let a = Self.pixel(plain, i)
                guard a.max() > 0.02, (a.max() - a.min()) / a.max() > 0.9 else { continue }
                let o = Self.mul(Self.srgbToP3, Self.pixel(old, i)), n = Self.pixel(new, i)
                was += o.max() - o.min()
                now += n.max() - n.min()
                // The LUT's own hue must not turn with the narrowing's (degrees across the grey axis).
                func across(_ c: SIMD3<Double>) -> (Double, Double) { ((2 * c.x - c.y - c.z) / 6.0.squareRoot(), (c.y - c.z) / 2.0.squareRoot()) }
                let (ax, ay) = across(o), (bx, by) = across(n)
                if hypot(ax, ay) > 0.08 { turn = max(turn, abs(atan2(ax * by - ay * bx, ax * bx + ay * by)) * 180 / .pi) }
            }
            if ["unseen", "redscale", "redscalev2", "violetdust"].contains(name) {
                print(String(format: "bench editor hue %@: turned at most %.1f degrees", name, turn))
                XCTAssertLessThan(turn, 15, name)
            }
            print(String(format: "bench editor wide %@: %.1f%% of the chart outside sRGB, saturated colours x%.3f", name, share * 100, now / was))
            XCTAssertGreaterThan(now / was, 1.01, name)
            if !["moviegreenv2", "lagoon", "violetdust", "unseen", "leak"].contains(name) { XCTAssertGreaterThan(share, 0.03, name) }
        }
    }

    func testGreysStayGreyAndBlackAndWhiteIsUntouched() throws {
        let copy = Self.chart()
        var mono = copy.defaults
        mono.monoFx = true
        mono.lut = Self.lut(Looks.trixSoft)
        XCTAssertEqual(try Self.rendered(copy, mono), try Self.rendered(copy, Self.wide(mono)))
        XCTAssertEqual(copy.shaderParams(Self.wide(mono), lut: nil, film: nil).wide, 0)
        // A mono LUT below full strength still greys its part: saturation -100 leaves no colour at all.
        var grey = copy.defaults
        grey.saturation = -100
        grey.lut = Self.lut(Looks.trixSoft)
        grey.lutAmount = 60
        let px = try Self.rendered(copy, Self.wide(grey))
        var most = 0
        for i in 0..<px.count / 4 {
            let c: [Int] = [Int(px[i * 4]), Int(px[i * 4 + 1]), Int(px[i * 4 + 2])]
            most = max(most, c.max()! - c.min()!)
        }
        XCTAssertLessThan(most, 200, "of 65535")
        // The chart's grey row through the plain develop.
        let plain = try Self.rendered(copy, Self.wide(copy.defaults))
        for i in 0..<384 * 20 {
            XCTAssertLessThan(abs(Int(plain[i * 4]) - Int(plain[i * 4 + 1])), 200)
            XCTAssertLessThan(abs(Int(plain[i * 4 + 2]) - Int(plain[i * 4 + 1])), 200)
        }
    }

    /** Smooth ramps from grey to Rec.2020's edge must stay smooth: no steps the sRGB picture didn't have. */
    func testRampsStaySmooth() throws {
        let w = 1024, hues: [SIMD3<Float>] = [[1, 0, 0], [1, 0.4, 0], [0.2, 1, 0], [0, 1, 0.1], [0, 1, 1], [0, 0.1, 1], [0.5, 0, 1], [1, 0, 0.6]]
        let h = hues.count * 8
        var px = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w {
            let u = Float(x) / Float(w - 1)
            let c = (SIMD3<Float>(repeating: 1 - u) + hues[y / 8] * u) * 0.3
            for k in 0..<3 { px[(y * w + x) * 3 + k] = Float16(c[k]).bitPattern }
        } }
        let chart = Self.chart(width: w, height: h)
        let copy = WorkingCopy(preview: PreviewImage(width: w, height: h, pixels: px, fullWidth: w, fullHeight: h), snapshot: chart.snapshot, context: RenderContext())
        func roughest(_ p: DevelopParams) throws -> Double {
            let out = try Self.rendered(copy, p, width: w, height: h)
            var most = 0
            for y in stride(from: 4, to: h, by: 8) { for x in 1..<w - 1 { for k in 0..<3 {
                let i = (y * w + x) * 4 + k
                most = max(most, abs(Int(out[i - 4]) - 2 * Int(out[i]) + Int(out[i + 4])))
            } } }
            return Double(most) / 257
        }
        for (name, p) in Self.looks(copy.defaults) where p.saturation == 0 && !["camera", "leak"].contains(name) && !ShaderParams.isMono(p) {
            let before = try roughest(p), after = try roughest(Self.wide(p))
            print(String(format: "bench editor ramp %@: bend %.2f of 255 in sRGB, %.2f wide", name, before, after))
            XCTAssertLessThan(after, max(before * 1.6, 1.7), name)
        }
    }

    func testPreviewExportAndStagedAgree() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        for (name, p) in Self.looks(copy.defaults) where ["plain", "camera", "redscale", "half film", "half lut", "curves", "leak"].contains(name) {
            var w = Self.wide(p, film: true)
            w.saturation += 25
            w.labSaturation = true
            w.temperature += 900
            w.tint -= 12
            let film = try w.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
            let params = copy.shaderParams(w, lut: try w.lut.map { try LutLoader.load($0) }, film: film)
            let single = StagedDevelopTests.Canvas(copy, staged: false, width: 320, height: 240)
            let staged = StagedDevelopTests.Canvas(copy, staged: true, width: 320, height: 240)
            single.renderer.frameWidth = 0
            staged.renderer.frameWidth = 0
            let want = single.draw(params)
            for _ in 0..<3 { XCTAssertLessThanOrEqual(zip(staged.draw(params), want).map { abs(Int($0) - Int($1)) }.max()!, 2, name) }
            var file = [UInt16](repeating: 0, count: 320 * 240 * 4)
            try file.withUnsafeMutableBufferPointer {
                try OffscreenDeveloper(imageWidth: 320, imageHeight: 240).renderPreview(params, preview: copy.preview, width: 320, height: 240, output: $0.baseAddress!)
            }
            func off(_ picture: [UInt8]) -> [Int] {
                var all: [Int] = []
                for i in 0..<320 * 240 {
                    for k in 0..<3 {
                        let want = (Int(file[i * 4 + k]) + 128) / 257
                        all.append(abs(Int(picture[i * 4 + 2 - k]) - want))
                    }
                }
                return all.sorted()
            }
            // The export denoises in whole floats; a renderer that does too gives the same picture.
            let exact = StagedDevelopTests.Canvas(copy, staged: false, width: 320, height: 240, half: false)
            exact.renderer.frameWidth = 0
            XCTAssertLessThanOrEqual(off(exact.draw(params)).last!, 2, "\(name): the export differs from the preview")
            // The editor's half floats show in single deep, strongly coloured pixels only.
            let half = off(want), mean = Double(half.reduce(0, +)) / Double(half.count)
            print("bench editor half floats against the export, \(name): mean \(mean), p99.9 \(half[half.count * 999 / 1000]), max \(half.last!) of 255")
            XCTAssertLessThan(mean, 0.3, name)
            XCTAssertLessThanOrEqual(half[half.count * 999 / 1000], 2, name)
        }
    }

    // MARK: - Files

    /** A display picture of saturated bars; more Saturation takes them out of sRGB. */
    private func barsFile() throws -> URL {
        let w = 256, h = 192
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        let bars: [[UInt8]] = [[230, 20, 20], [240, 130, 10], [30, 210, 30], [20, 200, 200], [30, 40, 230], [210, 30, 190], [128, 128, 128], [250, 250, 250]]
        for y in 0..<h { for x in 0..<w { for k in 0..<3 { rgba[(y * w + x) * 4 + k] = bars[x * bars.count / w][k] } } }
        let url = ProcessScratch.temporary.appendingPathComponent("bars-\(UUID().uuidString).png")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try ThumbnailRenderer.cgImage(rgba, w, h), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    func testFilesCarryTheProfileAndTheColour() throws {
        let source = try barsFile()
        defer { try? FileManager.default.removeItem(at: source) }
        let image = try RawImage.open(url: source)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        var p = Self.wide(copy.defaults)
        p.saturation = 60
        let cases: [(String, ExportSettings)] = [
            ("jpegli", ExportSettings(format: .jpeg, jpegQuality: 98, jpegEncoder: .jpegli)), ("system", ExportSettings(format: .jpeg, jpegQuality: 98)),
            ("heic", ExportSettings(format: .heic, jpegQuality: 98)), ("png", ExportSettings(format: .png)), ("tiff8", ExportSettings(format: .tiff, tiffBits: 8)), ("tiff16", ExportSettings(format: .tiff)),
        ]
        for (name, settings) in cases {
            for color in ExportColor.allCases {
                for marked in [true, false] {
                    var q = p
                    q.wideColor = marked
                    var s = settings
                    s.color = color
                    let url = try Exporter().export(image, sourceName: "bars", params: copy.shaderParams(q, lut: nil, film: nil), settings: s,
                                                    naming: OutputNaming(suffix: "\(name)-\(color.rawValue)-\(marked)"))
                    defer { try? FileManager.default.removeItem(at: url) }
                    let read = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
                    let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(read, 0, nil))
                    let isP3 = marked && color == .displayP3, label = "\(name) \(color) marked \(marked)"
                    XCTAssertEqual(cg.colorSpace?.name == CGColorSpace.displayP3, isP3, "\(label): \(String(describing: cg.colorSpace))")
                    let props = CGImageSourceCopyPropertiesAtIndex(read, 0, nil) as? [CFString: Any]
                    let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
                    XCTAssertEqual(exif?[kCGImagePropertyExifColorSpace] as? Int, isP3 ? 65535 : 1, label)
                    // The first bar in extended sRGB: red beyond 1 or the others below 0 is a colour sRGB can't hold.
                    var out = [Float](repeating: 0, count: cg.width * cg.height * 4)
                    let made = out.withUnsafeMutableBytes { raw -> Bool in
                        guard let c = CGContext(data: raw.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 32, bytesPerRow: cg.width * 16,
                                                space: CGColorSpace(name: CGColorSpace.extendedSRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                        else { return false }
                        c.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                        return true
                    }
                    XCTAssertTrue(made)
                    let at = (cg.height / 2 * cg.width + 16) * 4, grey = (cg.height / 2 * cg.width + 208) * 4
                    if isP3 { XCTAssertLessThan(out[at + 1], -0.05, label) } else { XCTAssertGreaterThan(out[at + 1], -0.02, label) }
                    XCTAssertEqual(out[grey], out[grey + 1], accuracy: 0.012, label)
                    XCTAssertEqual(out[grey], out[grey + 2], accuracy: 0.012, label)
                }
            }
        }
        // A DNG's preview has no profile, so it is always sRGB.
        let shader = copy.shaderParams(p, lut: nil, film: nil), settings = ExportSettings(format: .jpeg, jpegEncoder: .jpegli)
        let preview = try Exporter().exportJpegData(image, params: shader, settings: settings)
        let cg = try XCTUnwrap(CGImageSourceCreateWithData(preview as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertNotEqual(cg.colorSpace?.name, CGColorSpace.displayP3)
    }

    // MARK: - The film's own table

    static let filmTables = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("luts/spektrafilm_p3")

    static func wideFilm(_ stock: FilmStock) throws -> FilmData {
        let plain = try FilmStocks.load(stock)
        let print = try LutLoader.parseCube(stock.printP3Id, Data(contentsOf: filmTables.appendingPathComponent(stock.printLut)))
        return FilmData(stock: stock, film: plain.film, print: plain.print, printP3: print)
    }

    func testFilmTables() throws {
        let copy = Self.chart()
        for stock in try FilmStocks.all() {
            var p = copy.defaults
            p.film = stock.id
            p.filmGrain = 0
            func render(_ p: DevelopParams, _ f: FilmData) throws -> [UInt16] {
                var out = [UInt16](repeating: 0, count: 384 * 288 * 4)
                try out.withUnsafeMutableBufferPointer {
                    try OffscreenDeveloper(imageWidth: 384, imageHeight: 288).renderPreview(copy.shaderParams(p, lut: nil, film: f), preview: copy.preview, width: 384, height: 288, output: $0.baseAddress!)
                }
                return out
            }
            let data = try Self.wideFilm(stock)
            let old = try render(p, data), converted = try render(Self.wide(p), data), made = try render(Self.wide(p, film: true), data)
            var most = 0.0, moved = 0.0
            for i in 0..<old.count / 4 {
                let want = Self.mul(Self.srgbToP3, Self.pixel(old, i))
                for k in 0..<3 {
                    most = max(most, abs(Self.encode(want[k]) - Double(converted[i * 4 + k]) / 65535))
                    moved += abs(Double(made[i * 4 + k]) - Double(converted[i * 4 + k])) / 65535
                }
            }
            print(String(format: "bench editor film %@: sRGB table in P3 moves %.2f of 255; the P3 table on average %.2f, %.1f%% of the chart outside sRGB", stock.id,
                         most * 255, moved / Double(old.count / 4 * 3) * 255, outside(made) * 100))
            XCTAssertLessThan(most * 255, 1, stock.id)
            XCTAssertGreaterThan(outside(made), 0.01, stock.id)
        }
    }

    // MARK: - The mark

    func testMarkIsKeptWithTheEditsAndMissingMeansOld() throws {
        var p = DevelopParams()
        XCTAssertNil(Edits.encodeFull(p)["wideColor"])
        XCTAssertFalse(try XCTUnwrap(Edits.decodeFull(Edits.encodeFull(p), defaults: Self.wide(p, film: true))).wideColor)
        p.wideColor = true
        p.wideFilm = true
        let back = try XCTUnwrap(Edits.decodeFull(Edits.encodeFull(p), defaults: DevelopParams()))
        XCTAssertTrue(back.wideColor && back.wideFilm)
    }

    /**
     * RAWBOY_WIDE_OUT=<folder>: pictures to look at, each with the old way, wide, and (films) the P3 table side by side: the
     * chart, and the raws named in RAWBOY_WIDE_RAWS (paths, colon separated).
     */
    func testComparisonPictures() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["RAWBOY_WIDE_OUT"] else { throw XCTSkip("no output folder") }
        var copies: [(String, WorkingCopy, DevelopParams)] = []
        let chart = Self.chart(width: 768, height: 480)
        copies.append(("chart", chart, chart.defaults))
        for path in (env["RAWBOY_WIDE_RAWS"] ?? "").split(separator: ":").map(String.init) {
            let image = try RawImage.open(url: URL(fileURLWithPath: path))
            defer { image.close() }
            let copy = WorkingCopy(image, context: RenderContext())
            let auto = copy.analyze(noiseIsoScale: 1, meter: .centre(0.5)).autoBase
            copies.append(((path as NSString).lastPathComponent, copy, auto))
        }
        let renderer = ThumbnailRenderer()
        for (file, copy, start) in copies {
            var cases: [(String, DevelopParams, FilmData?)] = [("plain", start, nil)]
            for look in [Looks.redscale, Looks.redscaleV2, Looks.movieGreen, Looks.violetDust, Looks.unseen, Looks.velvia50] {
                var p = start
                p.lut = Self.lut(look)
                p.lutAmount = 100
                cases.append((look.id, p, nil))
            }
            for id in (env["RAWBOY_WIDE_FILMS"] ?? "portra400,velvia100,vision250d").split(separator: ",").map(String.init) {
                var p = start
                p.film = id
                p.filmGrain = 0
                cases.append(("film " + id, p, try Self.wideFilm(XCTUnwrap(FilmStocks.byId(id)))))
            }
            for (name, p, film) in cases {
                let lut = try p.lut.map { try LutLoader.load($0) }
                for (way, q) in [("a-old", p), ("b-wide", Self.wide(p))] + (film == nil ? [] : [("c-table", Self.wide(p, film: true))]) {
                    let cg = try await copy.image(q, lut: lut, film: film, maxDimension: 900, renderer: renderer)
                    let url = URL(fileURLWithPath: out).appendingPathComponent("\(file)-\(name)-\(way).png")
                    let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
                    CGImageDestinationAddImage(dest, cg, nil)
                    XCTAssertTrue(CGImageDestinationFinalize(dest))
                }
            }
        }
    }

    /** The gallery's edited picture is written by ImageIO from the thumbnail's CGImage: its colours have to stay Display P3. */
    func testJpegOfAWidePictureKeepsItsProfile() throws {
        let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: ColorProfiles.displayP3,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(colorSpace: ColorProfiles.displayP3, components: [1, 0, 0, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let data = NSMutableData()
        let d = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(d))
        let back = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(data, nil)!, 0, nil)!
        XCTAssertEqual(back.colorSpace?.name, CGColorSpace.displayP3)
    }
}
