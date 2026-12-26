import XCTest
@testable import RawBoyEngine

/** The retouch of single faces: whose value is whose, what is saved, and the map the shader gets. */
final class FaceRetouchTests: XCTestCase {
    private var roster = FaceRoster()
    private var ids: [Int] = []

    override func setUp() {
        roster = FaceRoster()
        ids = roster.update([0.1, 0.4, 0.7].map { FacePlace(box: CGRect(x: $0, y: 0.25, width: 0.125, height: 0.25)) })
    }

    // MARK: - Values

    func testAFaceOfItsOwnAndAll() {
        var f = FaceRetouch.none
        f.set(.amount, 40, face: nil, roster: roster)
        f.set(.redness, 30, face: ids[1], roster: roster)
        XCTAssertEqual(ids.map { f[$0][.amount] }, [40, 40, 40])
        XCTAssertEqual(ids.map { f[$0][.redness] }, [0, 30, 0])
        XCTAssertEqual(Array(f.own.keys), [ids[1]])
        // All changes the one value on every face and leaves the others where they differ.
        f.set(.amount, 60, face: nil, roster: roster)
        XCTAssertEqual(ids.map { f[$0][.amount] }, [60, 60, 60])
        XCTAssertEqual(ids.map { f[$0][.redness] }, [0, 30, 0])
        f.set(.redness, 0, face: nil, roster: roster)
        XCTAssertTrue(f.own.isEmpty, "no longer different from the others")
        // One face without retouch among the rest.
        f.set(.none, face: ids[0], roster: roster)
        XCTAssertFalse(f[ids[0]].isActive)
        XCTAssertTrue(f[ids[2]].isActive)
    }

    func testZeroIsNoEdit() {
        var p = DevelopParams()
        p.faces.set(.amount, 40, face: ids[0], roster: roster)
        XCTAssertNotEqual(p, DevelopParams())
        p.faces.set(.amount, 0, face: ids[0], roster: roster)
        XCTAssertEqual(p, DevelopParams(), "the faces found don't count as an edit")
        XCTAssertEqual(FaceRetouch(all: .none, roster: roster), .none)
    }

    func testOneSliderNeverChangesAnother() {
        var v = FaceValues.none
        v[.amount] = 40
        let auto = v.skin
        v[.redness] = 20
        XCTAssertEqual(v.skin.redness, auto.redness + 20, accuracy: 0.001)
        XCTAssertEqual(v.skin.blemishes, auto.blemishes)
        XCTAssertEqual(v.skin.lines, auto.lines)
        v[.shine] = 300
        XCTAssertEqual(v[.shine], 100)
    }

    func testDamagedJsonGivesNoFaceAWrongValue() {
        XCTAssertEqual(FaceRetouch.parse("x"), .none)
        XCTAssertEqual(FaceRetouch.parse(["all": ["amount": "40"], "own": ["9": ["amount": 40]]]), .none, "a value of a face nobody has")
        var f = FaceRetouch.none
        f.set(.lines, 12, face: ids[2], roster: roster)
        var json = f.toJson()
        XCTAssertEqual(FaceRetouch.parse(json), f)
        json["roster"] = ["next": 1, "faces": [["id": ids[2], "box": [0.7, 0.25, 0.125, 0.25]], ["id": ids[2], "box": [0, 0, 1, 1]], ["id": 8, "box": [2, 2, 1, 1]]]]
        let back = FaceRetouch.parse(json)
        XCTAssertEqual(back.roster.faces.map(\.id), [ids[2]])
        var next = back.roster
        XCTAssertGreaterThan(next.add(CGRect(x: 0.05, y: 0.05, width: 0.1, height: 0.1)), ids[2], "a number isn't given twice")
    }

    // MARK: - The map

    private func part(_ rect: CGRect, _ w: Int, _ h: Int, _ v: Float) -> RetouchGains {
        RetouchGains(rect: rect, width: w, height: h, data: .init(repeating: SIMD3(v, v / 2, -v), count: w * h))
    }

