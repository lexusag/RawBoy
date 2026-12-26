import XCTest
@testable import RawBoyEngine

/** Camera's faces: their lasting numbers, and the cut, shares and outlines their masks are made of. */
final class FaceMasksTests: XCTestCase {
    private func box(_ x: CGFloat, _ y: CGFloat = 0.4, _ side: CGFloat = 0.1) -> CGRect { CGRect(x: x, y: y, width: side, height: side) }

    private func at(_ boxes: [CGRect]) -> [FacePlace] { boxes.map { FacePlace(box: $0) } }

    // MARK: - Numbers

    func testNumbersStayWithTheFaces() {
        var roster = FaceRoster()
        XCTAssertEqual(roster.update(at([box(0.7), box(0.1), box(0.4)])), [3, 1, 2])  // new ones from left to right
        // Another order, boxes a little off: the same faces.
        XCTAssertEqual(roster.update(at([box(0.41), box(0.705), box(0.1, 0.41)])), [2, 3, 1])
        XCTAssertEqual(roster[2]?.place.box, box(0.41))
    }

    func testLostFaceKeepsItsNumberAndNewOnesGetNewNumbers() {
        var roster = FaceRoster()
        _ = roster.update(at([box(0.1), box(0.4)]))
        XCTAssertEqual(roster.update(at([box(0.4), box(0.8)])), [2, 3])
        XCTAssertEqual(roster.faces.map(\.id), [1, 2, 3])
        XCTAssertEqual(roster.update(at([box(0.1)])), [1])
        // Marked by hand while the detector doesn't see it: the same face, with its settings.
        XCTAssertEqual(roster[3]?.byHand, false)
        XCTAssertEqual(roster.add(box(0.8)), 3)
        XCTAssertEqual(roster[3]?.byHand, true)
    }

    func testCloseFacesDontSwap() {
        var roster = FaceRoster()
        _ = roster.update(at([box(0.40), box(0.45)]))
        // Both moved right: the left one now overlaps the right one's old place too.
        XCTAssertEqual(roster.update(at([box(0.46), box(0.41)])), [2, 1])
    }

