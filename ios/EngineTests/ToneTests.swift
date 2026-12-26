import CoreGraphics
import XCTest
@testable import RawBoyEngine

/** Levels and curves of the photo editor (`DevelopParams.tone`): the shader against the same sums done here, the file, the graphs. */
final class ToneTests: XCTestCase {
    private func rendered(_ copy: WorkingCopy, _ p: DevelopParams) throws -> [UInt16] { try WideColorTests.rendered(copy, p) }

    private func with(_ p: DevelopParams, wide: Bool, _ change: (inout Tone) -> Void) -> DevelopParams {
        var q = p
        q.wideColor = wide
        change(&q.tone)
        return q
    }

    /** The largest distance (of 255) between a picture and what [expected] makes of the one without tone. */
    private func furthest(_ got: [UInt16], _ plain: [UInt16], _ expected: (Int, Float) -> Float) -> Float {
        var most: Float = 0
        for i in 0..<plain.count / 4 {
            for k in 0..<3 { most = max(most, abs(Float(got[i * 4 + k]) / 65535 - expected(k, Float(plain[i * 4 + k]) / 65535))) }
        }
        return most * 255
    }

    private static let bend = [CurvePoint(0, 0), CurvePoint(0.25, 0.15), CurvePoint(0.7, 0.8), CurvePoint(1, 1)]

    func testNothingSetIsTheSamePicture() throws {
        XCTAssertNil(ToneTable(.none))
        // A point on the straight line changes nothing, but it is an edit: it stays where it was put.
        var straight = Tone()
        straight[curve: .red] = [CurvePoint(0, 0), CurvePoint(0.5, 0.5), CurvePoint(1, 1)]
        XCTAssertNil(ToneTable(straight))
        XCTAssertFalse(straight.isIdentity)
        let copy = WideColorTests.chart()
        for wide in [false, true] {
            let plain = try rendered(copy, with(copy.defaults, wide: wide) { _ in })
            XCTAssertEqual(try rendered(copy, with(copy.defaults, wide: wide) { $0 = straight }), plain)
        }
    }

    func testLevelsAndCurvesInOrder() throws {
        let copy = WideColorTests.chart()
        let all = LevelsSetting(black: 20, mid: 1.4, white: 230, outBlack: 8, outWhite: 250), red = LevelsSetting(black: 5, mid: 0.8)
        let blue = [CurvePoint(0, 0.1), CurvePoint(1, 0.9)]
        for wide in [false, true] {
            let plain = try rendered(copy, with(copy.defaults, wide: wide) { _ in })
            let levels = try rendered(copy, with(copy.defaults, wide: wide) { $0[levels: .rgb] = all; $0[levels: .red] = red })
            XCTAssertLessThan(furthest(levels, plain) { k, v in k == 0 ? red.apply(all.apply(v)) : all.apply(v) }, 0.5)
            let both = try rendered(copy, with(copy.defaults, wide: wide) {
                $0[levels: .rgb] = all
                $0[curve: .rgb] = Self.bend
                $0[curve: .blue] = blue
            })
            XCTAssertLessThan(furthest(both, plain) { k, v in
                let c = ToneCurves.evaluate(Self.bend, all.apply(v))
                return k == 2 ? ToneCurves.evaluate(blue, c) : c
            }, 0.5)
        }
    }

    /** Levels of the lightness between the channels' levels and curves: four steps instead of one table. */
    func testLightnessStandsBetweenLevelsAndCurves() throws {
        let copy = WideColorTests.chart()
        let red = LevelsSetting(outWhite: 200), light = LevelsSetting(mid: 1.5)
        let first = with(copy.defaults, wide: true) { $0[levels: .red] = red; $0[levels: .luma] = light }
        let step = try rendered(copy, first)
        let all = try rendered(copy, with(first, wide: true) { $0[curve: .rgb] = Self.bend })
        XCTAssertLessThan(furthest(all, step) { _, v in ToneCurves.evaluate(Self.bend, v) }, 0.3)
    }

