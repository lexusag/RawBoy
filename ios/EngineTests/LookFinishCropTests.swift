import Metal
import XCTest
@testable import RawBoyEngine

/** The editor's film change, Finish and crop: the rules without a screen, and Finish in the picture. */
final class LookFinishCropTests: XCTestCase {
    // MARK: - Film

    private func develop(film: String?, lut: String? = nil, contrast: Float, grain: Float = 0) -> DevelopParams {
        var p = DevelopParams()
        p.exposure = 0.5
        p.contrast = contrast
        p.film = film
        p.lut = lut
        p.filmGrain = grain
        return p
    }

    func testLookPickIsKeptAsText() {
        let pick = LookPick(kind: .film, id: "portra400", strength: 72)
        XCTAssertEqual(LookPick(pick.text), pick)
        for bad in [nil, "", "film", "film:@80", "tape:x@80", "film:x@", "film:x@nan"] as [String?] { XCTAssertNil(LookPick(bad), bad ?? "nil") }
        XCTAssertEqual(LookPick("lut:gold@500")?.strength, 100)
        XCTAssertFalse(LookPick(kind: .lut, id: "portra400").same(look: pick), "a LUT look may have a film's id")
    }

    func testFilmThereAndBackIsTheSamePhoto() {
        // Saved with numbers of its own, which the camera's develop would not give again.
        var shot = develop(film: "portra400", contrast: 13, grain: 90)
        shot.denoise = 17.3
        shot.colorDenoise = 41.7
        let old = develop(film: "portra400", contrast: 10, grain: 90), new = develop(film: nil, lut: "gold.cube", contrast: 16)
        let pick = LookPick(kind: .lut, id: "gold")
        let base = LookBase.with(shot, old: old, new: new, pick: pick, hasSkin: false)
        XCTAssertEqual(base.contrast, 19)
        XCTAssertEqual(base.lut, "gold.cube")
        XCTAssertNil(base.film)
        XCTAssertEqual(base.lookPick, pick.text)

        var edited = shot
        edited.exposure += 0.7
        edited.shadows = 30
        edited.temperature = 4100
        edited.tone[curve: .rgb] = [CurvePoint(0, 0.1), CurvePoint(1, 1)]
        edited.finish.warmth = 20
        let there = LookBase.carry(edited, from: shot, to: base)
        XCTAssertEqual(there.exposure, base.exposure + 0.7, accuracy: 1e-5)
        XCTAssertEqual(there.shadows, 30)
        XCTAssertEqual(there.temperature, 4100, "a white set by hand stays")
        XCTAssertEqual(there.finish, edited.finish)
        let back = LookBase.carry(there, from: base, to: shot)
        XCTAssertEqual(back.exposure, edited.exposure, accuracy: 1e-5)
        var same = back
        same.exposure = edited.exposure
        XCTAssertEqual(same, edited)
        XCTAssertEqual(LookBase.carry(LookBase.carry(shot, from: shot, to: base), from: base, to: shot), shot, "untouched: to the last digit")
    }

    func testBlackAndWhiteHidesTheSaturationAndGivesItBack() {
        let shot = develop(film: "portra400", contrast: 0)
        var grey = develop(film: nil, contrast: 0)
        grey.saturation = -100
        grey.lookPick = "mono:trix@80"
        var edited = shot
        edited.saturation = 25
        let mono = LookBase.carry(edited, from: shot, to: grey)
        XCTAssertEqual(mono.saturation, -100)
        XCTAssertEqual(LookBase.carry(mono, from: grey, to: shot, saturation: 25), edited)
    }

    // MARK: - Finish

    func testFinishIsKept() throws {
        var f = Finish()
        XCTAssertTrue(f.toJson().isEmpty)
        f.on = false
        XCTAssertEqual(f.tidy, .none, "an eye over nothing is no edit")
        f.exposure = -0.35
        f.saturation = 12
        f.tone[curve: .blue] = [CurvePoint(0, 0), CurvePoint(0.5, 0.6), CurvePoint(1, 1)]
        let text = try JSONSerialization.data(withJSONObject: f.toJson())
        XCTAssertEqual(Finish.parse(try JSONSerialization.jsonObject(with: text)), f)
        XCTAssertEqual(Finish.parse(["exposure": 90, "warmth": "a lot"]).exposure, 2)
        XCTAssertEqual(Finish.parse("nonsense"), .none)
    }

