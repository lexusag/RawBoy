import Foundation
import Metal

/** Linear Rec.2020 half-float RGB pixels, row 0 = top of the image. */
public struct PreviewImage: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt16]
    /** Size of the full-resolution image this preview was made from. */
    public let fullWidth: Int
    public let fullHeight: Int

    public init(width: Int, height: Int, pixels: [UInt16], fullWidth: Int, fullHeight: Int) {
        self.width = width
        self.height = height
        self.pixels = pixels
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
    }
}

/**
 * Where the bound texture ([input], in full-resolution pixels) and the rendered
 * quad ([output]) sit in the full-resolution image. They differ when lens
 * correction moves pixels, and in tiled export. Spatial effects (denoise radius,
 * grain) are sized in full-resolution pixels.
 */
struct SampleGeometry {
    var textureWidth: Int
    var textureHeight: Int
    let input: PixelRect
    let output: PixelRect
    /** Full-resolution image size, which sets the grain size. */
    let imageWidth: Int
    let imageHeight: Int
    /** Smallest grain cell in full-resolution pixels: more than 1 when the export is saved smaller. */
    var minGrainPx: Float = 1
    /** [output] with fractional edges, [x, y, width, height] (a pinch zoom's view, ZoomMath.viewRectF); nil = [output]. */
    var outputF: [Float]? = nil
    /**
     * Output pixels per full-resolution pixel: 1.5 in a film scan export ([output] is then in output pixels, the texture is
     * `renderScale` x the input's), else 1.
     */
    var renderScale: Float = 1

    /** Grain cell in full-resolution pixels: ~1/3200 of the long edge (fine-grain film). */
    var grainSize: Float { max(minGrainPx, Float(max(imageWidth, imageHeight)) / 3200) }
}

extension SampleGeometry: Equatable {}

public struct MetalError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}

/**
 * The device, the develop shader's pipelines (generated from <repo>/shaders by ios/shaders/gen.sh) and the one
 * sampler every texture uses (linear, clamp to edge, as Android's textures). Shared by every renderer.
 */
final class MetalContext: @unchecked Sendable {
    static let shared: MetalContext = {
        do {
            return try MetalContext()
        } catch {
            fatalError("Metal unavailable: \(error)")
        }
    }()

    /** Vertex buffer index of the quad: clear of the vertex uniform block. */
    static let quadBufferIndex = 30
    /** Preview drawables: the shader writes display-encoded values itself, so no sRGB conversion. */
    static let previewPixelFormat = MTLPixelFormat.bgra8Unorm

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    let previewPipeline: MTLRenderPipelineState
    /** Full-precision develop target (.rgba16Float) for single-pass 10-bit video grading before YUV10 encoding. */
    let develop16Pipeline: MTLRenderPipelineState
    let exportPipeline: MTLRenderPipelineState
    let sampler: MTLSamplerState
    let quad: MTLBuffer

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw MetalError(message: "no Metal device")
        }
        self.device = device
        self.queue = queue
        library = try device.makeDefaultLibrary(bundle: Bundle(for: MetalContext.self))
        previewPipeline = try Self.pipeline(device, library, fragment: "developFragment", format: Self.previewPixelFormat)
        develop16Pipeline = try Self.pipeline(device, library, fragment: "developFragment", format: .rgba16Float)
        exportPipeline = try Self.pipeline(device, library, fragment: "developExportFragment", format: .rgba16Uint)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        s.rAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { throw MetalError(message: "no sampler") }
        self.sampler = sampler
        let vertices: [Float] = [-1, -1, 1, -1, -1, 1, 1, 1]
        guard let quad = device.makeBuffer(bytes: vertices, length: vertices.count * 4, options: .storageModeShared)
        else { throw MetalError(message: "no quad buffer") }
        self.quad = quad
    }

    /** [constants]: the develop shader's switches (LiveShader); without any it is the whole shader. */
    static func pipeline(_ device: MTLDevice, _ library: MTLLibrary, fragment: String, format: MTLPixelFormat, second: MTLPixelFormat = .invalid,
                         constants: MTLFunctionConstantValues = MTLFunctionConstantValues()) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "developVertex")
        d.fragmentFunction = try library.makeFunction(name: fragment, constantValues: constants)
        d.colorAttachments[0].pixelFormat = format
        d.colorAttachments[1].pixelFormat = second
        let v = MTLVertexDescriptor()
        v.attributes[0].format = .float2
        v.attributes[0].offset = 0
        v.attributes[0].bufferIndex = quadBufferIndex
        v.layouts[quadBufferIndex].stride = 8
        d.vertexDescriptor = v
        return try device.makeRenderPipelineState(descriptor: d)
    }

    func makeTexture(_ format: MTLPixelFormat, _ width: Int, _ height: Int,
                     usage: MTLTextureUsage = .shaderRead) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: max(1, width),
                                                         height: max(1, height), mipmapped: false)
        d.usage = usage
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }
}

/** A std140 uniform block written by name, using the offsets SPIRV-Cross reported (DevelopLayout). */
struct UniformBlock {
    private(set) var bytes: [UInt8]
    private let layout: [String: DevelopLayout.Uniform]

    init(size: Int, layout: [String: DevelopLayout.Uniform]) {
        bytes = [UInt8](repeating: 0, count: size)
        self.layout = layout
    }

    private mutating func write<T>(_ value: T, at offset: Int) {
        withUnsafeBytes(of: value) { src in
            bytes.withUnsafeMutableBytes { dst in
                dst.baseAddress!.advanced(by: offset).copyMemory(from: src.baseAddress!, byteCount: src.count)
            }
        }
    }

    private func slot(_ name: String) -> DevelopLayout.Uniform? { layout[name] }

    /** The block's bytes with the uniforms in [names] zeroed: two draws that differ only in those compare equal. */
    func bytes(without names: Set<String>) -> [UInt8] {
        let starts = layout.sorted { $0.value.offset < $1.value.offset }
        var out = bytes
        for (i, u) in starts.enumerated() where names.contains(u.key) {
            let end = i + 1 < starts.count ? starts[i + 1].value.offset : out.count
            for k in u.value.offset..<max(end, u.value.offset) { out[k] = 0 }
        }
        return out
    }

    mutating func float(_ name: String, _ v: Float) { if let u = slot(name) { write(v, at: u.offset) } }
    mutating func int(_ name: String, _ v: Int) { if let u = slot(name) { write(Int32(v), at: u.offset) } }

