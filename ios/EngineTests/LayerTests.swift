import Metal
import XCTest
@testable import RawBoyEngine

/** The editor's mask layers: up to 16, each with its own levels and curves, painted masks that grow under the staged preview. */
final class LayerTests: XCTestCase {
    private typealias Canvas = StagedDevelopTests.Canvas
    private let radial = MaskShape.radial(cx: 0.45, cy: 0.5, rx: 0.25, ry: 0.18, angle: 20, feather: 60)

    private static func bent(_ y: Float) -> Tone {
        var t = Tone()
        t[levels: .rgb] = LevelsSetting(black: 10, mid: 1.3, white: 230)
        t[curve: .luma] = [CurvePoint(0, 0), CurvePoint(0.5, y), CurvePoint(1, 1)]
        return t
    }

    private func stroke(_ id: String, erase: Bool = false, auto: Bool = false, _ points: [Float]) -> BrushStroke {
        BrushStroke(id: id, erase: erase, auto: auto, radius: 0.08, hardness: 40, flow: 80, points: points)
    }

    private func layer(_ id: String, _ shape: MaskShape, _ adjust: LayerAdjust, strokes: [BrushStroke] = []) -> MaskLayer {
        MaskLayer(id: id, name: id, shape: shape, adjust: adjust, strokes: strokes)
    }

    private func most(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0 }

    private func film() throws -> FilmData { try FilmStocks.load(XCTUnwrap(FilmStocks.byId("portra400"))) }

