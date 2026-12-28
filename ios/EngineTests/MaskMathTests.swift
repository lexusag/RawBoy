import XCTest
@testable import RawBoyEngine

/** The editor's masks under the fingers, and copied to photos that are framed another way. */
final class MaskMathTests: XCTestCase {
    private let math = MaskMath(width: 4000, height: 3000)
    private typealias V = SIMD2<Double>

    private func radial(_ cx: Float = 0.5, _ cy: Float = 0.5, _ rx: Float = 0.2, _ ry: Float = 0.1, _ angle: Float = 0) -> MaskLayer {
        MaskLayer(id: "r", name: "r", shape: .radial(cx: cx, cy: cy, rx: rx, ry: ry, angle: angle, feather: 40))
    }

    private func near(_ a: V, _ b: V, _ within: Double = 1, _ note: String = "", line: UInt = #line) {
        XCTAssertLessThan(hypot(a.x - b.x, a.y - b.y), within, "\(a) \(b) \(note)", line: line)
    }

    func testAnEdgeMovesAloneWhateverTheAngle() throws {
        for angle in [Float(0), 35, 90, -120] {
            let l = radial(0.5, 0.5, 0.2, 0.1, angle), e = try XCTUnwrap(math.ellipse(l))
            for i in 0..<4 {
                let (u, v) = [(1.0, 0.0), (0, 1), (-1, 0), (0, -1)][i], out = MaskMath.turned(V(u, v), e.angle) * 100
                let after = try XCTUnwrap(math.ellipse(math.dragged(l, .side(i), from: e.at(u, v), to: e.at(u, v) + out)))
                near(after.at(u, v), e.at(u, v) + out, 1, "side \(i) at \(angle)")
                near(after.at(-u, -v), e.at(-u, -v), 1, "across \(i) at \(angle)")
                near(after.at(v, u) - after.centre, e.at(v, u) - e.centre, 1, "the other radius")
            }
        }
    }

    func testMasksNeverTurnInsideOut() throws {
        let l = radial(), e = try XCTUnwrap(math.ellipse(l))
        let after = try XCTUnwrap(math.ellipse(math.dragged(l, .side(0), from: e.at(1, 0), to: e.at(-9, 0))))
        XCTAssertGreaterThan(after.rx, 0)
        near(after.at(-1, 0), e.at(-1, 0), 2)
        let g = MaskLayer(id: "g", name: "g", shape: .linear(x0: 0.5, y0: 0.6, x1: 0.5, y1: 0.4, curve: 0)), was = try XCTUnwrap(math.line(g))
        let moved = try XCTUnwrap(math.line(math.dragged(g, .start, from: was.start, to: was.start + V(0, -2500))))
        // An end goes where the finger does, past the other too, which stays. On top of it there is still a gradient.
        near(moved.end, was.end)
        near(moved.start, was.start + V(0, -2500))
        let short = try XCTUnwrap(math.line(math.dragged(g, .start, from: was.start, to: was.end)))
        XCTAssertGreaterThan(hypot(short.start.x - short.end.x, short.start.y - short.end.y), 1)
    }

    func testTwoFingersCarryTheMaskAndItsPaint() throws {
        var l = radial()
        l.strokes = [BrushStroke(id: "s", erase: true, auto: false, radius: 0.05, hardness: 50, flow: 100, points: [0.5, 0.5, 0.6, 0.5])]
        let m = MaskMove(pivot: V(2000, 1500), shift: V(100, 50), scale: 1.5, turn: .pi / 2)
        let out = math.moved(l, m, strokes: true), e = try XCTUnwrap(math.ellipse(out))
        near(e.centre, V(2100, 1550))
        XCTAssertEqual(e.rx, 1200, accuracy: 1)
        XCTAssertEqual(e.angle, .pi / 2, accuracy: 1e-4)
        XCTAssertEqual(out.strokes[0].radius, 0.075, accuracy: 1e-5)
        XCTAssertNotEqual(out.strokes[0].id, "s")
        // 400 px to the right became 600 px down.
        near(V(Double(out.strokes[0].points[2]) * 4000, Double(out.strokes[0].points[3]) * 3000), V(2100, 2150))
        XCTAssertEqual(math.moved(l, m).strokes, l.strokes)
    }