    func testMapKeepsTheSkinMaskAndOnlyTouchesTheParts() throws {
        let skin = SkinMask(width: 4, height: 2, data: [0, 0.25, 0.5, 1, 0, 0.25, 0.5, 1], sigmaPx: 3, hasSkin: true, faceDiameterPx: 10)
        let ground = FaceRetouchMap(width: 80, height: 40, skin: skin)
        XCTAssertNil(ground.map([]))
        let m = try XCTUnwrap(ground.map([part(CGRect(x: 0.25, y: 0.25, width: 0.25, height: 0.5), 20, 20, 0.5),
                                          part(CGRect(x: 0.45, y: 0.25, width: 0.25, height: 0.5), 10, 10, -0.75)]))
        let v = try XCTUnwrap(m.halves)
        func at(_ x: Int, _ y: Int) -> [Float] { (0..<4).map { Float(v[(y * 80 + x) * 4 + $0]) } }
        XCTAssertEqual(at(79, 20)[0], 1)
        XCTAssertEqual(at(0, 20)[0], 0)
        XCTAssertEqual(Array(at(25, 20)[1...]), [0.5, 0.25, -0.5])
        XCTAssertEqual(Array(at(38, 20)[1...]), [-0.75, -0.375, 0.75], "where they overlap: the stronger, not the sum")
        XCTAssertEqual(Array(at(50, 20)[1...]), [-0.75, -0.375, 0.75])
        for (x, y) in [(19, 20), (57, 20), (25, 9), (25, 30)] { XCTAssertEqual(Array(at(x, y)[1...]), [0, 0, 0], "\(x) \(y)") }
        // Used as it is, whatever the portrait sliders say.
        XCTAssertEqual(PortraitRetouch.skinFix(params: DevelopParams(), map: m), 1)
    }

    /** Skin with ripples, a pimple at (110, 150), small enough for the engine (at most 2% of the face across, blur included), and the edge of a shadow at x = 190. */
    private static func face() -> (PreviewImage, SkinMask) {
        let w = 300, h = 300
        var px = [UInt16](repeating: 0, count: w * h * 3), mask = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            mask[y * w + x] = hypot(Float(x) - 150, Float(y) - 150) < 110 ? 1 : 0
            let spot: Float = hypot(Float(x) - 110, Float(y) - 150) <= 1 ? 1 : 0
            let light: Float = 1 / (1 + exp((Float(x) - 190) / 2)) * 0.7 + 0.3
            let skin: [Float] = [0.3 * (1 - 0.03 * spot), 0.2 * (1 - 0.22 * spot), 0.15 * (1 - 0.22 * spot)]
            let texture: Float = 1 + 0.008 * sinf(Float(x) * 1.7 + Float(y))
            for c in 0..<3 { px[(y * w + x) * 3 + c] = Float16(skin[c] * light * texture).bitPattern }
        } }
        return (PreviewImage(width: w, height: h, pixels: px, fullWidth: w, fullHeight: h),
                SkinMask(width: w, height: h, data: mask, sigmaPx: 3, hasSkin: true, faceDiameterPx: 220))
    }

    private static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /** Blemishes are the engine's own, as Pro has them, and lie where the whole picture's retouch puts them. */
    func testBlemishesAreTheEnginesOwn() throws {
        let (preview, skin) = Self.face(), weights = PortraitWeights(blemishes: 100)
        let engine = PortraitRetouch.compose(try XCTUnwrap(PortraitRetouch.analyze(preview, skin)), weights: weights)
        let basis = try XCTUnwrap(FaceBasis(preview, skin, rect: Self.whole))
        XCTAssertNil(basis.gains(.zero))
        let map = try XCTUnwrap(FaceRetouchMap(width: 300, height: 300, skin: skin).map([try XCTUnwrap(basis.gains(weights))])?.halves)
        var worst: Float = 0, most: Float = 0
        for i in map.indices where i % 4 > 0 {
            worst = max(worst, abs(Float(map[i]) - engine.data[i]))
            most = max(most, abs(engine.data[i]))
        }
        XCTAssertLessThan(worst, 0.002)
        XCTAssertGreaterThan(most, 0.2, "the pimple is lifted")
    }

    /** With everything at its most: no pale ring around a healed spot, the shadow's edge stays, and nothing off the skin. */
    func testValuesTogetherLeaveNoRingAndKeepTheLight() throws {
        let (preview, skin) = Self.face(), basis = try XCTUnwrap(FaceBasis(preview, skin, rect: Self.whole))
        func made(_ weights: PortraitWeights) throws -> (Int, Int) -> Float {
            let map = try XCTUnwrap(FaceRetouchMap(width: 300, height: 300, skin: skin).map([try XCTUnwrap(basis.gains(weights))])?.halves)
            return { x, y in Float(map[(y * 300 + x) * 4 + 2]) }
        }
        let all = try made(PortraitWeights(blemishes: 150, skinEven: 150, redness: 150, underEye: 150, lines: 150, shine: 150))
        XCTAssertGreaterThan(all(110, 150), 0.25)
        let plain = (0..<12).map { all(80 + $0, 185) }.reduce(0, +) / 12
        for a in stride(from: Float(0), to: 6.28, by: 0.5) {
            var ring: Float = 0
            for r in 6...11 {
                let dx = (cosf(a) * Float(r)).rounded(), dy = (sinf(a) * Float(r)).rounded()
                ring += all(110 + Int(dx), 150 + Int(dy)) / 6
            }
            XCTAssertEqual(ring, plain, accuracy: 0.05)
        }
        for y in stride(from: 100, through: 200, by: 10) { for x in 178...202 { XCTAssertLessThan(abs(all(x, y)), 0.12, "the edge of the shadow at \(x) \(y)") } }
        XCTAssertEqual(all(20, 20), 0)
    }

    // MARK: - Healing the preview

    func testHealingThePreviewAndTakingItBack() throws {
        let copy = StagedDevelopTests.photo(width: 640, height: 480)
        let pixels = try XCTUnwrap(copy.pixels())
        func sync(_ spots: [HealSpot]) -> PixelRect? {
            pixels.syncHeal([], packedStrokes: HealSpots.packStrokes(spots, width: pixels.width, height: pixels.height), strokeCount: spots.count).dirty
        }
        let spot = HealSpot(x: 0.5, y: 0.5, radius: 0.02, source: [0.3, 0.6], mode: .clone)
        let dirty = try XCTUnwrap(sync([spot]))
        let healed = copy.healed(pixels, dirty: dirty)
        XCTAssertNotEqual(healed.preview.pixels, copy.preview.pixels)
        // Only there.
        let w = copy.preview.width
        for i in stride(from: 0, to: copy.preview.pixels.count, by: 3) where healed.preview.pixels[i] != copy.preview.pixels[i] {
            let x = i / 3 % w, y = i / 3 / w
            guard x >= dirty.x - 1, y >= dirty.y - 1, x <= dirty.x + dirty.width, y <= dirty.y + dirty.height else { return XCTFail("changed at \(x) \(y)") }
        }
        let back = healed.healed(pixels, dirty: try XCTUnwrap(sync([])))
        XCTAssertEqual(back.preview.pixels, copy.preview.pixels)
    }
}

