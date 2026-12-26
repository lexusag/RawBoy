import Foundation
import Metal

/**
 * Multi-scale denoise pre-pass: renders a denoised copy of the image texture that the develop shader reads in place
 * of the image, with `uDenoisePre` 1 so it only adds its fine chroma stage. Port of gl/WaveletDenoise.kt (method,
 * measurements and constants are explained there); the passes are Helpers.metal's hand ports of
 * <repo>/shaders/denoise_*.frag. Encoded on the caller's command buffer ahead of the develop pass. The camera
 * viewfinder doesn't use it (per frame it would cost too much); its shots do, through OffscreenDeveloper.
 * Not thread-safe: one per renderer.
 */
final class WaveletDenoise {
    /** Luma noise per band relative to band 0, measured on flat raw patches (sqrt domain). */
    private static let lumaProfile: [Float] = [1.0, 0.32, 0.14, 0.065, 0.03, 0.015]
    /** Chroma noise per band, relative to luma band 0. */
    private static let chromaProfile: [Float] = [0.76, 0.48, 0.28, 0.14, 0.06, 0.03]
    /** Threshold per band in noise sigmas (firm, so flat areas lose each band's noise consistently). */
    private static let lumaK: [Float] = [1.3, 1.4, 1.8, 2.2, 2.5, 2.5]
    private static let chromaK: [Float] = [1.5, 2.0, 2.5, 3.0, 3.0, 3.0]
    /** Fraction of each band's original added back: the camera's own noise at a lower level, not plastic. */
    private static let lumaKeep: [Float] = [0.525, 0.525, 0.4375, 0.35, 0.35, 0.35]
    /** Coarse chroma kept: invisible as colour, but grain for a mono LUT under coloured light. */
    private static let chromaKeep: Float = 0.175
    /** Full-res bands below this are the develop shader's fine chroma stage, not shrunk here. */
    private static let fineChromaBands: Float = 1.5
    /** Full-resolution levels: reach 2 * (1 + 2 + 4 + 8 + 16) = 62 px (margin). */
    private static let levelCount = 5
    /** Ratio chroma offset in the sqrt domain. */
    private static let ratioK: Float = 0.02
    /** c of the sqrt(x + c) transform = (offsetK sigma)^2: keeps read noise near black from turning into dark dots. */
    private static let offsetK: Float = 12

    /** Source pixels the pre-pass reads around a pixel (5 levels of a 5-tap kernel, strides 1..16). */
    static let margin = 64

    struct Level: Equatable {
        let stride: Int
        let lumaThreshold: Float
        let chromaThreshold: Float
        let lumaKeep: Float
        let chromaKeep: Float
    }

    /** Matches Helpers.metal's DenoiseSplit. */
    private struct SplitUniforms {
        var k: Float
        var offset: Float
    }

    /** Matches Helpers.metal's DenoiseShrink. */
    private struct ShrinkUniforms {
        var lumaThreshold: Float
        var chromaThreshold: Float
        var k: Float
        var offset: Float
        var keep: Float
        var keepC: Float
        var stride: Int32
        var first: Int32
    }

    private let ctx = MetalContext.shared
    private let working: MTLPixelFormat
    private let split: MTLRenderPipelineState
    private let across: MTLRenderPipelineState
    private let level: MTLRenderPipelineState
    private let shrink: MTLRenderPipelineState
    private let merge: MTLRenderPipelineState
    private let energy: MTLRenderPipelineState
    private let live: MTLRenderPipelineState
    /** The picture's bands, for [encodeLive]. */
    private struct Bands {
        let of: [AnyHashable]
        /** Of the sqrt(x + c) transform they were made with. */
        let offset: Float
        let low: MTLTexture
        let details: [MTLTexture]
        let energies: [MTLTexture]
    }
    private var bands: Bands?
    /** The last result came from [encodeLive]: close to the real one, for a picture that is changing. */
    private(set) var isLive = false
    /** How often a result was made, not taken from the last one. */
    private(set) var runs = 0
    /** Whether the working textures are there (tests). */
    var hasScratch: Bool { !low.isEmpty }
    private var low: [MTLTexture] = []
    private var acc: [MTLTexture] = []
    private var detail: MTLTexture?
    private var out: MTLTexture?
    /** What [out] holds, so an unchanged image and strength aren't denoised again on every slider move. */
    private var key: [AnyHashable]?
    /** The texture [out] was made from, held so its identity can't be reused while cached. */
    private var source: MTLTexture?