    func testTheWholePhotoStaysWhole() {
        let l = math.new(.whole, name: "w", centre: V(1, 1), height: 100, down: V(0, 1))
        XCTAssertEqual(LayerKind(l), .whole)
        XCTAssertEqual(math.moved(l, MaskMove(shift: V(500, 0), scale: 0.2)).shape, l.shape)
        XCTAssertNil(math.place(l))
        XCTAssertEqual(MaskDial.of(l, brushing: false), [.strength])
    }

    // MARK: - On the screen

    private func copy(_ change: (inout DevelopParams) -> Void = { _ in }) -> (WorkingCopy, DevelopParams) {
        let c = StagedDevelopTests.photo(width: 400, height: 300)
        var p = c.defaults
        change(&p)
        return (c, p)
    }

    func testScreenAndImageAgree() throws {
        let (c, p) = copy { $0.cropLeft = 0.1; $0.cropTop = 0.2; $0.cropRight = 0.8; $0.cropBottom = 0.9; $0.straighten = 6; $0.rotation = 1 }
        for (center, scale) in [(nil, 1), ((400, 300), 1.7)] as [((Float, Float)?, Float)] {
            let place = try XCTUnwrap(MaskPlace(lens: c.lensFor(p), view: (900, 1200), center: center, scale: scale))
            for s in [V(450, 600), V(200, 500), V(800, 900)] { near(place.screen(place.image(s)), s, 0.5) }
            // A new mask is in the middle and stands upright on the screen, whichever way the image lies.
            let l = place.new(.radial, name: "x"), e = try XCTUnwrap(place.math.ellipse(l))
            near(place.screen(e.centre), place.middle, 1)
            let side = place.screen(e.at(1, 0)) - place.screen(e.centre)
            XCTAssertLessThan(abs(side.y), abs(side.x) * 0.05)
            let g = try XCTUnwrap(place.math.line(place.new(.gradient, name: "g")))
            XCTAssertGreaterThan(place.screen(g.start).y, place.screen(g.end).y + 50)
            // Sky has its full effect at the top of the screen, ground at the bottom.
            let sky = try XCTUnwrap(place.math.line(place.new(.sky, name: "s"))), ground = try XCTUnwrap(place.math.line(place.new(.ground, name: "g")))
            XCTAssertLessThan(place.screen(sky.start).y, place.screen(sky.end).y - 50)
            XCTAssertLessThan(place.screen(sky.end).y, place.middle.y + 10)
            XCTAssertGreaterThan(place.screen(ground.start).y, place.screen(ground.end).y + 50)
            XCTAssertGreaterThan(place.screen(ground.end).y, place.middle.y - 10)
        }
    }

    /** The list's icon is the side a gradient works on as the photo is seen, whichever way it was turned or flipped since. */
    func testTheIconFollowsThePhoto() throws {
        func place(_ change: (inout DevelopParams) -> Void = { _ in }) throws -> MaskPlace {
            let (c, p) = copy(change)
            return try XCTUnwrap(MaskPlace(lens: c.lensFor(p), view: (900, 900), center: nil, scale: 1))
        }
        let sky = try place().new(.sky, name: "s"), up = LayerWay.sky.icon, down = LayerWay.ground.icon
        XCTAssertEqual(LayerKind.icon(sky, try place()), up)
        XCTAssertEqual(LayerKind.icon(sky, try place { $0.rotation = 2 }), down, "upside down it works on the lower side")
        for turn in 0..<4 {
            let turned = try place { $0.rotation = turn }
            XCTAssertEqual(LayerKind.icon(turned.new(.sky, name: "s"), turned), up)
            XCTAssertEqual(LayerKind.icon(turned.new(.ground, name: "g"), turned), down)
        }
        var inverted = sky
        inverted.invert = true
        XCTAssertEqual(LayerKind.icon(inverted, try place()), down)
    }

