import Foundation
import Metal

/**
 * Halation as its own effect (`DevelopParams.filmHalo`, shaders/film_halo.glsl), worked out for the whole photo ahead of the
 * develop shader, so that the preview, the 100% view and every tile of an export read the same light.
 *
 * From the optics of a film: light that the emulsion scatters into the base is reflected at its back (Fresnel) and returns at
 * r = 2 t tan(angle). Up to the critical angle most of it leaves the film; beyond it all of it comes back. For a base of 125 um
 * and an index of 1.48 the halo is therefore weak close to the light, strongest about 0.24 mm from it on a 36 mm frame, and fades
 * out by 0.9 mm. Three tenths of the light are kept close by (sigma 80 um), which softens the hard ring around a point of light: a choice by
 * eye. `spread` is that kernel fitted with three Gaussians (14% rms), which are quick to blur with.
 */
final class FilmHalo {
    /** Long side of the copy the light is taken from. */
    static let sourceMaxDimension = 1024
    /** Long side of the spread map for Extreme halation (keeps 3*720 um within maxTaps). */
    static let extremeMaxDimension = 512
    /** The viewfinder's Extreme map: half that, about an eighth of the work each frame; the glow is wide enough not to show it. */
    static let extremeLiveMaxDimension = 256
    /** Sigmas in micrometres on the film, and each Gaussian's share; the shares add up to 1. */
    static let spread: [(um: Float, share: Float)] = [(80, 0.556), (110, -0.68), (230, 1.124)]
    /** Wider CineStill-style spread (up to ~2.1 mm / ~6% of the long side) for Camera's Extreme halation mode. */
    static let extremeSpread: [(um: Float, share: Float)] = [(160, 0.32), (380, 0.34), (720, 0.34)]
    /** Room for the weights of one side in FilmHaloKernel (Helpers.metal), the middle included. */
    private static let maxTaps = 32

    /**
     * The share of the light each layer gets back at 100, red first. Black and white film has one layer, which gets all of it.
     * [value] 0..100 grows faster towards the end: at 65 it is about what a film with a normal backing shows, at 100 twice that, towards
     * a film without one.
     */
    static func strength(_ value: Float, mono: Bool) -> [Float] {
        let t = (value / 100).clamped(0, 1)
        let k = t * (0.34 + 0.66 * t)
        return (mono ? [0.12, 0.12, 0.12, 1] : [0.2, 0.044, 0.004, 0]).enumerated().map { $0.offset < 3 ? $0.element * k : $0.element }
    }

    /** Post-exposure soft cap and highlight knee for Extreme halation (keeps night +2 EV and daylight 0 EV, and viewfinder vs RAW, matched). */
    static let extremeCap: Float = 4.0
    static let extremeKneeLo: Float = 0.75
    static let extremeKneeHi: Float = 1.80

    /** Camera's Extreme halation mode: peach-orange core fading to a wide crimson halo (white silver-halide glow in B&W). */
    static func extremeStrength(mono: Bool) -> [Float] {
        mono ? [0.34, 0.34, 0.34, 1] : [0.56, 0.095, 0.008, 0]
    }

    /** Spread map size for a [sourceWidth] x [sourceHeight] input; capped when [extreme] is on, lower for the viewfinder ([live]). */
    static func targetSize(sourceWidth: Int, sourceHeight: Int, extreme: Bool, live: Bool = false) -> (Int, Int) {
        let from = max(sourceWidth, sourceHeight)
        let most = live ? extremeLiveMaxDimension : extremeMaxDimension
        guard extreme, from > most else { return (sourceWidth, sourceHeight) }
        return (max(1, sourceWidth * most / from), max(1, sourceHeight * most / from))
    }

    // MARK: - The light

