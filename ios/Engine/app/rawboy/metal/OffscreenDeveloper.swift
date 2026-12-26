import Foundation
import Metal

/**
 * Runs the develop shader on full-resolution tiles off screen. Not thread-safe: use one per thread or queue.
 *
 * Output is read back as RGBA 16-bit values (0..65535) from an RGBA16Uint target, row 0 = top. Android reads a GL
 * framebuffer (row 0 = bottom) with flipY off; Metal's row 0 is the top, so the quad is drawn with flipY on.
 */
final class OffscreenDeveloper {
    /** Source image size (display orientation); setImageSize changes it when the developer is reused. */
    private var imageWidth: Int
    private var imageHeight: Int
    private let ctx = MetalContext.shared
    private let textures = DevelopTextures()
    private var inputTexture: MTLTexture?
    private var outputTexture: MTLTexture?
    private lazy var denoiser = WaveletDenoise(half: keepsPreview)
    private lazy var localTonePass = LocalTonePass()
    private lazy var scanner = ScanUpscaler()
    private var uploads = 0
    /** renderPreview only: the preview whose upload and denoise are kept for the next render of it ([keepsPreview]). */
    private var uploadedPreview: [UInt16]?

    /**
     * For one photo developed again and again (RawBoy Camera's editor): renderPreview uploads and denoises a preview once, and
     * the denoise's working textures (~125 MB at 2048 px, in half floats) are let go after each render. Set before the first one.
     */
    var keepsPreview = false

    /** Bytes per sample of render/renderPreview output: always 2 on Metal (Android may need 4). */
    let bytesPerSample = 2

    /** Smallest grain cell for render (see SampleGeometry.minGrainPx). */
    var minGrainPx: Float = 1

    /** A photo in Display P3 (ShaderParams.wide) comes out narrowed to sRGB. */
    var srgbOutput = false

