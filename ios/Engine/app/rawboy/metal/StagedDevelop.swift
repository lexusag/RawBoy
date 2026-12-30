import Foundation
import Metal

/**
 * The preview's develop in two passes, so that dragging a light or colour slider doesn't work out the rest again
 * (opt-in: `DevelopRenderer.staged`). The detail pass renders lens geometry, colour denoise, retouch, sharpening and
 * clarity at the view's size; the light pass (bloom, film, exposure and everything after) reads it back pixel by pixel.
 * Both are the one develop shader cut at main_body.glsl's //@detail lines (ios/shaders/gen.sh), so the picture is the
 * single pass's within half-float rounding.
 *
 * The kept detail is found stale by everything the detail pass is given: its whole uniform block and every texture
 * it samples, except the uniforms listed in [lightUniforms]. A new uniform nobody adds there costs speed, never
 * a wrong picture. While the detail itself changes from frame to frame (a pan, a pinch, a clarity drag) the single pass
 * draws: two passes would only be slower.
 *
 * One per renderer; not thread-safe.
 */
final class StagedDevelop {
    /** Uniforms read only after the detail pass. */
    static let lightUniforms: Set<String> = [
        "uWhiteBalance", "uExposure", "uContrast", "uLumaContrast", "uSaturation", "uSatLab", "uGamutSoft", "uToneMapper",
        "uDisplaySource", "uClipLevel", "uMonoFx", "uShadows", "uHighlights", "uBlacks", "uWhites",
        "uGrain", "uGrainSize", "uGrainRoughness", "uGrainColor", "uGrainFrame", "uGrainHeld",
        "uBloom", "uBloomHaloTexel", "uBloomTailTexel", "uBloomPre",
        "uAnamorphic", "uAnamorphicTint", "uAnamorphicLen", "uAnamorphicBar", "uFlareInfo",
        "uLutSize", "uLutAmount", "uColorEdit", "uCurveOn", "uCurve", "uToneParts", "uLayerToneParts", "uFinishParts", "uClipWarn", "uMaskView",
        "uFilmAmount", "uFilmLutSize", "uPrintLutSize", "uFilmDMin", "uFilmDMax", "uFilmUmPerPx", "uFilmGrain",
        "uWide", "uPrintWide", "uHaloPre", "uFormGrainRms", "uFormHalation", "uFormHaloUm", "uFormScatter", "uFormScatterUm",
        "uFilmHalo",
        "uLeakCount", "uLeakGeom", "uLeakShape", "uLeakColor", "uLeakOuter", "uLeakForm", "uLeakLook", "uLeakRadii",
        "uFlCount", "uFlBox", "uFlForm", "uFlTint", "uFlTint2", "uFlLook", "uFlGrade",
        "uLfCount", "uLfAt", "uLfForm", "uLfTint", "uLfLook",
        "uFxCount", "uFxGeom", "uFxShape", "uFxColor", "uFxRange",
    ]
    /**
     * Clarity or local contrast is on. They fade by how bright a place comes out, so the exposure decides on their gain in the light
     * pass; the detail pass hands their strength and the place's own brightness over in a second texture.
     */
    private static func hasMids(_ p: ShaderParams) -> Bool {
        p.localContrast != 0 || p.highpassContrast != 0 || stride(from: 1, to: p.layers.color.count, by: 4).contains { p.layers.color[$0] != 0 }
    }

    /** What the detail was, or would be, made from. Holds the textures, so an identity can't be reused meanwhile. */
    private struct Key {
        let bytes: [UInt8]
        let place: [Float]
        let stamp: [AnyHashable]
        let textures: [String: MTLTexture]
        /** The painted masks it read, and their versions: they grow in place. */
        let painted: [BrushRaster]
        let versions: [Int?]

        func same(_ o: Key) -> Bool {
            bytes == o.bytes && place == o.place && stamp == o.stamp && textures.count == o.textures.count
                && textures.allSatisfy { o.textures[$0.key] === $0.value }
                && versions == o.versions && painted.elementsEqual(o.painted, by: ===)
        }
    }

    private static let pipelines: (detail: MTLRenderPipelineState, detailMids: MTLRenderPipelineState, light: MTLRenderPipelineState)? = {
        let ctx = MetalContext.shared
        guard let detail = try? MetalContext.pipeline(ctx.device, ctx.library, fragment: "developDetailFragment", format: .rgba16Float),
              let mids = try? MetalContext.pipeline(ctx.device, ctx.library, fragment: "developDetailFragment", format: .rgba16Float, second: .rgba16Float),
              let light = try? MetalContext.pipeline(ctx.device, ctx.library, fragment: "developLightFragment",
                                                     format: MetalContext.previewPixelFormat) else { return nil }
        return (detail, mids, light)
    }()

