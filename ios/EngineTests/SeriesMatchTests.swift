import XCTest
@testable import RawBoyEngine

/** The match of a series: which way it goes, how far, and when it stays out of it. Its pictures: `testRenderedSeriesComesTogether`. */
final class SeriesMatchTests: XCTestCase {
    /** A made-up scene: sky, a grey wall, dark ground, some colour; [ev] and [warm] (log2 of R/B) change the light in the raw. */
    private func picture(ev: Float = 0, warm: Float = 0, night: Bool = false, panned: Int = 0) -> PreviewImage {
        let w = 96, h = 64
        var px: [UInt16] = []
        var seed: UInt64 = 7
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24)
        }
        let gain = exp2f(ev), r = exp2f(warm / 2), b = exp2f(-warm / 2)
        for y in 0..<h {
            for x in 0..<w {
                var c: (Float, Float, Float)
                if night { c = noise() > 0.97 ? (0.6, 0.4, 0.1) : (0.0006, 0.0006, 0.0008) }
                else if y < 24 { c = (0.20, 0.26, 0.34) }
                else if (x + panned) % 96 < 50 { c = (0.09, 0.09, 0.09) }
                else { c = (0.03, 0.028, 0.015) }
                let t = gain * exp2f((noise() - 0.5) * 1.2)
                c = (c.0 * t * r, c.1 * t, c.2 * t * b)
                px += [Float16(c.0).bitPattern, Float16(c.1).bitPattern, Float16(c.2).bitPattern]
            }
        }
        return PreviewImage(width: w, height: h, pixels: px, fullWidth: w, fullHeight: h)
    }

    private func shot(_ ev: Float = 0, _ kelvin: Float = 5200) -> DevelopParams {
        var p = DevelopParams()
        p.exposure = ev
        p.temperature = kelvin
        return p
    }

    private func scene(_ image: PreviewImage, _ shot: DevelopParams, iso: Float = 100, raw: Bool = true) -> SeriesMatch.Scene {
        SeriesMatch.scene(image, asShot: shot, shot: shot, iso: iso, raw: raw)
    }

    private func source(_ edited: DevelopParams? = nil) -> SeriesMatch.Source {
        SeriesMatch.Source(scene: scene(picture(), shot()), edited: edited ?? shot())
    }

    func testAFrameMeteredDarkerGetsLighter() throws {
        for ev in [Float(-0.9), -0.4, 0, 0.35, 1] {
            // Panned a little too: never the same frame twice.
            let dark = scene(picture(ev: ev, panned: 9), shot())
            let c = try XCTUnwrap(SeriesMatch.change(dark, to: source(), pasted: shot(), exposure: true, white: true))
            XCTAssertEqual(c.ev, -ev, accuracy: 0.11, "\(ev)")
        }
        // What the camera's own develop put on top counts too.
        let c = try XCTUnwrap(SeriesMatch.change(scene(picture(ev: -0.5), shot(0.5)), to: source(), pasted: shot(1.2), exposure: true, white: true))
        XCTAssertEqual(c.ev, 0, accuracy: 0.06)
    }

    func testOnlyWhatWasCopied() throws {
        let other = scene(picture(ev: -0.6), shot(0, 6000))
        var p = shot()
        p.temperature = 6000
        let light = try XCTUnwrap(SeriesMatch.change(other, to: source(), pasted: p, exposure: true, white: false))
        XCTAssertNil(light.white)
        XCTAssertGreaterThan(light.ev, 0.4)
        XCTAssertEqual(try XCTUnwrap(SeriesMatch.change(other, to: source(), pasted: p, exposure: false, white: true)).ev, 0)
    }

    /** One light, and the camera's guess wandered: the raw's colours moved the other way, and one white puts them right. */
    func testOneLightGetsOneWhite() throws {
        let apart: Float = 1e6 / 4600 - 1e6 / 5200
        let wandered = scene(picture(warm: -0.0111 * apart), shot(0, 4600))
        // The source's white was changed: pasted as it is, that is right already.
        var edited = shot(0, 6000)
        XCTAssertNil(try XCTUnwrap(SeriesMatch.change(wandered, to: source(edited), pasted: edited, exposure: true, white: true)).white)
        // It wasn't: each photo has its own shot's, and gets the source's.
        edited = shot()
        let c = try XCTUnwrap(SeriesMatch.change(wandered, to: source(edited), pasted: shot(0, 4600), exposure: true, white: true))
        XCTAssertEqual(try XCTUnwrap(c.white).temperature, 5200, accuracy: 60)
    }

    /** The light turned warmer, and the camera followed: so does the copied white. */
    func testChangedLightMovesTheWhite() throws {
        let edited = shot(0, 6000)
        let c = try XCTUnwrap(SeriesMatch.change(scene(picture(), shot(0, 4600)), to: source(edited), pasted: edited, exposure: true, white: true))
        let to = try XCTUnwrap(c.white).temperature
        XCTAssertLessThan(to, 6000)
        XCTAssertEqual(1e6 / to - 1e6 / 6000, 1e6 / 4600 - 1e6 / 5200, accuracy: 2)
    }

    func testAnotherSceneAndAJpeg() throws {
        XCTAssertNil(SeriesMatch.change(scene(picture(night: true), shot()), to: source(), pasted: shot(), exposure: true, white: true))
        XCTAssertNil(SeriesMatch.change(scene(picture(), shot(0, 2900)), to: source(), pasted: shot(), exposure: true, white: true), "lamp light")
        XCTAssertNil(SeriesMatch.change(scene(picture(), shot(), iso: 3200), to: source(), pasted: shot(), exposure: true, white: true))
        let jpeg = try XCTUnwrap(SeriesMatch.change(scene(picture(ev: -0.5), shot(0, 6504), raw: false), to: source(), pasted: shot(0, 6504), exposure: true, white: true))
        XCTAssertNil(jpeg.white)
        XCTAssertEqual(jpeg.ev, 0.5, accuracy: 0.11)
    }

    func testStaysOnTheRuler() throws {
        let c = try XCTUnwrap(SeriesMatch.change(scene(picture(ev: -1), shot()), to: source(), pasted: shot(4.8), exposure: true, white: true))
        XCTAssertEqual(c.ev, 0.2, accuracy: 0.001)
        let black = PreviewImage(width: 1, height: 1, pixels: [0, 0, 0], fullWidth: 1, fullHeight: 1)
        XCTAssertNil(SeriesMatch.change(scene(black, shot()), to: source(), pasted: shot(), exposure: true, white: true))
    }

    func testSwitchingGoesBackToThePastedValues() {
        let change = SeriesMatch.Change(ev: 0.4, white: .init(temperature: 5750, tint: 3))
        let photo = MatchedPhoto(source: .asset(id: "A", raw: true), item: "B", raw: true, pasted: shot(0.7, 6000), change: change)
        XCTAssertEqual(photo.params(MatchChoice(exposure: false, white: false)), shot(0.7, 6000))
        let on = photo.params(MatchChoice())
        XCTAssertEqual(on.exposure, 1.1, accuracy: 0.001)
        XCTAssertEqual(on.temperature, 5750)
        XCTAssertEqual(photo.params(MatchChoice(exposure: false, white: true)).exposure, 0.7)
        XCTAssertEqual(photo.evText, "+0.4 EV")
        XCTAssertEqual(MatchedPhoto.kelvinText(photo.kelvin ?? 0), "\u{2212}250 K")
        let defaults = UserDefaults(suiteName: "rb-match-\(UUID().uuidString)")!
        XCTAssertEqual(MatchChoice.load(defaults), MatchChoice())
        MatchChoice(exposure: true, white: false).save(defaults)
        XCTAssertEqual(MatchChoice.load(defaults), MatchChoice(exposure: true, white: false))
    }

    /**
     * Through the real develop: two frames of one scene, metered and balanced apart, with the same edits pasted. With the match
     * their pictures are much closer than without, in brightness and in colour.
     */
    @MainActor
    func testRenderedSeriesComesTogether() async throws {
        let renderer = ThumbnailRenderer()
        func mean(_ image: PreviewImage, _ p: DevelopParams, _ asShot: DevelopParams) async throws -> (Float, Float, Float) {
            let s = ShaderParams.from(p, asShot: asShot, lut: nil, lens: LensTransform(info: .none(width: image.width, height: image.height), params: p), base: image,
                                      bloomSources: nil, skinMask: nil)
            let rendered = try await renderer.render(s, preview: image, maxDimension: 96)
            let h = try XCTUnwrap(Histogram(image: rendered))
            func m(_ bins: [Int]) -> Float {
                var sum = 0, count = 0
                for (i, n) in bins.enumerated() { sum += i * n; count += n }
                return Float(sum) / Float(max(count, 1))
            }
            return (m(h.red), m(h.green), m(h.blue))
        }
        let a = shot(), b = shot(0, 4600)
        let apart: Float = 1e6 / 4600 - 1e6 / 5200
        let first = picture(), second = picture(ev: -0.7, warm: -0.0111 * apart, panned: 5)
        var edited = a
        edited.exposure += 0.5
        edited.contrast = 10
        var pasted = b
        pasted.exposure += 0.5
        pasted.contrast = 10
        let change = try XCTUnwrap(SeriesMatch.change(scene(second, b), to: SeriesMatch.Source(scene: scene(first, a), edited: edited),
                                                      pasted: pasted, exposure: true, white: true))
        let want = try await mean(first, edited, a)
        let without = try await mean(second, pasted, b), with = try await mean(second, change.applied(pasted), b)
        func gap(_ m: (Float, Float, Float)) -> Float { abs(m.0 - want.0) + abs(m.1 - want.1) + abs(m.2 - want.2) }
        func tint(_ m: (Float, Float, Float)) -> Float { abs((m.0 - m.2) - (want.0 - want.2)) }
        print("series match: without \(gap(without)) / \(tint(without)), with \(gap(with)) / \(tint(with))")
        XCTAssertLessThan(gap(with), gap(without) * 0.35)
        XCTAssertLessThan(tint(with), tint(without) * 0.6 + 0.5)
    }
}