    mutating func vec2(_ name: String, _ x: Float, _ y: Float) {
        guard let u = slot(name) else { return }
        write(x, at: u.offset)
        write(y, at: u.offset + 4)
    }

    /** Two 32-bit integers (an ivec2). */
    mutating func ivec2(_ name: String, _ x: Int, _ y: Int) {
        guard let u = slot(name) else { return }
        write(Int32(x), at: u.offset)
        write(Int32(y), at: u.offset + 4)
    }

    mutating func vec3(_ name: String, _ x: Float, _ y: Float, _ z: Float) {
        guard let u = slot(name) else { return }
        for (k, v) in [x, y, z].enumerated() { write(v, at: u.offset + k * 4) }
    }

    mutating func vec3(_ name: String, _ v: [Float], _ k: Float = 1) { vec3(name, v[0] * k, v[1] * k, v[2] * k) }

    mutating func vec4(_ name: String, _ x: Float, _ y: Float, _ z: Float, _ w: Float) {
        guard let u = slot(name) else { return }
        for (k, v) in [x, y, z, w].enumerated() { write(v, at: u.offset + k * 4) }
    }

    /** Arrays of [count] vec4 (flat), or of floats (each in its own 16-byte slot, as std140 lays them out). */
    mutating func array(_ name: String, _ values: [Float], components: Int) {
        guard let u = slot(name) else { return }
        let count = values.count / components
        for i in 0..<count {
            for c in 0..<components { write(values[i * components + c], at: u.offset + i * u.arrayStride + c * 4) }
        }
    }

    /** One or more column-major mat3 (9 floats each), columns [matrixStride] apart. */
    mutating func mat3(_ name: String, _ m: [Float]) {
        guard let u = slot(name) else { return }
        let stride = max(u.arrayStride, 3 * u.matrixStride)
        for i in 0..<(m.count / 9) {
            for col in 0..<3 {
                for row in 0..<3 { write(m[i * 9 + col * 3 + row], at: u.offset + i * stride + col * u.matrixStride + row * 4) }
            }
        }
    }
}

/**
 * A built fragment uniform block kept from one draw to the next (opt-in, `DevelopProgram.draw(cache:)`): the viewfinder
 * draws the same params and geometry every frame, and rebuilding ~150 named uniforms each time ran on the main thread.
 * `ShaderParams` is an immutable class, so its identity stands for its whole contents (weak: a freed object never
 * matches a new one at the same address); the geometry is compared by value, and `key` carries whatever else the
 * caller's `configure` closure reads. Params with painted masks (rasters that can change under the same object)
 * are never cached. Not thread-safe: one cache per draw site and thread.
 */
final class FragmentUniformCache {
    private weak var params: ShaderParams?
    private var geometry: SampleGeometry?
    private var key: [Int] = []
    private var block: UniformBlock?

    func block(_ p: ShaderParams, _ g: SampleGeometry, key: [Int], build: () -> UniformBlock) -> UniformBlock {
        if p.layers.brush.contains(where: { $0 != nil }) { return build() }
        if let block, params === p, geometry == g, self.key == key { return block }
        let built = build()
        params = p
        geometry = g
        self.key = key
        block = built
        return built
    }
}

extension MTLRenderCommandEncoder {
    /**
     * [block] for the fragment shader. Metal takes 4 KB at most as bytes; a larger block goes in a buffer of its own for each draw,
     * so that a frame in flight keeps the values it was drawn with.
     */
    func setFragmentBlock(_ block: UniformBlock, index: Int) {
        block.bytes.withUnsafeBytes { b in
            if b.count <= 4096 {
                setFragmentBytes(b.baseAddress!, length: b.count, index: index)
            } else {
                setFragmentBuffer(device.makeBuffer(bytes: b.baseAddress!, length: b.count, options: .storageModeShared), offset: 0, index: index)
            }
        }
    }
}

/** The develop shader's uniforms for one draw: Android's DevelopProgram.bind, into two uniform blocks. */
struct DevelopProgram {
    private static let fullUvRect: [Float] = [0, 0, 1, 1]

    /**
     * Encodes uniforms and the input [image] texture, plus every whole-image texture in [inputs], and draws the quad.
     * [flipY]: true puts output row 0 at the top of the render target (Metal's row 0); see OffscreenDeveloper.
     * [cache] (the viewfinder): the block `configure` finished is kept while [p], [g] and [cacheKey] stay the same, so
     * `configure` may read only those; whatever changes per draw goes in [perFrame], which runs after it every time.
     * Without a cache the block is built and configured on every call, as before.
     */
    static func draw(_ encoder: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState, params p: ShaderParams,
                     geometry g: SampleGeometry, image: MTLTexture, inputs: DevelopTextures, scaleX: Float = 1,
                     scaleY: Float = 1, flipY: Bool, uvRect: [Float] = fullUvRect,
                     overrides: [String: MTLTexture] = [:], cache: FragmentUniformCache? = nil,
                     cacheKey: [Int] = [], configure: ((inout UniformBlock) -> Void)? = nil,
                     perFrame: ((inout UniformBlock) -> Void)? = nil) {
        let build = { () -> UniformBlock in
            var built = fragmentUniforms(p, g)
            configure?(&built)
            return built
        }
        var f = cache?.block(p, g, key: cacheKey, build: build) ?? build()
        perFrame?(&f)
        encode(encoder, pipeline: pipeline, block: f, bufferIndex: DevelopLayout.fragmentBufferIndex,
               indices: DevelopLayout.textures, textures: textureTable(image, inputs).merging(overrides) { $1 },
               scaleX: scaleX, scaleY: scaleY, flipY: flipY, uvRect: uvRect)
    }

    /** Every texture the develop shader (and its staged passes) can sample, by uniform name. */
    static func textureTable(_ image: MTLTexture, _ inputs: DevelopTextures) -> [String: MTLTexture] {
        [
            "uImage": image, "uLut": inputs.lut, "uShading": inputs.shading, "uBase": inputs.base,
            "uBloomHalo": inputs.bloomHalo, "uBloomTail": inputs.bloomTail, "uSkinMask": inputs.skinMask,
            "uBrushMask": inputs.brush, "uFilmLut": inputs.filmLut, "uPrintLut": inputs.printLut,
            "uFlare": inputs.flare, "uFx": inputs.fx,
            "uBokeh": inputs.bokeh, "uDepthMap": inputs.depth, "uToneTable": inputs.tone,
            "uFinishTable": inputs.finish, "uHaloMap": inputs.haloMap, "uColorTable": inputs.colors,
        ]
    }