    private var texture: MTLTexture?
    /** With [texture], when it was made with clarity or local contrast. */
    private var mids: MTLTexture?
    /** What [texture] holds, and what the last frame needed. */
    private var held: Key?
    private var last: Key?
    /** How many times the detail pass ran (tests, signposts). */
    private(set) var detailRuns = 0

    /** Compiles the two passes ahead of the first frame that needs them. Call off the main thread. */
    static func warm() {
        _ = pipelines
        FilmHalo.warm()
    }

    /** Lets go of the kept detail (the photo closed). */
    func drop() {
        texture = nil
        mids = nil
        held = nil
        last = nil
    }

    private static func makeTexture(_ width: Int, _ height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        return MetalContext.shared.device.makeTexture(descriptor: d)
    }

    /**
     * Makes the detail texture ready for a draw of [p] into a [width] x [height] view and returns it, or nil: draw the
     * single pass. Encodes on [commands] before the view's own pass. [stamp] identifies [image]'s contents, which the
     * pre-passes rewrite in place; [configure] is the draw's own (as `DevelopProgram.draw`'s).
     */
    func detail(_ commands: MTLCommandBuffer, params p: ShaderParams, geometry g: SampleGeometry, image: MTLTexture,
                stamp: [AnyHashable], inputs: DevelopTextures, scaleX: Float, scaleY: Float, width: Int, height: Int,
                configure: (inout UniformBlock) -> Void) -> MTLTexture? {
        // The censored copies are rewritten in place: nothing here would notice.
        guard p.censor == nil, let pipelines = Self.pipelines else {
            drop()
            return nil
        }
        let layers = p.layers.forDetail, painted = layers.brush.compactMap { $0 }
        var block = DevelopProgram.fragmentUniforms(p, g, size: DevelopLayout.detailBlockSize, layout: DevelopLayout.detailUniforms, layers: layers)
        configure(&block)
        let table = DevelopProgram.textureTable(image, inputs)
        let key = Key(bytes: block.bytes(without: Self.lightUniforms), place: [scaleX, scaleY, Float(width), Float(height)],
                      stamp: stamp, textures: table.filter { DevelopLayout.detailTextures[$0.key] != nil && $0.key != "uBrushMask" },
                      painted: painted, versions: painted.map(inputs.uploadedVersion))
        defer { last = key }
        if let held, held.same(key), let texture { return texture }
        // Not twice the same yet: it may be changing with every frame.
        guard let last, last.same(key) else { return nil }
        if texture?.width != width || texture?.height != height {
            texture = nil
            mids = nil
            texture = Self.makeTexture(width, height)
        }
        held = nil
        let hasMids = Self.hasMids(p)
        if !hasMids { mids = nil } else if mids == nil { mids = Self.makeTexture(width, height) }
        guard let texture, !hasMids || mids != nil else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        if let mids {
            pass.colorAttachments[1].texture = mids
            pass.colorAttachments[1].loadAction = .dontCare
            pass.colorAttachments[1].storeAction = .store
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        DevelopProgram.encode(encoder, pipeline: mids == nil ? pipelines.detail : pipelines.detailMids, block: block, bufferIndex: DevelopLayout.detailBufferIndex,
                              indices: DevelopLayout.detailTextures, textures: table, scaleX: scaleX, scaleY: scaleY, flipY: true)
        encoder.endEncoding()
        held = key
        detailRuns += 1
        return texture
    }

    /** Draws the light pass over [detail] into the view's pass, at the place [detail] was made for. */
    func drawLight(_ encoder: MTLRenderCommandEncoder, detail: MTLTexture, params p: ShaderParams, geometry g: SampleGeometry,
                   image: MTLTexture, inputs: DevelopTextures, scaleX: Float, scaleY: Float,
                   overrides: [String: MTLTexture] = [:], configure: (inout UniformBlock) -> Void) {
        guard let pipelines = Self.pipelines else { return }
        var block = DevelopProgram.fragmentUniforms(p, g, size: DevelopLayout.lightBlockSize, layout: DevelopLayout.lightUniforms)
        configure(&block)
        block.float("uDetailMids", mids == nil ? 0 : 1)
        var table = DevelopProgram.textureTable(image, inputs).merging(overrides) { $1 }
        table["uDetail"] = detail
        // Unread without them, but the shader wants a texture there.
        table["uDetailMid"] = mids ?? detail
        DevelopProgram.encode(encoder, pipeline: pipelines.light, block: block, bufferIndex: DevelopLayout.lightBufferIndex,
                              indices: DevelopLayout.lightTextures, textures: table, scaleX: scaleX, scaleY: scaleY, flipY: true)
    }
}
