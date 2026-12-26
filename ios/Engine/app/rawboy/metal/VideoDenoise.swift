import Foundation
import Metal

/**
 * WaveletDenoise for the frames of a video, at about a third of its cost. Only the finest band of the brightness is worked on at
 * full size; the coarser bands and all of the colour are cleaned at half size, where a pass costs a quarter. A video file keeps the
 * colour at half size anyway (4:2:0). It also does the develop shader's own fine colour stages, so the develop runs without any.
 * Photos keep WaveletDenoise. Not thread-safe: one per renderer.
 */
final class VideoDenoise {
    /** Matches VideoDenoise.metal's VideoColor. */
    private struct Color {
        var sigma: Float
        var wide: Float
        var scale: Float
    }

    /** Matches VideoDenoise.metal's VideoMerge. */
    private struct Merge {
        var threshold: Float
        var keep: Float
        var k: Float
        var offset: Float
    }

    private let ctx = MetalContext.shared
    private let half: MTLRenderPipelineState
    private let color: MTLRenderPipelineState
    private let detail: MTLRenderPipelineState
    private let merge: MTLRenderPipelineState
    private let bands = WaveletDenoise(half: true)
    private var small: MTLTexture?
    private var clean: MTLTexture?
    private var fine: MTLTexture?
    private var out: MTLTexture?
    private var runs = 0

    init() {
        let context = ctx
        func pipeline(_ fragment: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = context.library.makeFunction(name: "passVertex")
            d.fragmentFunction = context.library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try! context.device.makeRenderPipelineState(descriptor: d)
        }
        half = pipeline("videoHalfFragment", .rgba16Float)
        color = pipeline("videoColorFragment", .rgba16Float)
        detail = pipeline("videoDetailFragment", .r16Float)
        merge = pipeline("videoMergeFragment", .rgba16Float)
    }

    /** Encodes the denoise of [src] ([pixelScale]: its texels per full-resolution pixel); [denoise], [colorDenoise], [wide]: as ShaderParams' (0..1). */
    func encode(_ commands: MTLCommandBuffer, src: MTLTexture, pixelScale: Float, denoise: Float, colorDenoise: Float, wide: Float) -> MTLTexture {
        let w = src.width, h = src.height, hw = (w + 1) / 2, hh = (h + 1) / 2
        let usage: MTLTextureUsage = [.shaderRead, .renderTarget]
        if out?.width != w || out?.height != h {
            small = ctx.makeTexture(.rgba16Float, hw, hh, usage: usage)
            clean = ctx.makeTexture(.rgba16Float, hw, hh, usage: usage)
            fine = ctx.makeTexture(.r16Float, w, h, usage: usage)
            out = ctx.makeTexture(.rgba16Float, w, h, usage: usage)
        }
        guard let small, let clean, let fine, let out else { return src }
        runs += 1
        let sigmaL = denoise * 0.03, sigmaC = colorDenoise * 0.03
        func pass(_ target: MTLTexture, _ pipeline: MTLRenderPipelineState, _ inputs: [MTLTexture], _ body: (MTLRenderCommandEncoder) -> Void) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target
            d.colorAttachments[0].loadAction = .dontCare
            d.colorAttachments[0].storeAction = .store
            guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
            e.setRenderPipelineState(pipeline)
            for (i, t) in inputs.enumerated() { e.setFragmentTexture(t, index: i) }
            body(e)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            e.endEncoding()
        }
        pass(small, half, [src]) { _ in }
        let coarse = bands.encode(commands, src: small, srcKey: runs, pixelScale: pixelScale * 0.5, denoise: denoise, colorDenoise: colorDenoise)
        var c = Color(sigma: sigmaC, wide: wide, scale: pixelScale)
        let low: MTLTexture
        if colorDenoise > 0 {
            pass(clean, color, [coarse]) { $0.setFragmentBytes(&c, length: MemoryLayout<Color>.stride, index: 0) }
            low = clean
        } else {
            low = coarse
        }
        let finest = WaveletDenoise.levels(pixelScale: pixelScale, sigmaL: sigmaL, sigmaC: sigmaC)[0]
        // A picture made much smaller has the noise of all it was made from in its finest band, more than the photo's own band of
        // that width; and nothing scales it down after this, which thins the noise of an exported photo.
        let shrunk = min(1, max(0, (0.714 - pixelScale) / 0.357))
        var m = Merge(threshold: finest.lumaThreshold * (1 + 0.4 * shrunk), keep: finest.lumaKeep * (1 - 0.15 * shrunk), k: 0.02, offset: WaveletDenoise.offset(sigmaL, sigmaC))
        pass(fine, detail, [src, small]) { $0.setFragmentBytes(&m, length: MemoryLayout<Merge>.stride, index: 0) }
        pass(out, merge, [fine, low]) { $0.setFragmentBytes(&m, length: MemoryLayout<Merge>.stride, index: 0) }
        return out
    }
}
