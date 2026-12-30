import Metal
import XCTest
@testable import RawBoyEngine

/**
 * The viewfinder's and the video's smaller versions of the develop shader (LiveShader) and the halation gathered once per
 * frame (HalationPrepass): which version a picture gets, and that the picture stays the same. No camera and no UIKit, so
 * that CI runs them on the Mac too. With RAWBOY_LIVE_BENCH set (from xcodebuild: TEST_RUNNER_RAWBOY_LIVE_BENCH=1),
 * `testTimings` prints the GPU times of both.
 */
final class LiveShaderTests: XCTestCase {
    private let cube = LutData(id: "look", size: 2, data: (0..<8).flatMap { (i: Int) -> [Float] in
        let r = Float(i & 1)
        let g = Float((i >> 1) & 1)
        let b = Float((i >> 2) & 1)
        return [r * 0.9, g * 0.8 + 0.1, b * 0.7 + 0.2]
    })
    private static let film = Result { try FilmStocks.load(FilmStocks.all().max { $0.formation.halation[0] < $1.formation.halation[0] }!) }

    private func params(_ asShot: DevelopParams = DevelopParams(), _ change: (inout DevelopParams) -> Void = { _ in }) throws -> ShaderParams {
        var p = asShot
        p.denoise = 0
        p.grain = 0
        p.sharpening = 0
        change(&p)
        let lens = LensTransform(info: LensInfo.none(width: Scene.fullWidth, height: Scene.fullHeight), params: p)
        return ShaderParams.from(p, asShot: asShot, lut: cube, lens: lens, base: nil, bloomSources: nil, skinMask: nil,
                                 film: try Self.film.get())
    }

    private func shader(_ change: (inout DevelopParams) -> Void = { _ in }) throws -> LiveShader? { LiveShader(try params(DevelopParams(), change)) }

    private func version(_ change: (inout LiveShader) -> Void = { _ in }) -> LiveShader {
        var s = LiveShader()
        change(&s)
        return s
    }

    // MARK: - Which version

    func testAPictureGetsWhatItUses() throws {
        XCTAssertEqual(try shader(), version())
        // The tones, colour and vignette are in every version.
        XCTAssertEqual(try shader {
            $0.exposure = 1
            $0.contrast = 10
            $0.lumaContrast = 5
            $0.shadows = 20
            $0.whites = 5
            $0.saturation = 9
            $0.vignetteAmount = -20
            $0.monoFx = true
        }, version())
        XCTAssertEqual(try shader { $0.lut = "look"; $0.colorDenoise = 70 }, version { $0.lut = true; $0.colorDenoise = true })
        XCTAssertEqual(try shader { $0.lut = "look"; $0.lutAmount = 0 }, version())
        XCTAssertEqual(try shader { $0.grain = 20; $0.bloom = 30; $0.highpassContrast = -10 },
                       version { $0.grain = true; $0.bloom = true; $0.clarity = true })
        XCTAssertEqual(try shader { $0.extremeHalation = true }, version { $0.filmHalo = true })
        var sdr = DevelopParams()
        sdr.displaySource = true
        XCTAssertEqual(LiveShader(try params(sdr)), version { $0.displaySource = true })
    }

    func testAFilmAloneHasNoToneMapper() throws {
        let stock = try Self.film.get().stock.id
        XCTAssertEqual(try shader { $0.film = stock; $0.grain = 20 }, version { $0.film = .only })
        XCTAssertEqual(try shader { $0.film = stock; $0.filmAmount = 80; $0.grain = 20 }, version { $0.film = .mixed; $0.grain = true })
        XCTAssertEqual(try shader { $0.film = stock; $0.filmAmount = 0 }, version())
        // With bloom the halation can't be gathered ahead (HalationPrepass): it is summed per pixel.
        XCTAssertEqual(try shader { $0.film = stock; $0.bloom = 20 }, version { $0.film = .only; $0.bloom = true; $0.haloSum = true })
        XCTAssertEqual(try shader { $0.film = stock; $0.bloom = 20; $0.halation = 0 }, version { $0.film = .only; $0.bloom = true })
    }