final class EyeRetouchTests: XCTestCase {
    private let side = 40
    private func patch(_ on: (Int, Int) -> Bool) -> MaskPatch {
        MaskPatch(rect: CGRect(x: 0, y: 0, width: 1, height: 1), width: side, height: side,
                  data: (0..<side * side).map { on($0 % side, $0 / side) ? 255 : 0 })
    }
    private func image(_ c: SIMD3<Float>) -> PreviewImage {
        PreviewImage(width: side, height: side, pixels: (0..<side * side).flatMap { _ in [c.x, c.y, c.z].map { Float16($0).bitPattern } }, fullWidth: side, fullHeight: side)
    }

    func testZeroIsNothing() {
        let eye = FaceMasks.Eye(whites: patch { x, _ in x < 10 }, iris: patch { x, _ in x >= 20 })
        XCTAssertNil(EyeRetouch.gains(eye, image(SIMD3(0.2, 0.15, 0.1)), skin: .one, whites: 0, light: 0, colour: 0, sharp: 0))
        XCTAssertNil(EyeRetouch.teeth(eye.whites, image(.one), skin: .one, 0))
    }

    func testWhitesPalerIrisLighterInTheirPlace() throws {
        let eye = FaceMasks.Eye(whites: patch { x, _ in x < 10 }, iris: patch { x, _ in x >= 20 })
        let c = SIMD3<Float>(0.3, 0.2, 0.15)
        let g = try XCTUnwrap(EyeRetouch.gains(eye, image(c), skin: SIMD3(0.3, 0.2, 0.15), whites: 1, light: 1, colour: 0, sharp: 0))
        let white = g.data[5], iris = g.data[30], between = g.data[15]
        XCTAssertLessThan(white.x, white.y, "less red")
        XCTAssertGreaterThan(white.z, white.y)
        XCTAssertGreaterThan(iris.y, 0.4)
        XCTAssertEqual(iris.x, iris.z, accuracy: 0.01, "light alone keeps the colour")
        XCTAssertEqual(between, .zero)
        // Whites much lighter than the skin get no more light.
        let lit = try XCTUnwrap(EyeRetouch.gains(eye, image(c * 4), skin: c, whites: 1, light: 0, colour: 0, sharp: 0)).data[5]
        XCTAssertLessThan(lit.y, white.y)
    }

    func testEyesLieOnTheSkinsGains() throws {
        func part(_ v: Float, adds: Bool) -> RetouchGains {
            RetouchGains(rect: CGRect(x: 0, y: 0, width: 1, height: 1), width: 2, height: 2, data: Array(repeating: SIMD3(repeating: v), count: 4), adds: adds)
        }
        let map = try XCTUnwrap(FaceRetouchMap(width: 4, height: 4, skin: nil).map([part(0.5, adds: false), part(-0.25, adds: true)]))
        XCTAssertEqual(Float(try XCTUnwrap(map.halves)[1]), 0.25, accuracy: 0.001)
    }
}
