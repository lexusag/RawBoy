import Foundation
import Metal

/**
 * Film halation for the staged preview (StagedDevelop), gathered once on the ~512 px highlight copy instead of for every
 * pixel of the view. Port of gl/HalationPrepass.kt (measurements there): `filmOptics` (shaders/film_form.glsl) sums a 9 x 9
 * window of the copy per output pixel, more than half of a frame's GPU time while a slider moves. The same sum is worked
 * out on a grid of twice the copy's resolution, and the develop shader reads it with one bilinear tap (`uHaloPre`). It
 * depends on the exposure and the film only, so the other sliders reuse it. The exports and thumbnails keep the full sum; the
 * two are within one level of 255 of each other.
 *
 * Only while bloom is off: bloom reads the copy itself from the same texture. One per renderer; not thread-safe.
 */
final class HalationPrepass {
    /** Grid points per copy texel, per axis; Helpers.metal's halationFragment has it too. */
    private static let scale = 2

    /** What the sum depends on besides the copy. */
    private struct Settings: Equatable {
        var exposure: Float
        var falloff: Float
        var invRim2: Float
    }

    private static func make(_ fragment: String) -> MTLRenderPipelineState? {
        let ctx = MetalContext.shared
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = ctx.library.makeFunction(name: "passVertex")
        d.fragmentFunction = ctx.library.makeFunction(name: fragment)
        d.colorAttachments[0].pixelFormat = .rgba16Float
        return try? ctx.device.makeRenderPipelineState(descriptor: d)
    }

    private static let kneePipeline = make("halationKneeFragment")
    private static let pipeline = make("halationFragment")

    /**
     * Helpers.metal's Halation: the texels around a grid point that count and their weights, adding up to 1. The same for every
     * point (mirrored), and worked out here once: an exponential per texel read was most of the pass on a phone, and an
     * exposure drag runs it every frame.
     */
    private static func taps(_ s: Settings) -> [SIMD4<Float>] {
        var taps: [SIMD4<Float>] = []
        // filmOptics reads -4..4, but a grid point is always 0.25 texel from t0: the outer ring lies past the rim.
        for j in -3...3 {
            for i in -3...3 {
                let x = Float(i) + 0.25, y = Float(j) + 0.25
                let r2 = x * x + y * y, rim = max(1 - r2 * s.invRim2, 0)
                if rim > 0 { taps.append(SIMD4(Float(i), Float(j), exp(r2 * s.falloff) * rim * rim, 0)) }
            }
        }
        let sum = taps.reduce(0) { $0 + $1.z }
        for i in taps.indices { taps[i].z /= sum }
        return taps
    }

    /** The copy weighed by the knee at the exposure of [held]. */
    private var kneed: MTLTexture?
    private var texture: MTLTexture?
    /** What [texture] was made from; the copy is held so that its identity can't be reused meanwhile. */
    private var source: MTLTexture?
    private var held: Settings?
    /** How many times the gather ran (tests). */
    private(set) var runs = 0

    /** Compiles the pass ahead of the first frame that needs it. */
    static func warm() { _ = (kneePipeline, pipeline) }

    /** Whether [p] halates through this pass: film halation on, bloom off. */
    static func applies(_ p: ShaderParams) -> Bool {
        guard let form = p.film?.stock.formation, let halo = p.bloomHalo, halo.width > 1 else { return false }
        return p.filmAmount > 0 && p.halation > 0 && p.bloom <= 0 && form.haloRadiusUm > 0 && form.halation.contains { $0 > 0 }
    }

    /**
     * The gathered halation of [boosted] (the highlight copy) for [p] on an [imageWidth] x [imageHeight] photo, encoded on
     * [commands] when it isn't the one at hand; nil: let the develop shader do the sum.
     */
    func encode(_ commands: MTLCommandBuffer, boosted: MTLTexture, params p: ShaderParams, imageWidth: Int, imageHeight: Int) -> MTLTexture? {
        guard Self.applies(p), let form = p.film?.stock.formation, let kneePipeline = Self.kneePipeline, let pipeline = Self.pipeline else { return nil }
        // As filmOptics: sigma in copy texels, + 1/6 for what bilinear taps used to blur.
        let umPerPx = FilmStock.frameWidthUm / Float(max(imageWidth, imageHeight))
        let sigma = 0.5 * form.haloRadiusUm / umPerPx * (Float(boosted.width) / Float(imageWidth))
        let s2 = sigma * sigma + 1 / 6
        let s = Settings(exposure: p.exposure, falloff: -0.5 / s2, invRim2: 1 / min(6.25 * s2, 12.25))
        if let texture, source === boosted, held == s { return texture }
        let w = boosted.width * Self.scale, h = boosted.height * Self.scale
        if texture?.width != w || texture?.height != h {
            texture = Self.target(w, h)
            kneed = Self.target(boosted.width, boosted.height)
        }
        held = nil
        guard let texture, let kneed else { return nil }
        var exposure = s.exposure
        guard Self.pass(commands, kneePipeline, from: boosted, into: kneed, { $0.setFragmentBytes(&exposure, length: 4, index: 0) }) else { return nil }
        // Halation: an int, padded to the first tap, and room for all 49.
        let taps = Self.taps(s)
        var u = [SIMD4<Float>](repeating: .zero, count: 50)
        u[0].x = Float(bitPattern: UInt32(taps.count))
        u.replaceSubrange(1...taps.count, with: taps)
        guard Self.pass(commands, pipeline, from: kneed, into: texture, {
            $0.setFragmentBytes(u, length: u.count * MemoryLayout<SIMD4<Float>>.stride, index: 0)
        }) else { return nil }
        source = boosted
        held = s
        runs += 1
        return texture
    }

    private static func target(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return MetalContext.shared.device.makeTexture(descriptor: d)
    }

    private static func pass(_ commands: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, from source: MTLTexture, into target: MTLTexture,
                             _ configure: (MTLRenderCommandEncoder) -> Void) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(source, index: 0)
        configure(encoder)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        return true
    }
}