    /** Every adjustment, kind of mask and way of changing one, after a detail that was kept for another picture. */
    func testStagedPreviewIsTheSinglePass() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240), stock = try film()
        var from = StagedDevelopTests.cameraLike(copy.defaults)
        from.wideColor = true
        let clear = LayerAdjust(exposure: 0.5, clarity: 40)
        from.masks = [layer("a", radial, clear), layer("b", .brush, LayerAdjust(exposure: -0.6), strokes: [stroke("s", [0.2, 0.2, 0.6, 0.7])])]
        let changes: [(String, (inout [MaskLayer]) -> Void)] = [
            ("exposure", { $0[0].adjust.exposure = -1 }), ("contrast", { $0[0].adjust.contrast = 40 }), ("highlights", { $0[0].adjust.highlights = -60 }),
            ("shadows", { $0[0].adjust.shadows = 60 }), ("temperature", { $0[0].adjust.temperature = 50 }), ("tint", { $0[0].adjust.tint = 40 }),
            ("saturation", { $0[0].adjust.saturation = -70 }), ("clarity", { $0[0].adjust.clarity = -50 }), ("tone", { $0[0].adjust.tone = Self.bent(0.65) }),
            ("tone of the second", { $0[1].adjust.tone = Self.bent(0.4) }), ("clarity on the painted one", { $0[1].adjust.clarity = 60 }),
            ("no clarity", { $0[0].adjust.clarity = 0 }), ("opacity", { $0[0].opacity = 40 }), ("invert", { $0[0].invert = true }),
            ("off", { $0[0].enabled = false }), ("moved", { $0[0].shape = .radial(cx: 0.6, cy: 0.4, rx: 0.2, ry: 0.2, angle: 0, feather: 30) }),
            ("gradient", { $0[0].shape = .linear(x0: 0.5, y0: 0.2, x1: 0.5, y1: 0.7, curve: 20) }),
            ("stripe", { $0[0].shape = .stripe(cx: 0.5, cy: 0.5, rx: 0.4, ry: 0.1, angle: 10, feather: 50, bend: 20, taper: 10) }),
            ("everywhere", { $0[0].shape = .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0) }),
            ("painted on", { $0[0].strokes = [self.stroke("t", erase: true, [0.45, 0.5, 0.5, 0.5])] }),
            ("another stroke", { $0[1].strokes.append(self.stroke("u", auto: true, [0.8, 0.3, 0.8, 0.8])) }),
            ("order", { $0.swapAt(0, 1) }), ("gone", { $0.removeFirst() }), ("none", { $0 = [] }),
        ]
        let single = Canvas(copy, staged: false, width: 260, height: 200), staged = Canvas(copy, staged: true, width: 260, height: 200)
        let before = copy.shaderParams(from, lut: nil, film: stock)
        for (name, change) in changes {
            var to = from
            change(&to.masks)
            for _ in 0..<2 { staged.draw(before) }
            let params = copy.shaderParams(to, lut: nil, film: stock), want = single.draw(params)
            for frame in 0..<3 { XCTAssertLessThanOrEqual(most(staged.draw(params), want), 2, "\(name), frame \(frame)") }
        }
    }

    /** Turning, moving and painting a layer leaves the kept detail alone unless the layer has clarity. */
    func testDetailIsMadeAgainOnlyForClarity() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240), stock = try film()
        var p = StagedDevelopTests.cameraLike(copy.defaults)
        var painted = stroke("s", [0.2, 0.3])
        p.masks = [layer("a", radial, LayerAdjust(exposure: 0.4)), layer("b", .brush, LayerAdjust(exposure: 0.8), strokes: [painted])]
        let staged = Canvas(copy, staged: true, width: 260, height: 200), single = Canvas(copy, staged: false, width: 260, height: 200)
        for _ in 0..<3 { staged.draw(copy.shaderParams(p, lut: nil, film: stock, live: true)) }
        XCTAssertEqual(staged.renderer.detailRuns, 1)
        for i in 1...6 {
            painted.points += [0.2 + Float(i) * 0.08, 0.3 + Float(i) * 0.05]
            p.masks[1].strokes = [painted]
            p.masks[0].shape = .radial(cx: 0.4 + Float(i) * 0.02, cy: 0.5, rx: 0.2, ry: 0.2, angle: 0, feather: 40)
            p.masks[0].adjust.exposure = Float(i) / 5
            p.masks[0].adjust.tone = Self.bent(0.5 + Float(i) / 50)
            let params = copy.shaderParams(p, lut: nil, film: stock, live: true)
            XCTAssertLessThanOrEqual(most(staged.draw(params), single.draw(params)), 2, "step \(i)")
        }
        XCTAssertEqual(staged.renderer.detailRuns, 1)
        p.masks[1].adjust.clarity = 50
        for _ in 0..<3 { staged.draw(copy.shaderParams(p, lut: nil, film: stock, live: true)) }
        XCTAssertEqual(staged.renderer.detailRuns, 2)
        painted.points += [0.9, 0.9]
        p.masks[1].strokes = [painted]
        let params = copy.shaderParams(p, lut: nil, film: stock, live: true)
        for _ in 0..<3 { XCTAssertLessThanOrEqual(most(staged.draw(params), single.draw(params)), 2) }
        XCTAssertEqual(staged.renderer.detailRuns, 3)
    }

    /** All sixteen count, painted or not, on screen and in a file. */
    func testSixteenLayers() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        var p = copy.defaults
        // A small lamp each, in a grid; every other one painted.
        p.masks = (0..<16).map { i in
            let x = (Float(i % 4) + 0.5) / 4, y = (Float(i / 4) + 0.5) / 4
            let look = LayerAdjust(exposure: 2)
            return i % 2 == 0 ? layer("\(i)", .radial(cx: x, cy: y, rx: 0.05, ry: 0.05, angle: 0, feather: 20), look)
                : layer("\(i)", .brush, look, strokes: [BrushStroke(id: "s\(i)", erase: false, auto: false, radius: 0.05, hardness: 90, flow: 100, points: [x, y])])
        }
        let canvas = Canvas(copy, staged: false, width: 320, height: 240)
        canvas.renderer.frameWidth = 0
        var plain = p
        plain.masks = []
        let lit = canvas.draw(copy.shaderParams(p, lut: nil, film: nil)), dark = canvas.draw(copy.shaderParams(plain, lut: nil, film: nil))
        func green(_ a: [UInt8], _ x: Int, _ y: Int) -> Int { Int(a[(y * 320 + x) * 4 + 1]) }
        for i in 0..<16 {
            let x = i % 4 * 80 + 40, y = i / 4 * 60 + 30
            XCTAssertGreaterThan(green(lit, x, y) + green(lit, x + 3, y + 3), green(dark, x, y) + green(dark, x + 3, y + 3), "layer \(i)")
            XCTAssertEqual(green(lit, i % 4 * 80 + 2, i / 4 * 60 + 2), green(dark, i % 4 * 80 + 2, i / 4 * 60 + 2), "beside layer \(i)")
        }
        var file = [UInt16](repeating: 0, count: 320 * 240 * 4)
        try file.withUnsafeMutableBufferPointer {
            try OffscreenDeveloper(imageWidth: copy.preview.fullWidth, imageHeight: copy.preview.fullHeight)
                .renderPreview(copy.shaderParams(p, lut: nil, film: nil), preview: copy.preview, width: 320, height: 240, output: $0.baseAddress!)
        }
        var worst = 0
        for i in 0..<320 * 240 { for (k, b) in [2, 1, 0].enumerated() { worst = max(worst, abs(Int(lit[i * 4 + b]) - (Int(file[i * 4 + k]) + 128) / 257)) } }
        XCTAssertLessThanOrEqual(worst, 2)
    }

    /** A layer over the whole photo does to it what the photo's own levels and curves do; half of it at half strength. */
    func testLayerToneIsThePhotosTone() {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        let canvas = Canvas(copy, staged: false, width: 260, height: 200)
        for wide in [false, true] {
            var own = copy.defaults, layered = copy.defaults
            own.wideColor = wide
            layered.wideColor = wide
            let plain = canvas.draw(copy.shaderParams(own, lut: nil, film: nil))
            own.tone = Self.bent(0.7)
            layered.masks = [layer("x", radial, LayerAdjust(exposure: 0.001)),
                             layer("a", .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), LayerAdjust(tone: Self.bent(0.7)))]
            let want = canvas.draw(copy.shaderParams(own, lut: nil, film: nil))
            XCTAssertLessThanOrEqual(most(canvas.draw(copy.shaderParams(layered, lut: nil, film: nil)), want), 1)
            XCTAssertGreaterThan(most(want, plain), 20)
            layered.masks[1].opacity = 50
            let half = canvas.draw(copy.shaderParams(layered, lut: nil, film: nil))
            for i in stride(from: 0, to: half.count, by: 97) { XCTAssertEqual(Double(half[i]), (Double(want[i]) + Double(plain[i])) / 2, accuracy: 1.6) }
        }
    }

    /** The red of a shown mask stays red whatever the look: it lies over the finished picture. */
    func testShownMaskIsRedOverABlackAndWhiteLook() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        var p = copy.defaults
        let lut = try LutLoader.load(XCTUnwrap(LookApplier.apply(DevelopParams(), look: Looks.trixSoft, strength: 100, adjust: .none, hasFace: false).lut))
        p.lut = lut.id
        p.lutAmount = 100
        p.masks = [layer("a", .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0), .init())]
        for staged in [false, true] {
            let c = Canvas(copy, staged: staged, width: 260, height: 200)
            for _ in 0..<2 { c.draw(copy.shaderParams(p, lut: lut, film: nil, maskView: "a")) }
            let shown = c.draw(copy.shaderParams(p, lut: lut, film: nil, maskView: "a")), i = (100 * 260 + 130) * 4
            XCTAssertGreaterThan(Int(shown[i + 2]), Int(shown[i]) + 100)
        }
    }

    // MARK: - Kept with the edits

    func testFullEditsKeepLayersWhole() throws {
        var p = DevelopParams()
        p.masks = [layer("one", radial, LayerAdjust(exposure: 0.3, tone: Self.bent(0.6)), strokes: [stroke("s", [0.25, 0.5, 0.5, 0.75])]),
                   layer("two", .brush, LayerAdjust(contrast: 5), strokes: [stroke("t", erase: true, [0.1, 0.1])]),
                   MaskLayer(id: "three", name: "Off", enabled: false, opacity: 35, invert: true, shape: .radial(cx: 0.5, cy: 0.5, rx: 3, ry: 3, angle: 0, feather: 0))]
        let data = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var back = try XCTUnwrap(Edits.decodeFull(json, defaults: DevelopParams()))
        XCTAssertEqual(back.masks.map(\.id), ["one", "two", "three"])
        for i in back.masks.indices { for k in back.masks[i].strokes.indices { back.masks[i].strokes[k].id = p.masks[i].strokes[k].id } }
        XCTAssertEqual(back, p)
        // Two layers never share an id, whatever a file says.
        p.masks[1].id = "one"
        let twice = try XCTUnwrap(Edits.decodeFull(Edits.encodeFull(p), defaults: DevelopParams()))
        XCTAssertEqual(Set(twice.masks.map(\.id)).count, 3)
        // What other platforms read: no ids, and no tone where there is none.
        let web = try XCTUnwrap(Edits.encode(p, defaults: DevelopParams()))
        XCTAssertFalse(web.contains("\"id\""))
        XCTAssertEqual(web.components(separatedBy: "\"levels\"").count, 2)
    }

    // MARK: - Painted masks

    private func values(_ r: BrushRaster) -> [Int] { (0..<r.width * r.height).flatMap { [r.valueAt($0).0, r.valueAt($0).1] } }

    func testARestedMaskGoesOnWhereItWas() {
        let copy = StagedDevelopTests.photo(width: 160, height: 120), guide = BrushGuide.of(copy.preview)
        let first = [stroke("s", auto: true, [0.2, 0.2, 0.7, 0.6])], all = first + [stroke("t", erase: true, [0.5, 0.2, 0.5, 0.8])]
        let straight = BrushRaster(width: 160, height: 120) { guide }, rested = BrushRaster(width: 160, height: 120) { guide }
        straight.sync(all)
        rested.sync(first)
        rested.rest()
        XCTAssertTrue(rested.shows(first))
        XCTAssertFalse(rested.shows(all))
        XCTAssertTrue(rested.grow(to: all))
        XCTAssertLessThanOrEqual(zip(values(straight), values(rested)).map { abs($0 - $1) }.max()!, 1)
        XCTAssertGreaterThan(values(straight).max()!, 200)
        XCTAssertFalse(rested.grow(to: [stroke("u", [0.1, 0.1])]))
        XCTAssertTrue(rested.shows(all))
    }

    /** On screen nothing waits for a mask that has to be drawn all over again; a file does. */
    @MainActor func testMasksDrawnInTheBackground() async throws {
        let copy = StagedDevelopTests.photo(width: 160, height: 120), rasters = copy.rasters
        let many = (0..<6).map { stroke("s\($0)", [0.1, Float($0) / 6, 0.9, Float($0) / 6, 0.5, 0.5]) }
        var l = layer("a", .brush, LayerAdjust(exposure: 1), strokes: many)
        let ready = expectation(description: "drawn")
        rasters.onReady = { ready.fulfill() }
        XCTAssertNil(rasters.live(l))
        await fulfillment(of: [ready], timeout: 20)
        rasters.onReady = nil
        let shown = try XCTUnwrap(rasters.live(l))
        XCTAssertTrue(shown.shows(many))
        XCTAssertTrue(rasters.now(l) === shown)
        // Undone: the mask as it was stays until the new one is there, and a picture made meanwhile has the right one.
        l.strokes.removeLast()
        XCTAssertTrue(rasters.live(l) === shown)
        XCTAssertTrue(try XCTUnwrap(rasters.now(l)).shows(l.strokes))
        for _ in 0..<400 where rasters.live(l)?.shows(l.strokes) != true { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(try XCTUnwrap(rasters.live(l)).shows(l.strokes))
        rasters.drop()
    }
}