    init(imageWidth: Int, imageHeight: Int) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
    }

    func setImageSize(_ width: Int, _ height: Int) {
        imageWidth = width
        imageHeight = height
    }

    /**
     * Develops the full-resolution region [out] and reads it back.
     *
     * [input] holds RGB half floats for [inRect], which must contain every source
     * pixel [out] needs (lens geometry + denoise neighbourhood), so tiles match
     * seamlessly. [output] receives out.width*out.height*4 values in 0..65535.
     *
     * [scale] > 1 (film scan export): [out] is in output pixels, [scale] times the photo's; the input is first upscaled by
     * [scale] (ScanUpscaler) and [inRect] must have even edges, so the upscaled grid is whole pixels that line up with the
     * output's (an integer number of output pixels from the photo's origin).
     */
    func render(_ params: ShaderParams, input: UnsafePointer<UInt16>, inRect: PixelRect, out: PixelRect,
                output: UnsafeMutablePointer<UInt16>, scale: Float = 1) throws {
        textures.bind(params)
        let image: MTLTexture
        var preDenoised = false
        if params.aiDenoise > 0 && AiDenoiser.isAvailable {
            // Wavelet (Luma/Colour) denoise first, the network on its output, then the develop minus that pre-pass (the
            // tile's margin includes WaveletDenoise.margin + AiDenoiser.margin). Strength 0 = the render without AI.
            let raw = Array(UnsafeBufferPointer(start: input, count: inRect.width * inRect.height * 3))
            let base = WaveletDenoise.denoiseHalfRgb(raw, width: inRect.width, height: inRect.height, pixelScale: 1,
                                                     denoise: params.denoise, colorDenoise: params.colorDenoise)
            preDenoised = WaveletDenoise.active(params.denoise, params.colorDenoise)
            let ai = try AiDenoiser.denoise(base, width: inRect.width, height: inRect.height)
            let blended = AiDenoiser.blendHalfRgb(base, ai, strength: params.aiDenoise * 100)
            image = blended.withUnsafeBufferPointer {
                DevelopTextures.halfRgbTexture(inRect.width, inRect.height, $0.baseAddress!, reuse: inputTexture)
            }
        } else {
            image = DevelopTextures.halfRgbTexture(inRect.width, inRect.height, input, reuse: inputTexture)
        }
        inputTexture = image
        uploadedPreview = nil
        uploads += 1
        var geometry = SampleGeometry(textureWidth: inRect.width, textureHeight: inRect.height, input: inRect,
                                      output: out, imageWidth: imageWidth, imageHeight: imageHeight)
        geometry.minGrainPx = minGrainPx
        var scan: (w: Int, h: Int)?
        if scale > 1 {
            let w = Int((Float(inRect.width) * scale).rounded()), h = Int((Float(inRect.height) * scale).rounded())
            scan = (w, h)
            geometry.renderScale = scale
        }
        try draw(params, geometry, image, 1, out.width, out.height, output, scan: scan, preDenoised: preDenoised,
                 localToneOrigin: (inRect.x, inRect.y))
    }

    /**
     * Develops the whole photo from its downscaled [preview] into a [width] x [height]
     * image (thumbnails), the way the on-screen fit view does: spatial effects are
     * scaled by the preview's footprint. [output] receives width*height*4 values in 0..65535.
     */
    func renderPreview(_ params: ShaderParams, preview: PreviewImage, width: Int, height: Int,
                       output: UnsafeMutablePointer<UInt16>) throws {
        textures.bind(params)
        let kept = uploadedPreview.map { a in
            a.withUnsafeBufferPointer { $0.baseAddress } == preview.pixels.withUnsafeBufferPointer { $0.baseAddress }
        } ?? false
        let image: MTLTexture
        if keepsPreview, kept, let t = inputTexture, t.width == preview.width, t.height == preview.height {
            image = t
        } else {
            image = preview.pixels.withUnsafeBufferPointer {
                DevelopTextures.halfRgbTexture(preview.width, preview.height, $0.baseAddress!, reuse: inputTexture)
            }
            uploads += 1
        }
        inputTexture = image
        uploadedPreview = keepsPreview ? preview.pixels : nil
        let input = PixelRect(x: 0, y: 0, width: preview.fullWidth, height: preview.fullHeight)
        let out = PixelRect(x: 0, y: 0, width: params.lens.outputWidth, height: params.lens.outputHeight)
        let geometry = SampleGeometry(textureWidth: preview.width, textureHeight: preview.height, input: input,
                                      output: out, imageWidth: preview.fullWidth, imageHeight: preview.fullHeight)
        try draw(params, geometry, image, Float(preview.width) / Float(preview.fullWidth), width, height, output,
                 localToneOrigin: (0, 0), localToneSize: (preview.width, preview.height))
    }

    /**
     * Draws into a [width] x [height] target and reads it back; [pixelScale]: [image]'s texels per full-resolution
     * pixel, for the denoise pre-pass.
     */
    private func draw(_ params: ShaderParams, _ geometry: SampleGeometry, _ image: MTLTexture, _ pixelScale: Float,
                      _ width: Int, _ height: Int, _ output: UnsafeMutablePointer<UInt16>,
                      scan: (w: Int, h: Int)? = nil, preDenoised: Bool = false,
                      localToneOrigin: (x: Int, y: Int)? = nil,
                      localToneSize: (width: Int, height: Int)? = nil) throws {
        var geometry = geometry
        let target: MTLTexture
        if let t = outputTexture, t.width == width, t.height == height {
            target = t
        } else {
            guard let t = ctx.makeTexture(.rgba16Uint, width, height, usage: .renderTarget) else {
                throw MetalError(message: "cannot allocate a \(width)x\(height) render target")
            }
            target = t
            outputTexture = t
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let commands = ctx.queue.makeCommandBuffer() else {
            throw MetalError(message: "cannot encode the develop pass")
        }
        textures.encodeHalo(commands, params)
        let denoised = WaveletDenoise.active(params.denoise, params.colorDenoise)
        // [preDenoised]: the pixels went through the pre-pass already (AI denoise); the shader is only told.
        var input = denoised && !preDenoised
            ? denoiser.encode(commands, src: image, srcKey: uploads, pixelScale: pixelScale, denoise: params.denoise,
                              colorDenoise: params.colorDenoise)
            : image
        if keepsPreview { denoiser.releaseScratch() }
        // The censor layers, so nothing after this reads a censored area's original pixels.
        if params.censor != nil, let censor = textures.censor {
            let r = geometry.input
            input = censor.encode(commands, params.censor, .export, input: input, stamp: [Double(uploads)],
                                  at: .init(x: Float(r.x), y: Float(r.y), scaleX: Float(r.width) / Float(input.width),
                                            scaleY: Float(r.height) / Float(input.height)))
        }
        // Local tone: the gain map (whole image) times this tile's pixels, after the denoise has seen the raw's own noise.
        if let map = params.localTone, let origin = localToneOrigin {
            input = localTonePass.encode(commands, src: input, map: map, origin: origin,
                                         imageWidth: localToneSize?.width ?? imageWidth,
                                         imageHeight: localToneSize?.height ?? imageHeight)
        }
        if let scan {
            input = scanner.encode(commands, src: input, srcW: geometry.textureWidth, srcH: geometry.textureHeight, w: scan.w, h: scan.h,
                                   denoise: params.denoise)
            geometry.textureWidth = scan.w
            geometry.textureHeight = scan.h
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalError(message: "cannot encode the develop pass")
        }
        DevelopProgram.draw(encoder, pipeline: ctx.exportPipeline, params: params, geometry: geometry, image: input,
                            inputs: textures, flipY: true) {
            $0.float("uDenoisePre", denoised ? 1 : 0)
            if self.srgbOutput && params.wide > 0 { $0.float("uWide", 2) }
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw MetalError(message: "develop failed: \(error.localizedDescription)") }
        target.getBytes(output, bytesPerRow: width * 8, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
}