    /** Draws the quad with a finished uniform [block]; [bufferIndex] and [indices]: that program's slots (DevelopLayout). */
    static func encode(_ encoder: MTLRenderCommandEncoder, pipeline: MTLRenderPipelineState, block f: UniformBlock,
                       bufferIndex: Int, indices: [String: Int], textures: [String: MTLTexture], scaleX: Float,
                       scaleY: Float, flipY: Bool, uvRect: [Float] = fullUvRect) {
        let ctx = MetalContext.shared
        var v = UniformBlock(size: DevelopLayout.vertexBlockSize, layout: DevelopLayout.vertexUniforms)
        v.vec2("uScale", scaleX, scaleY)
        v.float("uFlipY", flipY ? 1 : 0)
        v.vec4("uUvRect", uvRect[0], uvRect[1], uvRect[2], uvRect[3])

        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(ctx.quad, offset: 0, index: MetalContext.quadBufferIndex)
        v.bytes.withUnsafeBytes {
            encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: DevelopLayout.vertexBufferIndex)
        }
        encoder.setFragmentBlock(f, index: bufferIndex)
        for (name, index) in indices {
            encoder.setFragmentTexture(textures[name], index: index)
            // Metal has 16 samplers; a texture after them is only fetched from (uToneTable).
            if index < 16 { encoder.setFragmentSamplerState(ctx.sampler, index: index) }
        }
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /** [layers]: in place of the params' own (LayerUniforms.forDetail). */
    static func fragmentUniforms(_ p: ShaderParams, _ g: SampleGeometry, size: Int = DevelopLayout.fragmentBlockSize,
                                 layout: [String: DevelopLayout.Uniform] = DevelopLayout.fragmentUniforms,
                                 layers: LayerUniforms? = nil) -> UniformBlock {
        var u = UniformBlock(size: size, layout: layout)
        u.mat3("uWhiteBalance", p.whiteBalance)
        u.float("uExposure", p.exposure)
        u.float("uContrast", p.contrast)
        u.float("uLumaContrast", p.lumaContrast)
        u.float("uSaturation", p.saturation)
        u.float("uGamutSoft", p.gamutSoft)
        u.int("uToneMapper", p.toneMapper)
        u.float("uDisplaySource", p.displaySource)
        u.float("uClipLevel", p.clipLevel)
        u.float("uMonoFx", p.monoFx)
        u.float("uWide", p.wide)
        u.float("uSatLab", p.labSaturation)
        u.float("uShadows", p.shadows)
        u.float("uHighlights", p.highlights)
        u.float("uBlacks", p.blacks)
        u.float("uWhites", p.whites)
        u.float("uDenoise", p.denoise)
        u.float("uDenoiseWide", p.denoiseWide)
        u.float("uColorDenoise", p.colorDenoise)
        u.float("uColorDenoiseWide", p.colorDenoiseWide)
        u.float("uGrain", p.grain)
        u.float("uGrainSize", g.grainSize * p.grainSizeScale)
        u.float("uGrainRoughness", p.grainRoughness)
        u.float("uGrainColor", p.grainColor)
        u.float("uSharpen", p.sharpening)
        u.float("uLocalContrast", p.localContrast)
        u.float("uClarity", p.base != nil ? p.highpassContrast : 0)
        let skin = p.skinMask
        u.float("uRetouch", skin?.hasSkin == true ? p.skinRetouch : 0)
        u.float("uSkinSigma", skin?.sigmaPx ?? 3)
        u.float("uSkinFix", p.retouchMap != nil ? p.skinFix : 0)
        let bloomReady = p.bloomHalo != nil && p.bloomTail != nil
        u.float("uBloom", bloomReady ? p.bloom : 0)
        u.float("uAnamorphic", p.flareSource != nil ? p.anamorphic : 0)
        let tint = p.anamorphicTint
        u.vec4("uAnamorphicTint", tint[0], tint[1], tint[2], tint[3])
        let len = p.anamorphicLength, bar = p.anamorphicBar
        u.vec4("uAnamorphicLen", len[0], len[1], len[2], len[3])
        u.vec4("uAnamorphicBar", bar[0], bar[1], bar[2], bar[3])
        let flareRows = p.flareSource.map { FlareSource.rows($0) } ?? 1
        u.vec4("uFlareInfo", Float(p.flareSource?.width ?? 1), Float(flareRows), Float(FlareSource.coarseRows(flareRows)), 0)
        u.vec2("uBloomHaloTexel", 1 / Float(p.bloomHalo?.width ?? 1), 1 / Float(p.bloomHalo?.height ?? 1))
        u.vec2("uBloomTailTexel", 1 / Float(p.bloomTail?.width ?? 1), 1 / Float(p.bloomTail?.height ?? 1))
        u.vec2("uBaseTexel", 1 / Float(p.base?.width ?? 1), 1 / Float(p.base?.height ?? 1))
        u.vec2("uImageSize", Float(g.imageWidth), Float(g.imageHeight))
        u.float("uLutSize", Float(p.lut?.size ?? 2))
        u.float("uLutAmount", p.lut != nil ? p.lutAmount : 0)
        u.float("uCurveOn", p.curve != nil ? 1 : 0)
        if let curve = p.curve { u.array("uCurve", curve, components: 3) }
        if let t = p.tone?.parts { u.vec4("uToneParts", t[0], t[1], t[2], t[3]) }
        if let f = p.colors?.flags { u.vec4("uColorEdit", f.x, f.y, f.z, f.w) }
        if p.haloSource != nil { u.vec4("uFilmHalo", p.filmHalo[0], p.filmHalo[1], p.filmHalo[2], p.filmHalo[3]) }
        if let t = p.finish?.parts { u.vec4("uFinishParts", t[0], t[1], t[2], t[3]) }
        u.vec2("uTexel", 1 / Float(g.textureWidth), 1 / Float(g.textureHeight))
        u.float("uPixelScale", Float(g.textureWidth) / Float(g.input.width))
        u.vec2("uInOrigin", Float(g.input.x), Float(g.input.y))
        u.vec2("uInSpan", Float(g.input.width), Float(g.input.height))
        let k = g.renderScale
        let out = g.outputF ?? [Float(g.output.x) / k, Float(g.output.y) / k, Float(g.output.width) / k, Float(g.output.height) / k]
        u.float("uRenderScale", k)
        u.vec2("uOutOrigin", out[0], out[1])
        u.vec2("uOutSpan", out[2], out[3])
        bindLens(&u, p.lens)
        let bokeh = BokehTexture.uniforms(p)
        u.float("uBokehScale", bokeh.scale)
        u.vec2("uBokehTexel", bokeh.texelX, bokeh.texelY)
        u.vec4("uDepthBlur", p.depthBlurPx, p.depthFocus, p.depthFalloff, p.depthEdge)
        bindLayers(&u, layers ?? p.layers, p.layers.atlas)
        bindLeaks(&u, p.leaks)
        bindFilmLeaks(&u, p.filmLeaks)
        bindFlares(&u, p.flares)
        bindFx(&u, p.fx)
        bindFilm(&u, p, g)
        return u
    }

