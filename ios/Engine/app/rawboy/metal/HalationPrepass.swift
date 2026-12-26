import Foundation
import Metal

/**
 * Film halation for the viewfinder, the video and the photo editor's staged preview, gathered once per frame on the ~512 px boosted copy instead of per output
 * pixel. Port of Android's HalationPrepass.
 *
 * `filmOptics` (shaders/film_form.glsl) sums a 9 x 9 window of the copy for every output pixel. Here the very same sum is
 * evaluated on a grid of twice the copy's resolution, and the develop shader reads it with one bilinear tap (`uHaloPre`).
 * The glow is ~1.6 copy texels (sigma) wide, so between grid points it is nearly linear.
 *
 * Only usable while bloom is off: bloom reads the boosted copy itself from the same texture.
 */
final class HalationPrepass {
    /** Grid points per copy texel, per axis (haloGatherFragment counts on 2). */
    private static let scale = 2
    static let maxTaps = 28  // 7 rows of 4
    /** For comparing GPU times on a phone: set RAWBOY_HALATION_PER_PIXEL=1 at launch to sum it in the develop shader. */
    private static let perPixel = ProcessInfo.processInfo.environment["RAWBOY_HALATION_PER_PIXEL"] != nil

    private let ctx = MetalContext.shared
    private let knee: MTLRenderPipelineState
    private let gather: MTLRenderPipelineState
    private let lock = NSLock()
    /** The copy's highlights alone (haloKneeFragment), at its size, and the gathered halation at twice that. */
    private var textures: (knee: MTLTexture, halation: MTLTexture)?
    /** What the halation at hand was made from (`reuse`). The copy is held so that its identity can't be reused meanwhile. */
    private struct Made: Equatable {
        let boosted: MTLTexture
        let exposure: Float
        let s2: Float

        static func == (a: Made, b: Made) -> Bool { a.boosted === b.boosted && a.exposure == b.exposure && a.s2 == b.s2 }
    }
    private var made: Made?
    /** How many times the gather ran (tests). */
    private(set) var runs = 0

    init() throws {
        func pipeline(_ fragment: String) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = MetalContext.shared.library.makeFunction(name: "passVertex")
            d.fragmentFunction = MetalContext.shared.library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = .rgba16Float
            return try MetalContext.shared.device.makeRenderPipelineState(descriptor: d)
        }
        knee = try pipeline("haloKneeFragment")
        gather = try pipeline("haloGatherFragment")
    }

    /** Whether [p] halates through this pass: film halation on, bloom off (bloom needs the boosted copy itself). */
    static func applies(_ p: ShaderParams) -> Bool {
        guard !perPixel, let form = p.film?.stock.formation else { return false }
        return p.filmAmount > 0 && p.halation > 0 && p.bloom <= 0 && form.haloRadiusUm > 0 && form.halation.contains { $0 > 0 }
    }

    /**
     * Encodes the halation of [boosted] (the highlight-boosted copy) for [p]'s film stock and exposure, on an [imageWidth] x
     * [imageHeight] image, and returns the texture to bind as `uBloomHalo` with `uHaloPre` 1; nil when [p] has none this way.
     * [reuse]: hand out the last halation again while the copy, the exposure and the film stay as they are. Only for a copy
     * that is never rewritten in place: the photo editor's, not the viewfinder's.
     */
    func encode(_ commands: MTLCommandBuffer, boosted: MTLTexture, imageWidth: Int, imageHeight: Int, params p: ShaderParams,
                reuse: Bool = false) -> MTLTexture? {
        // One texel: no copy yet (DevelopTextures' stand-in).
        guard Self.applies(p), boosted.width > 1, let film = p.film, let (kneed, halation) = targets(boosted.width, boosted.height) else { return nil }
        // As filmOptics: sigma in copy texels, + 1/6 for what bilinear taps used to blur.
        let umPerPx = FilmStock.frameWidthUm / Float(max(imageWidth, imageHeight))
        let sigma = 0.5 * film.stock.formation.haloRadiusUm / umPerPx * (Float(boosted.width) / Float(imageWidth))
        let s2 = sigma * sigma + 1 / 6
        let wanted = Made(boosted: boosted, exposure: p.exposure, s2: s2)
        if reuse && made == wanted { return halation }
        made = reuse ? wanted : nil
        runs += 1
        var exposure = p.exposure
        draw(commands, knee, into: kneed, from: boosted) { e in
            e.setFragmentBytes(&exposure, length: MemoryLayout<Float>.stride, index: 0)
        }
        let taps = Self.taps(s2: s2, rim2: min(6.25 * s2, 12.25))
        var grid = SIMD4<Float>(1 / Float(boosted.width), 1 / Float(boosted.height), Float(taps.count), 0)
        draw(commands, gather, into: halation, from: kneed) { e in
            e.setFragmentBytes(&grid, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            e.setFragmentBytes(taps, length: taps.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
        }
        return halation
    }

    /**
     * filmOptics' weights for a point 0.25 texel right of and below the nearest texel, summing to 1, as (x, y, weight, 0) of
     * bilinear taps: two texels side by side are read by one tap between them, which weighs them exactly.
     */
    static func taps(s2: Float, rim2: Float) -> [SIMD4<Float>] {
        func weight(_ i: Int, _ j: Int) -> Float {
            let (x, y) = (Float(i) - 0.25, Float(j) - 0.25)
            let r2 = x * x + y * y
            let rim = max(1 - r2 / rim2, 0)
            return exp(-0.5 * r2 / s2) * rim * rim
        }
        var out: [SIMD4<Float>] = []
        // The outer ring of filmOptics' -4...4 lies past the rim here.
        for j in -3...3 {
            for i in stride(from: -3, through: 3, by: 2) {
                let a = weight(i, j)
                let b = i < 3 ? weight(i + 1, j) : 0
                if a + b > 0 { out.append(SIMD4(Float(i) + b / (a + b), Float(j), a + b, 0)) }
            }
        }
        let sum = out.reduce(Float(0)) { $0 + $1.z }
        return out.map { SIMD4($0.x, $0.y, $0.z / sum, 0) }
    }

    private func targets(_ w: Int, _ h: Int) -> (knee: MTLTexture, halation: MTLTexture)? {
        lock.withLock {
            if let t = textures, t.knee.width == w, t.knee.height == h { return t }
            func make(_ w: Int, _ h: Int) -> MTLTexture? {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                return ctx.device.makeTexture(descriptor: d)
            }
            guard let kneed = make(w, h), let halation = make(w * Self.scale, h * Self.scale) else { return nil }
            textures = (kneed, halation)
            return textures
        }
    }

    private func draw(_ commands: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, into target: MTLTexture,
                      from source: MTLTexture, configure: (MTLRenderCommandEncoder) -> Void) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(pipeline)
        e.setFragmentTexture(source, index: 0)
        e.setFragmentSamplerState(ctx.sampler, index: 0)
        configure(e)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }
}
