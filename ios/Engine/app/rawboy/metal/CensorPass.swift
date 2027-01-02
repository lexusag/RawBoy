import Foundation
import Metal

/**
 * The censor pre-pass (shaders/censor.frag): a copy of an image texture with the censor layers' areas replaced by their
 * effect, rendered before the develop shader reads it, like the wavelet denoise pre-pass. Port of web's CensorPass.ts. One
 * output per role (the preview, a tile, the base and bloom copies, an export tile), kept until its input, the layers or
 * their painted coverage change; while a stroke grows only the part of the image the stroke changed is drawn again.
 *
 * `prepare` uploads what the pass reads (once per frame, before any `encode`); one per renderer, not thread-safe.
 */
final class CensorPass {
    enum Role { case preview, tile, base, halo, glow, bokeh, export }

    /** Where an input texture sits in the full-resolution image: its texel (0, 0) corner and full-res px per texel. */
    struct Placement: Equatable {
        var x: Float = 0
        var y: Float = 0
        var scaleX: Float = 1
        var scaleY: Float = 1

        /** A whole-image copy of `width` x `height` texels. */
        static func whole(_ width: Int, _ height: Int, of image: PreviewImage) -> Placement {
            Placement(scaleX: Float(image.fullWidth) / Float(width), scaleY: Float(image.fullHeight) / Float(height))
        }
    }

    private struct Output {
        let texture: MTLTexture
        /** What it holds: the input texture (kept alive, so its identity stays unique) and its contents' stamp, the layers and the rasters drawn. */
        var input: MTLTexture?
        var stamp: [Double] = []
        var at = Placement()
        var view = false
        var values: CensorUniforms.Values?
        var rasters: [CensorRaster?] = []
        var versions: [Int] = []
        /** Counts its redraws, so that what is made from it knows when to be made again. */
        var generation = 0
    }

    private let ctx = MetalContext.shared
    private let pipeline: MTLRenderPipelineState
    private let mipSampler: MTLSamplerState
    private var source: MTLTexture
    private var uploadedSource: [UInt16]?
    private var mask: MTLTexture
    private var colour: MTLTexture
    private var slotW = 0
    private var slotH = 0
    private var slotRaster = [CensorRaster?](repeating: nil, count: Censor.maxLayers)
    private var slotVersion = [Int](repeating: 0, count: Censor.maxLayers)
    private var outputs: [Role: Output] = [:]
    private var generations = 0

    init() {
        let ctx = MetalContext.shared
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = ctx.library.makeFunction(name: "passVertex")
        d.fragmentFunction = ctx.library.makeFunction(name: "censorFragment")
        d.colorAttachments[0].pixelFormat = .rgba16Float
        pipeline = try! ctx.device.makeRenderPipelineState(descriptor: d)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        mipSampler = ctx.device.makeSamplerState(descriptor: s)!
        source = ctx.makeTexture(.rgba16Float, 1, 1)!
        mask = ctx.makeTexture(.rgba8Unorm, 1, 1)!
        colour = ctx.makeTexture(.rgba8Unorm, 1, 1)!
    }

    /** Drops everything kept, once a photo has nothing to censor. */
    private func clear() {
        if outputs.isEmpty && uploadedSource == nil { return }
        outputs = [:]
        source = ctx.makeTexture(.rgba16Float, 1, 1)!
        uploadedSource = nil
        slotRaster = slotRaster.map { _ in nil }
    }

    /** Uploads the source copy and the layers' painted coverage; `inFlight`: the last committed frame that read them. */
    func prepare(_ c: CensorUniforms?, inFlight: MTLCommandBuffer?) {
        guard let c else {
            clear()
            return
        }
        upload(c.source)
        upload(c.rasters, inFlight)
    }