    /**
     * Film look (shaders/film_form.glsl); a program's layout has only its own uniforms (the others are skipped by
     * name). Everything 0 = off without one.
     */
    private static func bindFilm(_ u: inout UniformBlock, _ p: ShaderParams, _ g: SampleGeometry) {
        guard let f = p.film else {
            u.float("uFilmAmount", 0)
            return
        }
        let s = f.stock
        let amount = p.filmAmount
        u.float("uFilmAmount", amount)
        u.float("uFilmLutSize", Float(f.film.size))
        let print = p.printLut ?? f.print
        u.float("uPrintLutSize", Float(print.size))
        u.float("uPrintWide", print === f.print ? 0 : 1)
        u.vec3("uFilmDMin", s.densityMin)
        u.vec3("uFilmDMax", s.densityMax)
        u.float("uFilmUmPerPx", FilmStock.frameWidthUm / Float(max(g.imageWidth, g.imageHeight)))
        // Halation and scatter happen before the film, so Strength fades them with the film render.
        let optics = p.halation * amount
        // A film scan export (finer pixels) matches the grain's strength at print size, not per pixel (see ScanScale).
        u.float("uFilmGrain", p.filmGrain * (g.renderScale > 1 ? ScanScale.grain : 1))
        let form = s.formation
        u.vec3("uFormGrainRms", form.grainRms)
        u.vec3("uFormHalation", p.channelOrder.before(form.halation), optics)
        u.float("uFormHaloUm", form.haloRadiusUm)
        u.vec3("uFormScatter", p.channelOrder.before(form.scatter), min(optics, 1))
        u.float("uFormScatterUm", form.scatterUm)
    }

    /** Light leaks (shaders/light_leak.glsl): count 0 = off. */
    private static func bindLeaks(_ u: inout UniformBlock, _ l: LeakUniforms) {
        u.int("uLeakCount", l.count)
        u.array("uLeakGeom", l.geom, components: 4)
        u.array("uLeakShape", l.shape, components: 4)
        u.array("uLeakColor", l.color, components: 4)
        u.array("uLeakOuter", l.outer, components: 4)
        u.array("uLeakForm", l.form, components: 4)
        u.array("uLeakLook", l.look, components: 4)
        u.array("uLeakRadii", l.radii, components: 4)
    }

    /** Generated film leaks (shaders/film_leak.glsl): count 0 = off. */
    static func bindFilmLeaks(_ u: inout UniformBlock, _ fl: FilmLeakUniforms) {
        u.int("uFlCount", fl.count)
        u.array("uFlBox", fl.box, components: 4)
        u.array("uFlForm", fl.form, components: 4)
        u.array("uFlTint", fl.tint, components: 4)
        u.array("uFlTint2", fl.tint2, components: 4)
        u.array("uFlLook", fl.look, components: 4)
        u.array("uFlGrade", fl.grade, components: 4)
    }

    /** Lens flares (shaders/lens_flare.glsl): count 0 = off. */
    static func bindFlares(_ u: inout UniformBlock, _ f: FlareUniforms) {
        u.int("uLfCount", f.count)
        u.array("uLfAt", f.at, components: 4)
        u.array("uLfForm", f.form, components: 4)
        u.array("uLfTint", f.tint, components: 4)
        u.array("uLfLook", f.look, components: 4)
    }

    /** Light effects (shaders/light_fx.glsl): count 0 = off; the segment data is the `uFx` texture (DevelopTextures.fx). */
    private static func bindFx(_ u: inout UniformBlock, _ f: FxUniforms) {
        u.int("uFxCount", f.count)
        u.array("uFxGeom", f.geom, components: 4)
        u.array("uFxShape", f.shape, components: 4)
        u.array("uFxColor", f.color, components: 4)
        u.array("uFxRange", f.range, components: 4)
    }

    private static func bindLayers(_ u: inout UniformBlock, _ l: LayerUniforms, _ atlas: LayerUniforms.Atlas) {
        let n = Masks.maxLayers
        u.int("uLayerCount", l.count)
        u.array("uMaskGeom", l.geom, components: 4)
        u.array("uMaskShape", l.shape, components: 4)
        u.array("uMaskForm", l.form, components: 4)
        u.array("uLayerBlur", l.blur, components: 1)
        u.array("uLayerRetouch", l.retouch, components: 1)
        u.array("uLayerTone", l.tone, components: 4)
        u.array("uLayerColor", l.color, components: 4)
        u.mat3("uLayerWb", l.whiteBalance)
        u.int("uMaskView", l.view)
        u.array("uLayerToneParts", l.tones.flatMap { $0?.parts ?? [0, 0, 0, 0] }, components: 4)
        // Painted masks: their slots in the brush atlas; zero size = no strokes.
        let w = 1 / Float(atlas.columns), h = 1 / Float(atlas.rows)
        var slots = [Float](repeating: 0, count: n * 4)
        for (i, r) in l.brush.enumerated() {
            guard let r, let k = atlas.slot(r) else { continue }
            slots.replaceSubrange(i * 4..<i * 4 + 4, with: [Float(k % atlas.columns) * w, Float(k / atlas.columns) * h, w, h])
        }
        u.array("uBrushSlot", slots, components: 4)
        if l.brush.contains(where: { $0 != nil }) { u.vec2("uBrushTexel", w / Float(atlas.width), h / Float(atlas.height)) }
    }

