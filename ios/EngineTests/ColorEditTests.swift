import CoreGraphics
import simd
import XCTest
@testable import RawBoyEngine

/** The Color Editor (`DevelopParams.colorEdits`): the shader against the same maths done here, its layers, view and files. */
final class ColorEditTests: XCTestCase {
    private typealias Canvas = StagedDevelopTests.Canvas

    private let width = 384, height = 288

    private func rendered(_ copy: WorkingCopy, _ p: DevelopParams) throws -> [UInt16] { try WideColorTests.rendered(copy, p) }

    private func rgb(_ px: [UInt16], _ i: Int) -> SIMD3<Float> {
        SIMD3(Float(px[i * 4]), Float(px[i * 4 + 1]), Float(px[i * 4 + 2])) / 65535
    }

    private func pixel(_ px: [UInt16], _ x: Int, _ y: Int) -> SIMD3<Float> { rgb(px, y * width + x) }

    /** The largest difference of two values, of 255. */
    private func apart(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_reduce_max(simd_abs(a - b)) * 255 }

    private func hue(_ c: SIMD3<Float>, p3: Bool) -> Float {
        let lab = ColorMath.lab(c, p3: p3)
        let h = atan2(lab.z, lab.y) * 180 / .pi
        return h < 0 ? h + 360 : h
    }

    /** The colour of the chart's pure red, at a middle brightness, as the photo renders it. */
    private func red(_ plain: [UInt16], p3: Bool) throws -> ColorEdit {
        try XCTUnwrap(ColorEdit(picked: pixel(plain, 345, 43), p3: p3))
    }

    private func changed(_ e: ColorEdit, hueShift: Float = 0, saturation: Float = 0, lightness: Float = 0) -> ColorEdit {
        var out = e
        out.hueShift = hueShift
        out.saturation = saturation
        out.lightness = lightness
        return out
    }

