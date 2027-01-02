import XCTest
@testable import RawBoyEngine

/** Censor layers against the web's numbers (web/src/engine/__tests__/censor.test.ts has the same cases). */
final class CensorTests: XCTestCase {
    private static let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    private let source = PreviewImage(width: 4, height: 3, pixels: [UInt16](repeating: 0, count: 36), fullWidth: 4000, fullHeight: 3000)

    private func stroke(_ points: [Float], id: String? = nil, erase: Bool = false, radius: Float = 0.05, hardness: Float = 80,
                        widths: [Float]? = nil, colour: String? = nil, colourMix: Float? = nil) -> CensorStroke {
        var s = CensorStroke(id: id ?? "s\(points)", erase: erase, radius: radius, hardness: hardness, points: points)
        s.widths = widths
        s.colour = colour
        s.colourMix = colourMix
        return s
    }

    private func shape(_ kind: CensorShape.Kind = .ellipse, cx: Float = 0.5, cy: Float = 0.5, rx: Float = 0.1, ry: Float = 0.05,
                       angle: Float = 0, bend: Float = 0) -> CensorShape {
        CensorShape(kind: kind, cx: cx, cy: cy, rx: rx, ry: ry, angle: angle, bend: bend)
    }

    private func layer(_ effect: CensorEffect = .mosaic, shapes: [CensorShape] = [], strokes: [CensorStroke] = []) -> CensorLayer {
        var l = CensorLayer(effect)
        l.shapes = shapes
        l.strokes = strokes
        return l
    }

    private func mask(_ r: CensorRaster) -> [UInt8] { r.read { Array($0) } }

    private func at(_ r: CensorRaster, _ x: Float, _ y: Float) -> [UInt8] {
        let i = (Int((y * Float(r.height - 1)).rounded()) * r.width + Int((x * Float(r.width - 1)).rounded())) * 4
        return Array(mask(r)[i..<i + 4])
    }

    private func pack(_ layers: [CensorLayer], source: PreviewImage? = nil, whiteBalance: [Float] = identity) -> CensorUniforms? {
        CensorUniforms.pack(layers, imageWidth: 4000, imageHeight: 3000, rasterFor: { _ in nil }, source: source ?? self.source,
                            whiteBalance: whiteBalance, exposure: 1, contrast: 1)
    }

    // MARK: - Brush

    func testStrokesDrawAsOnTheWeb() {
        let r = CensorRaster(width: 200, height: 120)
        r.sync([
            stroke([0.1, 0.2, 0.3, 0.6, 0.5, 0.4, 0.8, 0.7], hardness: 40, widths: [0.3, 1, 0.6, 0.9], colour: "#c8a088", colourMix: 70),
            stroke([0.3, 0.3, 0.4, 0.6], erase: true, radius: 0.02, hardness: 90),
            stroke([0.9, 0.1], radius: 0.03),
        ])
        // Sums of each channel in the web's raster of the same strokes (rounding may differ by a level on edge pixels).
        let web: [[Int]] = [[490_473, 76_804, 3_129_434, 3_178_491], [563_000, 450_400, 382_840, 328_260]]
        var sums = [[Int](repeating: 0, count: 4), [Int](repeating: 0, count: 4)]
        _ = r.upload(0, fresh: true) { m, c, rect in
            XCTAssertEqual(rect, PixelRect(x: 0, y: 0, width: 200, height: 120))
            for i in 0..<200 * 120 * 4 {
                sums[0][i % 4] += Int(m.load(fromByteOffset: i, as: UInt8.self))
                sums[1][i % 4] += Int(c.load(fromByteOffset: i, as: UInt8.self))
            }
        }
        for k in 0..<2 { for c in 0..<4 { XCTAssertEqual(Double(sums[k][c]), Double(web[k][c]), accuracy: Double(web[k][c]) * 0.001) } }
    }

