import CoreVideo
import Foundation
import Metal

/**
 * Develops the frames of a RAW series straight into the video encoder's buffers. An exported photo goes through Exporter: a full
 * decode on the CPU, tiles, read back, scaled. Here a frame goes to the GPU as the sensor's samples, is worked on at the video's
 * size, and never comes back. `prepare` may run on several threads at once; `render` on one at a time.
 */
public final class FrameDeveloper: @unchecked Sendable {
    /** What a video may measure: the short and the long side at most, whichever way the frame is held. */
    public struct Limit: Sendable, Equatable {
        public let short: Int
        public let long: Int

        public init(short: Int, long: Int) {
            self.short = short
            self.long = long
        }

        /** The size of a [width] x [height] picture within this; both sides even, as encoders want them. Never larger. */
        func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
            let scale = min(1, min(Double(short) / Double(max(1, min(width, height))), Double(long) / Double(max(1, max(width, height)))))
            func even(_ v: Int) -> Int { max(2, Int((Double(v) * scale / 2).rounded(.down)) * 2) }
            return (even(width), even(height))
        }
    }

    /** What a frame is developed with, from its file's own defaults. */
    public struct Develop {
        public var params: DevelopParams
        public var lut: LutData?
        public var film: FilmData?

        public init(params: DevelopParams, lut: LutData?, film: FilmData?) {
            self.params = params
            self.lut = lut
            self.film = film
        }
    }

    /** A frame on the GPU. */
    public final class Frame: @unchecked Sendable {
        let texture: MTLTexture
        /** The photo's full size. */
        let width: Int
        let height: Int
        public let params: ShaderParams
        public let size: (width: Int, height: Int)

        private let pool: MetalPool

        init(texture: MTLTexture, width: Int, height: Int, params: ShaderParams, size: (width: Int, height: Int), pool: MetalPool) {
            self.pool = pool
            self.texture = texture
            self.width = width
            self.height = height
            self.params = params
            self.size = size
        }

        deinit { pool.recycle(texture) }
    }

    private let ctx = MetalContext.shared
    private let mosaic: MosaicDevelop
    private let textures = DevelopTextures()
    private lazy var denoiser = VideoDenoise()
    private let halation: HalationPrepass
    /** The develop shader without what the series doesn't use; nil inside: it couldn't be made. */
    private var shaders: [LiveShader: MTLRenderPipelineState?] = [:]
    private lazy var localTone = LocalTonePass()
    private var cache: CVMetalTextureCache?
    /** GPU time of the last frame's develop, seconds. */
    public private(set) var gpuSeconds = 0.0

    public init() throws {
        mosaic = try MosaicDevelop()
        halation = try HalationPrepass()
        CVMetalTextureCacheCreate(nil, nil, ctx.device, nil, &cache)
    }

    /** Reads the photo at [url], opened as [context] says, and puts it on the GPU with what [develop] makes of its defaults. */
    public func prepare(_ url: URL, _ context: RenderContext, limit: Limit, develop: (DevelopParams) throws -> Develop) throws -> Frame {
        let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        if let photo = data.flatMap(PictureFrame.init) {
            return try developed(photo.width, photo.height, photo.defaults, photo.lens, context, limit, develop) {
                try mosaic.picture(photo, width: $0, height: $1)
            }
        }
        // A baseline taken off again is the full decode's.
        if context.addedBaselineEv == 0, let data,
           let frame = MosaicFrame(data, exactBlack: context.exactBlack, blackPedestal: context.blackPedestal, buffers: mosaic.pool) {
            defer { frame.image.close() }
            return try developed(frame.image.width, frame.image.height, PhotoSession.asShotDefaults(frame.image), frame.image.lens, context, limit, develop) {
                try mosaic.picture(frame, width: $0, height: $1, grey: (context.shadowGreyLow, context.shadowGreyHigh))
            }
        }
        let image = try context.open(url)
        defer { image.close() }
        return try developed(image.width, image.height, PhotoSession.asShotDefaults(image), image.lens, context, limit, develop) { try mosaic.picture(image, width: $0, height: $1) }
    }

    /** [width], [height]: the photo's, upright. */
    private func developed(_ width: Int, _ height: Int, _ defaults: DevelopParams, _ info: LensInfo, _ context: RenderContext, _ limit: Limit,
                           _ develop: (DevelopParams) throws -> Develop, _ picture: (Int, Int) throws -> MosaicDevelop.Result) throws -> Frame {
        let d = try develop(defaults)
        let lens = LensTransform(info: info, params: d.params)
        let size = limit.size(lens.outputWidth, lens.outputHeight)
        // The whole photo at the scale the crop is shown at.
        let scale = min(1, Double(max(size.width, size.height)) / Double(max(1, max(lens.outputWidth, lens.outputHeight))))
        let made = try picture(max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
        let params = ShaderParams.from(d.params, asShot: defaults, lut: d.lut, lens: lens, base: made.base, bloomSources: made.bloom,
                                       skinMask: nil, grainSizeScale: context.grainSizeScale, grainStrength: context.grainStrength, film: d.film)
        params.localTone = LocalToneMap.build(base: made.base, strength: context.localTone)
        return Frame(texture: made.texture, width: width, height: height, params: params, size: size, pool: mosaic.pool)
    }

    /** The shader for frames of this sort, made once. */
    private func pipeline(_ p: ShaderParams, denoised: Bool) -> MTLRenderPipelineState {
        // Not asked for and not done: only the whole shader denoises.
        guard denoised || !WaveletDenoise.active(p.denoise, p.colorDenoise), let shader = LiveShader(p, series: true) else { return ctx.previewPipeline }
        if let made = shaders[shader] { return made ?? ctx.previewPipeline }
        let made = try? shader.makePipeline(MetalContext.previewPixelFormat)
        shaders[shader] = .some(made)
        return made ?? ctx.previewPipeline
    }

    /** Develops [frame] over all of [buffer] (32BGRA, Metal compatible), in sRGB. Waits for the GPU. */
    public func render(_ frame: Frame, into buffer: CVPixelBuffer) throws {
        let params = frame.params, w = frame.width, h = frame.height
        var cv: CVMetalTexture?
        if let cache {
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, MetalContext.previewPixelFormat,
                                                      CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cv)
        }
        guard let cv, let target = CVMetalTextureGetTexture(cv), let commands = ctx.queue.makeCommandBuffer() else {
            throw MetalError(message: "cannot draw into the video's buffer")
        }
        textures.bind(params)
        textures.encodeHalo(commands, params)
        var image = frame.texture
        let denoised = WaveletDenoise.active(params.denoise, params.colorDenoise)
        if denoised {
            image = denoiser.encode(commands, src: image, pixelScale: Float(image.width) / Float(w), denoise: params.denoise,
                                    colorDenoise: params.colorDenoise, wide: params.colorDenoiseWide)
        }
        if let map = params.localTone {
            image = localTone.encode(commands, src: image, map: map, origin: (0, 0), imageWidth: image.width, imageHeight: image.height)
        }
        let halo = halation.encode(commands, boosted: textures.bloomHalo, imageWidth: w, imageHeight: h, params: params)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw MetalError(message: "cannot encode the develop pass") }
        let whole = PixelRect(x: 0, y: 0, width: w, height: h)
        let out = PixelRect(x: 0, y: 0, width: params.lens.outputWidth, height: params.lens.outputHeight)
        var geometry = SampleGeometry(textureWidth: image.width, textureHeight: image.height, input: whole, output: out, imageWidth: w, imageHeight: h)
        // A grain cell at least one pixel of the video, as an export at a smaller size has it.
        geometry.minGrainPx = max(1, Float(max(out.width, out.height)) / Float(max(target.width, target.height)))
        DevelopProgram.draw(encoder, pipeline: pipeline(params, denoised: denoised), params: params, geometry: geometry, image: image,
                            inputs: textures, flipY: true, overrides: halo.map { ["uBloomHalo": $0] } ?? [:]) {
            $0.float("uHaloPre", halo == nil ? 0 : 1)
            if denoised {
                // All of it is done.
                $0.float("uDenoise", 0)
                $0.float("uColorDenoise", 0)
                $0.float("uColorDenoiseWide", 0)
            }
            if params.wide > 0 { $0.float("uWide", 2) }
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        gpuSeconds = commands.gpuEndTime - commands.gpuStartTime
        if let error = commands.error { throw MetalError(message: "develop failed: \(error.localizedDescription)") }
    }
}
