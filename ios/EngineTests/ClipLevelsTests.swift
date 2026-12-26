import XCTest
@testable import RawBoyEngine

/** What the editor marks as lost light and shadows: against the look's own white and black. */
@MainActor
final class ClipLevelsTests: XCTestCase {
    func testTheFileItselfAndAFilm() async throws {
        let renderer = ThumbnailRenderer(), shot = DevelopParams()
        let found = await ClipLevels.of(shot, asShot: shot, lut: nil, film: nil, renderer: renderer)
        let plain = try XCTUnwrap(found)
        XCTAssertGreaterThan(plain.white.min(), 0.97)
        XCTAssertLessThan(plain.black.max(), 0.02)

        var p = shot
        p.film = "portra400"
        let stock = try XCTUnwrap(try FilmStocks.byId("portra400"))
        let film = try FilmStocks.load(stock)
        let one = await ClipLevels.of(p, asShot: shot, lut: nil, film: film, renderer: renderer)
        let paper = try XCTUnwrap(one)
        XCTAssertLessThan(paper.white.max(), 0.97, "a print's white is paper")
        XCTAssertGreaterThan(paper.white.min(), 0.7)
        // Exposure, a cut and grain have no part in it.
        p.exposure = 2
        p.cropLeft = 0.4
        p.grain = 80
        let again = await ClipLevels.of(p, asShot: shot, lut: nil, film: film, renderer: renderer)
        XCTAssertEqual(try XCTUnwrap(again).white.x, paper.white.x, accuracy: 0.005)
        // In wide colour the levels are those of the picture on the screen, and the histogram counts by them.
        p = shot
        p.film = "portra400"
        p.wideColor = true
        p.wideFilm = true
        p.exposure = 6
        let inWide = await ClipLevels.of(p, asShot: shot, lut: nil, film: film, renderer: renderer)
        let wide = try XCTUnwrap(inWide)
        let w = 32, h = 16
        let light = PreviewImage(width: w, height: h, pixels: [UInt16](repeating: Float16(1).bitPattern, count: w * h * 3), fullWidth: w, fullHeight: h)
        p.filmGrain = 0
        let s = ShaderParams.from(p, asShot: shot, lut: nil, lens: LensTransform(info: .none(width: w, height: h), params: p), base: light,
                                  bloomSources: nil, skinMask: nil, film: film)
        XCTAssertEqual(s.wide, 1)
        let lost = try await renderer.render(s, preview: light, maxDimension: w)
        XCTAssertEqual(try XCTUnwrap(Histogram(image: lost, levels: wide)).highlights, 1)
        XCTAssertEqual(try XCTUnwrap(Histogram(image: lost)).highlights, 0, "no 255 on paper")
        // Levels turned upside down have no white.
        p.curves.rgb = [CurvePoint(0, 1), CurvePoint(1, 0)]
        let upside = await ClipLevels.of(p, asShot: shot, lut: nil, film: film, renderer: renderer)
        XCTAssertEqual(upside, .file)
    }
}