    func testAGrowingStrokeDrawsAsAWholeOne() {
        // An L that ends inside the box of its first leg and its second, over a stroke that fills that corner.
        let under = stroke([0.2, 0.2, 0.8, 0.2, 0.8, 0.8, 0.2, 0.8, 0.5, 0.5], radius: 0.08)
        let points: [Float] = [0.2, 0.3, 0.3, 0.3, 0.4, 0.3, 0.55, 0.3, 0.7, 0.35, 0.7, 0.5, 0.7, 0.65, 0.7, 0.8, 0.5, 0.75, 0.35, 0.65, 0.25, 0.5]
        func erase(_ n: Int) -> CensorStroke { stroke(Array(points.prefix(n)), id: "grow", erase: true, radius: 0.02) }
        let whole = CensorRaster(width: 160, height: 120)
        whole.sync([under, erase(points.count)])
        let grown = CensorRaster(width: 160, height: 120), rested = CensorRaster(width: 160, height: 120)
        for n in stride(from: 2, through: points.count, by: 2) {
            grown.sync([under, erase(n)])
            rested.sync([under, erase(n)])
            if n == 12 { rested.rest() }  // the work buffers freed in the middle: drawn whole again
        }
        for r in [grown, rested] {
            XCTAssertLessThanOrEqual(zip(mask(whole), mask(r)).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
        }
    }

    func testReportsWhatChanged() throws {
        let r = CensorRaster(width: 100, height: 100)
        let first = stroke([0.3, 0.3, 0.6, 0.7])
        r.sync([first])
        let v = r.version
        XCTAssertNil(r.pendingRect(v))
        r.sync([first, stroke([0.9, 0.9])])
        XCTAssertGreaterThan(try XCTUnwrap(r.pendingRect(v)).x, 50)
    }

    func testEraseTakesBackWhatWasPaintedBefore() {
        let r = CensorRaster(width: 100, height: 100)
        let paint = stroke([0.5, 0.5], radius: 0.1), erase = stroke([0.5, 0.5], id: "e", erase: true, radius: 0.04)
        r.sync([paint, erase])
        XCTAssertEqual(Array(at(r, 0.5, 0.5).prefix(2)), [0, 255])
        XCTAssertGreaterThan(at(r, 0.56, 0.5)[0], 200)
        r.sync([paint, erase, stroke([0.5, 0.5], id: "again", radius: 0.1)])
        XCTAssertEqual(at(r, 0.5, 0.5)[0], 255)
    }

    // MARK: - Layers

    func testPacksInFullResolutionPixels() throws {
        var mosaic = layer(shapes: [shape(angle: 90), shape(.rect)])
        mosaic.size = 0.02
        let u = try XCTUnwrap(pack([mosaic])).values
        XCTAssertEqual(u.count, 1)
        XCTAssertEqual(u.param[0], 80, accuracy: 1e-3)
        XCTAssertEqual(Array(u.shape.prefix(4)), [2000, 1500, 400, 200])
        XCTAssertEqual([u.param[2], u.param[3], u.turn[3], u.turn[7]], [0, 2, 0, 1])
        XCTAssertEqual(u.kind[1], 200, accuracy: 1e-3)  // the covers are averaged over their short radius
        XCTAssertNil(CensorUniforms.pack([mosaic], imageWidth: 4000, imageHeight: 3000, rasterFor: { _ in nil }, source: nil,
                                         whiteBalance: Self.identity, exposure: 1, contrast: 1))

        var blur = layer(.blur, shapes: [shape(cx: 0.4, cy: 0.6, angle: 30)])
        blur.size = 0.02
        blur.seed = 3
        let b = try XCTUnwrap(pack([blur], whiteBalance: [1.2, 0.1, 0, 0.05, 0.9, 0.02, 0, 0.1, 1.1])).values
        for (got, want) in zip(b.kind, [7, 200, 0, 3] as [Float]) { XCTAssertEqual(got, want, accuracy: 1e-3) }
        for (got, want) in zip(b.param, [182.4476, 1, 0, 1] as [Float]) { XCTAssertEqual(got, want, accuracy: 1e-2) }
        let inverse: [Float] = [0.837217, -0.093212, 0.001695, -0.046606, 1.118549, -0.020337, 0.004237, -0.101686, 0.91094]
        for (got, want) in zip(b.invWhiteBalance, inverse) { XCTAssertEqual(got, want, accuracy: 1e-4) }
    }

    func testBlursASmallCoverByItsSizeAndALargeOneAsALensDoes() throws {
        func disc(_ ry: Float, _ size: Float) throws -> CensorUniforms.Values {
            var l = layer(.blur, shapes: [shape(rx: 0.4, ry: ry)])
            l.size = size
            return try XCTUnwrap(pack([l])).values
        }
        XCTAssertEqual(try disc(0.01, 0.006).param[0], 36, accuracy: 1e-2)
        XCTAssertEqual(try disc(0.3, 0.006).param[0], 112, accuracy: 1e-2)
        XCTAssertEqual(try disc(0.3, CensorEffect.blur.defaultSize).param[0], 189.63, accuracy: 0.05)
        XCTAssertEqual(try disc(0.3, 0.08).param[0], 320, accuracy: 1e-1)
        XCTAssertEqual(try disc(0.3, 0.02).edge, [0.75, 0, 0, 0])
    }

    func testGoesOnToALightBlurBelowTheSmallestSizeThatHides() throws {
        func disc(_ ry: Float, _ size: Float) throws -> CensorUniforms.Values {
            var l = layer(.blur, shapes: [shape(rx: 0.4, ry: ry)])
            l.size = size
            return try XCTUnwrap(pack([l])).values
        }
        XCTAssertEqual(try disc(0.3, 0.001).param[0], 4, accuracy: 1e-2)
        XCTAssertEqual(try disc(0.01, 0.001).param[0], 4, accuracy: 1e-2)
        XCTAssertEqual(try disc(0.3, 0.005999).param[0], 112, accuracy: 0.5)
        let sizes = try (0..<60).map { try disc(0.3, 0.001 * powf(80, Float($0) / 59)).param[0] }
        for (a, b) in zip(sizes, sizes.dropFirst()) { XCTAssertGreaterThan(b, a) }
        // Over what another layer hides it stays as wide as one that hides.
        XCTAssertEqual(try disc(0.3, 0.001).extra[0], 112, accuracy: 1e-2)
        XCTAssertEqual(try disc(0.3, 0.02).extra[0], try disc(0.3, 0.02).param[0], accuracy: 1e-2)
        // Only the lens blur: the other looks keep their floor.
        XCTAssertEqual(Censor.parse([["effect": "blur", "size": 0.0001], ["effect": "mosaic", "size": 0.0001]]).map(\.size), [0.001, 0.006])
    }

    func testAStreakComesInFromTheNearerSide() throws {
        for i in 0..<40 {
            let angle = abs(Censor.leak(.streak, seed: Double(i) / 40).angle)
            XCTAssertLessThanOrEqual(min(angle, 180 - angle), 25)
        }
        var bare = layer(.leak)
        bare.light?.angle = 0
        func placed(_ l: CensorLayer, _ cx: Float) -> CensorLayer {
            var next = l
            next.shapes = [shape(cx: cx)]
            return Censor.withCover(l, next)
        }
        let left = placed(bare, 0.3)
        XCTAssertEqual([left.light?.angle, placed(bare, 0.7).light?.angle], [0, 180])
        XCTAssertEqual(placed(left, 0.9).light?.angle, 0)  // only the first cover turns it
        let f = try XCTUnwrap(Censor.leaks([left], 4000, 2000).first)
        XCTAssertEqual((f.cx - 0.6 * f.w / 2) * 4000, 0, accuracy: 0.01)
        XCTAssertGreaterThan((f.cx + f.w / 2) * 4000, 1600 * 1.3)
    }

    func testEachLookHasItsOwnEdgeSoftnessAndSavedEditsKeepTheirs() {
        XCTAssertEqual(CensorLayer(.blur).with(effect: .mosaic).softness, 0)
        XCTAssertEqual(CensorLayer(.mosaic).with(effect: .wash).softness, 60)
        var wash = layer(.wash, shapes: [shape()])
        wash.softness = 35
        let back = Censor.parse(Censor.toJson([wash]))
        XCTAssertEqual(back.map(\.effect), [.wash])
        XCTAssertEqual(back.map(\.softness), [35])
        XCTAssertEqual(Censor.parse([["effect": "blur"]]).map(\.softness), [0])
    }

    func testOnlyLayersThatCoverAreDrawn() {
        var off = layer(shapes: [shape()]), weak = layer(shapes: [shape()])
        off.enabled = false
        weak.strength = 0
        XCTAssertEqual(Censor.active([layer(shapes: [shape()]), off, weak, layer()]).count, 1)
        XCTAssertNil(pack([off, weak, layer()]))
    }

    func testLightLiesOverItsCoverAsOnTheWeb() throws {
        // cx, cy, w, h of the web's censorLeaks for this cover on a 6000 x 4000 photo.
        let leaks: [(FilmLeakType, [Float])] = [
            (.blob, [0.4, 0.6, 0.43108, 0.68686]), (.streak, [0.57046, 0.57763, 1.43727, 0.5604]), (.flare, [0.47993, 0.96899, 0.68973, 1.0346]),
            (.fog, [0.4, 0.6, 0.43108, 0.62442]), (.edge, [0.43896, 0.77988, 0.56041, 0.68686]),
        ]
        for (type, box) in leaks {
            var l = layer(.leak, shapes: [shape(cx: 0.4, cy: 0.6, angle: 30)])
            l.light = Censor.leak(type, seed: 0.3)
            let f = try XCTUnwrap(Censor.leaks([l], 6000, 4000).first)
            for (got, want) in zip([f.cx, f.cy, f.w, f.h], box) { XCTAssertEqual(got, want, accuracy: 1e-3, "\(type)") }
            XCTAssertEqual(f.angle, type == .streak ? 175 : 72, "\(type)")
        }
        // x, y, size of its censorFlares.
        let flares: [(FlareType, [Float])] = [
            (.ball, [0.4, 0.6, 0.76923]), (.veil, [0.4, 0.6, 0.5]), (.aperture, [0.31657, 0.21482, 0.5]), (.rays, [0.4, 0.6, 0.625]),
            (.star, [0.4, 0.6, 0.83333]), (.orbs, [0.4, 0.6, 0.33333]),
        ]
        for (type, want) in flares {
            var l = layer(.flare, shapes: [shape(cx: 0.4, cy: 0.6, angle: 30)])
            l.strength = 50
            l.flare = Censor.flare(type, seed: 0.3)
            let f = try XCTUnwrap(Censor.flares([l], 6000, 4000).first)
            for (got, w) in zip([f.x, f.y, f.size], want) { XCTAssertEqual(Float(got), w, accuracy: 1e-3, "\(type)") }
            XCTAssertEqual(f.intensity, 30, accuracy: 1e-3)
        }
    }

    func testCleansWhatItParses() throws {
        let parsed = Censor.parse([
            ["effect": "nope", "size": 9, "strength": -3, "strokes": [["points": [0.1, 0.2, 0.3], "radius": 7, "colour": "red"]]] as [String: Any], 5,
        ] as [Any])
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].effect, .paint)
        XCTAssertEqual(parsed[0].strength, 0)
        XCTAssertEqual(parsed[0].strokes[0].points, [0.1, 0.2])
        XCTAssertNil(parsed[0].strokes[0].colour)
        XCTAssertEqual(Censor.parse([["effect": "ink"], ["effect": "heal"], ["effect": "hatching"]]).map(\.effect), [.glass, .paint, .hatching])
        XCTAssertEqual(Censor.parse([[String: Any]](repeating: [:], count: 9)).count, Censor.maxLayers)
    }

    // MARK: - Stripes

    func testAStripeKeepsItsBend() {
        let shapes = [shape(), shape(.stripe, rx: 0.2, bend: 50)]
        let back = Censor.parse(Censor.toJson([layer(.wash, shapes: shapes)]))[0].shapes
        XCTAssertEqual(back.map(\.kind), [.ellipse, .stripe])
        XCTAssertEqual(back.map(\.bend), [0, 50])
        XCTAssertNil((Censor.toJson([layer(shapes: [shape(.rect, bend: 9)])])[0]["shapes"] as? [[String: Any]])?[0]["bend"])
        let far = Censor.parse([["effect": "blur", "shapes": [["kind": "stripe", "cx": 0.5, "cy": 0.5, "rx": 0.2, "ry": 0.05, "bend": 400]]]])
        XCTAssertEqual(far[0].shapes[0].bend, 100)
    }

    func testABentStripesBoxHangsToItsSide() throws {
        let bent = shape(.stripe, rx: 0.2, bend: 50)
        let one = try XCTUnwrap(Censor.coverBox(layer(shapes: [bent]), 3000, 2000))
        XCTAssertEqual(one.cx, 1500, accuracy: 1e-3)
        XCTAssertEqual(one.cy, 1080.2, accuracy: 0.5)
        XCTAssertEqual(one.hy, 230.2, accuracy: 0.5)
        var turned = bent
        turned.angle = 90
        let two = try XCTUnwrap(Censor.coverBox(layer(shapes: [turned, shape(rx: 0.01, ry: 0.01)]), 3000, 2000))
        XCTAssertEqual(two.hx, one.hy, accuracy: 0.5)
        XCTAssertEqual(two.cx, 1500 - 80.2, accuracy: 0.5)
    }

    func testAStripeStartsSoftUnlessSetByHand() {
        func adding(_ l: CensorLayer, _ kind: CensorShape.Kind) -> CensorLayer {
            var next = l
            next.shapes.append(CensorShape(kind: kind))
            return Censor.withCover(l, next)
        }
        XCTAssertEqual(adding(layer(), .stripe).softness, 80)
        XCTAssertEqual(adding(layer(), .rect).softness, 0)
        var hand = layer()
        hand.softness = 12
        XCTAssertEqual(adding(hand, .stripe).softness, 12)
        var two = adding(layer(.blur), .stripe)
        two.softness = 50
        two = adding(two, .stripe)
        XCTAssertEqual(two.softness, 50)
        XCTAssertEqual(two.with(effect: .paint).softness, 80)
    }

    func testLightRunsAlongAStripe() throws {
        let bent = shape(.stripe, rx: 0.2, bend: 50)
        var l = layer(.leak, shapes: [bent])
        l.softness = 80
        let band = try XCTUnwrap(Censor.leaks([l], 3000, 2000).first)
        XCTAssertTrue(band.band)
        XCTAssertEqual(band.w, 2 * 0.26, accuracy: 1e-5)
        XCTAssertEqual(band.h, 2 * 0.11 * 1.5, accuracy: 1e-5)
        XCTAssertEqual(band.variant, 100 * 0.05 / 0.11, accuracy: 1e-4)
        XCTAssertEqual(band.amount, 100 * (.pi / 4 / 0.2) * 0.26, accuracy: 1e-3)
        XCTAssertEqual(Array(FilmLeaks.pack([band], imageWidth: 3000, imageHeight: 2000, free: [band.id]).form.prefix(2)), [14, 4])
        // With a second shape it is a beam over both again.
        l.shapes.append(shape())
        XCTAssertFalse(try XCTUnwrap(Censor.leaks([l], 3000, 2000).first).band)
        var f = layer(.flare, shapes: [shape(.stripe, rx: 0.2)])
        f.flare = Censor.flare(.ball, seed: 0.3)
        XCTAssertEqual(try XCTUnwrap(Censor.fitFlare(f, 3000, 2000)).size, 2.5 * 0.05 / 0.13, accuracy: 1e-5)
    }

    func testABentStripeCoversItsMiddleLine() throws {
        let halo = PreviewImage(width: 64, height: 48, pixels: [UInt16](repeating: 0, count: 64 * 48 * 3), fullWidth: 4000, fullHeight: 3000)
        func cover(_ s: CensorShape) throws -> [Float] { CensorScatter.cover(try XCTUnwrap(pack([layer(shapes: [s])], source: halo)), 64, 48) }
        // A straight stripe is a rectangle.
        let (flat, box) = (try cover(shape(.stripe, rx: 0.2, ry: 0.1)), try cover(shape(.rect, rx: 0.2, ry: 0.1)))
        XCTAssertTrue(zip(flat, box).allSatisfy { abs($0 - $1) < 1e-5 })
        let bent = try cover(shape(.stripe, rx: 0.3, bend: 60))
        for u: Float in [-0.28, -0.15, 0, 0.15, 0.28] {
            let p = shape(.stripe, rx: 0.3, bend: 60).along(CGFloat(u) / 0.3, 64, 48)
            let (x, y) = (Int(p.x), Int(p.y))
            XCTAssertEqual(bent[y * 64 + x], 1)
            XCTAssertEqual(bent[(y - 12) * 64 + x], 0)
        }
    }

    // MARK: - Scattered light and colours

    func testStripesAndTapeCoverUpToTheirHardEdge() throws {
        let halo = PreviewImage(width: 64, height: 48, pixels: [UInt16](repeating: 0, count: 64 * 48 * 3), fullWidth: 4000, fullHeight: 3000)
        for effect in [CensorEffect.bar, .tape] {
            let box = CensorScatter.cover(try XCTUnwrap(pack([layer(effect, shapes: [shape(.rect, rx: 0.25, ry: 0.25)])], source: halo)), 64, 48)
            XCTAssertEqual(box.reduce(0, +), 32 * 32)
            XCTAssertEqual([box[8 * 64 + 16], box[8 * 64 + 15], box[7 * 64 + 16]], [1, 0, 0])
        }
    }

    func testACoveredLampLeavesTheBloomTail() throws {
        var pixels = [UInt16](repeating: 0, count: 64 * 48 * 3)
        for y in 22..<26 { for x in 30..<34 { for c in 0..<3 { pixels[(y * 64 + x) * 3 + c] = Float16(20).bitPattern } } }
        let halo = PreviewImage(width: 64, height: 48, pixels: pixels, fullWidth: 4000, fullHeight: 3000)
        let tail = PreviewImage(width: 16, height: 12 * BloomTail.bands,
                                pixels: [UInt16](repeating: Float16(1).bitPattern, count: 16 * 12 * BloomTail.bands * 3),
                                fullWidth: 4000, fullHeight: 3000)
        let scatter = CensorScatter()
        let over = try XCTUnwrap(pack([layer(shapes: [shape(rx: 0.2, ry: 0.15)])], source: halo))
        XCTAssertEqual(CensorScatter.cover(over, 64, 48)[24 * 64 + 32], 1)
        XCTAssertEqual(CensorScatter.cover(over, 64, 48)[24 * 64 + 2], 0)
        XCTAssertEqual(scatter.tail(over, halo: halo, tail: tail).pixels.max(), 0)
        var soft = layer(shapes: [shape(rx: 0.2, ry: 0.15)])
        soft.softness = 50
        let (wide, tight) = (CensorScatter.cover(try XCTUnwrap(pack([soft], source: halo)), 64, 48), CensorScatter.cover(over, 64, 48))
        XCTAssertTrue(zip(wide, tight).allSatisfy { $0 >= $1 })
        XCTAssertGreaterThan(wide.reduce(0, +), 1.5 * tight.reduce(0, +))
        let beside = try XCTUnwrap(pack([layer(shapes: [shape(cx: 0.1, rx: 0.05)])], source: halo))
        XCTAssertGreaterThan(scatter.tail(beside, halo: halo, tail: tail).pixels.max() ?? 0, 0)
    }

    func testEyedropperMatchesTheWeb() {
        let d = CensorColour.sceneToDisplay([0.3, 0.18, 0.05], whiteBalance: [1.2, 0.1, 0, 0.05, 0.9, 0.02, 0, 0.1, 1.1], exposure: 1.5, contrast: 1.1)
        for (got, want) in zip(d, [0.794634, 0.584881, 0.307285] as [Float]) { XCTAssertEqual(got, want, accuracy: 1e-4) }
        XCTAssertEqual(Censor.parseColour("#ff8000") ?? [], [1, 128 / 255, 0] as [Float])
        XCTAssertNil(Censor.parseColour("ff8000"))
        XCTAssertEqual(Censor.colourHex([1, 0.5, 0]), "#ff8000")
    }

    // MARK: - Comic stripes and sticky tape

    func testStripesAndTapeHaveAHardEdge() throws {
        let stripe = shape(.stripe, rx: 0.3)
        XCTAssertEqual(Censor.withCover(layer(.bar), layer(.bar, shapes: [stripe])).softness, 0)
        var blur = layer(.blur, shapes: [stripe])
        blur.softness = 80
        var tape = blur.with(effect: .tape)
        XCTAssertEqual(tape.softness, 0)
        tape.softness = 50
        XCTAssertEqual(try XCTUnwrap(pack([tape])).values.edge[0], 0)
        XCTAssertEqual(tape.with(effect: .wash).softness, 80)
    }

    func testStripesAndTapePackTheirColourOutlineAndKind() throws {
        var bar = layer(.bar, shapes: [shape()])
        (bar.ink, bar.outline) = ("#808080", 50)
        var duct = layer(.tape, shapes: [shape()])
        (duct.tapeKind, duct.outline) = (.duct, 50)
        let v = try XCTUnwrap(pack([bar, duct])).values
        XCTAssertEqual([v.kind[0], v.kind[4], v.kind[6]], [11, 12, 2])
        XCTAssertEqual(Array(v.ink[0..<3]), [Float](repeating: 128 / 255, count: 3))
        XCTAssertEqual(v.ink[3], 0.5 * Censor.outlineMax * 4000, accuracy: 1e-3)
        XCTAssertEqual(Censor.colourHex(Array(v.ink[4..<7])), duct.inkColour)
        XCTAssertEqual(v.ink[7], 0)
    }

    func testStripesAndTapeKeepWhatTheyUseInSavedEdits() {
        var bar = layer(.bar, shapes: [shape(.stripe)])
        (bar.ink, bar.outline) = ("#ffd400", 30)
        var tape = layer(.tape, shapes: [shape(.rect)])
        tape.tapeKind = .clear
        let json = Censor.toJson([bar, tape])
        XCTAssertNil(json[0]["tapeKind"])
        XCTAssertNil(json[1]["ink"])
        let back = Censor.parse(json)
        XCTAssertEqual([back[0].effect, back[1].effect], [.bar, .tape])
        XCTAssertEqual(back[0].ink, "#ffd400")
        XCTAssertEqual(back[0].outline, 30)
        XCTAssertEqual(back[1].tapeKind, .clear)
        XCTAssertNil(back[1].ink)
        let odd = Censor.parse([["effect": "bar", "ink": "red", "outline": 900, "tapeKind": "rope"] as [String: Any]])[0]
        XCTAssertNil(odd.ink)
        XCTAssertEqual(odd.outline, 100)
        XCTAssertEqual(odd.tapeKind, .masking)
        XCTAssertEqual(odd.inkColour, "#ffffff")
    }

    func testPlacedStripesLieOnTheCroppedPhoto() {
        var turned = DevelopParams()
        (turned.rotation, turned.straighten) = (1, 3)
        (turned.cropLeft, turned.cropTop, turned.cropRight, turned.cropBottom) = (0.1, 0.2, 0.9, 0.7)
        for params in [DevelopParams(), turned] {
            let lens = LensTransform(info: LensInfo.none(width: 4000, height: 3000), params: params)
            let (w, h) = (Double(lens.outputWidth), Double(lens.outputHeight))
            func covered(_ s: CensorShape, _ x: Double, _ y: Double) -> Bool {
                let p = lens.source(x, y)
                let a = Double(s.angle) * .pi / 180
                let (dx, dy) = (p[0] - Double(s.cx) * 4000, p[1] - Double(s.cy) * 3000)
                let along = abs(cos(a) * dx + sin(a) * dy)
                let across = abs(cos(a) * dy - sin(a) * dx)
                return along <= Double(s.rx) * 4000 + 1 && across <= Double(s.ry) * 4000 + 1
            }
            let across = Censor.placedStripes(.across, lens)[0]
            XCTAssertTrue(covered(across, 1, h / 2) && covered(across, w - 1, h / 2))
            XCTAssertFalse(covered(across, w / 2, 1))
            let left = Censor.placedStripes(.left, lens, half: 0.02)[0]
            XCTAssertTrue(covered(left, 1, 1) && covered(left, 70, h - 1))
            XCTAssertFalse(covered(left, 90, h / 2))
            let frame = Censor.placedStripes(.frame, lens)
            XCTAssertEqual(frame.count, 4)
            for (x, y) in [(2, 2), (w - 2, 2), (2, h - 2), (w - 2, h - 2)] { XCTAssertTrue(frame.contains { covered($0, x, y) }) }
            XCTAssertFalse(frame.contains { covered($0, w / 2, h / 2) })
        }
    }

    func testInkIsThePickedColourOrTheNearestAgXCanMake() {
        func shown(_ hex: String) -> String { Censor.colourHex(InkColour.reachable(Censor.parseColour(hex)!)) }
        for c in ["#ffffff", "#000000", "#808080", "#f0a0c0"] { XCTAssertEqual(shown(c), c) }
        // The web's numbers.
        for (c, want) in [("#ff0000", "#e8484a"), ("#ffd400", "#e6d37b"), ("#1040c0", "#2a46b5")] {
            for (a, b) in zip(Censor.parseColour(shown(c))!, Censor.parseColour(want)!) { XCTAssertEqual(a, b, accuracy: 1.5 / 255, c) }
        }
        let back = CensorColour.sceneToDisplay([1.4638, 0.2839, 0.6999], whiteBalance: Self.identity, exposure: 1, contrast: 1, agxMatrices: true)
        XCTAssertEqual(Censor.colourHex(back), "#f0a0c0")
    }
}