    /** [half]: in half floats, half the memory and about half the time; the result is about 0.2 of an 8-bit level off. For what is shown, not exported. */
    init(half: Bool = false) {
        let context = ctx
        let working: MTLPixelFormat = half ? .rgba16Float : .rgba32Float
        self.working = working
        func pipeline(_ fragment: String, _ formats: [MTLPixelFormat]) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = context.library.makeFunction(name: "passVertex")
            d.fragmentFunction = context.library.makeFunction(name: fragment)
            for (i, f) in formats.enumerated() { d.colorAttachments[i].pixelFormat = f }
            return try! context.device.makeRenderPipelineState(descriptor: d)
        }
        split = pipeline("denoiseSplitFragment", [working])
        across = pipeline("denoiseAcrossFragment", [working])
        level = pipeline("denoiseLevelFragment", [working, working])
        shrink = pipeline("denoiseShrinkFragment", [working])
        merge = pipeline("denoiseMergeFragment", [.rgba16Float])
        energy = pipeline("denoiseEnergyFragment", [.rg16Float])
        live = pipeline("denoiseLiveFragment", [.rgba16Float])
    }

    /** Whether encode runs for these strengths (0..1 sliders, as ShaderParams.denoise / colorDenoise). */
    static func active(_ denoise: Float, _ colorDenoise: Float) -> Bool { denoise > 0 || colorDenoise > 0 }

    private func ensure(_ w: Int, _ h: Int) {
        if let o = out, o.width == w, o.height == h, !low.isEmpty { return }
        let usage: MTLTextureUsage = [.shaderRead, .renderTarget]
        low = (0..<2).map { _ in ctx.makeTexture(working, w, h, usage: usage)! }
        acc = (0..<2).map { _ in ctx.makeTexture(working, w, h, usage: usage)! }
        detail = ctx.makeTexture(working, w, h, usage: usage)
        out = ctx.makeTexture(.rgba16Float, w, h, usage: usage)
        key = nil
    }

    /**
     * Lets go of the working textures (five of 16 bytes a pixel, ~250 MB for a 2048 px preview; half of that in half floats) and keeps the result.
     * Safe right after `encode`: the command buffer holds them until it is done. The next `encode` makes them again.
     */
    func releaseScratch() {
        low = []
        acc = []
        detail = nil
    }

    /** Lets go of what [encodeLive] keeps (~220 MB for a 2048 px preview); its last result stays. */
    func releaseLive() { bands = nil }

    /** Whether the last result was of the same picture at other strengths: they are being dragged. */
    func isOther(_ src: MTLTexture, _ srcKey: AnyHashable, _ denoise: Float, _ colorDenoise: Float) -> Bool {
        guard src === source, let key, key.first == srcKey else { return false }
        return isLive || key.suffix(2) != [denoise, colorDenoise]
    }

    /**
     * As [encode], for strengths that change from frame to frame: the picture is split into its bands once, and each frame shrinks
     * and adds them up in a single pass. The split itself depends a little on the strength (the c of sqrt(x + c), which matters
     * in deep shadows), so it is made again when that has moved by about 15 of the slider; in between the result is
     * close, not the same. [encode] it once the strength rests. Only for one made with half.
     */
    func encodeLive(_ commands: MTLCommandBuffer, src: MTLTexture, srcKey: AnyHashable, pixelScale: Float,
                    denoise: Float, colorDenoise: Float) -> MTLTexture {
        let w = src.width, h = src.height
        let of: [AnyHashable] = [srcKey, w, h, pixelScale], newKey = of + [denoise, colorDenoise]
        if isLive, newKey == key, src === source, let out { return out }
        let sigmaL = denoise * 0.03, sigmaC = colorDenoise * 0.03
        let levels = Self.levels(pixelScale: pixelScale, sigmaL: sigmaL, sigmaC: sigmaC)
        let usage: MTLTextureUsage = [.shaderRead, .renderTarget]
        let wanted = Self.offset(sigmaL, sigmaC)
        if bands.map({ $0.of != of || src !== source || abs(sqrt($0.offset) - sqrt(wanted)) > max(0.036, 0.3 * sqrt($0.offset)) }) ?? true {
            bands = nil
            releaseScratch()
            var splitU = SplitUniforms(k: Self.ratioK, offset: wanted)
            var low = (0..<2).map { _ in ctx.makeTexture(.rgba16Float, w, h, usage: usage)! }
            let row = ctx.makeTexture(.rgba16Float, w, h, usage: usage)!
            var details: [MTLTexture] = [], energies: [MTLTexture] = []
            Self.pass(commands, [low[0]]) { e in
                e.setRenderPipelineState(split)
                e.setFragmentTexture(src, index: 0)
                e.setFragmentBytes(&splitU, length: MemoryLayout<SplitUniforms>.stride, index: 0)
            }
            for lv in levels {
                var stride = Int32(lv.stride), window = Int32(max(1, lv.stride >> 1))
                let band = ctx.makeTexture(.rgba16Float, w, h, usage: usage)!, power = ctx.makeTexture(.rg16Float, w, h, usage: usage)!
                Self.pass(commands, [row]) { e in
                    e.setRenderPipelineState(across)
                    e.setFragmentTexture(low[0], index: 0)
                    e.setFragmentBytes(&stride, length: MemoryLayout<Int32>.stride, index: 0)
                }
                Self.pass(commands, [low[1], band]) { e in
                    e.setRenderPipelineState(level)
                    e.setFragmentTexture(low[0], index: 0)
                    e.setFragmentTexture(row, index: 1)
                    e.setFragmentBytes(&stride, length: MemoryLayout<Int32>.stride, index: 0)
                }
                Self.pass(commands, [power]) { e in
                    e.setRenderPipelineState(energy)
                    e.setFragmentTexture(band, index: 0)
                    e.setFragmentBytes(&window, length: MemoryLayout<Int32>.stride, index: 0)
                }
                low.reverse()
                details.append(band)
                energies.append(power)
            }
            bands = Bands(of: of, offset: wanted, low: low[0], details: details, energies: energies)
        }
        let bands = bands!
        if out?.width != w || out?.height != h { out = ctx.makeTexture(.rgba16Float, w, h, usage: usage) }
        runs += 1
        var shrink = levels.map {
            ShrinkUniforms(lumaThreshold: $0.lumaThreshold, chromaThreshold: $0.chromaThreshold, k: Self.ratioK, offset: bands.offset,
                           keep: $0.lumaKeep, keepC: $0.chromaKeep, stride: 0, first: 0)
        }
        var count = Int32(levels.count)
        Self.pass(commands, [out!]) { e in
            e.setRenderPipelineState(live)
            e.setFragmentTexture(bands.low, index: 0)
            // All five places are filled: the shader reads [count] of them.
            for i in 0..<Self.levelCount {
                e.setFragmentTexture(bands.details[min(i, bands.details.count - 1)], index: 1 + i)
                e.setFragmentTexture(bands.energies[min(i, bands.energies.count - 1)], index: 6 + i)
            }
            e.setFragmentBytes(&shrink, length: MemoryLayout<ShrinkUniforms>.stride * shrink.count, index: 0)
            e.setFragmentBytes(&count, length: MemoryLayout<Int32>.stride, index: 1)
        }
        key = newKey
        source = src
        isLive = true
        return out!
    }

    private static func pass(_ commands: MTLCommandBuffer, _ targets: [MTLTexture], _ body: (MTLRenderCommandEncoder) -> Void) {
        let d = MTLRenderPassDescriptor()
        for (i, t) in targets.enumerated() {
            d.colorAttachments[i].texture = t
            d.colorAttachments[i].loadAction = .dontCare
            d.colorAttachments[i].storeAction = .store
        }
        let e = commands.makeRenderCommandEncoder(descriptor: d)!
        body(e)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    /**
     * Encodes the denoise of [src] ([pixelScale] texels per full-resolution pixel) on [commands] and returns the
     * texture that will hold the result. [denoise]/[colorDenoise]: the 0..1 sliders. [srcKey] identifies [src]'s
     * contents: with the same key and strengths the previous result is returned and nothing is encoded.
     */
    func encode(_ commands: MTLCommandBuffer, src: MTLTexture, srcKey: AnyHashable, pixelScale: Float,
                denoise: Float, colorDenoise: Float) -> MTLTexture {
        let w = src.width, h = src.height
        let newKey: [AnyHashable] = [srcKey, w, h, pixelScale, denoise, colorDenoise]
        if !isLive, newKey == key, src === source, let out { return out }
        isLive = false
        ensure(w, h)
        runs += 1
        // The sliders' sigma, as the develop shader's (0.03 at full strength, ~ISO 6400 on a typical sensor).
        let sigmaL = denoise * 0.03
        let sigmaC = colorDenoise * 0.03
        var splitU = SplitUniforms(k: Self.ratioK, offset: Self.offset(sigmaL, sigmaC))

        func pass(_ targets: [MTLTexture], _ body: (MTLRenderCommandEncoder) -> Void) { Self.pass(commands, targets, body) }

        pass([low[0]]) { e in
            e.setRenderPipelineState(split)
            e.setFragmentTexture(src, index: 0)
            e.setFragmentBytes(&splitU, length: MemoryLayout<SplitUniforms>.stride, index: 0)
        }
        var cur = 0, a = 0
        for (j, lv) in Self.levels(pixelScale: pixelScale, sigmaL: sigmaL, sigmaC: sigmaC).enumerated() {
            var stride = Int32(lv.stride)
            // The next sum's texture is free until the shrink below.
            let from = low[cur], row = acc[1 - a]
            pass([row]) { e in
                e.setRenderPipelineState(across)
                e.setFragmentTexture(from, index: 0)
                e.setFragmentBytes(&stride, length: MemoryLayout<Int32>.stride, index: 0)
            }
            pass([low[1 - cur], detail!]) { e in
                e.setRenderPipelineState(level)
                e.setFragmentTexture(from, index: 0)
                e.setFragmentTexture(row, index: 1)
                e.setFragmentBytes(&stride, length: MemoryLayout<Int32>.stride, index: 0)
            }
            cur = 1 - cur
            // Energy window at about the band's own spacing.
            var u = ShrinkUniforms(lumaThreshold: lv.lumaThreshold, chromaThreshold: lv.chromaThreshold, k: Self.ratioK,
                                   offset: splitU.offset, keep: lv.lumaKeep, keepC: lv.chromaKeep,
                                   stride: Int32(max(1, lv.stride >> 1)), first: j == 0 ? 1 : 0)
            let sum = acc[a]
            pass([acc[1 - a]]) { e in
                e.setRenderPipelineState(shrink)
                e.setFragmentTexture(detail, index: 0)
                e.setFragmentTexture(sum, index: 1)
                e.setFragmentBytes(&u, length: MemoryLayout<ShrinkUniforms>.stride, index: 0)
            }
            a = 1 - a
        }
        let lowFinal = low[cur], sumFinal = acc[a]
        pass([out!]) { e in
            e.setRenderPipelineState(merge)
            e.setFragmentTexture(lowFinal, index: 0)
            e.setFragmentTexture(sumFinal, index: 1)
            e.setFragmentBytes(&splitU, length: MemoryLayout<SplitUniforms>.stride, index: 0)
        }
        key = newKey
        source = src
        return out!
    }

    /** c of the sqrt(x + c) transform for the sliders' sigmas. */
    static func offset(_ sigmaL: Float, _ sigmaC: Float) -> Float {
        let s = offsetK * max(sigmaL, sigmaC * 0.5)
        return s * s
    }

    /** Value of a per-band table at fractional band b (log-linear between entries, halving past the end). */
    private static func profileAt(_ table: [Float], _ b: Float) -> Float {
        let last = table.count - 1
        if b >= Float(last) { return table[last] * pow(0.5, b - Float(last)) }
        let i = Int(b.rounded(.down))
        let f = b - Float(i)
        return exp(log(table[i]) * (1 - f) + log(table[i + 1]) * f)
    }

    private static func linearAt(_ table: [Float], _ b: Float) -> Float {
        let i = min(Int(b.rounded(.down)), table.count - 1)
        let j = min(i + 1, table.count - 1)
        let f = min(1, b - Float(i))
        return table[i] * (1 - f) + table[j] * f
    }

    /**
     * The levels for a texture of [pixelScale] texels per full-res pixel; [sigmaL]/[sigmaC]: the sliders' noise std
     * in the sqrt domain (full resolution).
     */
    static func levels(pixelScale: Float, sigmaL: Float, sigmaC: Float) -> [Level] {
        let shift = max(0, log2(1 / pixelScale))
        let count = min(levelCount, max(1, Int((Float(levelCount) - shift).rounded())))
        return (0..<count).map { j in
            let band = Float(j) + shift  // the full-resolution band this texture band stands for
            let fineChroma = band < fineChromaBands
            return Level(
                stride: 1 << j,
                lumaThreshold: sigmaL * profileAt(lumaProfile, band) * linearAt(lumaK, band),
                chromaThreshold: fineChroma ? 0 : sigmaC * profileAt(chromaProfile, band) * linearAt(chromaK, band),
                lumaKeep: linearAt(lumaKeep, band),
                chromaKeep: fineChroma ? 1 : chromaKeep)
        }
    }

    /**
     * Runs the Metal wavelet denoise pre-pass on a linear Rec.2020 half-float RGB buffer and reads back the denoised
     * half-float RGB pixels. Used before AI denoise so coarse colour blotches are removed first.
     * [denoise]/[colorDenoise]: 0..1 sliders. Returns [pixels] unchanged when both are 0.
     */
    nonisolated(unsafe) private static let shared = WaveletDenoise()
    private static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedCalls = 0

    public static func denoiseHalfRgb(_ pixels: [UInt16], width: Int, height: Int, pixelScale: Float,
                                      denoise: Float, colorDenoise: Float) -> [UInt16] {
        guard active(denoise, colorDenoise), width > 0, height > 0 else { return pixels }
        let ctx = MetalContext.shared
        guard let commands = ctx.queue.makeCommandBuffer() else { return pixels }
        let srcTex: MTLTexture = pixels.withUnsafeBufferPointer {
            DevelopTextures.halfRgbTexture(width, height, $0.baseAddress!)
        }
        // One shared denoiser (pipelines and work textures made once), used by one caller at a time; a fresh source key
        // per call, since its cache is keyed by the source.
        sharedLock.lock()
        defer { sharedLock.unlock() }
        sharedCalls &+= 1
        let outTex = shared.encode(commands, src: srcTex, srcKey: sharedCalls, pixelScale: pixelScale,
                                   denoise: denoise, colorDenoise: colorDenoise)
        commands.commit()
        commands.waitUntilCompleted()
        var rgba = [UInt16](repeating: 0, count: width * height * 4)
        outTex.getBytes(&rgba, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var out = [UInt16](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            out[i * 3] = rgba[i * 4]
            out[i * 3 + 1] = rgba[i * 4 + 1]
            out[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return out
    }
}

