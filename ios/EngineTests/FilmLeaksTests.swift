import XCTest
@testable import RawBoyEngine

final class FilmLeaksTests: XCTestCase {
    func testDeterministicParityWithWebGenerator() {
        let a = FilmLeaks.random(type: nil, aspect: 1.5, seed: 0.123456)
        XCTAssertEqual(a.type, .blob)
        XCTAssertEqual(a.palette, .magenta)
        XCTAssertEqual(a.turn, 0)
        XCTAssertTrue(a.mirror)
        XCTAssertEqual(a.seed, 0.64161602, accuracy: 1e-6)
        XCTAssertEqual(a.cx, 0.3313671, accuracy: 1e-5)
        XCTAssertEqual(a.cy, 0.24500187, accuracy: 1e-5)
        XCTAssertEqual(a.w, 0.7027342, accuracy: 1e-5)
        XCTAssertEqual(a.h, 0.9239125, accuracy: 1e-5)
        XCTAssertEqual(a.intensity, 68)
        XCTAssertEqual(a.softness, 31)
        XCTAssertEqual(a.texture, 79)
        XCTAssertEqual(a.amount, 45)
        XCTAssertEqual(a.variant, 11)
        XCTAssertEqual(a.warmth, 34)
        XCTAssertEqual(a.tint, 3)
        XCTAssertEqual(a.fade, 29)
        XCTAssertEqual(a.contrast, -7)

        let b = FilmLeaks.random(type: .scratches, aspect: 0.667, seed: 0.777, grade: false)
        XCTAssertEqual(b.type, .scratches)
        XCTAssertEqual(b.palette, .mono)
        XCTAssertEqual(b.turn, 1)
        XCTAssertFalse(b.mirror)
        XCTAssertEqual(b.seed, 0.50736765, accuracy: 1e-6)
        XCTAssertEqual(b.cx, 0.5, accuracy: 1e-6)
        XCTAssertEqual(b.cy, 0.5, accuracy: 1e-6)
        XCTAssertEqual(b.w, 1.0, accuracy: 1e-6)
        XCTAssertEqual(b.h, 1.0, accuracy: 1e-6)
        XCTAssertEqual(b.intensity, 75)
        XCTAssertEqual(b.softness, 71)
        XCTAssertEqual(b.texture, 71)
        XCTAssertEqual(b.amount, 79)
        XCTAssertEqual(b.variant, 80)
        XCTAssertEqual(b.warmth, 0)
        XCTAssertEqual(b.tint, 0)
        XCTAssertEqual(b.fade, 0)
        XCTAssertEqual(b.contrast, 0)

        let roll = FilmLeaks.randomRoll(aspect: 1.5, seed: 0.42)
        XCTAssertEqual(roll.count, 2)
        XCTAssertEqual(roll[0].type, .blob)
        XCTAssertEqual(roll[0].palette, .red)
        XCTAssertEqual(roll[0].turn, 3)
        XCTAssertEqual(roll[0].intensity, 72)
        XCTAssertEqual(roll[1].type, .rebate)
        XCTAssertEqual(roll[1].palette, .red)
        XCTAssertEqual(roll[1].turn, 2)
        XCTAssertEqual(roll[1].intensity, 81)
    }