    private static func hueAndLight(_ px: [UInt16], _ i: Int, p3: Bool) -> (light: Float, a: Float, b: Float) {
        func decode(_ v: UInt16) -> Double { let x = Double(v) / 65535; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let c = SIMD3(decode(px[i * 4]), decode(px[i * 4 + 1]), decode(px[i * 4 + 2]))
        let m: [SIMD3<Double>] = p3
            ? [[0.48137985, 0.46211837, 0.05650178], [0.22883194, 0.65321681, 0.11795124], [0.08394576, 0.22416527, 0.69188898]]
            : [[0.41222147, 0.53633254, 0.05144599], [0.21190350, 0.68069955, 0.10739696], [0.08830246, 0.28171884, 0.62997870]]
        let l = cbrt((m[0] * c).sum()), n = cbrt((m[1] * c).sum()), s = cbrt((m[2] * c).sum())
        return (Float(0.2104542553 * l + 0.7936177850 * n - 0.0040720403 * s), Float(1.9779984951 * l - 2.4285922050 * n + 0.4505937099 * s),
                Float(0.0259040371 * l + 0.7827717662 * n - 0.8086757660 * s))
    }

    func testLightnessKeepsTheHue() throws {
        let copy = StagedDevelopTests.photo(width: 384, height: 288)
        for wide in [false, true] {
            let plain = try rendered(copy, with(copy.defaults, wide: wide) { _ in })
            let got = try rendered(copy, with(copy.defaults, wide: wide) { $0[curve: .luma] = Self.bend })
            var turn: Float = 0, off: Float = 0, hues = 0, lights = 0
            for i in stride(from: 0, to: plain.count / 4, by: 7) {
                let was = Self.hueAndLight(plain, i, p3: wide), now = Self.hueAndLight(got, i, p3: wide)
                if hypot(was.a, was.b) > 0.04, hypot(now.a, now.b) > 0.03 {
                    hues += 1
                    turn = max(turn, abs(atan2(was.a * now.b - was.b * now.a, was.a * now.a + was.b * now.b)) * 180 / .pi)
                }
                // The lightness as the grey that has it, through the curve.
                func grey(_ l: Float) -> Float { let v = l * l * l; return v <= 0.0031308 ? v * 12.92 : 1.055 * powf(v, 1 / 2.4) - 0.055 }
                let edge = (0..<3).contains { got[i * 4 + $0] < 400 || got[i * 4 + $0] > 65100 }
                if !edge {
                    lights += 1
                    off = max(off, abs(grey(now.light) - ToneCurves.evaluate(Self.bend, grey(was.light))))
                }
            }
            print(String(format: "bench editor tone luma wide %d: hue turned %.2f degrees (%d pixels), lightness off %.3f of 255 (%d)", wide ? 1 : 0, turn, hues, off * 255, lights))
            XCTAssertGreaterThan(min(hues, lights), 3000)
            XCTAssertLessThan(turn, 2)
            XCTAssertLessThan(off * 255, 1)
        }
        // Greys: the lightness curve is the RGB curve.
        let chart = WideColorTests.chart()
        let rgb = try rendered(chart, with(chart.defaults, wide: true) { $0[curve: .rgb] = Self.bend })
        let luma = try rendered(chart, with(chart.defaults, wide: true) { $0[curve: .luma] = Self.bend })
        for i in 0..<384 * 20 { for k in 0..<3 { XCTAssertLessThan(abs(Int(rgb[i * 4 + k]) - Int(luma[i * 4 + k])), 200) } }
    }

    /** No steps in a smooth ramp, and no colour that isn't a number at the edges of the gamut. */
    func testStrongSettingsStaySmoothAndInRange() throws {
        let copy = WideColorTests.chart()
        for c in ToneChannel.allCases {
            let px = try rendered(copy, with(copy.defaults, wide: true) {
                $0[levels: c] = LevelsSetting(black: 60, mid: 3, white: 180)
                $0[curve: c] = [CurvePoint(0, 1), CurvePoint(0.5, 0.2), CurvePoint(1, 0)]
            })
            XCTAssertGreaterThan(Set(px).count, 100, c.rawValue)
        }
        let table = try XCTUnwrap(ToneTable({ var t = Tone(); t[curve: .rgb] = Self.bend; return t }()))
        for i in 1..<ToneTable.size { XCTAssertLessThan(abs(table.data[i * 4] - table.data[i * 4 - 4]), 0.004) }
    }

    // MARK: - The curves of Lab

    /** Of a or b: from grey outwards everything is [k] times as far, up to the ends of the everyday colours. */
    private static func spread(_ k: Float) -> [CurvePoint] {
        [CurvePoint(0, 0), CurvePoint(0.35, 0.5 - 0.15 * k), CurvePoint(0.5, 0.5), CurvePoint(0.65, 0.5 + 0.15 * k), CurvePoint(1, 1)]
    }

    func testLabCurvesMoveColoursAndLeaveGreys() throws {
        let chart = WideColorTests.chart(), copy = StagedDevelopTests.photo(width: 384, height: 288)
        let shifted = [CurvePoint(0, 0.04), CurvePoint(0.5, 0.52), CurvePoint(1, 1)]
        for wide in [false, true] {
            let greys = try rendered(chart, with(chart.defaults, wide: wide) { $0[curve: .labA] = Self.spread(1.8); $0[curve: .labB] = Self.spread(0.3) })
            let were = try rendered(chart, with(chart.defaults, wide: wide) { _ in })
            for i in 0..<384 * 20 { for k in 0..<3 { XCTAssertLessThan(abs(Int(greys[i * 4 + k]) - Int(were[i * 4 + k])), 90, "locked grey stays") } }

            let plain = try rendered(copy, with(copy.defaults, wide: wide) { _ in })
            for (name, a, b) in [("wider", Self.spread(1.3), Self.spread(0.6)), ("shifted", shifted, ToneChannel.labB.identity)] {
                let got = try rendered(copy, with(copy.defaults, wide: wide) { $0[curve: .labA] = a; $0[curve: .labB] = b })
                var off: Float = 0, light: Float = 0, n = 0
                for i in stride(from: 0, to: plain.count / 4, by: 7) {
                    // Colours far enough from the edge of what the picture holds, on both sides, that nothing is held back.
                    func inside(_ px: [UInt16]) -> Bool { (0..<3).allSatisfy { px[i * 4 + $0] > 16000 && px[i * 4 + $0] < 52000 } }
                    guard inside(plain), inside(got) else { continue }
                    let was = Self.hueAndLight(plain, i, p3: wide), now = Self.hueAndLight(got, i, p3: wide)
                    n += 1
                    off = max(off, abs(Tone.place(now.a) - ToneCurves.evaluate(a, Tone.place(was.a))), abs(Tone.place(now.b) - ToneCurves.evaluate(b, Tone.place(was.b))))
                    light = max(light, abs(now.light - was.light))
                }
                print(String(format: "bench editor lab %@ wide %d: off %.5f, lightness %.5f (%d pixels)", name, wide ? 1 : 0, off, light, n))
                XCTAssertGreaterThan(n, 500)
                XCTAssertLessThan(off, 0.002)
                XCTAssertLessThan(light, 0.002)
            }
        }
    }

    /** Colours pushed too far keep their hue and lightness, and none is cut off channel by channel. */
    func testStrongLabKeepsHueAndLight() throws {
        let copy = StagedDevelopTests.photo(width: 384, height: 288)
        for wide in [false, true] {
            let plain = try rendered(copy, with(copy.defaults, wide: wide) { _ in })
            let got = try rendered(copy, with(copy.defaults, wide: wide) { $0[curve: .labA] = Self.spread(3); $0[curve: .labB] = Self.spread(3) })
            var turn: Float = 0, light: Float = 0, n = 0
            for i in stride(from: 0, to: plain.count / 4, by: 7) {
                let was = Self.hueAndLight(plain, i, p3: wide), now = Self.hueAndLight(got, i, p3: wide)
                light = max(light, abs(now.light - was.light))
                let to = (a: (ToneCurves.evaluate(Self.spread(3), Tone.place(was.a)) - 0.5), b: (ToneCurves.evaluate(Self.spread(3), Tone.place(was.b)) - 0.5))
                guard hypot(now.a, now.b) > 0.04, hypot(to.a, to.b) > 0.04 else { continue }
                n += 1
                turn = max(turn, abs(atan2(to.a * now.b - to.b * now.a, to.a * now.a + to.b * now.b)) * 180 / .pi)
            }
            print(String(format: "bench editor lab strong wide %d: hue turned %.2f degrees (%d pixels), lightness %.4f", wide ? 1 : 0, turn, n, light))
            XCTAssertGreaterThan(n, 1000)
            XCTAssertLessThan(turn, 2)
            XCTAssertLessThan(light, 0.01)
        }
    }

    /** A tiny bend of a changes the picture a tiny bit: the lightness curve is the same with and without curves of a and b. */
    func testLabStartsWithoutAJump() throws {
        for (name, copy) in [("photo", StagedDevelopTests.photo(width: 384, height: 288)), ("chart", WideColorTests.chart())] {
            for luma in [ToneCurves.identity, Self.bend] {
                let a = try rendered(copy, with(copy.defaults, wide: true) { $0[curve: .luma] = luma })
                let b = try rendered(copy, with(copy.defaults, wide: true) {
                    $0[curve: .luma] = luma
                    $0[curve: .labA] = [CurvePoint(0, 0), CurvePoint(0.4, 0.3995), CurvePoint(0.5, 0.5), CurvePoint(1, 1)]
                })
                let most = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
                print("bench editor lab start \(name) \(luma.count): \(Float(most) / 257) of 255")
                XCTAssertLessThan(most, 2 * 257, name)
            }
        }
    }

    func testPreviewStagedAndExportAgreeInLab() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        var p = with(StagedDevelopTests.cameraLike(copy.defaults), wide: true) {
            $0[curve: .labA] = Self.spread(1.5)
            $0[curve: .labB] = Self.spread(0.5)
            $0[curve: .luma] = Self.bend
        }
        p.wideFilm = true
        var own = Tone()
        own[curve: .labB] = Self.spread(1.6)
        own[curve: .luma] = Self.bend
        let film = try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
        for layered in [false, true] {
            if layered {
                p.masks = [MaskLayer(id: "a", name: "a", shape: .radial(cx: 0.45, cy: 0.5, rx: 0.25, ry: 0.18, angle: 20, feather: 60), adjust: LayerAdjust(exposure: 0.2)),
                           MaskLayer(id: "b", name: "b", shape: .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), adjust: LayerAdjust(tone: own))]
            }
            let single = StagedDevelopTests.Canvas(copy, staged: false, width: 320, height: 240)
            let staged = StagedDevelopTests.Canvas(copy, staged: true, width: 320, height: 240)
            single.renderer.frameWidth = 0
            staged.renderer.frameWidth = 0
            let params = copy.shaderParams(p, lut: nil, film: film), want = single.draw(params)
            for _ in 0..<3 { XCTAssertLessThanOrEqual(zip(staged.draw(params), want).map { abs(Int($0) - Int($1)) }.max()!, 2) }
            let file = try rendered320(copy, params)
            var most = 0
            for i in 0..<320 * 240 { for (k, b) in [2, 1, 0].enumerated() { most = max(most, abs(Int(want[i * 4 + b]) - (Int(file[i * 4 + k]) + 128) / 257)) } }
            XCTAssertLessThanOrEqual(most, 2)
        }
    }

    /** Prints what the curves of Lab cost the GPU at an iPhone's photo size, against the lightness's alone, on the photo, a layer and in Finish. */
    func testLabTimings() {
        let copy = StagedDevelopTests.photo(width: 640, height: 480)
        var luma = Tone(), lab = Tone()
        luma[curve: .luma] = Self.bend
        lab[curve: .luma] = Self.bend
        lab[curve: .labA] = Self.spread(3)
        lab[curve: .labB] = Self.spread(3)
        for (name, tone) in [("none", Tone.none), ("luma", luma), ("lab", lab)] {
            for places in [1, 3] {
                var p = with(copy.defaults, wide: true) { $0 = tone }
                if places == 3 {
                    p.finish.tone = tone
                    p.masks = [MaskLayer(id: "b", name: "b", shape: .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), adjust: LayerAdjust(exposure: 0.01, tone: tone))]
                }
                let c = StagedDevelopTests.Canvas(copy, staged: true, width: 1116, height: 1488)
                var ms: [Double] = []
                for i in 0..<44 {
                    p.exposure = Float(i) / 100
                    c.draw(copy.shaderParams(p, lut: nil, film: nil))
                    if i > 3 { ms.append(c.gpuMs) }
                }
                print(String(format: "bench editor lab time %@ in %d: GPU median %.2f ms", name, places, ms.sorted()[20]))
            }
        }
    }

    /** A layer over everything is the same as the photo's own curves. */
    func testLabOnALayer() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        let photo = with(copy.defaults, wide: true) { $0[curve: .labA] = Self.spread(1.5); $0[curve: .luma] = Self.bend }
        var layer = photo
        layer.tone = .none
        layer.masks = [MaskLayer(id: "b", name: "b", shape: .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), adjust: LayerAdjust(tone: photo.tone))]
        let a = try rendered(copy, photo), b = try rendered(copy, layer)
        XCTAssertLessThan(zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0, 130)
        XCTAssertNotEqual(a, try rendered(copy, with(copy.defaults, wide: true) { _ in }))
    }

    func testLabIsKept() throws {
        var t = Tone()
        XCTAssertFalse(t.hasLab)
        t[curve: .labA] = [CurvePoint(0, 0), CurvePoint(0.3, 0.3), CurvePoint(0.5, 0.5), CurvePoint(1, 1)]
        XCTAssertFalse(t.hasLab, "a point on the straight line changes nothing")
        t[curve: .labA] = Self.spread(1.5)
        t[curve: .luma] = Self.bend
        XCTAssertTrue(t.hasLab)
        XCTAssertEqual(Tone.parse(t.toJson()), t)
        let bare = Tone.parse(["curves": ["a": [[0, 0.1], [1, 1]], "b": [[0, 0], [0.5, 0.6], [1, 1]]]] as [String: Any])
        XCTAssertEqual(bare[curve: .labA], ToneChannel.labA.identity, "without its point on grey it is no curve of ours")
        XCTAssertEqual(bare[curve: .labB][1], CurvePoint(0.5, 0.6))
    }

    func testPreviewStagedAndExportAgree() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        var p = with(StagedDevelopTests.cameraLike(copy.defaults), wide: true) {
            $0[levels: .rgb] = LevelsSetting(black: 14, mid: 1.2, white: 240)
            $0[levels: .luma] = LevelsSetting(mid: 0.9)
            $0[curve: .green] = [CurvePoint(0, 0.03), CurvePoint(1, 0.95)]
            $0[curve: .luma] = Self.bend
        }
        p.wideFilm = true
        let film = try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) }
        let single = StagedDevelopTests.Canvas(copy, staged: false, width: 320, height: 240)
        let staged = StagedDevelopTests.Canvas(copy, staged: true, width: 320, height: 240)
        single.renderer.frameWidth = 0
        staged.renderer.frameWidth = 0
        // A drag: every frame has another table, and the detail isn't worked out again.
        for step in 0..<8 {
            p.tone[levels: .rgb].black = Float(step) * 3
            let params = copy.shaderParams(p, lut: nil, film: film)
            XCTAssertLessThanOrEqual(zip(staged.draw(params), single.draw(params)).map { abs(Int($0) - Int($1)) }.max()!, 2, "step \(step)")
        }
        XCTAssertEqual(staged.renderer.detailRuns, 1)
        let params = copy.shaderParams(p, lut: nil, film: film)
        let want = single.draw(params), file = try rendered320(copy, params)
        var most = 0
        for i in 0..<320 * 240 { for (k, b) in [2, 1, 0].enumerated() { most = max(most, abs(Int(want[i * 4 + b]) - (Int(file[i * 4 + k]) + 128) / 257)) } }
        XCTAssertLessThanOrEqual(most, 2)
    }

    private func rendered320(_ copy: WorkingCopy, _ params: ShaderParams) throws -> [UInt16] {
        var file = [UInt16](repeating: 0, count: 320 * 240 * 4)
        try file.withUnsafeMutableBufferPointer {
            try OffscreenDeveloper(imageWidth: copy.preview.fullWidth, imageHeight: copy.preview.fullHeight)
                .renderPreview(params, preview: copy.preview, width: 320, height: 240, output: $0.baseAddress!)
        }
        return file
    }

    func testTableIsQuick() {
        var t = Tone()
        t[levels: .rgb] = LevelsSetting(black: 14, mid: 1.2)
        t[levels: .luma] = LevelsSetting(mid: 0.9)
        for c in ToneChannel.allCases { t[curve: c] = Self.bend }
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<100 { _ = ToneTable(t) }
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 10
        print(String(format: "bench editor tone table: %.3f ms", ms))
        XCTAssertLessThan(ms, 2)
    }

    // MARK: - Kept edits

    func testEditsKeepTheTone() throws {
        var p = DevelopParams()
        p.tone[levels: .luma] = LevelsSetting(black: 13, mid: 1.12, white: 237, outBlack: 5)
        p.tone[curve: .blue] = [CurvePoint(0, 0.07), CurvePoint(0.45, 0.47), CurvePoint(1, 0.93)]
        let data = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
        let read = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Edits.decodeFull(read, defaults: DevelopParams()), p)
        let text = try XCTUnwrap(Edits.encode(p, defaults: DevelopParams()))
        XCTAssertEqual(Edits.decode(text, defaults: DevelopParams()), p)
        XCTAssertNil(Edits.encode(DevelopParams(), defaults: DevelopParams()))
        // A record from before: no tone in it.
        var old = read, values = try XCTUnwrap(read["values"] as? [String: Any])
        values["tone"] = nil
        old["values"] = values
        XCTAssertEqual(Edits.decodeFull(old, defaults: DevelopParams())?.tone, Tone.none)
    }

    func testDamagedToneIsLeftOut() {
        XCTAssertEqual(Tone.parse("x"), .none)
        XCTAssertEqual(Tone.parse(["levels": ["rgb": [1, 2]], "curves": ["red": [[0.5, 0], [0.2, 1]]]] as [String: Any]), .none)
        XCTAssertEqual(Tone.parse(["levels": ["rgb": [200, 1, 100, 0, 255]]] as [String: Any]), .none)
        let one = Tone.parse(["levels": ["rgb": [10, 1, 200, 0, 255], "red": "no"]] as [String: Any])
        XCTAssertEqual(one[levels: .rgb], LevelsSetting(black: 10, white: 200))
        XCTAssertEqual(one[levels: .red], .none)
    }

    // MARK: - The graphs

    private func picture(_ pixel: (Int) -> [UInt8]) throws -> TonePicture {
        let w = 200, h = 100
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { for (k, v) in pixel(x).enumerated() { px[(y * w + x) * 4 + k] = v } } }
        return try XCTUnwrap(TonePicture(try ThumbnailRenderer.cgImage(px, w, h)))
    }

    func testAutoStretchesWhatIsThere() throws {
        let ramp = ToneHistogram(try picture { x in [UInt8(40 + x / 2), UInt8(50 + x / 2), UInt8(60 + x / 2)] })
        XCTAssertEqual(ramp.auto(.red), LevelsSetting(black: 40, white: 139))
        XCTAssertEqual(ramp.auto(.rgb), LevelsSetting(black: 40, white: 159), "RGB cuts none of the channels")
        XCTAssertEqual(ramp[.green].reduce(0, +), 20000)
        XCTAssertNil(ToneHistogram(try picture { _ in [90, 90, 90] }).auto(.luma), "one tone has no ends")
        let full = ToneHistogram(try picture { x in [UInt8(x * 255 / 199), UInt8(x * 255 / 199), UInt8(x * 255 / 199)] })
        let l = try XCTUnwrap(full.auto(.luma))
        XCTAssertLessThan(l.black, 2)
        XCTAssertGreaterThan(l.white, 253)
    }

    func testPickedTone() throws {
        let p = try picture { x in x < 100 ? [100, 150, 200] : [30, 30, 30] }
        XCTAssertEqual(p.value(.red, x: 0.2, y: 0.5), 100 / 255, accuracy: 0.001)
        XCTAssertEqual(p.value(.rgb, x: 0.2, y: 0.5), 150 / 255, accuracy: 0.001)
        XCTAssertEqual(p.value(.luma, x: 0.9, y: 1), 30 / 255, accuracy: 0.001)
        XCTAssertEqual(p.value(.labA, x: 0.9, y: 1), Tone.grey)
        XCTAssertLessThan(p.value(.labB, x: 0.2, y: 0.5), 0.45, "blue")
        let bins = ToneHistogram(p)
        XCTAssertEqual(bins[.labB][ToneHistogram.labBins / 2], 10000, "grey has the middle bin")
        XCTAssertEqual(bins[.labA].reduce(0, +), 20000)
    }

    func testBeforeIsWhatAChannelGets() {
        var t = Tone()
        for c in ToneChannel.allCases {
            t[levels: c] = LevelsSetting(black: 9)
            t[curve: c] = Self.bend
        }
        XCTAssertEqual(t.before(.rgb, inCurves: false), .none)
        XCTAssertEqual(t.before(.red, inCurves: false)[levels: .rgb], LevelsSetting(black: 9))
        XCTAssertEqual(t.before(.red, inCurves: false)[levels: .green], .none)
        let luma = t.before(.luma, inCurves: true)
        XCTAssertEqual(luma[levels: .luma], LevelsSetting(black: 9))
        XCTAssertEqual(luma[curve: .blue], Self.bend)
        XCTAssertEqual(luma[curve: .luma], ToneCurves.identity)
        XCTAssertEqual(luma[curve: .labA], ToneChannel.labA.identity)
        // a and b are worked out together, after everything else.
        for c in [ToneChannel.labA, .labB] {
            let before = t.before(c, inCurves: true)
            XCTAssertEqual(before[curve: .luma], Self.bend)
            XCTAssertFalse(before.hasLab)
        }
    }

    // MARK: - The ruler and the fingers (Camera/edit/ToneDial.swift)

    func testLevelsKeepTheirOrder() {
        var l = LevelsSetting()
        ToneDial.white.set(100.4, on: &l)
        XCTAssertEqual(l.white, 100)
        ToneDial.black.set(300, on: &l)
        XCTAssertEqual(l.black, 98)
        ToneDial.mid.set(1.234, on: &l)
        XCTAssertEqual(l.mid, 1.23)
        ToneDial.outBlack.set(12.4, on: &l, stepped: false)
        XCTAssertEqual(l.outBlack, 12.4)
        // The middle handle and the gamma are one thing.
        XCTAssertEqual(l.mid(at: l.middle), l.mid, accuracy: 0.001)
    }

    func testRuler() {
        for d in ToneDial.allCases {
            let r: ClosedRange<Float> = d == .mid ? LevelsSetting.midRange : 0...255
            let v: Float = d == .mid ? 1.12 : 13
            let ticks = d.ticks(at: v, reach: 150, in: r)
            XCTAssertGreaterThan(ticks.count, 6, d.rawValue)
            XCTAssertGreaterThan(ticks.filter { $0.label != nil }.count, 2, d.rawValue)
            // The ticks follow the finger.
            let to = d.dragged(from: v, travel: 20, in: r)
            XCTAssertGreaterThan(to, v)
            let same = d.ticks(at: to, reach: 150, in: r)
            let label = ticks.first { $0.label != nil && $0.x > 0 }!
            XCTAssertEqual(same.first { $0.label == label.label }!.x, label.x - 20, accuracy: 0.1, d.rawValue)
        }
        XCTAssertEqual(ToneDial.black.dragged(from: 5, travel: -500, in: 0...200), 0)
        XCTAssertFalse(ToneDial.black.ticks(at: 0, reach: 150, in: 0...200).contains { $0.x < 0 })
        XCTAssertEqual(ToneDial.black.text(7, turning: true).count, 3)
        XCTAssertEqual(ToneDial.mid.text(1), "1.00")
    }

    func testPointsMoveBetweenTheirNeighbours() {
        let r = ToneDial.input.range(Self.bend, 1)
        XCTAssertGreaterThan(r.lowerBound, 4)
        XCTAssertLessThan(r.upperBound, 175)
        let moved = ToneDial.input.set(255, on: Self.bend, 1)
        XCTAssertLessThan(moved[1].x, moved[2].x)
        XCTAssertEqual(ToneDial.output.value(ToneDial.output.set(204, on: Self.bend, 2)[2]), 204)
    }

    func testUnitsOfLab() {
        let points = [CurvePoint(0, 0), CurvePoint(0.5, 0.5), CurvePoint(0.6, 0.65), CurvePoint(1, 1)]
        XCTAssertEqual(ToneDial.input.value(points[2], .signed), 20)
        XCTAssertEqual(ToneDial.output.value(points[2], .signed), 30)
        XCTAssertEqual(ToneDial.output.value(points[2], .percent), 65)
        XCTAssertEqual(ToneDial.output.range(points, 2, .signed), -100...100)
        XCTAssertEqual(ToneDial.input.range(points, 1, .signed), 0...0, "grey is grey's place")
        XCTAssertEqual(ToneDial.input.set(40, on: points, 1, .signed), points)
        XCTAssertEqual(ToneDial.output.set(-6, on: points, 1, .signed)[1], CurvePoint(0.5, 0.47))
        XCTAssertEqual(ToneDial.output.text(-6, turning: false, .signed), "\u{2212}6")
        XCTAssertEqual(ToneDial.output.text(18, turning: false, .signed), "+18")
        XCTAssertEqual(ToneDial.output.text(0, turning: false, .signed), "0")
        XCTAssertEqual(CurveScale(dial: .output, unit: .signed).ticks(at: 18, reach: 100, in: -100...100).compactMap(\.label).first, "+10")
    }

    func testWindowOfLab() {
        let w = CurveWindow.near
        XCTAssertEqual(w.at(0), 0.3, accuracy: 0.0001)
        XCTAssertEqual(w.at(1), 0.7, accuracy: 0.0001)
        XCTAssertEqual(w.seen(w.at(0.2)), 0.2, accuracy: 0.0001)
        XCTAssertFalse(w.shows(0.2))
        XCTAssertEqual(w.kept(0.9), 0.7, accuracy: 0.0001)
        let bins = w.bins([Int](0..<ToneHistogram.labBins))
        XCTAssertEqual(bins.first, 192)
        XCTAssertEqual(bins.last, 448)
        XCTAssertEqual(CurveWindow.whole.at(0.37), 0.37)
    }

    func testFingerFindsHandles() {
        let w: Float = 344, h: Float = 172
        XCTAssertEqual(ToneTouch.curve(Self.bend, x: 0.26, y: 0.17, width: w, height: h), .point(1))
        XCTAssertEqual(ToneTouch.curve(Self.bend, x: 0.45, y: 0.46, width: w, height: h), .line)
        XCTAssertNil(ToneTouch.curve(Self.bend, x: 0.2, y: 0.8, width: w, height: h))
        let l = LevelsSetting(black: 13, white: 237, outBlack: 5)
        XCTAssertEqual(ToneTouch.levels(l, x: 0.06, y: 0.1, width: w), .black)
        XCTAssertEqual(ToneTouch.levels(l, x: 0.5, y: 0.1, width: w), .mid)
        XCTAssertEqual(ToneTouch.levels(l, x: 0.02, y: 0.9, width: w), .outBlack)
        XCTAssertNil(ToneTouch.levels(l, x: 0.5, y: 0.9, width: w))
        XCTAssertNil(ToneTouch.levels(l, x: 0.05, y: 0.5, width: w), "the middle of the graph is the photo's")
    }
}