    func testFingersFindTheHandles() throws {
        let (c, p) = copy()
        let place = try XCTUnwrap(MaskPlace(lens: c.lensFor(p), view: (1200, 900), center: nil, scale: 1))
        for kind in [LayerKind.radial, .gradient] {
            let l = place.new(kind, name: "x")
            for h in place.handles(l, unit: 3) { XCTAssertEqual(place.grip(l, at: h.at + V(20, -20), unit: 3), h.grip) }
            XCTAssertNil(place.grip(l, at: V(5, 5), unit: 3), "beside the handles the finger has the photo")
        }
        XCTAssertNil(place.grip(place.new(.whole, name: "x"), at: place.middle, unit: 3))
        // Something small stays in sight between the handles, and they are apart.
        let spot = place.new(.radial, name: "x"), e = try XCTUnwrap(place.math.ellipse(spot))
        let face = place.math.moved(spot, MaskMove(pivot: e.centre, scale: 60 / place.scale / min(e.rx, e.ry)))
        let at = place.handles(face, unit: 3).map(\.at)
        for (i, a) in at.enumerated() {
            XCTAssertGreaterThan(hypot(a.x - place.middle.x, a.y - place.middle.y), 60 + 13 * 3)
            for b in at.dropFirst(i + 1) { XCTAssertGreaterThan(hypot(a.x - b.x, a.y - b.y), 26 * 3) }
        }
    }

    // MARK: - To another photo

    private func frame(_ size: (Int, Int), _ change: (inout DevelopParams) -> Void = { _ in }) -> (MaskFrame, LensTransform) {
        let c = StagedDevelopTests.photo(width: size.0, height: size.1)
        var p = c.defaults
        change(&p)
        let lens = c.lensFor(p)
        return (MaskFrame(lens), lens)
    }

    /** The same place of the frame, and a circle stays a circle, between any two ways of holding, cropping and turning. */
    func testMasksLandAtTheSamePlaceOfTheFrame() throws {
        let ways: [((Int, Int), (inout DevelopParams) -> Void)] = [
            ((400, 300), { _ in }), ((300, 400), { _ in }), ((200, 150), { $0.rotation = 1 }),
            ((400, 300), { $0.cropLeft = 0.3; $0.cropTop = 0.1; $0.cropRight = 0.9; $0.cropBottom = 0.8; $0.straighten = -8 }),
        ]
        for (i, a) in ways.enumerated() {
            let (from, lensA) = frame(a.0, a.1)
            // A circle a third across and a quarter down the frame.
            let at = lensA.source(Double(lensA.outputWidth) / 3, Double(lensA.outputHeight) / 4)
            let x = Float(at[0] / Double(lensA.width)), y = Float(at[1] / Double(lensA.height))
            var l = MaskLayer(id: "c", name: "c", shape: .radial(cx: x, cy: y, rx: 0.05, ry: 0.05, angle: 0, feather: 0))
            l.strokes = [BrushStroke(id: "s", erase: false, auto: false, radius: 0.02, hardness: 50, flow: 100, points: [x, y])]
            for (k, b) in ways.enumerated() {
                let (to, lensB) = frame(b.0, b.1)
                let there = try XCTUnwrap(from.carried([l], to: to).first)
                guard case let .radial(cx, cy, rx, ry, _, _) = there.shape else { return XCTFail() }
                let o = lensB.output(Double(cx) * Double(lensB.width), Double(cy) * Double(lensB.height))
                XCTAssertEqual(o[0] / Double(lensB.outputWidth), 1.0 / 3, accuracy: 0.01, "\(i) to \(k)")
                XCTAssertEqual(o[1] / Double(lensB.outputHeight), 0.25, accuracy: 0.01, "\(i) to \(k)")
                XCTAssertEqual(rx, ry)
                XCTAssertEqual(there.strokes[0].points[0], cx, accuracy: 1e-3)
                if i == k { XCTAssertEqual(there, l) }
            }
        }
    }

    /** A tilted oval pasted onto a mirrored photo leans the other way, as the picture under it does. */
    func testATiltMirrorsWithThePhoto() throws {
        let (from, _) = frame((400, 300))
        let oval = MaskLayer(id: "o", name: "o", shape: .radial(cx: 0.4, cy: 0.5, rx: 0.2, ry: 0.05, angle: 30, feather: 0))
        func tilt(_ change: @escaping (inout DevelopParams) -> Void) throws -> Double {
            let (to, _) = frame((400, 300), change)
            guard case let .radial(_, _, _, _, angle, _) = try XCTUnwrap(from.carried([oval], to: to).first).shape else { throw XCTSkip() }
            // An oval is the same turned half round.
            return (Double(angle) + 360).truncatingRemainder(dividingBy: 180)
        }
        XCTAssertEqual(try tilt { $0.flipHorizontal = true }, 150, accuracy: 0.5)
        XCTAssertEqual(try tilt { $0.flipVertical = true }, 150, accuracy: 0.5)
        // Both: a half turn, the same oval.
        XCTAssertEqual(try tilt { $0.flipHorizontal = true; $0.flipVertical = true }, 30, accuracy: 0.5)
    }