    func testAnythingElseNeedsTheWholeShader() throws {
        let others: [(String, (inout DevelopParams) -> Void)] = [
            ("tone mapper", { $0.toneMapper = .filmic }),
            ("denoise", { $0.denoise = 10 }),
            ("sharpening", { $0.sharpening = 10 }),
            ("local contrast", { $0.localContrast = -10 }),
            ("skin retouch", { $0.skinRetouch = 10 }),
            ("anamorphic", { $0.anamorphic = 10 }),
            ("curves", { $0.curves.rgb = [CurvePoint(0, 0.1), CurvePoint(1, 0.9)] }),
            ("last step", { $0.finish.exposure = 0.4 }),
            ("fisheye", { $0.lensFisheye = 50 }),
            ("lens crop", { $0.lensCrop = -20 }),
            ("extended crop", { $0.cropLeft = -0.1 }),
            ("red/cyan", { $0.caRed = 20 }),
            ("blue/yellow", { $0.caBlue = 20 }),
            ("leaks", { $0.leaks = [LightLeaks.newLeak()] }),
            ("film leaks", { $0.filmLeaks = [FilmLeak()] }),
            ("flares", { $0.flares = [LensFlare(type: FlareType.allCases[0], x: 0.5, y: 0.5)] }),
            ("effects", { $0.fx = [LightEffects.newEffect()] }),
            ("masks", { p in
                var layer = Masks.newRadial()
                layer.adjust.exposure = 1
                p.masks = [layer]
            }),
        ]
        for (name, change) in others { XCTAssertNil(try shader(change), name) }
    }

    /** gen.sh's table and `LiveShader.switches` name the same switches. */
    func testTheShaderHasEverySwitch() {
        XCTAssertEqual(Set(DevelopLayout.switches.keys), Set(LiveShader().switches.keys))
    }

    // MARK: - The same picture

    func testTheSmallerShadersDrawTheSamePicture() throws {
        let scene = try Scene()
        let stock = try Self.film.get().stock.id
        var sdr = DevelopParams()
        sdr.displaySource = true
        let looks: [(String, ShaderParams)] = [
            ("nothing", try params()),
            ("grain and clarity", try params { $0.grain = 30; $0.highpassContrast = 20; $0.contrast = 15; $0.vignetteAmount = -30 }),
            ("LUT", try params { $0.lut = "look"; $0.lutAmount = 80; $0.grain = 20 }),
            ("LUT and colour denoise", try params { $0.lut = "look"; $0.colorDenoise = 80 }),
            ("bloom", try params { $0.bloom = 40 }),
            ("film", try params { $0.film = stock }),
            ("film at 80", try params { $0.film = stock; $0.filmAmount = 80; $0.grain = 20 }),
            ("film and bloom", try params { $0.film = stock; $0.bloom = 30 }),
            ("extreme halation", try params { $0.extremeHalation = true }),
            ("film and extreme halation", try params { $0.film = stock; $0.extremeHalation = true }),
            ("Display P3", try params { $0.wideColor = true; $0.saturation = 30; $0.contrast = 10 }),
            ("Display P3, LUT", try params { $0.wideColor = true; $0.lut = "look"; $0.grain = 20 }),
            ("Display P3, film", try params { $0.wideColor = true; $0.wideFilm = true; $0.film = stock }),
            ("OKLab saturation", try params { $0.labSaturation = true; $0.saturation = 40 }),
            ("SDR video", try params(sdr) { $0.lut = "look"; $0.contrast = 15 }),
        ]
        let whole = MetalContext.shared.develop16Pipeline
        for (name, p) in looks {
            let version = try XCTUnwrap(LiveShader(p), name)
            let a = try scene.draw(p, whole)
            let b = try scene.draw(p, version.makePipeline(.rgba16Float))
            let (mean, worst) = Self.difference(a, b)
            print("live shader, \(name): mean \(mean * 255) levels, worst \(worst * 255)")
            XCTAssertGreaterThan(a.max() ?? 0, 0.3, "\(name): the picture is there")
            XCTAssertLessThan(mean, 0.05 / 255, name)
            XCTAssertLessThan(worst, 1 / 255, name)
        }
    }