    func testFaceMarkedByHand() throws {
        var roster = FaceRoster()
        _ = roster.update(at([box(0.1)]))
        XCTAssertEqual(roster.add(box(0.11)), 1)
        XCTAssertEqual(roster[1]?.byHand, true)
        XCTAssertEqual(roster.add(box(0.6)), 2)
        XCTAssertEqual(roster[2]?.byHand, true)
        let saved = FaceRoster.parse(try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: roster.toJson())))
        XCTAssertEqual(saved, roster)
        var opened = saved
        XCTAssertEqual(opened.update(at([box(0.9), box(0.61)])), [3, 2])
    }

    // MARK: - The cut

    func testCutStaysInsideAndSquare() {
        for b in [box(0, 0, 0.1), box(0.9, 0.9, 0.1), box(0.2, 0.1, 0.8), box(0.3, 0.3, 0.02)] {
            let r = FaceCrop.square(FacePlace(box: b), 2000, 1000)
            XCTAssertEqual(r.width, r.height)
            XCTAssertTrue(PixelRect(x: 0, y: 0, width: 2000, height: 1000).contains(r), "\(r)")
            // A face off the centre is still wholly in its cut.
            let part = FaceCrop.fractions(r, 2000, 1000)
            XCTAssertLessThanOrEqual(part.minX, b.midX)
            XCTAssertGreaterThanOrEqual(part.maxX, b.midX)
        }
    }

    func testCutKeepsPlaceAndBrightness() {
        // Red grows to the right, green downwards.
        let w = 60, h = 40
        var px = [UInt16]()
        for y in 0..<h { for x in 0..<w { px += [Float16(x) / 64, Float16(y) / 64, 0.5].map(\.bitPattern) } }
        let image = PreviewImage(width: w, height: h, pixels: px, fullWidth: 120, fullHeight: 80)
        for side in [10, 20, 50] {
            let cut = FaceCrop.cut(image, PixelRect(x: 20, y: 10, width: 20, height: 20), width: side, height: side)
            XCTAssertEqual(cut.fullWidth, 40)
            let c = FaceParts.colours(cut)
            let half = side / 2, before = c[(half - 1) * side + half - 1], after = c[half * side + half]
            let mid = (before + after) / 2
            XCTAssertEqual(mid.x, 29.5 / 64, accuracy: 0.004)
            XCTAssertEqual(mid.y, 19.5 / 64, accuracy: 0.004)
            for v in c { XCTAssertEqual(v.z, 0.5, accuracy: 0.002) }
        }
    }

    func testTurns() {
        // 1 2 / 3 4 a quarter clockwise is 3 1 / 4 2.
        XCTAssertEqual(FaceCrop.turned([1, 2, 3, 4], 2, 1), [3, 1, 4, 2])
        for n in 0..<4 {
            XCTAssertEqual(FaceCrop.turned(FaceCrop.turned(Array(0..<27), 3, channels: 3, n), 3, channels: 3, (4 - n) % 4), Array(0..<27))
            // The mark in the top left cell goes where the point in it goes.
            let map = FaceCrop.turned([1, 0, 0, 0], 2, n), p = FaceCrop.turned(points: [0.25, 0.25], n)
            XCTAssertEqual(map[(p[1] > 0.5 ? 2 : 0) + (p[0] > 0.5 ? 1 : 0)], 1)
            // And the top of the head goes where `up` points.
            let top = FaceCrop.turned(points: [0.5, 0], n), up = FacePlace(box: .zero, turns: n).up
            XCTAssertEqual(SIMD2(top[0] - 0.5, top[1] - 0.5) * 2, up)
        }
    }

    // MARK: - Whose skin

    func testSkinBelongsToOneFace() {
        let a = FacePlace(box: CGRect(x: 100, y: 100, width: 100, height: 100))
        let b = FacePlace(box: CGRect(x: 190, y: 110, width: 100, height: 100))
        XCTAssertEqual(FaceParts.share(SIMD2(150, 150), a, others: [b]), 1)
        XCTAssertEqual(FaceParts.share(SIMD2(150, 150), b, others: [a]), 0)
        for x in stride(from: Float(150), through: 240, by: 3) {
            let sum = FaceParts.share(SIMD2(x, 150), a, others: [b]) + FaceParts.share(SIMD2(x, 150), b, others: [a])
            XCTAssertEqual(sum, 1, accuracy: 1e-4)
        }
        XCTAssertEqual(FaceParts.share(SIMD2(150, 400), a, others: []), 0)
    }

    // MARK: - Outlines

    /** A face of 100 px around (100, 100) in a 200 px picture: only the points the masks use are where they belong. */
    private func mesh(eye: Float, mouth: Float) -> [Float] {
        var m = [Float](repeating: 0.5, count: 478 * 2)
        func put(_ i: Int, _ x: Float, _ y: Float) { m[i * 2] = x / 200; m[i * 2 + 1] = y / 200 }
        func ring(_ indices: [Int], _ cx: Float, _ cy: Float, _ rx: Float, _ ry: Float) {
            for (k, i) in indices.enumerated() {
                let t = Float.pi - 2 * Float.pi * Float(k) / Float(indices.count)  // from the left corner, below first
                put(i, cx + rx * cosf(t), cy + ry * sinf(t))
            }
        }
        ring(FaceParts.rightEye, 75, 85, 12, eye)
        ring(FaceParts.leftEye, 125, 85, 12, eye)
        ring(FaceParts.innerLips, 100, 130, 20, mouth)
        for (iris, x) in zip(FaceParts.irises, [Float(125), 75]) {  // the other way round: found by place, not by number
            put(iris[0], x, 85)
            for (k, d) in [(5, 0), (0, 5), (-5, 0), (0, -5)].enumerated() { put(iris[k + 1], x + Float(d.0), 85 + Float(d.1)) }
        }
        return m
    }

    /** Skin all over, white in the eyes and behind the lips. */
    private func picture() -> PreviewImage {
        var px = [UInt16]()
        for y in 0..<200 {
            for _ in 0..<200 {
                let white = (75...95).contains(y) || (120...140).contains(y)
                px += (white ? [0.6, 0.6, 0.55] : [0.4, 0.25, 0.18] as [Float16]).map(\.bitPattern)
            }
        }
        return PreviewImage(width: 200, height: 200, pixels: px, fullWidth: 400, fullHeight: 400)
    }

    private let skin = SIMD3<Float>(0.4, 0.25, 0.18)
    private let cheeks = MaskPatch(rect: CGRect(x: 0, y: 0, width: 1, height: 1), width: 4, height: 4, data: [UInt8](repeating: 255, count: 16))

    private func at(_ p: MaskPatch, _ x: CGFloat, _ y: CGFloat) -> UInt8 {
        let u: CGFloat = (x / 200 - p.rect.minX) / p.rect.width, v: CGFloat = (y / 200 - p.rect.minY) / p.rect.height
        let i = Int(u * CGFloat(p.width)), j = Int(v * CGFloat(p.height))
        guard (0..<p.width).contains(i), (0..<p.height).contains(j) else { return 0 }
        return p.data[j * p.width + i]
    }

    func testEyesAndTeeth() throws {
        let m = mesh(eye: 6, mouth: 6), image = picture()
        let eyes = FaceParts.eyes(m, image, skin: cheeks, tone: skin)
        XCTAssertEqual(eyes.count, 2)
        for (eye, x) in zip(eyes, [CGFloat(75), 125]) {
            XCTAssertGreaterThan(at(eye.iris, x, 85), 250)
            XCTAssertEqual(at(eye.whites, x, 85), 0)
            XCTAssertGreaterThan(at(eye.whites, x - 8, 85), 200)
            XCTAssertGreaterThan(at(eye.whites, x + 8, 85), 200)
            XCTAssertEqual(at(eye.whites, x + 8, 91), 0)  // outside the lids
            XCTAssertEqual(at(eye.iris, x + 8, 85), 0)
        }
        let teeth = try XCTUnwrap(FaceParts.teeth(m, image, tone: skin))
        XCTAssertGreaterThan(at(teeth, 100, 130), 200)
        XCTAssertEqual(at(teeth, 100, 138), 0)
    }

    /** Dark hairs over the lower face are no skin; the same face shaved, or half in shadow, keeps all of it. */
    func testBeardIsNoSkin() throws {
        let side = 300
        var m = [Float](repeating: 0.5, count: 478 * 2)
        for (i, x, y) in [(234, 60, 140), (454, 240, 140), (10, 150, 50), (152, 150, 270), (9, 150, 110), (33, 100, 125), (263, 200, 125), (2, 150, 180)] {
            m[i * 2] = Float(x) / 300
            m[i * 2 + 1] = Float(y) / 300
        }
        let mask = (0..<(side * side)).map { i -> UInt8 in
            hypot(Float(i % side) - 150, (Float(i / side) - 160) * 0.85) < 92 ? 240 : 0
        }
        func cut(_ light: (Int, Int) -> Float) -> PreviewImage {
            var px = [UInt16](), seed: UInt32 = 7
            for y in 0..<side { for x in 0..<side {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let v = light(x, y) * (1 + 0.04 * (Float(seed >> 16) / 65535 - 0.5))
                px += [Float16(0.3 * v).bitPattern, Float16(0.2 * v).bitPattern, Float16(0.15 * v).bitPattern]
            } }
            return PreviewImage(width: side, height: side, pixels: px, fullWidth: side, fullHeight: side)
        }
        XCTAssertNil(FaceParts.beard(mask, cut { _, _ in 1 }, mesh: m))
        XCTAssertNil(FaceParts.beard(mask, cut { x, _ in x < 150 ? 1 : 0.25 }, mesh: m), "a shadow")
        XCTAssertNil(FaceParts.beard(mask, cut { _, _ in 1 }, mesh: []), "a profile")
        let hair = try XCTUnwrap(FaceParts.beard(mask, cut { x, y in y > 200 && (x + y / 3) % 4 < 2 ? 0.2 : 1 }, mesh: m))
        XCTAssertGreaterThan(hair[235 * side + 150], 0.9)
        XCTAssertEqual(hair[90 * side + 150], 0, "the forehead")
        XCTAssertEqual(hair[150 * side + 110], 0, "a cheek")
    }

    func testClosedEyesAndMouthHaveNoMask() {
        let m = mesh(eye: 1, mouth: 0.8), image = picture()
        XCTAssertTrue(FaceParts.eyes(m, image, skin: cheeks, tone: skin).isEmpty)
        XCTAssertNil(FaceParts.teeth(m, image, tone: skin))
        XCTAssertTrue(FaceParts.eyes([], image, skin: cheeks, tone: skin).isEmpty)
    }

    func testSunglassesHideTheEyes() {
        // No skin in the picture's second quarter from the top, where the eyes and the lenses are.
        let glasses = MaskPatch(rect: cheeks.rect, width: 4, height: 4, data: (0..<16).map { (4..<8).contains($0) ? 0 : 255 })
        XCTAssertTrue(FaceParts.eyes(mesh(eye: 6, mouth: 6), picture(), skin: glasses, tone: skin).isEmpty)
    }

    func testRedAndDarkAreNotWhite() {
        XCTAssertGreaterThan(FaceParts.whiteness(SIMD3(0.5, 0.45, 0.35), skin: skin), 0.99)
        XCTAssertLessThan(FaceParts.whiteness(SIMD3(0.4, 0.18, 0.15), skin: skin), 0.01)  // lips
        XCTAssertLessThan(FaceParts.whiteness(SIMD3(0.02, 0.018, 0.015), skin: skin), 0.01)  // the gap behind the teeth
    }

    func testNoTeethInAnOpenDarkMouth() {
        let dark = PreviewImage(width: 200, height: 200, pixels: [UInt16](repeating: Float16(0.01).bitPattern, count: 120000), fullWidth: 200, fullHeight: 200)
        XCTAssertNil(FaceParts.teeth(mesh(eye: 6, mouth: 8), dark, tone: skin))
    }

    func testDarkStageDoesntBurnTheFaceOut() {
        let box = CGRect(x: 30, y: 30, width: 40, height: 40)
        func cut(_ background: Float16) -> PreviewImage {
            let px = (0..<10000).flatMap { i -> [UInt16] in
                let v: Float16 = box.contains(CGPoint(x: i % 100, y: i / 100)) ? 0.4 : background
                return [v, v, v].map(\.bitPattern)
            }
            return PreviewImage(width: 100, height: 100, pixels: px, fullWidth: 100, fullHeight: 100)
        }
        XCTAssertEqual(FaceParts.balanced(cut(0.3), box).pixels, cut(0.3).pixels)
        let lifted = FaceParts.colours(FaceParts.balanced(cut(0.001), box))
        XCTAssertEqual(lifted[0].y, 0.1, accuracy: 0.001)
        XCTAssertEqual(lifted[50 * 100 + 50].y, 0.4, accuracy: 0.001)
    }

    func testMeshOfTheRightFace() {
        let left = [Float](repeating: 0.25, count: 956), right = [Float](repeating: 0.7, count: 956)
        let place = CGRect(x: 60, y: 60, width: 20, height: 20)
        XCTAssertEqual(FaceParts.mesh(of: place, in: [left, right], 100), right)
        XCTAssertNil(FaceParts.mesh(of: place, in: [left], 100))
    }

    // MARK: - For the engine's skin tools

    func testEngineMaskIsOneFaceOverItsCut() {
        let patch = MaskPatch(rect: CGRect(x: 0.5, y: 0.25, width: 0.25, height: 0.5), width: 2, height: 2, data: [255, 0, 0, 255])
        var points = [Float](repeating: 0.5, count: 956)
        points[0] = 0.75
        points[1] = 0.75
        let m = FaceMasks(id: 1, skin: patch, eyes: [], teeth: nil, mesh: points, tone: .one, sigmaPx: 5, faceDiameterPx: 300).engineMask()
        XCTAssertTrue(m.hasSkin)
        XCTAssertEqual(m.data, [1, 0, 0, 1])
        XCTAssertEqual(Array(m.meshes[0][0..<4]), [1, 1, 0, 0.5])
        XCTAssertEqual(m.faces.count, 1)
    }
}