    /** The retouch's own places: a tap on a face means the same place of the photo however it is cut, turned and zoomed. */
    func testRetouchPlaceInAnyFrame() throws {
        for (center, zoom) in [(nil, 1), ((200, 150), 1.7)] as [((Float, Float)?, Float)] {
            let (c, p) = copy {
                $0.rotation = 1
                $0.flipHorizontal = true
                $0.straighten = 6
                ($0.cropLeft, $0.cropTop, $0.cropRight, $0.cropBottom) = (0.1, 0.2, 0.8, 0.9)
            }
            let place = try XCTUnwrap(RetouchPlace(lens: c.lensFor(p), view: (900, 1200), density: 3, center: center, zoom: zoom))
            for s in [CGPoint(x: 150, y: 200), CGPoint(x: 120, y: 230)] {
                let back = place.screen(try XCTUnwrap(place.image(s)))
                XCTAssertEqual(back.x, s.x, accuracy: 0.3)
                XCTAssertEqual(back.y, s.y, accuracy: 0.3)
            }
        }
    }

    func testSourceStepsBackFromAGrowingSpot() throws {
        var s = HealSpot(x: 0.9, y: 0.5, radius: 0.01, source: [0.925, 0.5])
        RetouchDial.size.set(HealSpots.sizeValue(0.05), on: &s)
        XCTAssertEqual(try XCTUnwrap(s.source)[0], 0.79, accuracy: 1e-3, "the other side, clear of the spot")
        let once = s.source
        for r: Float in [0.03, 0.05, 0.02, 0.05] { RetouchDial.size.set(HealSpots.sizeValue(r), on: &s) }
        XCTAssertEqual(s.source, once, "up and down doesn't walk it away")
        var far = HealSpot(x: 0.2, y: 0.5, radius: 0.01, source: [0.8, 0.5])
        RetouchDial.size.set(HealSpots.sizeValue(0.02), on: &far)
        XCTAssertEqual(far.source, [0.8, 0.5])
        RetouchDial.size.set(HealSpots.sizeValue(0.01), on: &far)
        XCTAssertEqual(far.source, [0.8, 0.5])
    }