    func testFinishKeepsBlackAndWhiteAndNeverTurnsBack() throws {
        XCTAssertNil(FinishTable(.none))
        for (e, c, w) in [(2, 0, 0), (-2, 0, 0), (0, 100, 0), (0, -100, 0), (0, 0, 100), (0, 0, -100), (1.5, 60, -70)] as [(Float, Float, Float)] {
            var f = Finish()
            f.exposure = e
            f.contrast = c
            f.warmth = w
            let t = try XCTUnwrap(FinishTable(f)), n = FinishTable.size
            for k in 0..<3 {
                XCTAssertEqual(t.data[k], 0, accuracy: 1e-5)
                XCTAssertEqual(t.data[(n - 1) * 4 + k], 1, accuracy: 1e-4)
                for i in 1..<n { XCTAssertGreaterThanOrEqual(t.data[i * 4 + k], t.data[(i - 1) * 4 + k] - 1e-6, "\(e) \(c) \(w) \(k) \(i)") }
            }
            f.on = false
            XCTAssertNil(FinishTable(f), "the eye")
        }
        var warm = Finish()
        warm.warmth = 50
        let g = warm.gains()
        XCTAssertGreaterThan(g[0], 1)
        XCTAssertLessThan(g[2], 1)
        XCTAssertEqual(0.2289746 * g[0] + 0.6917385 * g[1] + 0.0792869 * g[2], 1, accuracy: 1e-5, "warmer, not lighter")
    }

