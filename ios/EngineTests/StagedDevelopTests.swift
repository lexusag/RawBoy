import Metal
import XCTest
@testable import RawBoyEngine

/** The staged preview (StagedDevelop) must be the single pass's picture, whatever changes, and only redo what changed. */
final class StagedDevelopTests: XCTestCase {
    private static let raws = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".raw/sim")

    /** A made-up photo with edges, colour, fine noise and a few lights far over white. */
    static func photo(width: Int = 640, height: Int = 480, context: RenderContext = RenderContext()) -> WorkingCopy {
        var seed: UInt64 = 42
        func noise() -> Float {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Float(seed >> 40) / Float(1 << 24) - 0.5
        }
        func image(_ w: Int, _ h: Int, boost: Float) -> PreviewImage {
            var px = [UInt16](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    let u = Float(x) / Float(w), v = Float(y) / Float(h)
                    var c = SIMD3<Float>(0.02 + 0.3 * u, 0.03 + 0.2 * v, 0.05 + 0.15 * (1 - u))
                    if Int(u * 12) % 3 == 0 { c *= 0.25 }
                    if hypot(u - 0.7, v - 0.3) < 0.03 { c = SIMD3(repeating: 2.2 * boost) }
                    if hypot(u - 0.3, v - 0.6) < 0.1 { c = SIMD3(0.5, 0.06, 0.04) }
                    c += SIMD3(noise(), noise(), noise()) * 0.02
                    for k in 0..<3 { px[(y * w + x) * 3 + k] = Float16(max(c[k], 0)).bitPattern }
                }
            }
            return PreviewImage(width: w, height: h, pixels: px, fullWidth: width * 4, fullHeight: height * 4)
        }
        let lens = LensInfo(lensName: "", width: width * 4, height: height * 4, sensorWidth: width * 4, sensorHeight: height * 4,
                            orientation: 1, warp: nil, vignette: nil, shading: nil, gainMapsApplied: 0)
        let snapshot = AnalysisSnapshot(base: image(256, 192, boost: 1), halo: image(256, 192, boost: 3),
                                        tail: BloomTail.scatter(image(64, 48, boost: 3)), lens: lens, iso: 400, temperature: 5200, tint: 4,
                                        displaySource: false, clipLevel: 1, cameraMetered: true, noise: .none, skin: nil, skinDone: false)
        return WorkingCopy(preview: image(width, height, boost: 1), snapshot: snapshot, context: context)
    }

    /** About what RawBoy Camera saves a photo with: film, grain, denoise, sharpening, shadows. */
    static func cameraLike(_ defaults: DevelopParams) -> DevelopParams {
        var p = defaults
        p.exposure = 0.4
        p.contrast = 8
        p.shadows = 25
        p.highlights = -20
        p.denoise = 24
        p.colorDenoise = 45
        p.sharpening = 14
        p.film = "portra400"
        p.filmAmount = 80
        p.highpassContrast = 12
        p.bloom = 10
        return p
    }

    /** A renderer drawing into a texture in place of a view. */
    final class Canvas {
        let renderer = DevelopRenderer()
        let target: MTLTexture
        private(set) var gpuMs = 0.0
        private(set) var encodeMs = 0.0
        private(set) var last: [UInt8] = []

        init(_ copy: WorkingCopy, staged: Bool, width: Int, height: Int, half: Bool = true) {
            renderer.staged = staged
            // The same denoise in both: what is compared is the two passes. testRendererThatKeepsThePreview… has the precisions.
            renderer.halfNoise = half
            renderer.image = copy.preview
            renderer.frameWidth = 8
            target = MetalContext.shared.makeTexture(MetalContext.previewPixelFormat, width, height, usage: [.renderTarget, .shaderRead])!
        }

        @discardableResult func draw(_ p: ShaderParams) -> [UInt8] {
            renderer.params = p
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let commands = MetalContext.shared.queue.makeCommandBuffer()!
            let t = CFAbsoluteTimeGetCurrent()
            renderer.encode(commands, pass, target.width, target.height)
            encodeMs = (CFAbsoluteTimeGetCurrent() - t) * 1000
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)
            gpuMs = (commands.gpuEndTime - commands.gpuStartTime) * 1000
            var out = [UInt8](repeating: 0, count: target.width * target.height * 4)
            target.getBytes(&out, bytesPerRow: target.width * 4, from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
            last = out
            return out
        }
    }

    private func difference(_ a: [UInt8], _ b: [UInt8]) -> (max: Int, mean: Double) {
        var most = 0, sum = 0
        for i in 0..<a.count {
            let d = abs(Int(a[i]) - Int(b[i]))
            most = max(most, d)
            sum += d
        }
        return (most, Double(sum) / Double(a.count))
    }

    private func film(_ p: DevelopParams) throws -> FilmData? { try p.film.flatMap { try FilmStocks.byId($0) }.map { try FilmStocks.load($0) } }

    // Once over the film and once over a LUT look, so that neither hides the other's sliders.
    func testEveryFieldOverFilmGivesTheSinglePassPicture() throws { try everyField(film: true) }
    func testEveryFieldOverLutGivesTheSinglePassPicture() throws { try everyField(film: false) }

    private func everyField(film overFilm: Bool) throws {
        DevelopFieldChanges.assertCoversEveryField()
        let copy = Self.photo(width: 320, height: 240)
        let start = Self.cameraLike(copy.defaults)
        let stock = try film(start)
        let lut = try LutLoader.load(XCTUnwrap(LookApplier.apply(DevelopParams(), look: Looks.trixSoft, strength: 80, adjust: .none, hasFace: false).lut))
        var from = start
        if !overFilm {
            from.film = nil
            from.lut = lut.id
            from.grain = 30
        }
        let before = copy.shaderParams(from, lut: lut, film: stock)
        let single = Canvas(copy, staged: false, width: 260, height: 200)
        let staged = Canvas(copy, staged: true, width: 260, height: 200)
        for (name, change) in DevelopFieldChanges.all {
            var to = from
            change(&to)
            // The kept detail belongs to [from] when the change comes.
            for _ in 0..<2 { staged.draw(before) }
            let params = copy.shaderParams(to, lut: lut, film: stock)
            let want = single.draw(params)
            for frame in 0..<3 {
                let d = difference(staged.draw(params), want)
                // One level is the half floats' rounding; the grain and steep curves can make it two.
                XCTAssertLessThanOrEqual(d.max, 2, "\(name), frame \(frame)")
                XCTAssertLessThan(d.mean, 0.03, "\(name), frame \(frame)")
            }
        }
    }

    func testZoomTurnAndCrop() throws {
        let copy = Self.photo()
        var p = Self.cameraLike(copy.defaults)
        p.rotation = 1
        p.straighten = 4
        p.cropLeft = 0.1
        p.cropBottom = 0.8
        let params = copy.shaderParams(p, lut: nil, film: try film(p))
        let single = Canvas(copy, staged: false, width: 300, height: 420)
        let staged = Canvas(copy, staged: true, width: 300, height: 420)
        for zoom in [nil, (900, 1000), (700, 800)] as [(Float, Float)?] {
            for c in [single, staged] {
                c.renderer.zoomCenter = zoom
                c.renderer.zoomScale = 0.6
            }
            let want = single.draw(params)
            for _ in 0..<3 { XCTAssertLessThanOrEqual(difference(staged.draw(params), want).max, 2) }
        }
        XCTAssertEqual(staged.renderer.detailRuns, 3)
    }

    /** The halation gathered once on the copy (HalationPrepass) against the full sum per pixel, around lights far over white. */
    func testGatheredHalationIsTheFullSum() throws {
        let copy = Self.photo()
        var p = Self.cameraLike(copy.defaults)
        p.bloom = 0
        p.halation = 100
        p.filmGrain = 0
        for id in ["portra400", "gold200", "kodachrome64"] {
            p.film = id
            let stock = try film(p)
            let single = Canvas(copy, staged: false, width: 520, height: 400)
            let staged = Canvas(copy, staged: true, width: 520, height: 400)
            for ev in [-1, 0, 0.4, 2] as [Float] {
                p.exposure = ev
                let params = copy.shaderParams(p, lut: nil, film: stock)
                let want = single.draw(params)
                for _ in 0..<2 {
                    let d = difference(staged.draw(params), want)
                    XCTAssertLessThanOrEqual(d.max, 2, "\(id) at \(ev) EV")
                    XCTAssertLessThan(d.mean, 0.05, "\(id) at \(ev) EV")
                }
            }
            XCTAssertEqual(staged.renderer.halationRuns, 4)
            p.contrast += 5
            staged.draw(copy.shaderParams(p, lut: nil, film: stock))
            XCTAssertEqual(staged.renderer.halationRuns, 4, "contrast gathered the halation again")
            XCTAssertEqual(single.renderer.halationRuns, 0)
        }
    }

    /** Clarity and local contrast fade by the exposure: the kept detail must not outlive a change of it. */
    func testExposureWithClarityOrLocalContrast() throws {
        let copy = Self.photo()
        let layer = MaskLayer(id: "a", name: "a", shape: .radial(cx: 0.5, cy: 0.5, rx: 0.3, ry: 0.3, angle: 0, feather: 60),
                              adjust: LayerAdjust(exposure: 0.5, clarity: 70))
        for change in [{ $0.highpassContrast = 60 }, { $0.localContrast = 60 }, { $0.localContrast = -50; $0.highpassContrast = -40 },
                       { $0.masks = [layer] }] as [(inout DevelopParams) -> Void] {
            var p = Self.cameraLike(copy.defaults)
            p.highpassContrast = 0
            change(&p)
            let stock = try film(p)
            let single = Canvas(copy, staged: false, width: 520, height: 400)
            let staged = Canvas(copy, staged: true, width: 520, height: 400)
            for ev in [-1, 0, 2] as [Float] {
                p.exposure = ev
                let params = copy.shaderParams(p, lut: nil, film: stock)
                let want = single.draw(params)
                for _ in 0..<3 { XCTAssertLessThanOrEqual(difference(staged.draw(params), want).max, 2, "\(ev) EV") }
            }
            XCTAssertEqual(staged.renderer.detailRuns, 1, "the exposure ran the detail pass again")
        }
    }

    /** The editor's renderer keeps the photo's upload and denoise between renders: same pictures as one that doesn't. */
    func testRendererThatKeepsThePreviewGivesTheSamePicture() async throws {
        let a = Self.photo(width: 320, height: 240), b = Self.photo(width: 240, height: 320)
        let kept = ThumbnailRenderer(keepsPreview: true)
        func bytes(_ r: ThumbnailRenderer, _ c: WorkingCopy, _ p: DevelopParams) async throws -> Data {
            let image = try await c.image(p, lut: nil, film: nil, maxDimension: 200, renderer: r)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        for copy in [a, b, a] {
            var p = copy.defaults
            for (denoise, exposure) in [(20, 0), (20, 1), (60, 1), (0, 0)] as [(Float, Float)] {
                p.denoise = denoise
                p.exposure = exposure
                let got = try await bytes(kept, copy, p), want = try await bytes(ThumbnailRenderer(keepsPreview: true), copy, p)
                XCTAssertEqual(got, want)
                // Its denoise works in half floats, the export's in whole ones.
                let export = try await bytes(ThumbnailRenderer(), copy, p), d = difference([UInt8](got), [UInt8](export))
                XCTAssertLessThanOrEqual(d.max, 2)
                XCTAssertLessThan(d.mean, 0.3)
                if denoise == 60 { print("half float denoise: mean \(d.mean) of 255") }
            }
        }
    }

    func testDetailIsKeptWhileLightMoves() throws {
        let copy = Self.photo()
        var p = Self.cameraLike(copy.defaults)
        p.highpassContrast = 0
        let stock = try film(p)
        let staged = Canvas(copy, staged: true, width: 520, height: 400)
        for _ in 0..<2 { staged.draw(copy.shaderParams(p, lut: nil, film: stock)) }
        XCTAssertEqual(staged.renderer.detailRuns, 1)
        for i in 1...10 {
            p.exposure = Float(i) / 10
            p.contrast = Float(i)
            p.highlights = -Float(i)
            p.shadows = Float(i)
            p.whites = Float(i)
            p.blacks = -Float(i)
            p.temperature += 40
            p.tint += 1
            p.saturation += 2
            staged.draw(copy.shaderParams(p, lut: nil, film: stock))
        }
        XCTAssertEqual(staged.renderer.detailRuns, 1, "a light or color slider ran the detail pass again")
        // A drag that changes the detail itself stays on the single pass until it rests.
        for i in 1...5 {
            p.highpassContrast = 20 + Float(i)
            staged.draw(copy.shaderParams(p, lut: nil, film: stock))
        }
        XCTAssertEqual(staged.renderer.detailRuns, 1)
        staged.draw(copy.shaderParams(p, lut: nil, film: stock))
        XCTAssertEqual(staged.renderer.detailRuns, 2)
    }

    /** While Noise is dragged the picture is close to the real one, and exactly that when it is drawn after the drag. */
    func testQuickNoiseIsCloseAndSettles() throws {
        let copy = Self.photo()
        var p = Self.cameraLike(copy.defaults)
        p.filmGrain = 0
        let stock = try film(p)
        let exact = Canvas(copy, staged: true, width: 520, height: 400), quick = Canvas(copy, staged: true, width: 520, height: 400)
        quick.renderer.quickNoise = true
        for color in [0, 45, 90] as [Float] {
            p.colorDenoise = color
            var worst = 0.0, most = 0
            for noise in stride(from: Float(0), through: 100, by: 4) {
                p.denoise = noise
                let params = copy.shaderParams(p, lut: nil, film: stock)
                let d = difference(quick.draw(params), exact.draw(params))
                worst = max(worst, d.mean)
                most = max(most, d.max)
            }
            print("quick noise at color \(color): mean \(worst), max \(most) of 255")
            XCTAssertTrue(quick.renderer.isQuick)
            XCTAssertLessThan(worst, 0.5)
            XCTAssertLessThanOrEqual(most, 8)
        }
        quick.renderer.quickNoise = false
        XCTAssertEqual(quick.draw(copy.shaderParams(p, lut: nil, film: stock)), exact.last)
        XCTAssertFalse(quick.renderer.isQuick)
    }

    /** What Noise costs while it is dragged, on a preview of a real photo's size. */
    func testNoiseDragTimings() throws {
        let copy = Self.photo(width: 1536, height: 2048)
        var p = Self.cameraLike(copy.defaults)
        let stock = try film(p)
        for (half, quick) in [(false, false), (true, false), (true, true)] {
            let c = Canvas(copy, staged: half, width: 1290, height: 1720)
            c.renderer.halfNoise = half
            c.renderer.quickNoise = quick
            var ms: [Double] = []
            for i in 0..<30 {
                p.denoise = 20 + Float(i)
                c.draw(copy.shaderParams(p, lut: nil, film: stock))
                if i > 5 { ms.append(c.gpuMs) }
            }
            print(String(format: "bench editor noise drag half=%d quick=%d: GPU median %.1f ms, slowest %.1f, %d MB on the GPU", half ? 1 : 0, quick ? 1 : 0, ms.sorted()[12], ms.max()!,
                         MetalContext.shared.device.currentAllocatedSize >> 20))
        }
    }

    func testLocalToneInThePreviewAndThumbnail() throws {
        var context = RenderContext()
        context.localTone = 1
        let plain = Self.photo(), toned = Self.photo(context: context)
        let p = plain.defaults
        XCTAssertNotNil(toned.shaderParams(p, lut: nil, film: nil).localTone)
        let single = Canvas(toned, staged: false, width: 520, height: 400)
        let staged = Canvas(toned, staged: true, width: 520, height: 400)
        let want = single.draw(toned.shaderParams(p, lut: nil, film: nil))
        for _ in 0..<3 { XCTAssertLessThanOrEqual(difference(staged.draw(toned.shaderParams(p, lut: nil, film: nil)), want).max, 2) }
        let off = Canvas(plain, staged: false, width: 520, height: 400).draw(plain.shaderParams(p, lut: nil, film: nil))
        XCTAssertGreaterThan(difference(off, want).mean, 1, "local tone changes the picture")
    }

    /** Prints GPU times of a light drag, single pass against staged, on a real raw at an iPhone's photo size. */
    func testLightDragTimings() throws {
        guard let file = ["DSCF3972.RAF", "IMG_0060.DNG"].map(Self.raws.appendingPathComponent).first(where: { FileManager.default.fileExists(atPath: $0.path) })
        else { throw XCTSkip("no test raw") }
        var t = Date()
        let image = try RawImage.open(url: file)
        let decode = Date().timeIntervalSince(t) * 1000
        t = Date()
        let copy = WorkingCopy(image, context: RenderContext())
        let making = Date().timeIntervalSince(t) * 1000
        image.close()
        var start = Self.cameraLike(copy.defaults)
        start.highpassContrast = 0
        let stock = try film(start)
        for staged in [false, true] {
            let c = Canvas(copy, staged: staged, width: 1116, height: 1488)
            for _ in 0..<4 { c.draw(copy.shaderParams(start, lut: nil, film: stock)) }
            var ms: [Double] = []
            for i in 0..<40 {
                var p = start
                p.exposure = Float(i) / 40
                c.draw(copy.shaderParams(p, lut: nil, film: stock))
                ms.append(c.gpuMs)
            }
            ms.sort()
            print(String(format: "bench editor %@ staged=%d | decode %.0f ms copies %.0f ms | light drag GPU median %.2f ms, p90 %.2f ms",
                         file.lastPathComponent, staged ? 1 : 0, decode, making, ms[20], ms[36]))
        }
        // What the light pass and the main thread spend it on.
        let cases: [(String, (inout DevelopParams) -> Void)] = [
            ("all", { _ in }), ("no halation", { $0.halation = 0 }), ("no bloom", { $0.bloom = 0 }),
            ("no bloom, halation", { $0.bloom = 0; $0.halation = 0 }), ("no film", { $0.film = nil }), ("bare", { $0.film = nil; $0.bloom = 0 })]
        for (name, change) in cases {
            for exposure in [true, false] {
                let c = Canvas(copy, staged: true, width: 1116, height: 1488)
                var ms: [Double] = [], cpu: [Double] = []
                for i in 0..<34 {
                    var p = start
                    change(&p)
                    if i > 3 { if exposure { p.exposure = Float(i) / 40 } else { p.contrast = Float(i) } }
                    let t = CFAbsoluteTimeGetCurrent()
                    let s = copy.shaderParams(p, lut: nil, film: p.film == nil ? nil : stock)
                    let made = CFAbsoluteTimeGetCurrent()
                    c.draw(s)
                    guard i > 3 else { continue }
                    ms.append(c.gpuMs)
                    cpu.append((made - t) * 1000 + c.encodeMs)
                }
                ms.sort(); cpu.sort()
                print(String(format: "bench editor drag of %@, %@: GPU %.2f ms, main thread %.2f ms, %d MB on the GPU", exposure ? "exposure" : "contrast",
                             name, ms[15], cpu[15], MetalContext.shared.device.currentAllocatedSize >> 20))
            }
        }
    }
}
