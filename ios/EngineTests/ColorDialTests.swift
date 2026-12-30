import CoreGraphics
import XCTest
@testable import RawBoyEngine

/** RawBoy Camera's side of the Color Editor (Camera/edit/ColorDial.swift): the ruler, the dropper, names, copy and paste, marks. */
final class ColorDialTests: XCTestCase {
    private func color(_ hue: Float, light: Float = 0.6, chroma: Float = 0.1, x: Float? = nil, y: Float? = nil) -> ColorEdit {
        ColorEdit(hue: hue, chroma: chroma, light: light, x: x, y: y)
    }

    /** A picture of vertical stripes of the given sRGB colours. */
    private func picture(_ stripes: [(UInt8, UInt8, UInt8)], side: Int = 120) throws -> TonePicture {
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let c = stripes[x * stripes.count / side], o = (y * side + x) * 4
                bytes[o] = c.0
                bytes[o + 1] = c.1
                bytes[o + 2] = c.2
            }
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), data = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                                          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try XCTUnwrap(TonePicture(image))
    }

    // MARK: - The ruler

    func testDialsKeepTheirLimitsAndDefaults() {
        var c = color(30)
        ColorDial.hue.set(90, on: &c)
        ColorDial.saturation.set(-140, on: &c)
        ColorDial.lightness.set(5.6, on: &c)
        ColorDial.range.set(-3, on: &c)
        ColorDial.feather.set(61.4, on: &c, stepped: false)
        XCTAssertEqual(c.hueShift, 60)
        XCTAssertEqual(c.saturation, -100)
        XCTAssertEqual(c.lightness, 6)
        XCTAssertEqual(c.range, 0)
        XCTAssertEqual(c.feather, 61.4)
        XCTAssertEqual(ColorDial.allCases.map(\.home), [0, 0, 0, 40, 50])
    }

    func testDialTextAndTicks() {
        XCTAssertEqual(ColorDial.hue.text(-30, turning: false), "\u{2212}30\u{00B0}")
        XCTAssertEqual(ColorDial.hue.text(0, turning: false), "0")
        XCTAssertEqual(ColorDial.saturation.text(20, turning: false), "+20")
        XCTAssertEqual(ColorDial.range.text(40, turning: false), "40")
        let ticks = ColorDial.hue.ticks(at: -30, reach: 100, in: ColorDial.hue.limits)
        XCTAssertEqual(ticks.first { abs($0.x) < 0.01 }?.label, "\u{2212}30")
        XCTAssertEqual(ticks.first { abs($0.x - EditDial.majorSpacing) < 0.01 }?.label, "\u{2212}20")
        XCTAssertEqual(ColorDial.hue.dragged(from: 0, travel: EditDial.majorSpacing, in: ColorDial.hue.limits), 10)
        XCTAssertEqual(ColorDial.saturation.dragged(from: 90, travel: 480, in: ColorDial.saturation.limits), 100)
    }

    func testResetKeepsThePickAndWhetherItIsOn() {
        var c = color(200, x: 0.25, y: 0.75)
        c.hueShift = 20
        c.range = 80
        c.on = false
        var want = color(200, x: 0.25, y: 0.75)
        want.on = false
        XCTAssertEqual(ColorPick.reset(c), want)
    }

    func testPickedAgainKeepsTheValues() {
        var old = color(20, x: 0.1, y: 0.1)
        old.saturation = 30
        old.feather = 10
        let new = color(250, light: 0.4, chroma: 0.2, x: 0.8, y: 0.9)
        let out = ColorPick.again(old, as: new)
        XCTAssertEqual(out.saturation, 30)
        XCTAssertEqual(out.feather, 10)
        XCTAssertEqual([out.hue, out.chroma, out.light, out.x ?? -1, out.y ?? -1], [250, 0.2, 0.4, 0.8, 0.9])
    }

    // MARK: - The lists and the grey view

    func testSelectionStaysWithinTheList() {
        XCTAssertNil(ColorPick.selection(0, count: 0))
        XCTAssertEqual(ColorPick.selection(5, count: 2), 1)
        XCTAssertEqual(ColorPick.selection(1, count: 3), 1)
    }

    func testListsOfThePhotoAndOfALayer() {
        var p = DevelopParams()
        p.masks = [MaskLayer(id: "a", name: "a", shape: .brush)]
        let photo = ColorPick.changing(p, layer: nil) { $0.append(color(10)) }
        let layer = ColorPick.changing(photo, layer: "a") { $0.append(color(120)) }
        XCTAssertEqual(ColorPick.list(layer, layer: nil).map(\.hue), [10])
        XCTAssertEqual(ColorPick.list(layer, layer: "a").map(\.hue), [120])
        // A layer that is gone is nobody's: the photo's colours aren't touched.
        XCTAssertEqual(ColorPick.changing(layer, layer: "gone") { $0.removeAll() }, layer)
    }

    func testRangeShows() {
        func shows(_ turning: ColorDial? = nil, eye: Bool = false, flashing: Bool = false, comparing: Bool = false, picking: Bool = false) -> Bool {
            ColorPick.showsRange(comparing: comparing, picking: picking, turning: turning, eye: eye, flashing: flashing)
        }
        XCTAssertFalse(shows())
        XCTAssertTrue(shows(eye: true))
        XCTAssertTrue(shows(flashing: true))
        XCTAssertTrue(shows(.range))
        XCTAssertTrue(shows(.feather))
        for d in [ColorDial.hue, .saturation, .lightness] {
            XCTAssertFalse(shows(d, eye: true, flashing: true), "never while \(d) is turned")
        }
        XCTAssertFalse(shows(eye: true, comparing: true))
        XCTAssertFalse(shows(eye: true, picking: true))
    }

    func testBlackAndWhiteHasNoColors() {
        var p = DevelopParams()
        XCTAssertFalse(ColorPick.isColorless(p))
        p.saturation = -99
        XCTAssertFalse(ColorPick.isColorless(p))
        p.saturation = -100
        XCTAssertTrue(ColorPick.isColorless(p))
        p.saturation = 0
        p.monoFx = true
        XCTAssertTrue(ColorPick.isColorless(p))
    }

    // MARK: - The dropper

    func testPickTakesTheColorUnderTheFinger() throws {
        let p = try picture([(220, 30, 30), (128, 128, 128), (30, 60, 220)])
        let red = try XCTUnwrap(ColorPick.take(p, at: SIMD2(0.15, 0.5), place: SIMD2(0.3, 0.4)))
        XCTAssertEqual(ColorPick.name(red), "Red")
        XCTAssertEqual(red.x, 0.3)
        XCTAssertEqual(red.y, 0.4)
        XCTAssertNil(ColorPick.take(p, at: SIMD2(0.5, 0.5), place: .zero), "grey has no hue")
        XCTAssertEqual(ColorPick.take(p, at: SIMD2(0.85, 0.5), place: .zero).map(ColorPick.name), "Blue")
    }

    func testOfferedColorsAreTheMainOnes() throws {
        let p = try picture([(220, 30, 30), (128, 128, 128), (30, 60, 220), (255, 255, 255)])
        let offers = ColorPick.offers(p)
        XCTAssertEqual(Set(offers.map { ColorPick.name($0.color) }), ["Red", "Blue"])
        for o in offers {
            XCTAssertEqual(ColorPick.sample(p, at: o.at).x > 0.5, ColorPick.name(o.color) == "Red", "offered where it is")
        }
    }

    func testSampleSquareIsTheLoupes() {
        // Half a side of 0.6% of the short side, never less than a pixel.
        XCTAssertEqual(ColorPick.radius(512, 384), 2)
        XCTAssertEqual(ColorPick.radius(4032, 3024), 18)
        XCTAssertEqual(ColorPick.radius(64, 64), 1)
    }

    func testPlaceFollowsTheFrame() throws {
        var p = DevelopParams().withCrop(CropRect(0.5, 0, 1, 0.5))
        let lens = LensTransform(info: .none(width: 4000, height: 3000), params: p)
        let place = ColorPick.place(of: SIMD2(0.5, 0.5), lens)
        XCTAssertEqual(place.x, 0.75, accuracy: 0.002)
        XCTAssertEqual(place.y, 0.25, accuracy: 0.002)
        let back = try XCTUnwrap(ColorPick.onPicture(of: place, lens))
        XCTAssertEqual(back.x, 0.5, accuracy: 0.002)
        XCTAssertEqual(back.y, 0.5, accuracy: 0.002)
        XCTAssertNil(ColorPick.onPicture(of: SIMD2(0.2, 0.25), lens), "cut off by the frame")
        // Turned a quarter: the same place of the image stands elsewhere on the picture, and is found again.
        p = DevelopParams()
        p.rotation = 1
        let turned = LensTransform(info: .none(width: 4000, height: 3000), params: p)
        let at = ColorPick.place(of: SIMD2(0.2, 0.3), turned)
        XCTAssertNotEqual(at.x, 0.2, accuracy: 0.05)
        let again = try XCTUnwrap(ColorPick.onPicture(of: at, turned))
        XCTAssertEqual(again.x, 0.2, accuracy: 0.002)
        XCTAssertEqual(again.y, 0.3, accuracy: 0.002)
    }

    func testNames() {
        let want: [(Float, Float, String)] = [
            (29, 0.63, "Red"), (0, 0.8, "Pink"), (70, 0.79, "Orange"), (50, 0.46, "Brown"), (110, 0.95, "Yellow"), (142, 0.6, "Green"),
            (195, 0.6, "Teal"), (264, 0.45, "Blue"), (300, 0.55, "Violet"), (295, 0.76, "Lilac"), (328, 0.42, "Violet"), (355, 0.65, "Pink"),
        ]
        for (hue, light, name) in want { XCTAssertEqual(ColorPick.name(color(hue, light: light)), name, "\(hue) \(light)") }
    }

    func testEveryNameAndDialHasAUkrainianLine() {
        let names = stride(from: Float(0), to: 360, by: 1).flatMap { hue in [Float(0.3), 0.6, 0.9].map { ColorPick.name(color(hue, light: $0)) } }
        for key in Set(names).union(ColorDial.allCases.map(\.title)) { XCTAssertNotNil(ukrainian[key], key) }
    }

    // MARK: - Copy, paste and presets

    private let key = EditKey.asset(id: "x", raw: true)

    private func edited() -> DevelopParams {
        var p = DevelopParams()
        var c = color(30, x: 0.2, y: 0.3)
        c.hueShift = -30
        p.colorEdits = [c]
        return p
    }

    func testPastedColorsHaveNoPlaceAndTheSourceKeepsIts() {
        let p = edited()
        let copied = CopiedEdits(p, shot: DevelopParams(), raw: true, source: key)
        let other = copied.pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params
        XCTAssertEqual(other.colorEdits, p.colorEdits.map(\.unplaced))
        XCTAssertNil(other.colorEdits.first?.x)
        XCTAssertEqual(copied.pasted(on: p, shot: DevelopParams(), raw: true).params.colorEdits, p.colorEdits)
        // A JPEG has colours too: only its white stays.
        XCTAssertEqual(copied.pasted(on: DevelopParams(), shot: DevelopParams(), raw: false).params.colorEdits, p.colorEdits.map(\.unplaced))
        XCTAssertEqual(copied.count(.color), 1)
        // No colours is a value too: it takes the others' away. Without Color they stay.
        let none = CopiedEdits(DevelopParams(), shot: DevelopParams(), raw: true, source: key)
        XCTAssertEqual(none.pasted(on: p, shot: DevelopParams(), raw: true).params.colorEdits, [])
        XCTAssertNil(none.count(.color))
        XCTAssertEqual(copied.taking([.light]).pasted(on: p, shot: DevelopParams(), raw: true).params.colorEdits, p.colorEdits)
    }

    func testPresetsKeepColors() throws {
        let p = edited()
        let preset = EditPreset(name: "c", edits: .forPreset(p, shot: DevelopParams(), raw: true, parts: [.color]))
        XCTAssertEqual(preset.functions[CaptureRecipe.colors], 1)
        let back = try XCTUnwrap(EditPreset.parse(preset.json()))
        XCTAssertEqual(back.edits.pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params.colorEdits, p.colorEdits.map(\.unplaced))
        // A preset from before the Color Editor says nothing of them.
        let old = try XCTUnwrap(CopiedEdits.parse(["parts": ["color"], "effects": true]))
        XCTAssertEqual(old.pasted(on: p, shot: DevelopParams(), raw: true).params.colorEdits, p.colorEdits)
    }

    func testPastedLayersHaveNoPlaces() {
        var p = DevelopParams()
        p.masks = [MaskLayer(id: "a", name: "a", shape: .brush, adjust: LayerAdjust(colorEdits: edited().colorEdits))]
        let copied = CopiedEdits(p, shot: DevelopParams(), raw: true, source: key, parts: [.layers])
        let other = copied.pasted(on: DevelopParams(), shot: DevelopParams(), raw: true).params
        XCTAssertEqual(other.masks.first?.adjust.colorEdits, edited().colorEdits.map(\.unplaced))
        XCTAssertEqual(copied.pasted(on: p, shot: DevelopParams(), raw: true).params, p, "nothing to paste on the photo they came from")
        XCTAssertTrue(copied.hasColors)
    }

    // MARK: - The record's marks

    func testColorsAreMarkedOnlyWhereThereAreSome() {
        XCTAssertNil(CaptureRecipe.functions(of: DevelopParams())[CaptureRecipe.colors])
        XCTAssertEqual(CaptureRecipe.functions(of: edited())[CaptureRecipe.colors], 1)
        var p = DevelopParams()
        p.masks = [MaskLayer(id: "a", name: "a", shape: .brush, adjust: LayerAdjust(colorEdits: [color(10)]))]
        XCTAssertEqual(CaptureRecipe.functions(of: p)[CaptureRecipe.colors], 1, "also a layer's, also only picked")
        XCTAssertFalse(CaptureRecipe.isNewer(CaptureRecipe.functions(of: p)))
        XCTAssertTrue(CaptureRecipe.isNewer([CaptureRecipe.colors: 2]))
    }
}