    func testFinishInThePicture() {
        let copy = StagedDevelopTests.photo()
        let canvas = StagedDevelopTests.Canvas(copy, staged: false, width: 640, height: 480)
        for wide in [false, true] {
            var p = copy.defaults
            p.wideColor = wide
            func draw(_ change: (inout Finish) -> Void) -> [Double] {
                var q = p
                change(&q.finish)
                let px = canvas.draw(copy.shaderParams(q, lut: nil, film: nil))
                return (0..<3).map { c in stride(from: c, to: px.count, by: 4).reduce(0.0) { $0 + Double(px[$1]) } / Double(px.count / 4) }
            }
            let plain = canvas.draw(copy.shaderParams(p, lut: nil, film: nil))
            var off = p
            off.finish.warmth = 80
            off.finish.on = false
            XCTAssertEqual(canvas.draw(copy.shaderParams(off, lut: nil, film: nil)), plain, "switched off: bit for bit")
            let was = draw { _ in }
            XCTAssertGreaterThan(draw { $0.exposure = 1 }.reduce(0, +), was.reduce(0, +) + 20)
            // The first and third bytes are red and blue in one order or the other.
            let warm = draw { $0.warmth = 100 }, cold = draw { $0.warmth = -100 }
            XCTAssertGreaterThan(abs((warm[0] - warm[2]) - (cold[0] - cold[2])), 10)
            XCTAssertLessThan((warm[0] - was[0]) * (warm[2] - was[2]), 0)
            var grey = p
            grey.finish.saturation = -100
            let px = canvas.draw(copy.shaderParams(grey, lut: nil, film: nil))
            var spread = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                let c: [Int] = [Int(px[i]), Int(px[i + 1]), Int(px[i + 2])]
                spread = max(spread, c.max()! - c.min()!)
            }
            XCTAssertLessThanOrEqual(spread, 2, "no colour left, wide \(wide)")
        }
    }

    /** The curves of Lab in Finish are those of the light: on a picture without effects the same, alone and with the lightness. */
    func testLabInFinishIsLabInTheLight() throws {
        let copy = StagedDevelopTests.photo(width: 320, height: 240)
        let a = [CurvePoint(0, 0), CurvePoint(0.35, 0.25), CurvePoint(0.5, 0.5), CurvePoint(0.65, 0.75), CurvePoint(1, 1)]
        for wide in [false, true] {
            for light in [false, true] {
                var t = Tone()
                t[curve: .labA] = a
                t[curve: .labB] = [CurvePoint(0, 0.02), CurvePoint(0.5, 0.47), CurvePoint(1, 1)]
                if light { t[curve: .luma] = [CurvePoint(0, 0), CurvePoint(0.4, 0.3), CurvePoint(1, 1)] }
                var p = copy.defaults
                p.wideColor = wide
                let plain = try WideColorTests.rendered(copy, p)
                var q = p
                p.tone = t
                q.finish.tone = t
                let x = try WideColorTests.rendered(copy, p), y = try WideColorTests.rendered(copy, q)
                XCTAssertNotEqual(x, plain)
                XCTAssertLessThan(zip(x, y).map { abs(Int($0) - Int($1)) }.max() ?? 0, 65, "wide \(wide) light \(light)")
            }
        }
    }

    func testFinishDialsTurnAndSwitchOn() {
        var f = Finish()
        FinishDial.warmth.set(31.4, on: &f)
        XCTAssertEqual(f.warmth, 31)
        f.on = false
        FinishDial.exposure.set(-0.21, on: &f)
        XCTAssertEqual(f.exposure, -0.2, accuracy: 1e-5)
        XCTAssertTrue(f.on)
        XCTAssertEqual(FinishDial.exposure.text(-0.2, turning: false), "\u{2212}0.2")
    }

    // MARK: - Detail

    func testDetailIsShownAsItIsAndGoesBackExactly() {
        var shot = DevelopParams()
        shot.sharpening = 14.4
        shot.denoise = 17.3
        var p = shot
        XCTAssertEqual(EditDial.noise.text(EditDial.noise.value(p, from: shot)), "17")
        EditDial.noise.set(40, on: &p, from: shot)
        XCTAssertEqual(p.denoise, 40)
        XCTAssertEqual(p.colorDenoise, 17.3, "the colour noise stays where it was")
        EditDial.noise.set(17, on: &p, from: shot)
        XCTAssertEqual(p, shot, "back home is no edit")
        EditDial.colorNoise.set(200, on: &p, from: shot)
        XCTAssertEqual(p.colorDenoise, 100)
        let to = CopiedEdits(p, shot: shot, raw: true, source: .asset(id: "a", raw: true)).pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params
        XCTAssertEqual(to.colorDenoise, 100)
        XCTAssertEqual(to.sharpening, DevelopParams().sharpening, "not turned, not copied")
    }

    // MARK: - Effects

    private func filmShot() -> DevelopParams {
        var p = DevelopParams()
        p.film = "portra400"
        p.filmGrain = 100
        return p
    }

    func testTheGrainOfAFilmIsTheStocks() {
        XCTAssertEqual(EditDial.effects(shot: DevelopParams()), [.grain, .bloom, .halation])
        XCTAssertEqual(EditDial.effects(shot: filmShot()), [.filmGrain, .bloom, .halation])
        XCTAssertEqual(EditDial.grain.on(raw: true, shot: filmShot()), .filmGrain)
        XCTAssertEqual(EditDial.filmGrain.on(raw: false, shot: DevelopParams()), .grain)
        XCTAssertEqual(EditDial.filmGrain.text(EditDial.filmGrain.value(filmShot(), from: filmShot())), "100")
        XCTAssertEqual(EditDial.localContrast.text(20), "+20")
        XCTAssertTrue(EditDial.localContrast.isRest)
        for d in EditDial.effects(shot: nil) + [.filmGrain] { XCTAssertFalse(d.isRest) }
    }

    /** Adjust's first row and the one behind More: together every dial that is no effect, each once. */
    func testRowsOfAdjust() {
        XCTAssertEqual(EditDial.main(raw: true, shot: nil), [.exposure, .contrast, .highlights, .shadows, .temperature, .saturation])
        XCTAssertEqual(EditDial.main(raw: false, shot: nil), [.exposure, .contrast, .highlights, .shadows, .warmth, .saturation])
        XCTAssertEqual(EditDial.rest, [.whites, .blacks, .localContrast, .tint, .sharpening, .noise, .colorNoise])
        XCTAssertEqual(EditDial.more.map(\.title), ["More light", "Color", "Detail"])
        let all = EditDial.main(raw: true, shot: nil) + EditDial.main(raw: false, shot: nil) + EditDial.rest
        XCTAssertEqual(Set(all), Set(EditDial.allCases.filter { !$0.isEffect }))
        for raw in [true, false] { XCTAssertTrue(Set(EditDial.main(raw: raw, shot: nil)).isDisjoint(with: EditDial.rest)) }
        XCTAssertEqual(EditDial.white(raw: true), [.temperature, .tint])
        XCTAssertEqual(EditDial.white(raw: false), [.warmth, .tint])
        Strings.choose(.ukrainian)
        defer { Strings.choose(.system) }
        for part in EditDial.more { XCTAssertNotEqual(tr(part.title), part.title) }
    }

    func testGrainGoesAlongToAnotherKindOfFilm() {
        let plain = DevelopParams(), film = filmShot()
        var p = plain
        EditDial.grain.set(30, on: &p, from: plain)
        EditDial.bloom.set(25, on: &p, from: plain)
        let there = LookBase.carry(p, from: plain, to: film)
        XCTAssertEqual(there.filmGrain, 160)
        XCTAssertEqual(there.grain, 0, "nothing hidden left behind")
        XCTAssertEqual(there.bloom, 25)
        XCTAssertEqual(LookBase.carry(there, from: film, to: plain), p, "and back")
    }

    func testEffectsAreCopiedAsDistances() throws {
        let plain = DevelopParams(), film = filmShot()
        var p = film
        EditDial.filmGrain.set(140, on: &p, from: film)
        EditDial.localContrast.set(-15, on: &p, from: film)
        let copied = CopiedEdits.forPreset(p, shot: film, raw: true, parts: [.finish, .light])
        let read = try XCTUnwrap(CopiedEdits.parse(JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: copied.toJson()))))
        XCTAssertEqual(read, copied)
        XCTAssertEqual(read.pasted(on: plain, shot: plain, raw: true).params.grain, 20)
        XCTAssertEqual(read.pasted(on: plain, shot: plain, raw: true).params.localContrast, -15)
        XCTAssertEqual(read.pasted(on: film, shot: film, raw: true).params, p)
        XCTAssertEqual(CopiedEdits(film, shot: film, raw: true, source: .asset(id: "a", raw: true)).pasted(on: p, shot: film, raw: true).params, film,
                       "untouched effects put the other photo's back")
    }

    /** Presets saved while grain, bloom, halation and local contrast were a part of Detail, and Finish was only the tone. */
    func testOldPresetsKeepTheirEffects() throws {
        let plain = DevelopParams()
        let detail = try XCTUnwrap(CopiedEdits.parse(["parts": ["detail"], "values": ["grain": 20, "bloom": 30, "localContrast": -15, "sharpening": 9]]))
        let out = detail.pasted(on: plain, shot: plain, raw: true).params
        XCTAssertEqual(out.grain, 20)
        XCTAssertEqual(out.bloom, 30)
        XCTAssertEqual(out.localContrast, -15)
        XCTAssertEqual(CopiedEdits.parse(detail.toJson()), detail, "saved again it is still an old one")
        // An old Finish never said anything about grain, nor an old Light about local contrast.
        var p = plain
        p.grain = 40
        p.localContrast = 10
        let tone = try XCTUnwrap(CopiedEdits.parse(["parts": ["finish", "light"], "finish": ["contrast": 12]]))
        let after = tone.pasted(on: p, shot: plain, raw: true).params
        XCTAssertEqual(after.grain, 40)
        XCTAssertEqual(after.localContrast, 10)
        XCTAssertEqual(after.finish.contrast, 12)
    }

    func testAnEffectInAJpegIsNotPastedTwice() {
        let plain = DevelopParams()
        var p = plain
        p.grain = 20
        p.bloom = 30
        let copied = CopiedEdits(p, shot: plain, raw: true, source: .asset(id: "a", raw: true))
        let out = copied.pasted(on: plain, looks: OneLook(shot: plain), raw: false, baked: [.grain]).params
        XCTAssertEqual(out.grain, 0)
        XCTAssertEqual(out.bloom, 30)
    }

    func testLeakAndFrameAreCopiedWhereTheyChanged() throws {
        let shot = DevelopParams()
        var p = shot
        XCTAssertEqual(CopiedExtras(p, shot: shot).toJson().count, 0)
        p.anotherLeak(width: 400, height: 300, shortSideSprockets: false, seed: 7)
        p.imprint = Imprint(.date(text: "'26 12 25", style: .classic))
        let e = CopiedExtras(p, shot: shot)
        XCTAssertEqual(e.leak, p.filmLeaks[0])
        // From a cropped photo and back into the same crop it is where it was.
        var cropped = shot
        cropped.cropLeft = 0.25
        cropped.cropBottom = 0.5
        cropped.anotherLeak(width: 400, height: 300, shortSideSprockets: false, seed: 7)
        let back = CopiedExtras.placed(try XCTUnwrap(CopiedExtras(cropped, shot: shot).leak), cropped.crop)
        XCTAssertEqual(back.cx, cropped.filmLeaks[0].cx, accuracy: 1e-4)
        XCTAssertEqual(back.h, cropped.filmLeaks[0].h, accuracy: 1e-4)
        XCTAssertEqual(e.frame, .dateStamp)
        XCTAssertEqual(CopiedExtras(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: e.toJson()))), e)
        // Switched off is a change too.
        p.setLeak(on: false)
        p.setImprint(on: false)
        let off = CopiedExtras(p, shot: shot)
        XCTAssertTrue(off.leakChanged && off.frameChanged)
        XCTAssertNil(off.leak)
        XCTAssertEqual(off.frame, .none)
    }

    func testEffectsAreKept() throws {
        var p = filmShot()
        p.filmGrain = 140
        p.grain = 12
        p.bloom = 33
        p.localContrast = -15
        let kept = try XCTUnwrap(Edits.decode(try XCTUnwrap(Edits.encode(p, defaults: DevelopParams())), defaults: DevelopParams()))
        XCTAssertEqual(kept, p)
    }

    // MARK: - Crop

    func testCropDials() {
        var p = DevelopParams()
        CropDial.straighten.set(3.14, on: &p)
        XCTAssertEqual(p.straighten, 3.1, accuracy: 1e-5)
        XCTAssertEqual(CropDial.straighten.text(3.1, turning: false), "+3.1°")
        CropDial.straighten.set(90, on: &p)
        XCTAssertEqual(p.straighten, 45)
        CropDial.vertical.set(-12.4, on: &p)
        XCTAssertEqual(p.perspectiveVertical, -12)
        let labels = CropDial.straighten.ticks(at: 0, reach: 100, in: -45...45).compactMap(\.label)
        XCTAssertEqual(labels, ["\u{2212}10", "\u{2212}5", "0", "+5", "+10"])
    }

    func testExportSheetKnowsTheCut() {
        XCTAssertTrue(CropDial.size(4000, 3000, nil) == (4000, 3000))
        var p = DevelopParams()
        p.rotation = 1
        p = p.withCrop(CropRect(0, 0, 0.5, 0.5))
        XCTAssertTrue(CropDial.size(4000, 3000, p) == (1500, 2000))
        XCTAssertEqual(ExportChoice.Side.offered(1500, 2000), [.full, .small], "nothing larger than what is left")
    }

    func testShapeFollowsAnUndo() {
        let full = CropMath.full
        XCTAssertEqual(CropDial.standing(full, .r3x2, frameWidth: 2000, frameHeight: 3000), true)
        XCTAssertEqual(CropDial.standing(full, .r3x2, frameWidth: 3000, frameHeight: 2000), false)
        XCTAssertNil(CropDial.standing(CropRect(0, 0, 0.5, 1), .r3x2, frameWidth: 3000, frameHeight: 2000), "another shape: let go")
        XCTAssertNotNil(CropDial.standing(CropRect(0, 0, 2 / 3, 1), .square, frameWidth: 3000, frameHeight: 2000))
    }

    /** A crop drag reuses the scale of the step before: it has to be the same as one worked out anew. */
    func testLensOfACropDragIsTheSame() {
        let copy = WideColorTests.chart()
        var p = copy.defaults
        for straighten: Float in [0, 7] {
            p.straighten = straighten
            for right: Float in [1, 0.9, 0.6] {
                let cut = p.withCrop(CropRect(0.1, 0, right, 0.8))
                let kept = copy.lensFor(cut), anew = LensTransform(info: copy.snapshot.lens, params: cut)
                XCTAssertEqual(kept.zoom, anew.zoom, accuracy: 1e-9)
                XCTAssertEqual(kept.outputWidth, anew.outputWidth)
                XCTAssertEqual(kept.outputHeight, anew.outputHeight)
            }
        }
    }

    func testGeometryIsAPartOfItsOwn() {
        var a = DevelopParams(), b = DevelopParams()
        a.exposure = 1
        b.rotation = 1
        b.flipHorizontal = true
        b.straighten = 2
        b.perspectiveHorizontal = 5
        b = b.withCrop(CropRect(0.1, 0.2, 0.8, 0.9))
        let c = a.withGeometry(of: b)
        XCTAssertEqual(c.exposure, 1)
        XCTAssertEqual(c.crop, b.crop)
        XCTAssertTrue(c.sameGeometry(as: b))
        XCTAssertFalse(a.sameGeometry(as: b))
        XCTAssertEqual(c.withGeometry(of: a), a)
    }

    func testCopyLeavesTheCropUnlessAsked() {
        let key = EditKey.asset(id: "a", raw: true)
        var p = DevelopParams()
        p.finish.contrast = 9
        p.straighten = 4
        let usual = CopiedEdits(p, shot: DevelopParams(), raw: true, source: key).pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params
        XCTAssertEqual(usual.finish, p.finish)
        XCTAssertEqual(usual.straighten, 0)
        let all = CopiedEdits(p, shot: DevelopParams(), raw: true, source: key, parts: Set(EditPart.allCases))
            .pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params
        XCTAssertEqual(all.straighten, 4)
    }

    func testExportIsTheSizeTheEditorPromises() throws {
        let w = 640, h = 480
        let data = SyntheticBayerDng.build(width: w, height: h, pixels: [UInt16](repeating: 1500, count: w * h), white: 4095)
        let url = ProcessScratch.temporary.appendingPathComponent("crop-\(UUID().uuidString).dng")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        var p = copy.defaults
        p.rotation = 1
        p.straighten = 3
        p.finish.exposure = 0.3
        p = p.withCrop(CropRect(0.1, 0.25, 0.7, 0.9))
        let lens = copy.lensFor(p)
        let out = try Exporter().export(image, sourceName: "crop", params: copy.shaderParams(p, lut: nil, film: nil), settings: ExportSettings(format: .png))
        defer { try? FileManager.default.removeItem(at: out) }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil)), made = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(made.width, lens.outputWidth)
        XCTAssertEqual(made.height, lens.outputHeight)
        XCTAssertLessThan(made.width, copy.lensFor(p.withoutCrop()).outputWidth)
    }

    func testExportIsThePictureOfTheEditor() async throws {
        let w = 640, h = 480
        var px = [UInt16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
            let more: Int = (x + y) % 2 == 0 ? 500 * y / h : 0
            px[y * w + x] = UInt16(560 + 1800 * x / w + more)
        }
        }
        let url = ProcessScratch.temporary.appendingPathComponent("same-\(UUID().uuidString).dng")
        try SyntheticBayerDng.build(width: w, height: h, pixels: px, white: 4095).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        let film = try FilmStocks.load(try XCTUnwrap(FilmStocks.byId("portra400"))).withPrintP3()
        var p = copy.defaults
        p.wideColor = true
        p.film = "portra400"
        p.filmAmount = 80
        p.finish.contrast = 40
        p.finish.warmth = 30
        p.finish.saturation = -20
        p.finish.tone[curve: .luma] = [CurvePoint(0, 0), CurvePoint(0.5, 0.42), CurvePoint(1, 1)]
        p = p.withCrop(CropRect(0.25, 0.1, 0.9, 0.8))
        let shown = try await copy.image(p, lut: nil, film: film, maxDimension: 640, renderer: ThumbnailRenderer())
        let out = try Exporter().export(image, sourceName: "same", params: copy.shaderParams(p, lut: nil, film: film), settings: ExportSettings(format: .png))
        defer { try? FileManager.default.removeItem(at: out) }
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(out as CFURL, nil)), made = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // Both into the same small picture, so that the grain and the scaling don't count.
        func small(_ i: CGImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 32 * 24 * 4)
            let c = try XCTUnwrap(CGContext(data: &data, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                                            space: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.interpolationQuality = .high
            c.draw(i, in: CGRect(x: 0, y: 0, width: 32, height: 24))
            return data
        }
        let a = try small(shown), b = try small(made)
        let off = zip(a, b).map { abs(Int($0) - Int($1)) }
        XCTAssertLessThan(Double(off.reduce(0, +)) / Double(off.count), 1.5)
        XCTAssertLessThanOrEqual(off.max() ?? 99, 10)
    }
}