    /**
     * The copy of [preview] that sends light back. A sensor clips light sources far below what they are, so each channel near
     * [clip] is taken for brighter, by itself: the red of a blue lamp isn't clipped, and must not be raised with its blue. A large blown area (a sky, a
     * window) is taken for little more than it is: it is bright, but no lamp. [display]: a JPEG or HEIC, whose white is far up the
     * tone curve and counts up to 2.5 (scatterLight in develop.glsl).
     */
    static func source(_ preview: PreviewImage, clip: Float, display: Bool) -> PreviewImage {
        let from = max(preview.width, preview.height), long = min(from, sourceMaxDimension)
        let w = max(1, preview.width * long / from), h = max(1, preview.height * long / from)
        let unit: Float = display ? 2.5 : clip > 0 ? clip : 1
        let extra = max(10.4 / unit, 2) - 1
        var plain = [Float](repeating: 0, count: w * h * 3), raised = plain
        var blown = [Float](repeating: 0, count: w * h)
        preview.pixels.withUnsafeBufferPointer { px in
            plain.withUnsafeMutableBufferPointer { plain in
                raised.withUnsafeMutableBufferPointer { raised in
                    blown.withUnsafeMutableBufferPointer { blown in
                        nonisolated(unsafe) let (px, plain, raised, blown) = (px, plain, raised, blown)
                        DispatchQueue.concurrentPerform(iterations: h) { y in
                            let y0 = y * preview.height / h, y1 = max(y0 + 1, (y + 1) * preview.height / h)
                            for x in 0..<w {
                                let x0 = x * preview.width / w, x1 = max(x0 + 1, (x + 1) * preview.width / w)
                                var sum = SIMD3<Float>(), more = SIMD3<Float>(), white: Float = 0
                                for sy in y0..<y1 {
                                    for sx in x0..<x1 {
                                        let i = (sy * preview.width + sx) * 3
                                        var c = SIMD3<Float>(Float(Float16(bitPattern: px[i])), Float(Float16(bitPattern: px[i + 1])),
                                                             Float(Float16(bitPattern: px[i + 2])))
                                        c = pointwiseMax(c, .zero)
                                        let top = c.max()
                                        if display, top > unit { c *= unit / top }
                                        let t = pointwiseMin(pointwiseMax((c / unit - 0.6) / 0.4, .zero), SIMD3(repeating: 1.25)) / 1.25
                                        sum += c
                                        more += c * t * t * extra
                                        if top > 0.97 * unit { white += 1 }
                                    }
                                }
                                let n = 1 / Float((y1 - y0) * (x1 - x0)), o = y * w + x
                                for k in 0..<3 {
                                    plain[o * 3 + k] = sum[k] * n
                                    raised[o * 3 + k] = more[k] * n
                                }
                                blown[o] = white * n
                            }
                        }
                    }
                }
            }
        }
        // How much of the surroundings is blown out, over about 5% of the photo's long side.
        let reach = max(1, long * 18 / 1024)
        for _ in 0..<2 { blown = boxed(boxed(blown, w, h, reach, across: true), w, h, reach, across: false) }
        var out = [UInt16](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            let t = ((blown[i] - 0.12) / 0.38).clamped(0, 1)
            let lamp = 1 - 0.85 * t * t * (3 - 2 * t)
            for k in 0..<3 { out[i * 3 + k] = Float16(plain[i * 3 + k] + raised[i * 3 + k] * lamp).bitPattern }
        }
        return PreviewImage(width: w, height: h, pixels: out, fullWidth: preview.fullWidth, fullHeight: preview.fullHeight)
    }

    /** The mean of 2 [r] + 1 values along a row or a column, the edges repeated. */
    private static func boxed(_ a: [Float], _ w: Int, _ h: Int, _ r: Int, across: Bool) -> [Float] {
        var out = a
        let (lines, n, step, next) = across ? (h, w, 1, w) : (w, h, w, 1)
        for line in 0..<lines {
            let o = line * next
            func at(_ i: Int) -> Float { a[o + min(max(i, 0), n - 1) * step] }
            var sum = (-r...r).reduce(Float(0)) { $0 + at($1) }
            for i in 0..<n {
                out[o + i * step] = sum / Float(2 * r + 1)
                sum += at(i + r + 1) - at(i - r)
            }
        }
        return out
    }

    // MARK: - Its spread