    func testTheWholeShaderDrawsUntilTheSmallerOneIsThere() throws {
        let whole = MetalContext.shared.develop16Pipeline
        let pipelines = LivePipelines(.rgba16Float, whole: whole)
        let plain = try params()
        XCTAssertTrue(pipelines.pipeline(for: plain) === whole)
        let end = Date().addingTimeInterval(60)
        while !pipelines.isReady(for: plain) && Date() < end { Thread.sleep(forTimeInterval: 0.05) }
        let small = pipelines.pipeline(for: plain)
        XCTAssertFalse(small === whole)
        // The same version for other values of the same effects.
        XCTAssertTrue(pipelines.pipeline(for: try params { $0.exposure = 1 }) === small)
        XCTAssertTrue(pipelines.pipeline(for: try params { $0.sharpening = 10 }) === whole)
        XCTAssertFalse(pipelines.isReady(for: try params { $0.sharpening = 10 }))
    }

    // MARK: - Halation once per frame

    /** The bilinear taps weigh every texel as filmOptics' own 9 x 9 sum does (film_form.glsl). */
    func testTapsAreFilmOpticsWeights() {
        for sigma: Float in [0.6, 1, 1.6, 2.5] {
            let s2 = sigma * sigma + 1 / 6
            let rim2 = min(6.25 * s2, 12.25)
            let taps = HalationPrepass.taps(s2: s2, rim2: rim2)
            XCTAssertLessThanOrEqual(taps.count, HalationPrepass.maxTaps)
            var got: [SIMD2<Int>: Float] = [:]
            for t in taps {
                let x0 = t.x.rounded(.down)
                got[SIMD2(Int(x0), Int(t.y)), default: 0] += t.z * (1 - (t.x - x0))
                got[SIMD2(Int(x0) + 1, Int(t.y)), default: 0] += t.z * (t.x - x0)
            }
            func weight(_ i: Int, _ j: Int) -> Float {
                let (x, y) = (Float(i) - 0.25, Float(j) - 0.25)
                let rim = max(1 - (x * x + y * y) / rim2, 0)
                return exp(-0.5 * (x * x + y * y) / s2) * rim * rim
            }
            var sum: Float = 0
            for j in -4...4 { for i in -4...4 { sum += weight(i, j) } }
            for j in -4...4 {
                for i in -4...4 { XCTAssertEqual(got[SIMD2(i, j)] ?? 0, weight(i, j) / sum, accuracy: 1e-5, "\(sigma) \(i) \(j)") }
            }
        }
    }

    func testHalationOncePerFrameLooksAsPerPixel() throws {
        let scene = try Scene()
        let stock = try Self.film.get().stock.id
        let p = try params { $0.film = stock; $0.filmGrain = 0 }
        let none = try params { $0.film = stock; $0.filmGrain = 0; $0.halation = 0 }
        XCTAssertTrue(HalationPrepass.applies(p))
        XCTAssertFalse(HalationPrepass.applies(none))
        XCTAssertFalse(HalationPrepass.applies(try params { $0.film = stock; $0.bloom = 10 }))
        let whole = MetalContext.shared.develop16Pipeline
        let perPixel = try scene.draw(p, whole, gather: false)
        let gathered = try scene.draw(p, whole)
        let (_, glow) = Self.difference(perPixel, try scene.draw(none, whole))
        let (mean, worst) = Self.difference(perPixel, gathered)
        print("halation: strongest \(glow * 255) levels; once per frame differs by \(mean * 255) on average, \(worst * 255) at worst")
        XCTAssertGreaterThan(glow, 0.05, "the scene halates")
        XCTAssertLessThan(worst, glow * 0.06)
        XCTAssertLessThan(mean, glow * 0.002)
    }