    /**
     * The viewfinder's whole-image copies: textures it renders from the current frame and binds to the base and
     * bloom slots itself, instead of ShaderParams.base / bloomHalo / bloomTail (copies made from a readback lag the
     * live image; bloom then trails behind moving lights). [halationReady]: the halo slot holds HalationPrepass's result.
     * [filmHaloReady]: the uHaloMap slot holds FilmHalo's live spread map.
     */
    static func liveCopies(_ u: inout UniformBlock, _ p: ShaderParams, baseWidth: Int, baseHeight: Int,
                           tailWidth: Int, tailHeight: Int, halationReady: Bool = false, filmHaloReady: Bool = false) {
        u.float("uClarity", p.highpassContrast)
        u.float("uBloom", p.bloom)
        // No anamorphic flare in the viewfinder (no flare source; Pro only): uAnamorphic stays as the develop set it.
        u.vec2("uBaseTexel", 1 / Float(baseWidth), 1 / Float(baseHeight))
        u.vec2("uBloomHaloTexel", 1 / Float(baseWidth), 1 / Float(baseHeight))
        u.vec2("uBloomTailTexel", 1 / Float(tailWidth), 1 / Float(tailHeight))
        u.float("uHaloPre", halationReady ? 1 : 0)
        if filmHaloReady { u.vec4("uFilmHalo", p.filmHalo[0], p.filmHalo[1], p.filmHalo[2], p.filmHalo[3]) }
    }