    private func everywhere(_ id: String, _ adjust: LayerAdjust) -> MaskLayer {
        MaskLayer(id: id, name: id, shape: .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), adjust: adjust)
    }

    private func spot(_ id: String, _ adjust: LayerAdjust) -> MaskLayer {
        MaskLayer(id: id, name: id, shape: .radial(cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.2, angle: 0, feather: 30), adjust: adjust)
    }

    /** A photo of upright stripes of the given scene colours (linear Rec.2020). */
    private func stripes(_ colors: [SIMD3<Float>]) -> WorkingCopy {
        func image(_ w: Int, _ h: Int) -> PreviewImage {
            var px = [UInt16](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let c = colors[x * colors.count / w]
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

    // MARK: - Nothing to draw

    /** Colours left from before a black and white look: they can't be seen or changed there, so they must not darken its greys. */
    func testABlackAndWhitePictureHasNoColours() throws {
        let copy = WideColorTests.chart()
        let picked = changed(try red(try rendered(copy, copy.defaults), p3: false), lightness: -80)
        for mono in [true, false] {
            var p = copy.defaults
            if mono { p.monoFx = true } else { p.saturation = -100 }
            let plain = try rendered(copy, p)
            p.colorEdits = [picked]
            p.masks = [everywhere("a", LayerAdjust(colorEdits: [picked]))]
            XCTAssertEqual(try rendered(copy, p), plain)
        }
        var p = copy.defaults
        let plain = try rendered(copy, p)
        p.colorEdits = [picked]
        XCTAssertNotEqual(try rendered(copy, p), plain, "the colour does change a colour picture")
    }

    func testNothingToDrawIsTheSamePicture() throws {
        let copy = WideColorTests.chart()
        for wide in [false, true] {
            var p = copy.defaults
            p.wideColor = wide
            let plain = try rendered(copy, p)
            let picked = try red(plain, p3: wide)
            var off = changed(picked, hueShift: 50, saturation: -80)
            off.on = false
            for (name, edits) in [("neutral", [picked]), ("off", [off])] {
                var q = p
                q.colorEdits = edits
                XCTAssertNil(copy.shaderParams(q, lut: nil, film: nil).colors, name)
                XCTAssertEqual(try rendered(copy, q), plain, name)
                // A layer that holds only such a colour is not even packed.
                var l = p
                l.masks = [everywhere("a", LayerAdjust(colorEdits: edits))]
                XCTAssertEqual(copy.shaderParams(l, lut: nil, film: nil).layers.count, 0, name)
                XCTAssertEqual(try rendered(copy, l), plain, name)
            }
            var q = p
            q.colorEdits = [changed(picked, hueShift: 40)]
            XCTAssertNotEqual(try rendered(copy, q), plain)
            XCTAssertNil(LiveShader(copy.shaderParams(q, lut: nil, film: nil)), "the viewfinder's shader has no colours")
            XCTAssertNotNil(LiveShader(copy.shaderParams(p, lut: nil, film: nil)))
        }
    }

    func testGreysAndColoursOutsideTheRangeKeepTheirBits() throws {
        let copy = WideColorTests.chart()
        for wide in [false, true] {
            var p = copy.defaults
            p.wideColor = wide
            let plain = try rendered(copy, p)
            let e = changed(try red(plain, p3: wide), hueShift: 40, saturation: -50, lightness: 40)
            p.colorEdits = [e]
            let got = try rendered(copy, p)
            var wider = e // a little more than the colour takes: the shader's own rounding can't reach further
            wider.range += 6
            var kept = 0, moved = 0, wrong = 0
            for i in 0..<width * height {
                if wider.weight(of: rgb(plain, i), p3: wide) == 0 {
                    kept += 1
                    if (0..<3).contains(where: { got[i * 4 + $0] != plain[i * 4 + $0] }) { wrong += 1 }
                } else if apart(rgb(got, i), rgb(plain, i)) > 10 {
                    moved += 1
                }
            }
            XCTAssertEqual(wrong, 0)
            XCTAssertGreaterThan(kept, width * height / 3)
            XCTAssertGreaterThan(moved, 1000)
            // The white row and the blue one, without asking the CPU twin.
            for y in [14, 216] {
                for x in 0..<width { XCTAssertEqual(pixel(got, x, y), pixel(plain, x, y)) }
            }
        }
    }

    // MARK: - The maths

    func testRedPickedAtTwoDegreesReaches355() throws {
        // From red towards pink: the hues pass 0 degrees.
        let copy = stripes((0..<48).map { SIMD3<Float>(0.25, 0.004, 0.25 * Float($0) / 47) })
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let columns = (0..<48).map { $0 * 8 + 4 }
        let across = try XCTUnwrap(columns.first { (340...357).contains(hue(pixel(plain, $0, 100), p3: true)) }, "no stripe below 0 degrees")
        let from = pixel(plain, across, 100), lab = ColorMath.lab(from, p3: true)
        var e = ColorEdit(hue: 2, chroma: hypot(lab.y, lab.z), light: lab.x, saturation: -100, range: 60)
        XCTAssertEqual(e.weight(of: from, p3: true), 1, accuracy: 0.01)
        p.colorEdits = [e]
        let got = pixel(try rendered(copy, p), across, 100)
        XCTAssertLessThan(simd_reduce_max(got) - simd_reduce_min(got), 0.02, "not greyed across the seam")
        XCTAssertGreaterThan(simd_reduce_max(from) - simd_reduce_min(from), 0.2)
        e.hue = 182
        XCTAssertEqual(e.weight(of: from, p3: true), 0)
    }

    func testTheCpuTwinIsTheShader() throws {
        let copy = WideColorTests.chart()
        for wide in [false, true] {
            var p = copy.defaults
            p.wideColor = wide
            let plain = try rendered(copy, p)
            let blue = try XCTUnwrap(ColorEdit(picked: pixel(plain, 345, 216), p3: wide))
            var green = try XCTUnwrap(ColorEdit(picked: pixel(plain, 345, 158), p3: wide))
            green.range = 80
            green.feather = 90
            p.colorEdits = [changed(try red(plain, p3: wide), hueShift: -45, saturation: 80, lightness: -60),
                            changed(blue, hueShift: 30, saturation: -70, lightness: 80), changed(green, hueShift: 60, saturation: 100)]
            let got = try rendered(copy, p)
            var most: Float = 0, change: Float = 0
            for i in 0..<width * height {
                most = max(most, apart(rgb(got, i), ColorEdit.applied(p.colorEdits, to: rgb(plain, i), p3: wide)))
                change = max(change, apart(rgb(got, i), rgb(plain, i)))
            }
            XCTAssertLessThan(most, 2, "wide \(wide)")
            XCTAssertGreaterThan(change, 60)
        }
    }

    func testOverlappingColoursAddUpWithoutAStep() throws {
        // Every column its own hue, from red to yellow.
        let copy = stripes((0..<width).map { SIMD3<Float>(0.2, 0.004 + 0.18 * Float($0) / Float(width - 1), 0.004) })
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let a = changed(try XCTUnwrap(ColorEdit(picked: pixel(plain, 96, 100), p3: true)), hueShift: 30, lightness: 30)
        let b = changed(try XCTUnwrap(ColorEdit(picked: pixel(plain, 288, 100), p3: true)), hueShift: -30, saturation: -60)
        XCTAssertEqual(apart(ColorEdit.applied([a, b], to: pixel(plain, 192, 100), p3: true),
                             ColorEdit.applied([b, a], to: pixel(plain, 192, 100), p3: true)), 0, accuracy: 0.01)
        p.colorEdits = [a, b]
        let got = try rendered(copy, p)
        var step: Float = 0, change: Float = 0
        for x in 1..<width {
            step = max(step, apart(pixel(got, x, 100), pixel(got, x - 1, 100)))
            change = max(change, apart(pixel(got, x, 100), pixel(plain, x, 100)))
        }
        XCTAssertLessThan(step, 6)
        XCTAssertGreaterThan(change, 25)
    }

    // MARK: - Layers

    func testAColourOnlyLayerBehindADisabledOne() throws {
        let copy = WideColorTests.chart()
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let e = changed(try red(plain, p3: true), hueShift: 60)
        let f = changed(try red(plain, p3: true), saturation: -100)
        var off = everywhere("off", LayerAdjust(exposure: 1, colorEdits: [f]))
        off.enabled = false
        var idle = everywhere("idle", LayerAdjust(colorEdits: [ColorEdit(hue: e.hue, chroma: e.chroma, light: e.light)]))
        idle.enabled = true
        var one = p, three = p, photo = p
        one.masks = [everywhere("a", LayerAdjust(colorEdits: [e]))]
        three.masks = [off, idle, everywhere("a", LayerAdjust(colorEdits: [e]))]
        photo.colorEdits = [e]
        let got = try rendered(copy, three)
        XCTAssertEqual(got, try rendered(copy, one))
        XCTAssertNotEqual(got, plain)
        // Inside the mask, what the colour doesn't reach keeps its bits too: the white row and the blue one.
        for y in [14, 216] {
            for x in 0..<width { XCTAssertEqual(pixel(got, x, y), pixel(plain, x, y)) }
        }
        // Everywhere, a layer's colours are the photo's colours.
        let whole = try rendered(copy, photo)
        for i in 0..<width * height { XCTAssertLessThan(apart(rgb(got, i), rgb(whole, i)), 1) }
    }

    func testLayersWorkOneAfterAnother() throws {
        let copy = WideColorTests.chart()
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let picked = try red(plain, p3: true)
        let first = changed(picked, hueShift: 25), second = changed(picked, saturation: -60), third = changed(picked, lightness: 50)
        p.colorEdits = [first]
        p.masks = [everywhere("a", LayerAdjust(colorEdits: [second])), everywhere("b", LayerAdjust(colorEdits: [third]))]
        let got = try rendered(copy, p)
        var most: Float = 0, other: Float = 0
        for i in 0..<width * height {
            var c = rgb(plain, i)
            for list in [[first], [second], [third]] { c = ColorEdit.applied(list, to: c, p3: true) }
            most = max(most, apart(rgb(got, i), c))
            // All at once would be something else: each layer gets what the one before made.
            other = max(other, apart(rgb(got, i), ColorEdit.applied([first, second, third], to: rgb(plain, i), p3: true)))
        }
        XCTAssertLessThan(most, 2)
        XCTAssertGreaterThan(other, 5)
    }

    func testLayerColoursStayInsideTheMask() throws {
        let copy = stripes([SIMD3<Float>(0.2, 0.01, 0.008)])
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let e = changed(try XCTUnwrap(ColorEdit(picked: pixel(plain, 192, 144), p3: true)), hueShift: 60, lightness: 40)
        p.masks = [spot("a", LayerAdjust(colorEdits: [e]))]
        let got = try rendered(copy, p)
        XCTAssertEqual(pixel(got, 8, 8), pixel(plain, 8, 8))
        XCTAssertEqual(pixel(got, 370, 144), pixel(plain, 370, 144))
        XCTAssertLessThan(apart(pixel(got, 192, 144), ColorEdit.applied([e], to: pixel(plain, 192, 144), p3: true)), 2)
        XCTAssertGreaterThan(apart(pixel(got, 192, 144), pixel(plain, 192, 144)), 20)
    }

    // MARK: - The preview

    /** The red disc of StagedDevelopTests.photo, picked from its render; and the same colours on a layer. */
    private func discColours(_ copy: WorkingCopy, _ p: DevelopParams) throws -> ColorEdit {
        let canvas = Canvas(copy, staged: false, width: 320, height: 240)
        let px = canvas.draw(copy.shaderParams(p, lut: nil, film: nil))
        let o = (144 * 320 + 96) * 4
        return try XCTUnwrap(ColorEdit(picked: SIMD3(Float(px[o + 2]), Float(px[o + 1]), Float(px[o])) / 255, p3: p.wideColor))
    }

    func testStagedPreviewIsTheSinglePass() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        var p = copy.defaults
        p.wideColor = true
        p.highpassContrast = 12
        let disc = try discColours(copy, p)
        p.colorEdits = [changed(disc, hueShift: 30)]
        p.masks = [spot("a", LayerAdjust(exposure: 0.3, colorEdits: [changed(disc, lightness: 60)]))]
        let single = Canvas(copy, staged: false, width: 260, height: 200), staged = Canvas(copy, staged: true, width: 260, height: 200)
        func params(_ p: DevelopParams, view: (layer: String?, index: Int)? = nil) -> ShaderParams {
            copy.shaderParams(p, lut: nil, film: nil, colorView: view)
        }
        var other = p
        other.colorEdits = [changed(disc, hueShift: -50, saturation: -40)]
        var on = p
        on.masks[0].adjust.colorEdits = [changed(disc, hueShift: 60)]
        let cases: [(String, ShaderParams)] = [("first", params(p)), ("photo colour", params(other)), ("layer colour", params(on)),
                                              ("view", params(p, view: (nil, 0))), ("layer view", params(p, view: ("a", 0))),
                                              ("none", params(copy.defaults))]
        for _ in 0..<2 { staged.draw(cases[0].1) }
        var runs = 0
        for (i, (name, to)) in cases.enumerated() {
            let want = single.draw(to)
            for frame in 0..<3 {
                let got = staged.draw(to)
                XCTAssertLessThanOrEqual(zip(got, want).map { abs(Int($0) - Int($1)) }.max() ?? 0, 2, "\(name), frame \(frame)")
            }
            if i == 0 { runs = staged.renderer.detailRuns }
            if i < 5 { XCTAssertEqual(staged.renderer.detailRuns, runs, "\(name) ran the detail pass again") }
        }
        XCTAssertGreaterThan(runs, 0)
        XCTAssertNotEqual(single.draw(cases[0].1), single.draw(cases[1].1))
    }

    func testViewTurnsAllOutsideTheRangeGrey() throws {
        let copy = WideColorTests.chart()
        var p = copy.defaults
        p.wideColor = true
        let export = try rendered(copy, p)
        // Only picked: the view must not need a colour that changes anything.
        p.colorEdits = [try red(export, p3: true)]
        let canvas = Canvas(copy, staged: false, width: width, height: height)
        func shown(_ q: DevelopParams, _ view: (layer: String?, index: Int)?) -> [SIMD3<Int>] {
            let px = canvas.draw(copy.shaderParams(q, lut: nil, film: nil, colorView: view))
            // Red, blue, and a red far from the middle of the picture.
            return [(345, 43), (345, 216), (370, 43)].map { x, y in
                let o = (y * width + x) * 4
                return SIMD3(Int(px[o + 2]), Int(px[o + 1]), Int(px[o]))
            }
        }
        func colourful(_ c: SIMD3<Int>) -> Int { c.max() - c.min() }
        let plain = shown(p, nil), view = shown(p, (nil, 0))
        XCTAssertGreaterThan(colourful(plain[1]), 60, "the default draw is in colour")
        XCTAssertLessThanOrEqual(colourful(view[1]), 2, "blue is outside")
        let moved = view[0] &- plain[0]
        XCTAssertLessThanOrEqual(max(abs(moved.x), abs(moved.y), abs(moved.z)), 2, "red is inside")
        XCTAssertGreaterThan(colourful(plain[2]), 40)
        for q in [1, 8, -1] { XCTAssertNil(copy.shaderParams(p, lut: nil, film: nil, colorView: (nil, q)).colors) }
        XCTAssertNil(copy.shaderParams(p, lut: nil, film: nil, colorView: ("gone", 0)).colors)
        // An export has no view, whatever was drawn before.
        var file = [UInt16](repeating: 0, count: width * height * 4)
        try file.withUnsafeMutableBufferPointer {
            try OffscreenDeveloper(imageWidth: copy.preview.fullWidth, imageHeight: copy.preview.fullHeight)
                .renderPreview(copy.shaderParams(p, lut: nil, film: nil, colorView: (nil, 0)), preview: copy.preview,
                               width: width, height: height, output: $0.baseAddress!)
        }
        XCTAssertEqual(file, export)
        // The preview's shader applies the colours as the CPU twin does (the export's is held to it above).
        var turned = p
        turned.colorEdits[0].hueShift = 50
        func value(_ c: SIMD3<Int>) -> SIMD3<Float> { SIMD3(Float(c.x), Float(c.y), Float(c.z)) / 255 }
        let drawn = value(shown(turned, nil)[0])
        XCTAssertLessThan(apart(drawn, ColorEdit.applied(turned.colorEdits, to: value(plain[0]), p3: true)), 3)
        XCTAssertGreaterThan(apart(drawn, value(plain[0])), 20)
        // In a layer the mask counts too.
        var l = copy.defaults
        l.wideColor = true
        l.masks = [MaskLayer(id: "a", name: "a", shape: .radial(cx: 0.9, cy: 0.15, rx: 0.04, ry: 0.04, angle: 0, feather: 1),
                             adjust: LayerAdjust(colorEdits: p.colorEdits))]
        let inside = shown(l, ("a", 0))
        XCTAssertGreaterThan(colourful(inside[0]), 60, "red inside the mask")
        XCTAssertLessThanOrEqual(colourful(inside[2]), 2, "red outside the mask")
        XCTAssertLessThanOrEqual(colourful(inside[1]), 2)
    }

    /** One uniform and one texture, in every pass that draws colours; the block is past setFragmentBytes' 4096 either way (setFragmentBlock). */
    func testThePassesHaveTheColours() {
        for uniforms in [DevelopLayout.fragmentUniforms, DevelopLayout.lightUniforms] { XCTAssertNotNil(uniforms["uColorEdit"]) }
        XCTAssertEqual(DevelopLayout.textures["uColorTable"], 23)
        XCTAssertEqual(DevelopLayout.lightTextures["uColorTable"], 23)
        XCTAssertNil(DevelopLayout.detailTextures["uColorTable"])
        XCTAssertNotNil(DevelopLayout.switches["kWhole"])
    }

    // MARK: - Picking

    func testBeforeColoursIsWhatTheStepGets() throws {
        let copy = WideColorTests.chart()
        var p = copy.defaults
        p.wideColor = true
        let plain = try rendered(copy, p)
        let picked = try red(plain, p3: true)
        let first = changed(picked, hueShift: 40), second = changed(picked, saturation: -80)
        var lifted = Tone()
        lifted[curve: .luma] = [CurvePoint(0, 0), CurvePoint(0.5, 0.65), CurvePoint(1, 1)]
        var later = p
        later.colorEdits = [first]
        later.masks = [everywhere("a", LayerAdjust(tone: lifted, colorEdits: [second])),
                       everywhere("b", LayerAdjust(colorEdits: [changed(picked, lightness: 70)]))]
        later.tone[curve: .rgb] = [CurvePoint(0, 0.1), CurvePoint(1, 0.8)]
        later.curves = try XCTUnwrap(ToneCurves.parse(["rgb": [[0, 0.05], [0.5, 0.35], [1, 0.9]]]))
        later.finish.exposure = 0.5
        later.filmLeaks = [FilmLeaks.randomForCamera(aspect: 1.33, seed: 7, shortSideSprockets: false)]
        later.fx = [LightEffects.newEffect()]
        XCTAssertNotEqual(try rendered(copy, later), plain)
        XCTAssertEqual(try rendered(copy, later.beforeColors()), plain)
        for (layer, lists) in [("a", [[first]]), ("b", [[first], [second]])] {
            let got = try rendered(copy, later.beforeColors(layer: layer))
            var most: Float = 0
            for i in 0..<width * height {
                var c = rgb(plain, i)
                for list in lists { c = ColorEdit.applied(list, to: c, p3: true) }
                most = max(most, apart(rgb(got, i), c))
            }
            XCTAssertLessThan(most, 2, layer)
        }
    }

    func testPickAndChip() throws {
        for grey: SIMD3<Float> in [.zero, .one, SIMD3(repeating: 0.5), SIMD3(0.5, 0.51, 0.5)] {
            XCTAssertNil(ColorEdit(picked: grey, p3: true))
        }
        for p3 in [false, true] {
            let c = SIMD3<Float>(0.8, 0.3, 0.2)
            var e = try XCTUnwrap(ColorEdit(picked: c, p3: p3, x: 0.25, y: 0.75))
            XCTAssertEqual(e.weight(of: c, p3: p3), 1, accuracy: 0.001)
            XCTAssertLessThan(apart(e.chip(p3: p3).before, c), 0.5)
            XCTAssertLessThan(apart(e.chip(p3: p3).after, c), 0.5)
            e.hueShift = 45
            XCTAssertGreaterThan(apart(e.chip(p3: p3).after, c), 30)
            XCTAssertEqual(e.chip(p3: p3).after, ColorEdit.applied([e], to: e.chip(p3: p3).before, p3: p3))
        }
        // A colour from wide colour that sRGB can't hold still shows.
        let wide = try XCTUnwrap(ColorEdit(picked: SIMD3(0, 1, 0), p3: true))
        let shown = wide.chip(p3: false).before
        XCTAssertGreaterThanOrEqual(shown.min(), 0)
        XCTAssertLessThanOrEqual(shown.max(), 1)
        XCTAssertGreaterThan(shown.y, shown.x)
    }

    func testPickedSquare() throws {
        var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
        for y in 0..<16 {
            for x in 0..<16 { bytes[(y * 16 + x) * 4] = x < 8 ? 40 : 200 }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64,
                                          space: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                                          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let picture = try XCTUnwrap(TonePicture(image))
        XCTAssertTrue(picture.isP3)
        XCTAssertEqual(picture.color(x: 0.2, y: 0.5, radius: 2).x * 255, 40, accuracy: 0.01)
        XCTAssertEqual(picture.color(x: 0.5, y: 0.5, radius: 0).x * 255, 200, accuracy: 0.01)
        XCTAssertEqual(picture.color(x: 0.5, y: 0.5, radius: 1).x * 255, (40 + 200 + 200) / 3, accuracy: 0.01)
        XCTAssertEqual(picture.color(x: 0, y: 0, radius: 100).x * 255, 120, accuracy: 0.01)
    }

    // MARK: - Files

    private let sample = ColorEdit(hue: 359.5, chroma: 0.1234, light: 0.6, hueShift: -12.5, saturation: 30, lightness: -40, range: 62,
                                   feather: 8, on: false, x: 0.25, y: 0.75)

    func testEditsKeepTheColours() throws {
        let defaults = DevelopParams()
        XCTAssertNil(Edits.encode(defaults, defaults: defaults))
        var p = defaults
        p.colorEdits = [sample, ColorEdit(hue: 120, chroma: 0.2, light: 0.5)]
        p.masks = [spot("a", LayerAdjust(colorEdits: [sample]))]
        let text = try XCTUnwrap(Edits.encode(p, defaults: defaults))
        let back = try XCTUnwrap(Edits.decode(text, defaults: defaults))
        XCTAssertEqual(back.colorEdits, p.colorEdits)
        XCTAssertEqual(back.masks.first?.adjust.colorEdits, [sample])
        XCTAssertEqual(Edits.decodeFull(Edits.encodeFull(p), defaults: defaults)?.colorEdits, p.colorEdits)
        // Taken away again, against a record that had them.
        let none = try XCTUnwrap(Edits.encode(defaults, defaults: p))
        XCTAssertEqual(Edits.decode(none, defaults: p)?.colorEdits, [])
    }

    func testAFileWithoutColoursIsAsItWas() throws {
        var p = DevelopParams()
        p.exposure = 1
        p.masks = [spot("a", LayerAdjust(exposure: 1))]
        XCTAssertFalse(try XCTUnwrap(Edits.encode(p, defaults: DevelopParams())).contains("colorEdits"))
        let full = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
        XCTAssertFalse(String(decoding: full, as: UTF8.self).contains("colorEdits"))
    }

    func testDamagedColoursAreLeftOutOrClamped() {
        XCTAssertEqual(ColorEdit.parse("colours"), [])
        XCTAssertEqual(ColorEdit.parse([1, "x", ["hue": 10, "chroma": 0.1], ["hue": true, "chroma": 0.1, "light": 0.5]]), [])
        let odd: [String: Any] = ["hue": -30, "chroma": 7, "light": -1, "hueShift": 500, "saturation": -500, "lightness": "much",
                                  "range": 101, "feather": -1, "x": 4, "on": "no"]
        XCTAssertEqual(ColorEdit.parse([odd]), [ColorEdit(hue: 330, chroma: 0.5, light: 0, hueShift: 60, saturation: -100,
                                                           range: 100, feather: 0, x: 1)])
        XCTAssertEqual(ColorEdit.parse(ColorEdit.toJson([ColorEdit](repeating: sample, count: 12))).count, ColorEdit.maxCount)
    }

    func testPresetsAndSections() throws {
        var p = DevelopParams()
        p.colorEdits = [sample]
        p.masks = [spot("a", LayerAdjust(colorEdits: [sample]))]
        let preset = Masks.parseLayers(Masks.toJson(p.masks))
        XCTAssertEqual(preset.first?.adjust.colorEdits, [sample.unplaced])
        XCTAssertNil(sample.unplaced.x)
        XCTAssertEqual(Masks.forPreset(p.masks).first?.adjust.colorEdits, [sample.unplaced])
        p.disabledSections = [EditSection.colour.rawValue]
        XCTAssertEqual(EditSections.effective(p, defaults: DevelopParams()).colorEdits, [])
    }
}