    private static let pipelines: (across: MTLRenderPipelineState, down: MTLRenderPipelineState)? = {
        let ctx = MetalContext.shared
        func make(_ fragment: String, _ targets: Int) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = ctx.library.makeFunction(name: "passVertex")
            d.fragmentFunction = ctx.library.makeFunction(name: fragment)
            for i in 0..<targets { d.colorAttachments[i].pixelFormat = .rgba16Float }
            return try? ctx.device.makeRenderPipelineState(descriptor: d)
        }
        guard let a = make("filmHaloAcrossFragment", 3), let b = make("filmHaloDownFragment", 1) else { return nil }
        return (a, b)
    }()

    /** Compiles the passes ahead of the first frame that needs them. */
    static func warm() { _ = pipelines }

    private var across: [MTLTexture] = []
    private var map: MTLTexture?
    /** What [map] was made from; the texture is held so that its identity can't be reused meanwhile. */
    private var held: (source: MTLTexture, stamp: Int, exposure: Float, extreme: Bool, liveClip: Float)?
    /** How many times it was spread (tests). */
    private(set) var runs = 0

    /** FilmHaloKernel: setup, shares, mode (cap, liveClip, kneeLo, kneeHi), then the three weights of each tap. */
    private static func kernel(texelUm: Float, exposure: Float, outTexel: SIMD2<Float>, spread: [(um: Float, share: Float)],
                               extreme: Bool, liveClip: Float) -> [SIMD4<Float>] {
        let reach = min(maxTaps - 1, Int((3 * spread.map(\.um).max()! / texelUm).rounded(.up)))
        var u = [SIMD4<Float>](repeating: .zero, count: 3 + maxTaps)
        u[0] = SIMD4(Float(reach), exposure, outTexel.x, outTexel.y)
        u[2] = SIMD4(extreme ? extremeCap : 0, liveClip, extreme ? extremeKneeLo : 0.36, extreme ? extremeKneeHi : 1.44)
        for (k, g) in spread.enumerated() {
            u[1][k] = g.share
            let w = (0...reach).map { exp(-0.5 * powf(Float($0) * texelUm / g.um, 2)) }
            let sum = w[0] + 2 * w.dropFirst().reduce(0, +)
            for i in 0...reach { u[3 + i][k] = w[i] / sum }
        }
        return u
    }

    /** uHaloMap for [source] at [exposure], encoded on [commands] unless it is the one at hand. [stamp]: changes when [source] is redrawn in place. */
    func encode(_ commands: MTLCommandBuffer, source: MTLTexture, stamp: Int, exposure: Float, extreme: Bool = false,
                live: Bool = false, liveClip: Float = 0) -> MTLTexture? {
        if let map, let held, held.source === source, held.stamp == stamp, held.exposure == exposure,
           held.extreme == extreme, held.liveClip == liveClip { return map }
        guard let pipelines = Self.pipelines else { return nil }
        let (w, h) = Self.targetSize(sourceWidth: source.width, sourceHeight: source.height, extreme: extreme, live: live)
        if map?.width != w || map?.height != h {
            across = (0..<3).compactMap { _ in Self.target(w, h) }
            map = Self.target(w, h)
        }
        held = nil
        guard let map, across.count == 3 else { return nil }
        let spread = extreme ? Self.extremeSpread : Self.spread
        let u = Self.kernel(texelUm: FilmStock.frameWidthUm / Float(max(w, h)), exposure: exposure,
                            outTexel: SIMD2(1 / Float(w), 1 / Float(h)), spread: spread, extreme: extreme, liveClip: liveClip)
        guard Self.pass(commands, pipelines.across, from: [source], into: across, u),
              Self.pass(commands, pipelines.down, from: across, into: [map], u) else { return nil }
        held = (source, stamp, exposure, extreme, liveClip)
        runs += 1
        return map
    }

    private static func target(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return MetalContext.shared.device.makeTexture(descriptor: d)
    }

    private static func pass(_ commands: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, from: [MTLTexture], into: [MTLTexture],
                             _ kernel: [SIMD4<Float>]) -> Bool {
        let pass = MTLRenderPassDescriptor()
        for (i, t) in into.enumerated() {
            pass.colorAttachments[i].texture = t
            pass.colorAttachments[i].loadAction = .dontCare
            pass.colorAttachments[i].storeAction = .store
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        for (i, t) in from.enumerated() { encoder.setFragmentTexture(t, index: i) }
        encoder.setFragmentBytes(kernel, length: kernel.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return true
    }
}