    func testCopiedRetouchAndSpots() throws {
        func roster(_ n: Int) -> FaceRoster {
            var r = FaceRoster()
            for i in 0..<n { _ = r.add(CGRect(x: 0.1 + 0.3 * Double(i), y: 0.2, width: 0.1 + 0.05 * Double(i), height: 0.2)) }
            return r
        }
        let mine = roster(2), theirs = roster(3), shot = DevelopParams(), key = EditKey.asset(id: "a", raw: true)
        var p = shot
        p.faces.set(.amount, 40, face: nil, roster: mine)
        p.faces.set(.teeth, 30, face: mine.faces[0].id, roster: mine)
        p.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.01, source: [0.6, 0.5])]
        var other = shot
        other.faces.set(.redness, 70, face: theirs.faces[2].id, roster: theirs)
        // The selected face's values, for everybody there; the other photo keeps its own faces.
        let there = CopiedEdits(p, shot: shot, raw: true, source: key, face: mine.faces[0].id).pasted(on: other, shot: shot, raw: true).params
        XCTAssertEqual(there.faces.roster, theirs)
        XCTAssertTrue(there.faces.own.isEmpty)
        XCTAssertEqual(there.faces.all[.teeth], 30)
        XCTAssertEqual(there.faces.all[.amount], 40)
        XCTAssertEqual(there.faces.all[.redness], 0)
        XCTAssertTrue(there.healSpots.isEmpty, "spots only when they are ticked")
        // Nobody selected: the largest face's.
        XCTAssertEqual(CopiedEdits(p, shot: shot, raw: true, source: key).pasted(on: shot, shot: shot, raw: true).params.faces.all[.teeth], 0)
        XCTAssertEqual(CopiedEdits(p, shot: shot, raw: true, source: key, parts: [.heal]).pasted(on: other, shot: shot, raw: true).params.healSpots, p.healSpots)
        // Copying a photo without retouch takes the other's away.
        XCTAssertEqual(CopiedEdits(shot, shot: shot, raw: true, source: key).pasted(on: other, shot: shot, raw: true).params.faces, .none)
        let preset = CopiedEdits.forPreset(p, shot: shot, raw: true, parts: [.retouch, .heal])
        XCTAssertEqual(preset.parts, [.retouch])
        XCTAssertEqual(CopiedEdits.parse(preset.toJson()), preset)
    }

    /** A finger's strokes are shortened when they are kept: pasted ones already are, or the editor would offer the same paste again. */
    func testPastedStrokesAreAsTheyAreKept() throws {
        var l = MaskLayer(id: "a", name: "Brush", shape: .brush, adjust: LayerAdjust())
        l.strokes = [BrushStroke(id: "s", erase: false, auto: false, radius: 0.0537123, hardness: 50, flow: 100, points: [0.3123456, 0.5000049, 0.61234567, 1 / 3])]
        let pasted = CopiedLayers([l], frame: nil).pasted(on: [], frame: nil)
        XCTAssertNotEqual(pasted, [l])
        XCTAssertEqual(Masks.parseFull(Masks.toFullJson(pasted)), pasted)
    }

    func testCopiedLayers() throws {
        var p = DevelopParams()
        p.masks = [radial(), MaskLayer(id: "w", name: "w", opacity: 40, shape: .brush, adjust: LayerAdjust(exposure: 1))]
        let shot = DevelopParams(), key = EditKey.asset(id: "a", raw: true)
        let all = CopiedEdits(p, shot: shot, raw: true, source: key)
        var other = DevelopParams()
        other.masks = [MaskLayer(id: "old", name: "old", shape: .brush)]
        XCTAssertEqual(all.pasted(on: other, shot: shot, raw: true).params.masks, p.masks)
        XCTAssertEqual(CopiedEdits(p, shot: shot, raw: true, source: key, parts: [.light]).pasted(on: other, shot: shot, raw: true).params.masks, other.masks)
        // One by itself comes on top, under an id of its own, until there is no more room.
        let one = CopiedEdits(layer: p.masks[1], frame: nil, source: key)
        var result = one.pasted(on: other, shot: shot, raw: true)
        XCTAssertEqual(result.params.masks.map(\.name), ["old", "w"])
        XCTAssertNotEqual(result.params.masks[1].id, "w")
        other.masks = (0..<Masks.maxLayers).map { MaskLayer(id: "\($0)", name: "", shape: .brush) }
        result = one.pasted(on: other, shot: shot, raw: true)
        XCTAssertTrue(result.layersFull)
        XCTAssertEqual(result.params, other)
        // Kept in a preset or a file.
        let layers = try XCTUnwrap(all.layers)
        XCTAssertEqual(try JSONDecoder().decode(CopiedLayers.self, from: JSONEncoder().encode(layers)).layers.map(\.id), ["r", "w"])
    }


    /** A brush's raster draws only the strokes it doesn't know: carried to another place, they are others. */
    func testStrokesCarriedElsewhereAreDrawnAnew() throws {
        let (from, _) = frame((400, 300)), (to, _) = frame((400, 300)) { $0.cropLeft = 0.3; $0.cropTop = 0.1; $0.cropRight = 0.9; $0.cropBottom = 0.8 }
        var l = MaskLayer(id: "b", name: "b", shape: .brush)
        l.strokes = [BrushStroke(id: "s", erase: false, auto: false, radius: 0.05, hardness: 50, flow: 100, points: [0.2, 0.3, 0.4, 0.3])]
        let there = from.carried([l], to: to)[0].strokes
        XCTAssertNotEqual(there[0].points, l.strokes[0].points)
        XCTAssertNotEqual(there[0].id, "s")
        // The same paste again changes nothing.
        XCTAssertEqual(from.carried([l], to: to)[0].strokes, there)
        let raster = BrushRaster(width: 40, height: 30) { fatalError("no auto mask") }
        raster.sync(l.strokes)
        XCTAssertTrue(raster.shows(l.strokes))
        XCTAssertFalse(raster.shows(there))
    }
}