    // MARK: - Timings

    /** GPU milliseconds of a 1440 x 1920 picture: before (whole shader, halation per pixel) and now. */
    func testTimings() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RAWBOY_LIVE_BENCH"] != nil, "set RAWBOY_LIVE_BENCH")
        let scene = try Scene(outWidth: 1440, outHeight: 1920)
        let stock = try Self.film.get().stock.id
        let looks: [(String, ShaderParams)] = [
            ("no look", try params { $0.grain = 20 }),
            ("LUT", try params { $0.lut = "look"; $0.grain = 20 }),
            ("LUT, colour denoise 70", try params { $0.lut = "look"; $0.grain = 20; $0.colorDenoise = 70 }),
            ("film", try params { $0.film = stock }),
        ]
        let whole = MetalContext.shared.develop16Pipeline
        for (name, p) in looks {
            let small = try XCTUnwrap(LiveShader(p)).makePipeline(.rgba16Float)
            func ms(_ pipeline: MTLRenderPipelineState, gather: Bool) throws -> Double {
                var times: [Double] = []
                for _ in 0..<40 {
                    _ = try scene.draw(p, pipeline, gather: gather, read: false)
                    times.append(scene.gpuMs)
                }
                return times.sorted()[times.count / 2]
            }
            // The smaller film shader needs the gathered halation.
            print(String(format: "bench live shader, %@: before %.2f ms, whole shader with halation once %.2f ms, now %.2f ms", name,
                         try ms(whole, gather: false), try ms(whole, gather: true), try ms(small, gather: true)))
        }
    }

    /** Mean and largest absolute difference of the colour channels. */
    private static func difference(_ a: [Float], _ b: [Float]) -> (mean: Float, worst: Float) {
        var sum = 0.0
        var worst: Float = 0
        for i in a.indices {
            let d = abs(a[i] - b[i])
            sum += Double(d)
            worst = max(worst, d)
        }
        return (Float(sum / Double(max(1, a.count))), worst)
    }
}

/** A made-up frame as pass 1 leaves it (gradients, coloured fields, noise, small lights far above white) with its live copies. */
private final class Scene {
    static let fullWidth = 3024
    static let fullHeight = 4032

    private let ctx = MetalContext.shared
    private let image: MTLTexture
    private let base: MTLTexture
    private let halo: MTLTexture
    private let tail: MTLTexture
    private let target: MTLTexture
    private let textures = DevelopTextures()
    private let halation: HalationPrepass
    private let filmHalo = FilmHalo()
    /** GPU time of the last `draw`. */
    private(set) var gpuMs = 0.0