    /**
     * `input` with the layers applied, encoded on `commands`, or `input` itself when nothing is censored. `identity` and
     * `stamp` tell the input's contents apart (`identity`: the texture it was made from, `input` itself by default).
     */
    func encode(_ commands: MTLCommandBuffer, _ c: CensorUniforms?, _ role: Role, input: MTLTexture, identity: MTLTexture? = nil,
                stamp: [Double] = [], at: Placement, mipmapped: Bool = false) -> MTLTexture {
        guard let c else { return input }
        let identity = identity ?? input
        let w = input.width, h = input.height
        let view = c.view && (role == .preview || role == .tile)
        var out: Output
        if let kept = outputs[role], kept.texture.width == w, kept.texture.height == h {
            out = kept
        } else {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mipmapped)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            guard let t = ctx.device.makeTexture(descriptor: d) else { return input }
            out = Output(texture: t)
        }
        var scissor: MTLScissorRect?
        if out.input === identity, out.stamp == stamp, out.at == at, out.view == view, out.values == c.values {
            let same = out.rasters.count == c.rasters.count && zip(out.rasters, c.rasters).allSatisfy { $0 === $1 }
            if same && out.versions == slotVersions(c) { return out.texture }
            if same {
                guard let r = changedTexels(c, out, w, h) else { return out.texture }
                scissor = r
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = out.texture
        pass.colorAttachments[0].loadAction = scissor == nil ? .dontCare : .load
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return input }
        if let scissor { e.setScissorRect(scissor) }
        let u = uniforms(c, at, view)
        e.setRenderPipelineState(pipeline)
        e.setFragmentBlock(u, index: DevelopLayout.censorBufferIndex)
        let textures: [String: MTLTexture] = ["uInput": input, "uCensorSource": source, "uCensorMask": mask, "uCensorColour": colour]
        for (name, index) in DevelopLayout.censorTextures {
            e.setFragmentTexture(textures[name], index: index)
            e.setFragmentSamplerState(name == "uCensorSource" ? mipSampler : ctx.sampler, index: index)
        }
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        if mipmapped, out.texture.mipmapLevelCount > 1, let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: out.texture)
            blit.endEncoding()
        }
        generations += 1
        out.input = identity
        out.stamp = stamp
        out.at = at
        out.view = view
        out.values = c.values
        out.rasters = c.rasters
        out.versions = slotVersions(c)
        out.generation = generations
        outputs[role] = out
        return out.texture
    }

    /** `encode` on a command buffer of its own, committed at once: what is committed later on the queue sees the result. */
    func run(_ c: CensorUniforms, _ role: Role, input: MTLTexture, at: Placement) -> MTLTexture {
        guard let commands = ctx.queue.makeCommandBuffer() else { return input }
        let out = encode(commands, c, role, input: input, at: at)
        commands.commit()
        return out
    }

    /** Changes whenever `role`'s output was drawn again. */
    func generation(_ role: Role) -> Int { outputs[role]?.generation ?? 0 }

    /** The versions of the rasters as uploaded (a stroke may have grown since). */
    private func slotVersions(_ c: CensorUniforms) -> [Int] { c.rasters.indices.map { c.rasters[$0] == nil ? -1 : slotVersion[$0] } }

    private func uniforms(_ c: CensorUniforms, _ at: Placement, _ view: Bool) -> UniformBlock {
        let v = c.values
        var u = UniformBlock(size: DevelopLayout.censorBlockSize, layout: DevelopLayout.censorUniforms)
        var slots = [Float](repeating: 0, count: Censor.maxLayers * 4)
        for (i, r) in c.rasters.enumerated() {
            guard let r, r === slotRaster[i] else { continue }
            slots.replaceSubrange(i * 4..<i * 4 + 4, with: [Float(i % 2) * 0.5, Float(i / 2) * 0.5, 0.5, 0.5])
        }
        u.vec2("uCensorTexel", 1 / Float(max(1, 2 * slotW)), 1 / Float(max(1, 2 * slotH)))
        u.vec4("uInputRect", at.x, at.y, at.scaleX, at.scaleY)
        u.vec2("uImageSize", Float(c.source.fullWidth), Float(c.source.fullHeight))
        u.vec2("uSourceSize", Float(c.source.width), Float(c.source.height))
        u.int("uCensorCount", v.count)
        u.array("uCensorSlot", slots, components: 4)
        u.array("uCensorKind", v.kind, components: 4)
        u.array("uCensorParam", v.param, components: 4)
        u.array("uCensorShape", v.shape, components: 4)
        u.array("uCensorTurn", v.turn, components: 4)
        u.array("uCensorExtra", v.extra, components: 4)
        u.array("uCensorInk", v.ink, components: 4)
        u.vec4("uCensorEdge", v.edge[0], v.edge[1], v.edge[2], v.edge[3])
        u.mat3("uInvWhiteBalance", v.invWhiteBalance)
        u.float("uExposure", v.exposure)
        u.float("uContrast", v.contrast)
        u.float("uAgxMatrices", v.agxMatrices ? 1 : 0)
        u.float("uCensorView", view ? 1 : 0)
        u.float("uHidePx", v.hidePx)
        DevelopProgram.bindFilmLeaks(&u, v.hideLeaks)
        DevelopProgram.bindFlares(&u, v.hideFlares)
        return u
    }

    /** The input texels the rasters changed since `out` was drawn, or nil for none. */
    private func changedTexels(_ c: CensorUniforms, _ out: Output, _ width: Int, _ height: Int) -> MTLScissorRect? {
        var (x0, y0, x1, y1) = (Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)
        for (i, r) in c.rasters.enumerated() {
            guard let r, let p = r.pendingRect(out.versions[i]) else { continue }
            // Raster px -> full-res px -> input texels.
            let fx = Float(c.source.fullWidth) / Float(r.width), fy = Float(c.source.fullHeight) / Float(r.height)
            x0 = min(x0, (Float(p.x) * fx - out.at.x) / out.at.scaleX)
            y0 = min(y0, (Float(p.y) * fy - out.at.y) / out.at.scaleY)
            x1 = max(x1, (Float(p.right) * fx - out.at.x) / out.at.scaleX)
            y1 = max(y1, (Float(p.bottom) * fy - out.at.y) / out.at.scaleY)
        }
        guard x0 < x1, y0 < y1 else { return nil }
        // Paint dabs reach up to ~2 cells from where their direction is read: widen by the largest effect size, and a
        // margin for the smoothing taps.
        let reach = 2.5 * ((0..<c.values.count).map { c.values.param[$0 * 4] }.max() ?? 0)
        let mx = reach / out.at.scaleX + 3, my = reach / out.at.scaleY + 3
        let ax = Int((x0 - mx).rounded(.down).clamped(0, Float(width))), ay = Int((y0 - my).rounded(.down).clamped(0, Float(height)))
        let bx = Int((x1 + mx).rounded(.up).clamped(0, Float(width))), by = Int((y1 + my).rounded(.up).clamped(0, Float(height)))
        return bx > ax && by > ay ? MTLScissorRect(x: ax, y: ay, width: bx - ax, height: by - ay) : nil
    }

    private func upload(_ img: PreviewImage) {
        if let u = uploadedSource, u.withUnsafeBufferPointer({ $0.baseAddress }) == img.pixels.withUnsafeBufferPointer({ $0.baseAddress }),
           source.width == img.width, source.height == img.height { return }
        guard let t = DevelopTextures.mippedTexture(img), let commands = ctx.queue.makeCommandBuffer() else { return }
        if t.mipmapLevelCount > 1, let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: t)
            blit.endEncoding()
        }
        commands.commit()
        source = t
        uploadedSource = img.pixels
        // Outputs made from the old copy are stale.
        for k in outputs.keys { outputs[k]!.values = nil }
    }

    /** The layers' rasters into the two 2x2 atlases (only what changed). */
    private func upload(_ rasters: [CensorRaster?], _ inFlight: MTLCommandBuffer?) {
        guard let any = rasters.lazy.compactMap({ $0 }).first, 2 * max(any.width, any.height) <= 16384 else { return }
        if any.width != slotW || any.height != slotH {
            guard let m = ctx.makeTexture(.rgba8Unorm, 2 * any.width, 2 * any.height),
                  let c = ctx.makeTexture(.rgba8Unorm, 2 * any.width, 2 * any.height) else { return }
            (mask, colour, slotW, slotH) = (m, c, any.width, any.height)
            slotRaster = slotRaster.map { _ in nil }
        }
        for (i, r) in rasters.enumerated() {
            guard let r, r.width == slotW, r.height == slotH else { continue }
            slotVersion[i] = r.upload(slotVersion[i], fresh: slotRaster[i] !== r) { m, c, rect in
                // The atlas is refilled in place: a frame that still reads it finishes first (as the mask brush's).
                inFlight?.waitUntilCompleted()
                let to = MTLRegionMake2D((i % 2) * slotW + rect.x, (i / 2) * slotH + rect.y, rect.width, rect.height)
                let from = (rect.y * r.width + rect.x) * 4
                mask.replace(region: to, mipmapLevel: 0, withBytes: m.advanced(by: from), bytesPerRow: r.width * 4)
                colour.replace(region: to, mipmapLevel: 0, withBytes: c.advanced(by: from), bytesPerRow: r.width * 4)
            }
            slotRaster[i] = r
        }
    }
}