    private static func bindLens(_ u: inout UniformBlock, _ l: LensTransform) {
        let info = l.info
        u.mat3("uOutToImage", Mat3.toGlColumnMajor(l.outToImage))
        u.mat3("uToSensor", Mat3.toGlColumnMajor(l.toSensor))
        u.mat3("uFromSensor", Mat3.toGlColumnMajor(l.fromSensor))
        u.vec2("uImageCenter", Float(l.centerX), Float(l.centerY))
        u.float("uHalfDiagonal", Float(l.halfDiagonal))
        u.float("uZoom", Float(l.zoom))
        u.float("uManualK", Float(l.manualK))
        u.float("uAnamorphicK", Float(l.anamorphicK))
        u.float("uFisheyeT", Float(l.fisheyeT))
        u.float("uFisheyeFe", Float(l.fisheyeFe))
        u.vec2("uFisheyeCenter", Float(l.fisheyeOffsetX), Float(l.fisheyeOffsetY))
        u.float("uClipFrame", l.clipFrame && !l.fillOutside ? 1 : 0)
        u.float("uFillOutside", l.fillOutside ? 1 : 0)
        let warp = l.warp
        u.float("uWarpOn", warp != nil ? 1 : 0)
        u.float("uWarpPlanes", Float(l.warpPlanes))
        var k = [Float](repeating: 0, count: 18)
        for (i, v) in (warp?.coefficients ?? []).enumerated() where i < 18 { k[i] = Float(v) }
        u.array("uWarpK", k, components: 1)
        u.vec2("uWarpCenter", Float(l.warpCenterX), Float(l.warpCenterY))
        u.float("uWarpNorm", Float(l.warpNorm))
        u.vec2("uCaShift", Float(l.caScaleRed - 1), Float(l.caScaleBlue - 1))
        let vig = l.vignette
        u.float("uVigOn", vig != nil ? 1 : 0)
        u.array("uVigK", (0..<5).map { Float(vig?.k[safe: $0] ?? 0) }, components: 1)
        u.vec2("uVigCenter", Float(l.vignetteCenterX), Float(l.vignetteCenterY))
        u.float("uVigNorm", Float(l.vignetteNorm))
        let shading = info.shading
        u.float("uShadingUndo", l.undoShading ? 1 : 0)
        u.vec4("uShadingGrid", Float(shading?.originV ?? 0), Float(shading?.originH ?? 0),
               Float(shading?.spacingV ?? 1), Float(shading?.spacingH ?? 1))
        u.vec2("uShadingPoints", Float(shading?.pointsV ?? 1), Float(shading?.pointsH ?? 1))
        u.vec2("uSensorSize", Float(info.sensorWidth), Float(info.sensorHeight))
        u.float("uManualVig", Float(l.manualVignette))
        u.float("uManualVigMid", Float(l.manualVignetteMidpoint))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

/**
 * The develop shader's whole-image textures (Android's texture units 1-9), each re-uploaded only when its source
 * object changes. One set per renderer; not thread-safe.
 */
final class DevelopTextures {
    private let ctx = MetalContext.shared
    private(set) var lut: MTLTexture
    /** Film and print LUTs (Android's FilmTextures, units 8 and 9). */
    private(set) var filmLut: MTLTexture
    private(set) var printLut: MTLTexture
    private(set) var shading: MTLTexture
    /** The base and bloom halo copies as the develop reads them: censored while censor layers are on. */
    private(set) var base: MTLTexture
    private(set) var bloomHalo: MTLTexture
    private var plainBase: MTLTexture
    private var plainHalo: MTLTexture
    private(set) var bloomTail: MTLTexture
    private(set) var flare: MTLTexture
    private(set) var skinMask: MTLTexture
    private(set) var brush: MTLTexture
    /** The portrait depth guided-filter coefficients (RGBA16F: mean_a.rgb, mean_b): a 1x1 stand-in until a photo has one. */
    private(set) var depth: MTLTexture
    /** The light effects' segment data (RGBA32F, LightEffects.row texels wide, read with texelFetch). */
    private(set) var fx: MTLTexture
    /** The editor's levels and curves (ToneTable, RGBA32F, read with texelFetch). */
    private(set) var tone: MTLTexture
    private(set) var finish: MTLTexture
    /** The Color Editor's colours (ColorTable, RGBA32F, read with texelFetch). */
    private(set) var colors: MTLTexture
    /** The light that halates, spread (FilmHalo); the renderers make it with `encodeHalo`, after `bind`. */
    private(set) var haloMap: MTLTexture
    private var haloSource: MTLTexture
    private let filmHalo = FilmHalo()
    /** How many times the halation was spread (tests). */
    var filmHaloRuns: Int { filmHalo.runs }
    /** The masks' lens blur (BokehTexture): 1x1 transparent until the first blur, so the develop shader then shows none. */
    var bokeh: MTLTexture { bokehTexture.output }
    private let bokehTexture = BokehTexture()
    /**
     * The censor pre-pass: `bind` runs it over the base and bloom halo copies, so nothing read around a pixel is
     * uncensored; the renderers run it over their own input (`encode`, after `bind`). Made with the first censored photo.
     */
    private(set) var censor: CensorPass?
    /** The bloom tail and flare source, made on the CPU, without the light under the censor layers. */
    private lazy var scatter = CensorScatter()

    private var uploadedLut: LutData?
    private var uploadedFilm: LutData?
    private var uploadedPrint: LutData?
    private var uploadedShading: [Float]?
    private var uploadedBase: [UInt16]?
    private var uploadedHalo: [UInt16]?
    private var uploadedTail: [UInt16]?
    private var uploadedGlow: [UInt16]?
    private var uploadedFlare: [UInt16]?
    private var uploadedMask: [Float]?
    private var uploadedMap: [Float]?
    private var uploadedHalves: [Float16]?
    private var uploadedFx: FxData?
    private var uploadedTone: [ToneTable?] = []
    private var uploadedFinish: FinishTable?
    private var uploadedColors: ColorTable?
    private var uploadedDepth: DepthMap?
    private var uploadedDepthBase: [UInt16]?
    private var uploadedDepthEdge: Float = -1
    /** What the atlas holds, by slot. */
    private var brushRasters: [BrushRaster] = []
    private var brushVersions: [Int] = []

    /**
     * The last command buffer drawn with these textures (the preview sets it after each commit). The censor's masks wait
     * for it before they are refilled in place: replacing bytes a frame in flight still reads drew a mixed frame.
     */
    var inFlight: MTLCommandBuffer?

    init() {
        let empty = { (f: MTLPixelFormat) in MetalContext.shared.makeTexture(f, 1, 1)! }
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = 2
        d.height = 2
        d.depth = 2
        lut = ctx.device.makeTexture(descriptor: d)!
        filmLut = ctx.device.makeTexture(descriptor: d)!
        printLut = ctx.device.makeTexture(descriptor: d)!
        shading = empty(.r16Float)
        // A neutral 1x1 gain map so the sampler is always complete.
        var one = Float16(1)
        shading.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &one, bytesPerRow: 2)
        base = empty(.rgba16Float)
        bloomHalo = empty(.rgba16Float)
        plainBase = base
        plainHalo = bloomHalo
        bloomTail = empty(.rgba16Float)
        flare = empty(.rgba16Float)
        skinMask = empty(.r16Float)
        brush = empty(.rg8Unorm)
        depth = empty(.rgba16Float)
        fx = empty(.rgba32Float)
        tone = empty(.rgba32Float)
        finish = empty(.rgba32Float)
        colors = empty(.rgba32Float)
        haloMap = empty(.rgba16Float)
        haloSource = haloMap
    }

    /**
     * [liveCopies]: the caller draws with its own base, bloom halo and tail textures (`DevelopProgram.draw`'s overrides,
     * as the viewfinder's per-frame copies), so the params' readback copies aren't uploaded: the 512 px base arrives about
     * three times a second and nothing would sample the texture.
     */
    func bind(_ p: ShaderParams, liveCopies: Bool = false) {
        bindLut(p.lut)
        if let f = p.film {
            if f.film !== uploadedFilm, let t = Self.lutTexture(f.film) { filmLut = t; uploadedFilm = f.film }
            let print = p.printLut ?? f.print
            if print !== uploadedPrint, let t = Self.lutTexture(print) { printLut = t; uploadedPrint = print }
        }
        bindShading(p.lens.info.shading)
        if p.censor != nil && censor == nil { censor = CensorPass() }
        censor?.prepare(p.censor, inFlight: inFlight)
        if !liveCopies {
            if let b = p.base { plainBase = upload(b, into: plainBase, uploaded: &uploadedBase) }
            if let b = p.bloomHalo { plainHalo = upload(b, into: plainHalo, uploaded: &uploadedHalo) }
            base = plainBase
            bloomHalo = plainHalo
            // Clarity, the extend-canvas fill and bloom read these copies around a pixel: censor them too.
            if let c = p.censor, let censor {
                if let b = p.base { base = censor.run(c, .base, input: plainBase, at: .whole(b.width, b.height, of: b)) }
                if let b = p.bloomHalo, p.bloom > 0 || p.film != nil {
                    bloomHalo = censor.run(c, .halo, input: plainHalo, at: .whole(b.width, b.height, of: b))
                }
            }
            if var b = p.bloomTail {
                if let c = p.censor, p.bloom > 0 { b = scatter.tail(c, halo: p.bloomHalo, tail: b) }
                bloomTail = upload(b, into: bloomTail, uploaded: &uploadedTail)
            }
        }
        if var b = p.flareSource {
            if let c = p.censor, p.anamorphic > 0 { b = scatter.flare(c, b) }
            flare = upload(b, into: flare, uploaded: &uploadedFlare)
        }
        // With a Portrait retouch map in use it takes the skin mask's place (RGBA16F: the mask, then the gains).
        let fixing = p.retouchMap != nil && (p.skinFix != 0 || p.layers.retouch.contains { $0 > 0 })
        bindMask(p.skinMask, map: fixing ? p.retouchMap : nil)
        bindBrush(p.layers.atlas)
        bindFx(p.fx.data)
        bindTone([p.tone] + p.layers.tones)
        bindFinish(p.finish)
        bindColors(p.colors)
        bindDepth(p.depthMap, base: p.base, edge: p.depthEdge)
        bokehTexture.bind(p, brush: brush, depth: depth, base: base, censor: censor)  // after the brush atlas and depth map: its mask pass reads them
    }

    /** Makes `haloMap` ready for a draw of [p], if it halates. Encodes on [commands] ahead of the develop's own pass. */
    func encodeHalo(_ commands: MTLCommandBuffer, _ p: ShaderParams) {
        guard let source = p.haloSource, p.filmHalo[0] > 0 else { return }
        haloSource = upload(source, into: haloSource, uploaded: &uploadedGlow)
        var from = haloSource
        if let c = p.censor, let censor {
            from = censor.encode(commands, c, .glow, input: haloSource, at: .whole(source.width, source.height, of: source))
        }
        if let made = filmHalo.encode(commands, source: from, stamp: p.censor == nil ? 0 : censor?.generation(.glow) ?? 0,
                                      exposure: p.exposure, extreme: p.extremeHalation) {
            haloMap = made
        }
    }

    /** The colour guided-filter depth coefficients (RGBA16F: mean_a.rgb, mean_b) for `uDepthMap`; re-uploaded when inputs change. */
    private func bindDepth(_ map: DepthMap?, base: PreviewImage?, edge: Float) {
        guard let map, map.width > 0, map.height > 0, map.data.count >= map.width * map.height else { return }
        let sameBase: Bool = switch (uploadedDepthBase, base?.pixels) {
        case (nil, nil): true
        case let (u?, b?): u.withUnsafeBufferPointer({ $0.baseAddress }) == b.withUnsafeBufferPointer({ $0.baseAddress })
        default: false
        }
        guard map !== uploadedDepth || !sameBase || edge != uploadedDepthEdge else { return }
        // A new texture each time: replacing the bytes of one a frame in flight still reads could flicker.
        guard let tex = ctx.makeTexture(.rgba16Float, map.width, map.height) else { return }
        let coeffs = GuidedDepth.compute(map, base: base, edge: edge)
        coeffs.withUnsafeBufferPointer {
            tex.replace(region: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: map.width * 8)
        }
        depth = tex
        uploadedDepth = map
        uploadedDepthBase = base?.pixels
        uploadedDepthEdge = edge
    }

    /**
     * The photo's own table, then each layer's (ToneTable.rows). A new texture for each change: the one before may still be read by a
     * frame in flight.
     */
    private func bindTone(_ all: [ToneTable?]) {
        guard let last = all.lastIndex(where: { $0 != nil }) else { return }
        let tables = Array(all[...last])
        if tables.count == uploadedTone.count, zip(tables, uploadedTone).allSatisfy({ $0 === $1 }) { return }
        guard let tex = ctx.makeTexture(.rgba32Float, ToneTable.size, ToneTable.rows * tables.count) else { return }
        for (i, table) in tables.enumerated() {
            table?.data.withUnsafeBufferPointer {
                tex.replace(region: MTLRegionMake2D(0, ToneTable.rows * i, ToneTable.size, ToneTable.rows), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: ToneTable.size * 16)
            }
        }
        tone = tex
        uploadedTone = tables
    }

    /** The Color Editor's table: a new texture for each change, as the one before may still be read by a frame in flight. */
    private func bindColors(_ table: ColorTable?) {
        guard let table, table !== uploadedColors, let tex = ctx.makeTexture(.rgba32Float, ColorTable.width, ColorTable.rows) else { return }
        table.data.withUnsafeBufferPointer {
            tex.replace(region: MTLRegionMake2D(0, 0, ColorTable.width, ColorTable.rows), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: ColorTable.width * 16)
        }
        colors = tex
        uploadedColors = table
    }

    private func bindFinish(_ table: FinishTable?) {
        guard let table, table !== uploadedFinish, let tex = ctx.makeTexture(.rgba32Float, FinishTable.size, FinishTable.rows) else { return }
        table.data.withUnsafeBufferPointer {
            tex.replace(region: MTLRegionMake2D(0, 0, FinishTable.size, FinishTable.rows), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: FinishTable.size * 16)
        }
        finish = tex
        uploadedFinish = table
    }

    /** The light effects' segment data; re-uploaded only when the packer hands out new data (not while an effect is dragged). */
    private func bindFx(_ data: FxData?) {
        guard let data, data !== uploadedFx else { return }
        let tex = ctx.makeTexture(.rgba32Float, LightEffects.row, data.rows)!
        data.data.withUnsafeBufferPointer {
            tex.replace(region: MTLRegionMake2D(0, 0, LightEffects.row, data.rows), mipmapLevel: 0,
                        withBytes: $0.baseAddress!, bytesPerRow: LightEffects.row * 16)
        }
        fx = tex
        uploadedFx = data
    }

    /** RGB half floats -> an RGBA16F texture (Metal has no 3-channel formats). */
    static func halfRgbTexture(_ width: Int, _ height: Int, _ pixels: UnsafePointer<UInt16>,
                               reuse: MTLTexture? = nil) -> MTLTexture {
        let ctx = MetalContext.shared
        let tex = reuse.flatMap { $0.width == width && $0.height == height ? $0 : nil }
            ?? ctx.makeTexture(.rgba16Float, width, height)!
        var rgba = [UInt16](repeating: 0x3C00, count: width * height * 4)  // alpha 1.0
        rgba.withUnsafeMutableBufferPointer { dst in
            for i in 0..<(width * height) {
                dst[i * 4] = pixels[i * 3]
                dst[i * 4 + 1] = pixels[i * 3 + 1]
                dst[i * 4 + 2] = pixels[i * 3 + 2]
            }
        }
        tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: rgba,
                    bytesPerRow: width * 8)
        return tex
    }