    init(outWidth: Int = 360, outHeight: Int = 480) throws {
        let fields: [SIMD3<Float>] = [SIMD3(0.5, 0.04, 0.03), SIMD3(0.03, 0.3, 0.05), SIMD3(0.02, 0.05, 0.5)]
        /** x, y, radius, power. */
        let lights: [SIMD4<Float>] = [SIMD4(0.3, 0.3, 0.004, 12), SIMD4(0.62, 0.22, 0.01, 6), SIMD4(0.7, 0.5, 0.003, 30)]
        func light(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let (r, g, b): (Float, Float, Float) = (0.02 + 0.3 * u, 0.03 + 0.2 * v, 0.02 + 0.2 * (1 - u))
            var c = SIMD3<Float>(r, g, b)
            if v > 0.7 { c = fields[min(2, Int(u * 3))] }
            for l in lights {
                let dx: Float = u - l.x
                let dy: Float = (v - l.y) * 4 / 3
                if dx * dx + dy * dy < l.z * l.z { c = SIMD3<Float>(1, 0.8, 0.6) * l.w }
            }
            return c
        }
        func texture(_ w: Int, _ h: Int, bands: Int = 1, _ colour: (Float, Float, Int) -> SIMD3<Float>) throws -> MTLTexture {
            var px = [Float16](repeating: 1, count: w * h * 4)
            for y in 0..<h {
                for x in 0..<w {
                    let row = Float(y * bands % h) + 0.5 * Float(bands)
                    let v = row / Float(h)
                    let c = colour((Float(x) + 0.5) / Float(w), v, y * w + x)
                    for k in 0..<3 { px[(y * w + x) * 4 + k] = Float16(c[k]) }
                }
            }
            let t = try XCTUnwrap(MetalContext.shared.makeTexture(.rgba16Float, w, h))
            t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 8)
            return t
        }
        /** boostFragment (Helpers.metal). */
        func boosted(_ c: SIMD3<Float>) -> SIMD3<Float> {
            let t = min(max((c.max() - 0.6) / 0.4, 0), 1.25)
            return c * (1 + 6 * t * t)
        }
        image = try texture(1440, 1920) { u, v, i in
            let hash = UInt32(truncatingIfNeeded: i) &* 2_654_435_761
            let n = Float(hash >> 20) / 4096 - 0.5
            let noise = SIMD3<Float>(1 + 0.1 * n, 1 - 0.1 * n, 1 + 0.1 * n * n)
            return light(u, v) * noise
        }
        base = try texture(384, 512) { u, v, _ in light(u, v) }
        halo = try texture(384, 512) { u, v, _ in boosted(light(u, v)) }
        tail = try texture(48, 64 * BloomTail.bands, bands: BloomTail.bands) { u, v, _ in light(u, v) * 0.2 }
        target = try XCTUnwrap(ctx.makeTexture(.rgba16Float, outWidth, outHeight, usage: [.renderTarget, .shaderRead]))
        halation = try HalationPrepass()
    }

    /** [p] drawn as the renderers do; [gather] false sums film halation per pixel. RGB values, empty without [read]. */
    func draw(_ p: ShaderParams, _ pipeline: MTLRenderPipelineState, gather: Bool = true, read: Bool = true) throws -> [Float] {
        let (w, h) = (Self.fullWidth, Self.fullHeight)
        let commands = try XCTUnwrap(ctx.queue.makeCommandBuffer())
        let gathered = gather ? halation.encode(commands, boosted: halo, imageWidth: w, imageHeight: h, params: p) : nil
        let wideHalo = p.filmHalo[0] > 0 ? filmHalo.encode(commands, source: halo, stamp: 1, exposure: p.exposure, extreme: p.extremeHalation) : nil
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        let e = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        textures.bind(p, liveCopies: true)
        let whole = PixelRect(x: 0, y: 0, width: w, height: h)
        let geometry = SampleGeometry(textureWidth: image.width, textureHeight: image.height, input: whole, output: whole,
                                      imageWidth: w, imageHeight: h)
        var overrides = ["uBase": base, "uBloomHalo": gathered ?? halo, "uBloomTail": tail]
        if let wideHalo { overrides["uHaloMap"] = wideHalo }
        DevelopProgram.draw(e, pipeline: pipeline, params: p, geometry: geometry, image: image, inputs: textures, flipY: true,
                            overrides: overrides,
                            configure: { [base, tail] u in
                                DevelopProgram.liveCopies(&u, p, baseWidth: base.width, baseHeight: base.height, tailWidth: tail.width,
                                                          tailHeight: tail.height, halationReady: gathered != nil, filmHaloReady: wideHalo != nil)
                            })
        e.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertEqual(commands.status, .completed)
        gpuMs = (commands.gpuEndTime - commands.gpuStartTime) * 1000
        guard read else { return [] }
        var px = [Float16](repeating: 0, count: target.width * target.height * 4)
        target.getBytes(&px, bytesPerRow: target.width * 8, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        return px.indices.filter { $0 % 4 != 3 }.map { Float(px[$0]) }
    }
}