    func testParsePackEditsAndPresets() throws {
        let raw: [Any] = [
            ["type": "scratches", "cx": 0.5, "cy": 0.5, "w": 1.0, "h": 1.0, "turn": -1, "palette": "cool", "intensity": 120.0],
            ["cx": 0.5],  // invalid: missing w/h
            ["type": "edge", "cx": 0.2, "cy": 0.5, "w": 0.4, "h": 1.0, "enabled": false, "intensity": 50.0],
        ]
        let parsed = FilmLeaks.parseLeaks(raw)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].turn, 3)
        XCTAssertEqual(parsed[0].intensity, 100)
        XCTAssertEqual(parsed[0].palette, .cool)
        XCTAssertTrue(FilmLeaks.isIdentity(parsed[1]))

        let u = FilmLeaks.pack(parsed, imageWidth: 1000, imageHeight: 800)
        XCTAssertEqual(u.count, 1)
        XCTAssertEqual(u.box[0], 500, accuracy: 1e-4)
        XCTAssertEqual(u.box[1], 400, accuracy: 1e-4)
        XCTAssertEqual(u.form[0], FilmLeakType.scratches.shaderId)
        XCTAssertEqual(u.form[1], 3)

        var params = DevelopParams()
        params.filmLeaks = [parsed[0]]
        let encoded = try XCTUnwrap(Edits.encode(params, defaults: DevelopParams()))
        let decoded = try XCTUnwrap(Edits.decode(encoded, defaults: DevelopParams()))
        XCTAssertEqual(decoded.filmLeaks.count, 1)
        XCTAssertEqual(decoded.filmLeaks[0].type, .scratches)
        XCTAssertEqual(decoded.filmLeaks[0].palette, .cool)

        XCTAssertFalse(PresetGroup.defaultGroups.contains(.leaks))
        let preset = Presets.capture("LeakTest", params, [.leaks])
        let jsonStr = Presets.encode([preset])
        let loaded = try XCTUnwrap(Presets.decode(jsonStr).first)
        var target = DevelopParams()
        target = Presets.apply(loaded, target)
        XCTAssertEqual(target.filmLeaks.count, 1)
        XCTAssertNotEqual(target.filmLeaks[0].id, params.filmLeaks[0].id)
        XCTAssertEqual(target.filmLeaks[0].type, .scratches)
    }

    /** As in web's filmleaks.test.ts: a turned box stretches along its own sides, and its opposite side stays. */
    func testTurnedBoxStretchesAlongItsOwnSides() {
        var leak = FilmLeaks.random(type: .edge, aspect: 1.5, seed: 0.3)
        (leak.cx, leak.cy, leak.w, leak.h, leak.angle) = (0.5, 0.5, 0.4, 0.3, 30)
        let (width, height): (Float, Float) = (3000, 2000)
        let before = FilmLeaks.boxPoint(leak, width: width, height: height, u: -1, v: 0)
        let pulled = FilmLeaks.boxStretched(leak, width: width, height: height, hu: 1, hv: 0, dx: 200, dy: 90)
        let after = FilmLeaks.boxPoint(pulled, width: width, height: height, u: -1, v: 0)
        XCTAssertEqual(before.x, after.x, accuracy: 0.01)
        XCTAssertEqual(before.y, after.y, accuracy: 0.01)
        XCTAssertGreaterThan(pulled.w, leak.w)
        XCTAssertEqual(pulled.h, leak.h)
        let inside = FilmLeaks.boxLocal(leak, width: width, height: height, x: before.x, y: before.y)
        XCTAssertEqual(inside.x, -1, accuracy: 1e-4)
        XCTAssertEqual(inside.y, 0, accuracy: 1e-4)
    }

    func testAngleAndHideAreKept() throws {
        var leak = FilmLeaks.random(type: .blob, aspect: 1.5, seed: 0.2)
        XCTAssertEqual(leak.angle, 0)
        XCTAssertFalse(leak.hide)
        (leak.angle, leak.hide) = (-35, true)
        var params = DevelopParams()
        params.filmLeaks = [leak]
        let json = try XCTUnwrap(Edits.encode(params, defaults: DevelopParams()))
        let back = try XCTUnwrap(Edits.decode(json, defaults: DevelopParams()))
        XCTAssertEqual(back.filmLeaks[0].angle, -35)
        XCTAssertTrue(back.filmLeaks[0].hide)
        let old = FilmLeaks.parseLeaks([["type": "blob", "cx": 0.5, "cy": 0.5, "w": 1.0, "h": 1.0]])
        XCTAssertEqual(old[0].angle, 0)
        XCTAssertFalse(old[0].hide)
    }

    func testSprocketLongSidesByDefaultAndShortSidesWhenEnabled() {
        var landscapeLong = Set<Int>()
        var portraitLong = Set<Int>()
        for i in 0..<100 {
            let s = (Double(i) + 0.5) / 100.0
            landscapeLong.insert(FilmLeaks.random(type: .sprocket, aspect: 1.5, seed: s).turn)
            portraitLong.insert(FilmLeaks.random(type: .sprocket, aspect: 0.667, seed: s).turn)
        }
        XCTAssertTrue(landscapeLong.allSatisfy { $0 == 1 || $0 == 3 })
        XCTAssertTrue(portraitLong.allSatisfy { $0 == 0 || $0 == 2 })

        var landscapeAll = Set<Int>()
        for i in 0..<100 {
            let s = (Double(i) + 0.5) / 100.0
            landscapeAll.insert(FilmLeaks.random(type: .sprocket, aspect: 1.5, seed: s, shortSideSprockets: true).turn)
        }
        XCTAssertTrue(landscapeAll.contains(0) || landscapeAll.contains(2))
        XCTAssertTrue(landscapeAll.contains(1) || landscapeAll.contains(3))
    }

    func testRandomForCameraDrawsOnlyCameraTypes() {
        var seen = Set<FilmLeakType>()
        for i in 0..<200 {
            let l = FilmLeaks.randomForCamera(aspect: 1.333, seed: Double(i) / 200)
            XCTAssertTrue(FilmLeaks.cameraTypes.contains(l.type), "unexpected \(l.type)")
            seen.insert(l.type)
        }
        XCTAssertEqual(seen, Set(FilmLeaks.cameraTypes))
    }

    func testFitToZoomMapsIntoTheCentreCrop() {
        let l = FilmLeaks.random(type: .edge, aspect: 1.333, seed: 0.3)
        XCTAssertEqual(FilmLeaks.fitToZoom(l, zoom: 1).cx, l.cx)
        let z = FilmLeaks.fitToZoom(l, zoom: 2)
        // A crop of half the frame: image x = 0.25 + 0.5 * output x.
        XCTAssertEqual(z.cx, 0.25 + 0.5 * l.cx, accuracy: 1e-6)
        XCTAssertEqual(z.cy, 0.25 + 0.5 * l.cy, accuracy: 1e-6)
        XCTAssertEqual(z.w, l.w / 2, accuracy: 1e-6)
        XCTAssertEqual(z.h, l.h / 2, accuracy: 1e-6)
    }

    func testFitToCropMatchesFitToZoomAndTakesOffCentreCrops() {
        let l = FilmLeaks.random(type: .edge, aspect: 1.333, seed: 0.3)
        let z = FilmLeaks.fitToZoom(l, zoom: 2)
        let c = FilmLeaks.fitToCrop(l, left: 0.25, top: 0.25, right: 0.75, bottom: 0.75)
        XCTAssertEqual(z.cx, c.cx, accuracy: 1e-6)
        XCTAssertEqual(z.cy, c.cy, accuracy: 1e-6)
        XCTAssertEqual(z.w, c.w, accuracy: 1e-6)
        XCTAssertEqual(z.h, c.h, accuracy: 1e-6)
        let wide = FilmLeaks.fitToCrop(l, left: 0, top: 0.125, right: 1, bottom: 0.875)
        XCTAssertEqual(wide.cx, l.cx, accuracy: 1e-6)
        XCTAssertEqual(wide.cy, 0.125 + 0.75 * l.cy, accuracy: 1e-6)
        XCTAssertEqual(wide.h, l.h * 0.75, accuracy: 1e-6)
    }
}
