import XCTest
@testable import RawBoyEngine

/** The Metal censor pre-pass and lens flares on a synthetic picture of bright and dark bars. */
final class CensorPassTests: XCTestCase {
    private let w = 512, h = 384
    private let bar = 24

    /** Bars `bar` px wide, light and dark, a little coloured. */
    private lazy var picture: PreviewImage = {
        var px = [UInt16](repeating: 0, count: w * h * 3)
        let light: [Float16] = [0.5, 0.42, 0.3], dark: [Float16] = [0.02, 0.025, 0.03]
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { px[(y * w + x) * 3 + c] = (lit(x) ? light[c] : dark[c]).bitPattern } } }
        return PreviewImage(width: w, height: h, pixels: px, fullWidth: w, fullHeight: h)
    }()

    private func lit(_ x: Int) -> Bool { x / bar % 2 == 0 }

    private func layer(_ effect: CensorEffect) -> CensorLayer {
        var l = CensorLayer(effect)
        l.seed = 7
        l.shapes = [CensorShape(cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.2)]
        if effect == .leak { l.light = Censor.leak(.blob, seed: 0.3) }
        if effect == .flare { l.flare = Censor.flare(.ball, seed: 0.3) }
        return l
    }

    private func render(_ dev: OffscreenDeveloper, _ change: (inout DevelopParams) -> Void,
                        rasterFor: ((CensorLayer) -> CensorRaster?)? = nil, view: Bool = false) throws -> [UInt16] {
        var p = DevelopParams()
        change(&p)
        let info = LensInfo(lensName: "", width: w, height: h, sensorWidth: w, sensorHeight: h, orientation: 1, warp: nil, vignette: nil,
                            shading: nil, gainMapsApplied: 0)
        let shader = ShaderParams.from(p, asShot: DevelopParams(), lut: nil, lens: LensTransform(info: info, params: p, knownZoom: 1),
                                       base: picture, bloomSources: nil, skinMask: nil,
                                       censorFor: rasterFor ?? PhotoSession.censorLookup(picture, p.censor), censorSource: picture, censorView: view)
        var out = [UInt16](repeating: 0, count: w * h * 4)
        try out.withUnsafeMutableBufferPointer {
            try dev.renderPreview(shader, preview: picture, width: w, height: h, output: $0.baseAddress!)
        }
        return out
    }

    /** How much brighter the light bars are than the dark ones inside `box` (green, 0..65535): what still shows of the picture. */
    private func bars(_ o: [UInt16], _ xs: Range<Int>, _ ys: Range<Int>) -> Double {
        var sum = [0.0, 0.0], n = [0.0, 0.0]
        for y in ys { for x in xs {
            let k = lit(x) ? 1 : 0
            sum[k] += Double(o[(y * w + x) * 4 + 1])
            n[k] += 1
        } }
        return sum[1] / n[1] - sum[0] / n[0]
    }

    func testEveryEffectHidesTheBarsAndNothingElse() throws {
        let dev = OffscreenDeveloper(imageWidth: w, imageHeight: h)
        let plain = try render(dev) { _ in }
        // Four whole bars in the middle of the cover (102 px to each side).
        let xs = 208..<304, ys = 160..<224
        let open = bars(plain, xs, ys)
        XCTAssertGreaterThan(open, 15000)
        for effect in CensorEffect.allCases {
            let o = try render(dev) { $0.censor = [self.layer(effect)] }
            XCTAssertLessThan(abs(bars(o, xs, ys)), open * 0.35, "\(effect.label)")
            // Far from the cover the photo is untouched, but for light, which spills by design.
            if effect != .leak && effect != .flare {
                for y in 0..<40 { for x in 0..<40 { XCTAssertEqual(o[(y * w + x) * 4 + 1], plain[(y * w + x) * 4 + 1], "\(effect.label) \(x) \(y)") } }
            }
        }
        // Off again: exactly the photo.
        XCTAssertEqual(try render(dev) { _ in }, plain)
    }

    func testAGrowingStrokeDrawsWhatAWholeOneDoes() throws {
        let points: [Float] = [0.25, 0.3, 0.35, 0.4, 0.5, 0.35, 0.6, 0.55, 0.45, 0.7, 0.3, 0.6]
        func painted(_ n: Int) -> CensorLayer {
            var l = layer(.mosaic)
            l.shapes = []
            l.strokes = [CensorStroke(id: "grow", radius: 0.05, hardness: 50, points: Array(points.prefix(n)))]
            return l
        }
        let raster = CensorRaster(width: w, height: h)
        let dev = OffscreenDeveloper(imageWidth: w, imageHeight: h)
        var grown: [UInt16] = []
        for n in stride(from: 2, through: points.count, by: 2) {
            grown = try render(dev, { $0.censor = [painted(n)] }, rasterFor: { l in
                raster.sync(l.strokes)
                return raster
            })
        }
        let whole = try render(OffscreenDeveloper(imageWidth: w, imageHeight: h)) { $0.censor = [painted(points.count)] }
        let apart = zip(grown, whole).filter { abs(Int($0) - Int($1)) > 1500 }.count
        XCTAssertLessThan(apart, w * h * 4 / 1000)
        XCTAssertNotEqual(whole, try render(dev) { _ in })
    }

    func testFlaresAddLightAndHideWhatIsUnderThemWhenAsked() throws {
        let dev = OffscreenDeveloper(imageWidth: w, imageHeight: h)
        let plain = try render(dev) { _ in }
        func mean(_ o: [UInt16]) -> Double {
            var sum: Double = 0
            for (i, v) in o.enumerated() where i % 4 != 3 { sum += Double(v) }
            return sum / Double(w * h * 3)
        }
        for type in FlareType.allCases {
            let f = LensFlares.random(type: type, aspect: Double(w) / Double(h), seed: 0.4)
            XCTAssertGreaterThan(mean(try render(dev) { $0.flares = [f] }), mean(plain) + 20, type.label)
        }
        var ball = Censor.flare(.ball, seed: 0.3)
        (ball.x, ball.y, ball.size) = (0.5, 0.5, 0.8)
        let xs = 208..<304, ys = 160..<224
        let over = bars(try render(dev) { $0.flares = [ball] }, xs, ys)
        ball.hide = true
        XCTAssertLessThan(bars(try render(dev) { $0.flares = [ball] }, xs, ys), over * 0.6)
    }

    func testShowCoverNeverReachesAnExport() throws {
        let dev = OffscreenDeveloper(imageWidth: w, imageHeight: h)
        XCTAssertEqual(try render(dev, { $0.censor = [self.layer(.blur)] }, view: true), try render(dev) { $0.censor = [self.layer(.blur)] })
    }

    func testTheUniformBlockFitsInACommand() {
        // setFragmentBytes takes at most 4 KB; a larger block costs a buffer for each draw (setFragmentBlock).
        XCTAssertLessThanOrEqual(DevelopLayout.censorBlockSize, 4096)
    }
}