    /** RGB half floats -> an RGBA16F texture (alpha 1) with room for its mip levels (the caller makes them), or nil. */
    static func mippedTexture(_ img: PreviewImage) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: img.width, height: img.height, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = MetalContext.shared.device.makeTexture(descriptor: d) else { return nil }
        return img.pixels.withUnsafeBufferPointer { halfRgbTexture(img.width, img.height, $0.baseAddress!, reuse: t) }
    }

    private func upload(_ image: PreviewImage, into tex: MTLTexture, uploaded: inout [UInt16]?) -> MTLTexture {
        if let u = uploaded, u.withUnsafeBufferPointer({ $0.baseAddress }) == image.pixels.withUnsafeBufferPointer({ $0.baseAddress }),
           tex.width == image.width, tex.height == image.height {
            return tex
        }
        uploaded = image.pixels
        // A new texture, not [tex] refilled: a frame still in flight samples the old one, and replacing its bytes
        // under it drew one frame mixing two photos (or before/after a heal). Uploads are rare (photo change, heal).
        return image.pixels.withUnsafeBufferPointer {
            Self.halfRgbTexture(image.width, image.height, $0.baseAddress!)
        }
    }

    private func bindLut(_ lut: LutData?) {
        guard let lut, lut !== uploadedLut, let tex = Self.lutTexture(lut) else { return }
        self.lut = tex
        uploadedLut = lut
    }

    /** A LUT as an RGBA16F 3D texture (Metal has no 3-channel formats). */
    private static func lutTexture(_ lut: LutData) -> MTLTexture? {
        let n = lut.size
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = n
        d.height = n
        d.depth = n
        d.storageMode = .shared
        guard let tex = MetalContext.shared.device.makeTexture(descriptor: d) else { return nil }
        var rgba = [Float16](repeating: 1, count: n * n * n * 4)
        for i in 0..<(n * n * n) {
            rgba[i * 4] = Float16(lut.data[i * 3])
            rgba[i * 4 + 1] = Float16(lut.data[i * 3 + 1])
            rgba[i * 4 + 2] = Float16(lut.data[i * 3 + 2])
        }
        tex.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: rgba,
                    bytesPerRow: n * 8, bytesPerImage: n * n * 8)
        return tex
    }

    private func bindShading(_ map: LensInfo.ShadingMap?) {
        guard let map, uploadedShading.map({ $0 != map.gains }) ?? true else { return }
        guard let tex = ctx.makeTexture(.r16Float, map.pointsH, map.pointsV) else { return }
        let halves = map.gains.map { Float16($0) }
        tex.replace(region: MTLRegionMake2D(0, 0, map.pointsH, map.pointsV), mipmapLevel: 0, withBytes: halves,
                    bytesPerRow: map.pointsH * 2)
        shading = tex
        uploadedShading = map.gains
    }

    private func bindMask(_ mask: SkinMask?, map: RetouchMap?) {
        if let halves = map?.halves, let map {
            if let u = uploadedHalves, u.withUnsafeBufferPointer({ $0.baseAddress }) == halves.withUnsafeBufferPointer({ $0.baseAddress }) { return }
            // A new texture each time: a frame in flight may still read the old one, and the staged preview tells maps apart by it.
            guard let tex = ctx.makeTexture(.rgba16Float, map.width, map.height) else { return }
            halves.withUnsafeBytes {
                tex.replace(region: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: map.width * 8)
            }
            skinMask = tex
            uploadedHalves = halves
            uploadedMap = nil
            uploadedMask = nil
            return
        }
        uploadedHalves = nil
        if let map {
            if let u = uploadedMap, u.withUnsafeBufferPointer({ $0.baseAddress }) == map.data.withUnsafeBufferPointer({ $0.baseAddress }),
               skinMask.pixelFormat == .rgba16Float {
                return
            }
            guard let tex = ctx.makeTexture(.rgba16Float, map.width, map.height) else { return }
            let halves = map.data.map { Float16($0) }
            tex.replace(region: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0, withBytes: halves,
                        bytesPerRow: map.width * 8)
            skinMask = tex
            uploadedMap = map.data
            uploadedMask = nil
            return
        }
        uploadedMap = nil
        guard let mask else { return }
        if skinMask.pixelFormat != .r16Float { uploadedMask = nil }
        if let u = uploadedMask, u.withUnsafeBufferPointer({ $0.baseAddress }) == mask.data.withUnsafeBufferPointer({ $0.baseAddress }) {
            return
        }
        guard let tex = ctx.makeTexture(.r16Float, mask.width, mask.height) else { return }
        let halves = mask.data.map { Float16($0) }
        tex.replace(region: MTLRegionMake2D(0, 0, mask.width, mask.height), mipmapLevel: 0, withBytes: halves,
                    bytesPerRow: mask.width * 2)
        skinMask = tex
        uploadedMask = mask.data
    }

    /**
     * The layers' painted masks (BrushRaster, RG8: paint, erase) in one atlas that is as large as they need (LayerUniforms.Atlas).
     * Uploads only what changed, and in the queue's own order: a frame in flight goes on reading the masks it was drawn with.
     */
    private func bindBrush(_ atlas: LayerUniforms.Atlas) {
        let w = atlas.width, h = atlas.height
        guard !atlas.rasters.isEmpty else {
            if !brushRasters.isEmpty {
                brush = ctx.makeTexture(.rg8Unorm, 1, 1)!
                brushRasters = []
                brushVersions = []
            }
            return
        }
        guard max(atlas.columns * w, atlas.rows * h) <= 16384 else { return }
        var new = false
        if brush.width != atlas.columns * w || brush.height != atlas.rows * h {
            guard let t = ctx.makeTexture(.rg8Unorm, atlas.columns * w, atlas.rows * h) else { return }
            brush = t
            new = true
        }
        let had = new ? [] : brushRasters, versions = brushVersions
        brushRasters = atlas.rasters
        brushVersions = [Int](repeating: 0, count: atlas.rasters.count)
        var commands: MTLCommandBuffer?
        var blit: MTLBlitCommandEncoder?
        for (i, r) in atlas.rasters.enumerated() where r.width == w && r.height == h {
            let same = had.indices.contains(i) && had[i] === r
            let x = i % atlas.columns * w, y = i / atlas.columns * h
            brushVersions[i] = r.upload(same ? versions[i] : 0, fresh: !same) { pixels, rect in
                let src = pixels.advanced(by: (rect.y * w + rect.x) * 2), row = rect.width * 2
                if !new, let buffer = ctx.device.makeBuffer(length: row * rect.height, options: .storageModeShared) {
                    for k in 0..<rect.height { memcpy(buffer.contents() + k * row, src + k * w * 2, row) }
                    if commands == nil { commands = ctx.queue.makeCommandBuffer() }
                    if blit == nil { blit = commands?.makeBlitCommandEncoder() }
                    if let blit {
                        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: row, sourceBytesPerImage: row * rect.height,
                                  sourceSize: MTLSize(width: rect.width, height: rect.height, depth: 1), to: brush, destinationSlice: 0,
                                  destinationLevel: 0, destinationOrigin: MTLOrigin(x: x + rect.x, y: y + rect.y, z: 0))
                        return
                    }
                }
                inFlight?.waitUntilCompleted()
                inFlight = nil
                brush.replace(region: MTLRegionMake2D(x + rect.x, y + rect.y, rect.width, rect.height), mipmapLevel: 0,
                              withBytes: src, bytesPerRow: w * 2)
            }
        }
        blit?.endEncoding()
        commands?.commit()
    }

    /** The version of a painted mask that is in the atlas. */
    func uploadedVersion(_ r: BrushRaster) -> Int? { brushRasters.firstIndex { $0 === r }.map { brushVersions[$0] } }
}
