import XCTest
@testable import RawBoyEngine

/** The Halation effect (DevelopParams.filmHalo, FilmHalo.swift): where its light shows, its colour, and that every render has the same. */
final class FilmHaloTests: XCTestCase {
    private static let w = 1200, h = 800
    /** Middles of the lamps (a warm and a blue one) and of a blown sky, in the preview's pixels. */
    private static let lamp = (300, 300), blue = (300, 600), sky = 800

    /** A dark scene as a sensor has it, clipped at 1: two lamps, a grey card and, on the right, a white sky. */
    static func scene(half: Bool = false) -> WorkingCopy {
        func image(_ w: Int, _ h: Int) -> PreviewImage {
            let k = Float(Self.w) / Float(w)
            var px = [UInt16](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let u = (Float(x) + 0.5) * k, v = (Float(y) + 0.5) * k
                    var c = SIMD3<Float>(0.012, 0.012, 0.014)
                    if hypot(u - Float(lamp.0), v - Float(lamp.1)) < 10 { c = SIMD3(1, 1, 1) }
                    if hypot(u - Float(blue.0), v - Float(blue.1)) < 10 { c = SIMD3(0.25, 0.9, 1) }
                    if u > 520, u < 600, v > 40, v < 120 { c = SIMD3(repeating: 0.11) }
                    if u > Float(sky) { c = SIMD3(1, 1, 1) }
                    for i in 0..<3 { px[(y * w + x) * 3 + i] = Float16(c[i]).bitPattern }
                }
            }
            return PreviewImage(width: w, height: h, pixels: px, fullWidth: Self.w, fullHeight: Self.h)
        }
        let lens = LensInfo(lensName: "", width: w, height: h, sensorWidth: w, sensorHeight: h, orientation: 1, warp: nil, vignette: nil,
                            shading: nil, gainMapsApplied: 0)
        let snapshot = AnalysisSnapshot(base: image(300, 200), halo: image(300, 200), tail: BloomTail.scatter(image(60, 40)), lens: lens, iso: 400,
                                        temperature: 5200, tint: 0, displaySource: false, clipLevel: 1, cameraMetered: true, noise: .none, skin: nil, skinDone: false)
        return WorkingCopy(preview: half ? image(w / 2, h / 2) : image(w, h), snapshot: snapshot, context: RenderContext())
    }

    private func plain(_ copy: WorkingCopy, film: Bool) -> DevelopParams {
        var p = copy.defaults
        p.film = film ? "portra400" : nil
        p.filmGrain = 0
        p.halation = 0
        return p
    }

    private func stock(_ p: DevelopParams) throws -> FilmData? { try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) } }

    /** 8-bit levels, as floats, of the whole photo. */
    private func render(_ copy: WorkingCopy, _ p: DevelopParams, developer: OffscreenDeveloper? = nil) throws -> [SIMD3<Float>] {
        var out = [UInt16](repeating: 0, count: Self.w * Self.h * 4)
        let d = developer ?? OffscreenDeveloper(imageWidth: Self.w, imageHeight: Self.h)
        try out.withUnsafeMutableBufferPointer {
            try d.renderPreview(copy.shaderParams(p, lut: nil, film: stock(p)), preview: copy.preview, width: Self.w, height: Self.h, output: $0.baseAddress!)
        }
        return (0..<Self.w * Self.h).map { (i: Int) -> SIMD3<Float> in
            let c = SIMD3<Float>(Float(out[i * 4]), Float(out[i * 4 + 1]), Float(out[i * 4 + 2]))
            return c / 257
        }
    }

    private func most(_ d: SIMD3<Float>) -> Float { max(abs(d.x), abs(d.y), abs(d.z)) }
    private func at(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>], _ x: Int, _ y: Int) -> SIMD3<Float> { a[y * Self.w + x] - b[y * Self.w + x] }

    func testARedHaloAroundALampAndNothingElse() throws {
        let copy = Self.scene()
        for film in [true, false] {
            var p = plain(copy, film: film)
            let off = try render(copy, p)
            p.filmHalo = 100
            let on = try render(copy, p)
            let near = at(on, off, Self.lamp.0 + 17, Self.lamp.1), far = at(on, off, Self.lamp.0 + 120, Self.lamp.1)
            print("film \(film): beside the lamp \(near), far \(far), blue \(at(on, off, Self.blue.0 + 17, Self.blue.1)), card \(at(on, off, 560, 80)), sky \(at(on, off, 1000, 400)), sky's edge \(at(on, off, Self.sky - 8, 400))")
            XCTAssertGreaterThan(near.x, 15)
            XCTAssertGreaterThan(near.x, 2 * near.y)
            XCTAssertLessThan(most(far), 1.5)
            XCTAssertLessThan(most(at(on, off, 560, 80)), 0.6, "the grey card")
            XCTAssertLessThan(most(at(on, off, 1000, 400)), 0.6, "a white sky turns no colour")
            let blue = at(on, off, Self.blue.0 + 17, Self.blue.1)
            XCTAssertLessThan(blue.y, max(blue.x, 1), "no green around a blue lamp")
            XCTAssertLessThan(blue.x, near.x / 2)
        }
    }

    func testBlackAndWhiteHaloIsGrey() throws {
        let copy = Self.scene()
        var p = plain(copy, film: false)
        p.saturation = -100
        let off = try render(copy, p)
        p.filmHalo = 100
        let d = at(try render(copy, p), off, Self.lamp.0 + 17, Self.lamp.1)
        XCTAssertGreaterThan(d.x, 8)
        XCTAssertLessThan(d.max() - d.min(), 1)
    }

    /** Tiles of the full photo, and a preview of half the size, have the whole photo's halation. */
    func testExportAndPreviewHaveTheSame() throws {
        let copy = Self.scene()
        var p = plain(copy, film: true)
        p.filmHalo = 100
        let whole = try render(copy, p)
        let shader = copy.shaderParams(p, lut: nil, film: try stock(p))
        let developer = OffscreenDeveloper(imageWidth: Self.w, imageHeight: Self.h)
        for x in [0, 256] {
            let tile = PixelRect(x: x, y: 200, width: 256, height: 256)
            var input = [UInt16]()
            for y in tile.y..<(tile.y + 256) { input += copy.preview.pixels[((y * Self.w + x) * 3)..<((y * Self.w + x + 256) * 3)] }
            var out = [UInt16](repeating: 0, count: 256 * 256 * 4)
            try input.withUnsafeBufferPointer { i in
                try out.withUnsafeMutableBufferPointer { try developer.render(shader, input: i.baseAddress!, inRect: tile, out: tile, output: $0.baseAddress!) }
            }
            var worst: Float = 0
            for y in 4..<252 { for i in 4..<252 {
                let there = whole[(tile.y + y) * Self.w + x + i]
                for k in 0..<3 {
                    let here = Float(out[(y * 256 + i) * 4 + k]) / 257
                    worst = max(worst, abs(here - there[k]))
                }
            } }
            XCTAssertLessThan(worst, 0.6)
        }
        let small = try render(Self.scene(half: true), p)
        for dx in [17, 24, 32, 45] {
            let d = most(at(small, whole, Self.lamp.0 + dx, Self.lamp.1))
            print("half size, \(dx) px from the lamp: \(d)")
            XCTAssertLessThan(d, 4)
        }
    }

    func testItIsSpreadOnlyWhenTheExposureMoves() throws {
        let copy = Self.scene()
        var p = plain(copy, film: true)
        p.filmHalo = 50
        let film = try stock(p)
        let canvas = StagedDevelopTests.Canvas(copy, staged: true, width: 300, height: 200)
        for v: Float in [50, 60, 70] { p.filmHalo = v; p.contrast = v / 5; canvas.draw(copy.shaderParams(p, lut: nil, film: film)) }
        XCTAssertEqual(canvas.renderer.filmHaloRuns, 1)
        p.exposure = 0.5
        canvas.draw(copy.shaderParams(p, lut: nil, film: film))
        XCTAssertEqual(canvas.renderer.filmHaloRuns, 2)
        p.filmHalo = 0
        canvas.draw(copy.shaderParams(p, lut: nil, film: film))
        XCTAssertEqual(canvas.renderer.filmHaloRuns, 2)
        p.extremeHalation = true
        canvas.draw(copy.shaderParams(p, lut: nil, film: film))
        XCTAssertEqual(canvas.renderer.filmHaloRuns, 3)
        canvas.draw(copy.shaderParams(p, lut: nil, film: film))
        XCTAssertEqual(canvas.renderer.filmHaloRuns, 3)
    }

    func testExtremeHalationIsWiderStrongerAndGreyInBw() throws {
        XCTAssertEqual(FilmHalo.targetSize(sourceWidth: 1024, sourceHeight: 768, extreme: true).0, 512)
        XCTAssertEqual(FilmHalo.targetSize(sourceWidth: 512, sourceHeight: 384, extreme: true, live: true).0, 256, "the viewfinder's map")
        let copy = Self.scene()
        let base = plain(copy, film: false)
        let off = try render(copy, base)
        var normal = base
        normal.filmHalo = 100
        let normalOut = try render(copy, normal)
        var extreme = base
        extreme.extremeHalation = true
        let extremeOut = try render(copy, extreme)
        let nearExtreme = at(extremeOut, off, Self.lamp.0 + 17, Self.lamp.1)
        let wideNormal = at(normalOut, off, Self.lamp.0 + 36, Self.lamp.1)
        let wideExtreme = at(extremeOut, off, Self.lamp.0 + 36, Self.lamp.1)
        XCTAssertGreaterThan(nearExtreme.x, 15)
        XCTAssertGreaterThan(wideExtreme.x, wideNormal.x + 8)
        XCTAssertGreaterThan(wideExtreme.x, 2 * wideExtreme.y)
        XCTAssertLessThan(most(at(extremeOut, off, 560, 80)), 1.0, "the grey card")

        // High-exposure night shot (+2 EV): soft cap keeps the saved photo controlled instead of exploding 4x.
        var nightBase = base
        nightBase.exposure = 2
        let nightOff = try render(copy, nightBase)
        var nightExtreme = nightBase
        nightExtreme.extremeHalation = true
        let nightOut = try render(copy, nightExtreme)
        let nightWide = at(nightOut, nightOff, Self.lamp.0 + 48, Self.lamp.1)
        XCTAssertGreaterThan(nightWide.x, 2)
        XCTAssertLessThan(nightWide.x, 60, "night +2 EV halo stays controlled")
        XCTAssertLessThan(most(at(nightOut, nightOff, 560, 80)), 1.5, "the grey card at +2 EV")

        var bw = base
        bw.saturation = -100
        let bwOff = try render(copy, bw)
        bw.extremeHalation = true
        let bwDiff = at(try render(copy, bw), bwOff, Self.lamp.0 + 17, Self.lamp.1)
        XCTAssertGreaterThan(bwDiff.x, 15)
        XCTAssertLessThan(bwDiff.max() - bwDiff.min(), 1)
    }
}
