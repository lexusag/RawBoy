import Foundation
import Metal
import MetalKit
import QuartzCore

/** Frame colours around the photo, cycled by tapping outside it. Levels are display-encoded (sRGB). */
public enum FrameColor: CaseIterable, Sendable {
    /** Perceptual middle grey (~18% reflectance). */
    case grey, white, black

    public var level: Float {
        switch self {
        case .grey: 0.46
        case .white: 1
        case .black: 0
        }
    }

    public func next() -> FrameColor {
        let all = FrameColor.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/**
 * Renders the developed image into an MTKView: either the whole downscaled
 * preview (aspect-fit) or, when zoomed, a window into a full-resolution tile (1:1 at 100%, any scale with a pinch).
 * Draws on demand (the view is paused; setNeedsDisplay after each change). Main thread only.
 */
public final class DevelopRenderer: NSObject, MTKViewDelegate {
    private let ctx = MetalContext.shared
    private let textures = DevelopTextures()
    private let solidPipeline: MTLRenderPipelineState
    private var previewTexture: MTLTexture?
    private var uploadedImage: [UInt16]?
    private var uploadedDetail: DetailTile?
    private lazy var denoiser = WaveletDenoise(half: halfNoise)
    private var scratchRelease: DispatchWorkItem?
    private static let scratchSeconds = 0.4
    /** A Noise that is being dragged is drawn from kept bands (WaveletDenoise.encodeLive), and properly once it rests. In a view only (and in the tests). */
    var quickNoise = false
    private var settles = false
    private weak var view: MTKView?
    /** The picture on screen has that quick denoise (tests). */
    var isQuick: Bool { denoiser.isLive }
    /** The denoise's working textures are there (tests). */
    var holdsScratch: Bool { denoiser.hasScratch }
    /** Bumped on each preview upload: the denoise pre-pass caches by it. */
    private var previewVersion = 0
    /** Bumped with each new zoom tile, as [previewVersion]. */
    private var tileVersion = 0
    private lazy var tone = LocalTonePass()
    private let stages = StagedDevelop()
    private let halation = try! HalationPrepass()
    private let imprint = ImprintPass()
    /**
     * The photo editor's way of drawing (RawBoy Camera; off by default): light and colour changes reuse the rest of the
     * develop (StagedDevelop), the film's halation is gathered once (HalationPrepass), at most [maxInFlight] frames are
     * on the GPU with the newest values drawn next, and the denoise's working textures are let go once its strength rests.
     */
    public var staged = false {
        didSet { halfNoise = staged }
    }
    /** The denoise works in half floats. */
    var halfNoise = false {
        didSet { if halfNoise != oldValue { denoiser = WaveletDenoise(half: halfNoise) } }
    }
    /**
     * Two, not one: with one, the next frame is only asked for once the last is done, and a frame that takes more than about
     * half the screen's interval already misses every other refresh. All a frame reads that is written later is written by
     * the GPU, in order on the one queue; the uploads make new textures or wait (DevelopTextures.inFlight).
     */
    private static let maxInFlight = 2
    /** Staged: frames on the GPU, and whether something changed since the last was encoded. */
    private var flying = 0
    private var again = false
    /** Runs of the detail pass so far (tests). */
    var detailRuns: Int { stages.detailRuns }
    /** Runs of the halation gather so far (tests). */
    var halationRuns: Int { halation.runs }
    /** Runs of the halation effect's spread so far (tests). */
    var filmHaloRuns: Int { textures.filmHaloRuns }

    public var image: PreviewImage?
    public var detail: DetailTile?
    public var params: ShaderParams?
    /** Frame around the photo in the fit and zoomed views: width in pixels and its grey level (display-encoded). */
    public var frameWidth = 0
    public var frameGrey: Float = FrameColor.grey.level
    /** Extra empty space around the frame in the fit view, pixels (room for the mask tool's handles). */
    public var margin = 0
    /** Paints clipped highlights red and crushed shadows blue (Pro's histogram, `clipWarning` in develop.glsl). */
    public var clipWarning = false
    /** From where on it marks them. */
    public var clipLevels = ClipLevels.file
    /** Centre of the zoomed view in full-resolution pixels, or nil for fit-to-view. */
    public var zoomCenter: (Float, Float)?
    /** View pixels per full-resolution pixel while zoomed: 1 = 100%, others from a pinch. */
    public var zoomScale: Float = 1

    public override init() {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = ctx.library.makeFunction(name: "solidVertex")
        d.fragmentFunction = ctx.library.makeFunction(name: "solidFragment")
        d.colorAttachments[0].pixelFormat = MetalContext.previewPixelFormat
        solidPipeline = try! ctx.device.makeRenderPipelineState(descriptor: d)
        super.init()
    }

    /**
     * Compiles the passes of the staged preview ahead of the first photo, or that photo's first frame waits for them: a second on
     * the first open after the app was installed or updated, later the system has them ready. Call off the main thread.
     */
    public static func warm() { StagedDevelop.warm() }

    /** Sets up [view] to be drawn by this renderer. */
    public func attach(_ view: MTKView) {
        view.device = ctx.device
        view.colorPixelFormat = MetalContext.previewPixelFormat
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.clearColor = MTLClearColor(red: 0.07, green: 0.07, blue: 0.07, alpha: 1)
        view.delegate = self
    }

    /**
     * The view draws only on request (paused, setNeedsDisplay), so a frame drawn before the view had its size, or at its old
     * size, stays until something asks again. A photo handed over at launch (RawBoy Viewer's E, Finder's Open With) loaded
     * and drew before the window laid the view out, and the photo area stayed blank until the view was made again (Auto and
     * back). Every change of the drawable's size asks for a redraw.
     */
    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { Self.askForFrame(view) }

    private static func askForFrame(_ view: MTKView) {
        #if os(macOS)
        view.needsDisplay = true
        #else
        view.setNeedsDisplay()
        #endif
    }

    /** How many frames have been drawn: the preview view checks it moved after it asked for one. */
    public private(set) var drawCount = 0

    #if DEBUG
    /** Phone measurements of the staged preview: each finished frame's GPU time (ms) and when it ended. Main thread. */
    public static var onFrame: ((Double, CFTimeInterval) -> Void)?
    /** How often the detail pass and the halation gather ran, frames skipped as two were on the GPU, and ms spent waiting for a drawable and encoding. */
    public static var work = (detail: 0, halation: 0, skipped: 0, wait: 0.0, encode: 0.0)
    #endif

    public func draw(in view: MTKView) {
        if staged && flying >= Self.maxInFlight {
            again = true
            #if DEBUG
            Self.work.skipped += 1
            #endif
            return
        }
        drawCount += 1
        self.view = view
        quickNoise = staged
        #if DEBUG
        let began = CACurrentMediaTime(), before = (detailRuns, halationRuns)
        #endif
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let commands = ctx.queue.makeCommandBuffer() else { return }
        #if DEBUG
        let got = CACurrentMediaTime()
        #endif
        if imprint.onReady == nil { imprint.onReady = { [weak view] in view.map(Self.askForFrame) } }
        encode(commands, pass, max(1, Int(view.drawableSize.width)), max(1, Int(view.drawableSize.height)))
        #if DEBUG
        Self.work.detail += detailRuns - before.0
        Self.work.halation += halationRuns - before.1
        Self.work.wait += (got - began) * 1000
        Self.work.encode += (CACurrentMediaTime() - got) * 1000
        #endif
        commands.present(drawable)
        if staged {
            flying += 1
            commands.addCompletedHandler { [weak self, weak view] done in
                DispatchQueue.main.async {
                    #if DEBUG
                    Self.onFrame?((done.gpuEndTime - done.gpuStartTime) * 1000, done.gpuEndTime)
                    #endif
                    guard let self else { return }
                    self.flying -= 1
                    guard self.again, let view else { return }
                    self.again = false
                    Self.askForFrame(view)
                }
            }
        }
        commands.commit()
        textures.inFlight = commands
    }

    /**
     * Lets go of the denoise's working textures (~125 MB) once no new result was made for [scratchSeconds]. Made again for every
     * tick of a drag of Noise they cost a good part of the frame, and two frames on the GPU each held a set of their own.
     * After a drag the picture is first denoised properly.
     */
    private func releaseScratchSoon() {
        scratchRelease?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.denoiser.isLive else { return self.denoiser.releaseScratch() }
            self.settles = true
            self.denoiser.releaseLive()
            if let view = self.view { Self.askForFrame(view) }
        }
        scratchRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.scratchSeconds, execute: work)
    }

    /** Where the photo goes in the view: its rectangle (pixels, top-left origin) and the part of the picture shown. */
    private struct Place {
        let rect: [Float]
        let geometry: SampleGeometry
    }

    /** Encodes one frame into [pass], a [viewWidth] x [viewHeight] target (the view's drawable; a texture in the tests). */
    func encode(_ commands: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor, _ viewWidth: Int, _ viewHeight: Int) {
        if let img = image, uploadedImage.map({ !Self.same($0, img.pixels) }) ?? true {
            // A new texture, not the old one refilled: the previous frame may still be sampling it (photo change,
            // heal patch; both rare).
            previewTexture = img.pixels.withUnsafeBufferPointer {
                DevelopTextures.halfRgbTexture(img.width, img.height, $0.baseAddress!)
            }
            uploadedImage = img.pixels
            previewVersion += 1
        }
        if uploadedDetail?.texture !== detail?.texture { tileVersion += 1 }
        uploadedDetail = detail

        // The pre-passes render into their own targets, so they are encoded before the view's pass.
        var source: MTLTexture?
        var denoised = false
        var place: Place?
        var detailTexture: MTLTexture?
        var halo: MTLTexture?
        if let p = params, let img = image, let preview = previewTexture {
            textures.bind(p)
            textures.encodeHalo(commands, p)
            var tile: DetailTile?
            if let c = zoomCenter { tile = usableTile(p, img, c, viewWidth, viewHeight) }
            let zoomed = tile != nil
            let texture = zoomed ? tile!.texture : preview
            source = texture
            if WaveletDenoise.active(p.denoise, p.colorDenoise) && zoomed && tile!.preDenoised {
                denoised = true  // AI denoise's tile: the pre-pass ran before the network
            } else if WaveletDenoise.active(p.denoise, p.colorDenoise) {
                let key: AnyHashable = zoomed ? "tile" : AnyHashable(previewVersion)
                let scale = zoomed ? 1 : Float(preview.width) / Float(image!.fullWidth)
                let runs = denoiser.runs
                if quickNoise, !settles, denoiser.isOther(texture, key, p.denoise, p.colorDenoise) {
                    source = denoiser.encodeLive(commands, src: texture, srcKey: key, pixelScale: scale,
                                                 denoise: p.denoise, colorDenoise: p.colorDenoise)
                } else {
                    source = denoiser.encode(commands, src: texture, srcKey: key, pixelScale: scale,
                                             denoise: p.denoise, colorDenoise: p.colorDenoise)
                    denoiser.releaseLive()
                }
                settles = false
                if staged, denoiser.runs != runs { releaseScratchSoon() }
                denoised = true
            }
            // Then the censor layers, so the develop shader never reads a censored area's original pixels.
            if p.censor != nil, let censor = textures.censor, let input = source {
                let at = tile.map { CensorPass.Placement(x: Float($0.rect.x), y: Float($0.rect.y)) }
                source = censor.encode(commands, p.censor, zoomed ? .tile : .preview, input: input, identity: texture,
                                       stamp: denoised ? [Double(p.denoise), Double(p.colorDenoise), Double(denoiser.runs)] : [],
                                       at: at ?? .whole(img.width, img.height, of: img))
            }
            // What the develop reads now: the picture's own pixels by their texture, and what the pre-passes made of them.
            let stamp: [AnyHashable] = [zoomed, zoomed ? tileVersion : previewVersion, denoised, p.denoise, p.colorDenoise, denoiser.runs]
            if let map = p.localTone, let input = source {
                // Local tone (RawBoy Camera's shots), in the exports' order: after denoise and censor.
                let at = tile.map { (x: $0.rect.x, y: $0.rect.y) } ?? (x: 0, y: 0)
                source = tone.encode(commands, src: input, map: map, origin: at, imageWidth: zoomed ? img.fullWidth : img.width,
                                     imageHeight: zoomed ? img.fullHeight : img.height, stamp: p.censor == nil ? stamp : nil)
            }
            let placed = zoomCenter.map { zoomedPlace(p, img, tile, $0, viewWidth, viewHeight) } ?? fitPlace(p, img, viewWidth, viewHeight)
            place = placed
            if staged, let input = source {
                // Censored, the copy is rewritten in place: nothing would notice.
                if p.censor == nil {
                    halo = halation.encode(commands, boosted: textures.bloomHalo, imageWidth: img.fullWidth, imageHeight: img.fullHeight, params: p, reuse: true)
                }
                detailTexture = stages.detail(commands, params: p, geometry: placed.geometry, image: input,
                                              stamp: stamp + [p.localTone?.gainEv],
                                              inputs: textures, scaleX: placed.rect[2] / Float(viewWidth),
                                              scaleY: placed.rect[3] / Float(viewHeight), width: viewWidth, height: viewHeight,
                                              configure: uniforms(denoised: denoised))
            }
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        if let p = params, let input = source, let place {
            let r = place.rect
            clearFrame(encoder, r[0], r[1], r[2], r[3], viewWidth, viewHeight)
            let gathered: [String: MTLTexture] = halo.map { ["uBloomHalo": $0] } ?? [:]
            let configure = uniforms(denoised: denoised, haloPre: halo != nil)
            let sx = r[2] / Float(viewWidth), sy = r[3] / Float(viewHeight)
            // flipY as on Android: in both GL and Metal, clip-space +y is the top of the screen.
            if let detailTexture {
                stages.drawLight(encoder, detail: detailTexture, params: p, geometry: place.geometry, image: input,
                                 inputs: textures, scaleX: sx, scaleY: sy, overrides: gathered, configure: configure)
            } else {
                DevelopProgram.draw(encoder, pipeline: ctx.previewPipeline, params: p, geometry: place.geometry, image: input,
                                    inputs: textures, scaleX: sx, scaleY: sy, flipY: true, overrides: gathered, configure: configure)
            }
            let g = place.geometry
            let shown = g.outputF ?? [Float(g.output.x), Float(g.output.y), Float(g.output.width), Float(g.output.height)]
            imprint.draw(encoder, p, rect: r, shown: shown, viewWidth: viewWidth, viewHeight: viewHeight)
        }
        encoder.endEncoding()
    }

    private func fitPlace(_ p: ShaderParams, _ img: PreviewImage, _ viewWidth: Int, _ viewHeight: Int) -> Place {
        let outW = p.lens.outputWidth
        let outH = p.lens.outputHeight
        let r = ZoomMath.fitRect(viewW: viewWidth, viewH: viewHeight, imgW: outW, imgH: outH, frame: frameWidth + margin)
        let input = PixelRect(x: 0, y: 0, width: img.fullWidth, height: img.fullHeight)
        let output = PixelRect(x: 0, y: 0, width: outW, height: outH)
        return Place(rect: r, geometry: SampleGeometry(textureWidth: img.width, textureHeight: img.height, input: input,
                                                       output: output, imageWidth: img.fullWidth, imageHeight: img.fullHeight))
    }

    /**
     * The loaded full-resolution tile when the zoomed view needs it and it covers the view; nil draws from the preview:
     * between fit and 100% (pinch) the preview may be enough, and it stands in while a tile for a new region or scale
     * loads.
     */
    private func usableTile(_ p: ShaderParams, _ img: PreviewImage, _ center: (Float, Float), _ viewWidth: Int,
                            _ viewHeight: Int) -> DetailTile? {
        guard let tile = uploadedDetail,
              !ZoomMath.previewSuffices(zoomScale, previewWidth: img.width, fullWidth: img.fullWidth) else { return nil }
        if zoomScale == 1 { return tile }
        let view = ZoomMath.viewRect(cx: center.0, cy: center.1, viewW: viewWidth, viewH: viewHeight,
                                     imgW: p.lens.outputWidth, imgH: p.lens.outputHeight, scale: zoomScale, frame: frameWidth)
        return tile.rect.contains(p.lens.sourceBounds(view, margin: 0)) ? tile : nil
    }

    /**
     * [tile] nil: drawn from the (denoised) preview. Output = what's on screen; input = the loaded full-resolution
     * tile. If the lens moves pixels outside the tile while a new one loads, edges smear briefly. The frame stays while
     * zoomed: the photo shows inside it, like in the fit view.
     */
    private func zoomedPlace(_ p: ShaderParams, _ img: PreviewImage, _ tile: DetailTile?, _ center: (Float, Float),
                             _ viewWidth: Int, _ viewHeight: Int) -> Place {
        let outW = p.lens.outputWidth
        let outH = p.lens.outputHeight
        let scale = zoomScale
        let viewF = ZoomMath.viewRectF(cx: center.0, cy: center.1, viewW: viewWidth, viewH: viewHeight, imgW: outW,
                                       imgH: outH, scale: scale, frame: frameWidth)
        let view = ZoomMath.viewRect(cx: center.0, cy: center.1, viewW: viewWidth, viewH: viewHeight, imgW: outW,
                                     imgH: outH, scale: scale, frame: frameWidth)
        let w = viewF[2] * scale
        let h = viewF[3] * scale
        var geometry: SampleGeometry
        if let t = tile?.rect {
            geometry = SampleGeometry(textureWidth: t.width, textureHeight: t.height, input: t, output: view,
                                      imageWidth: img.fullWidth, imageHeight: img.fullHeight)
        } else {
            let input = PixelRect(x: 0, y: 0, width: img.fullWidth, height: img.fullHeight)
            geometry = SampleGeometry(textureWidth: img.width, textureHeight: img.height, input: input, output: view,
                                      imageWidth: img.fullWidth, imageHeight: img.fullHeight)
        }
        geometry.outputF = viewF
        return Place(rect: [(Float(viewWidth) - w) / 2, (Float(viewHeight) - h) / 2, w, h], geometry: geometry)
    }

    /**
     * Frame: a band of neutral grey / white / black around the photo at ([left], [top], [width], [height]) (view
     * pixels, top-left origin), for judging exposure.
     */
    private func clearFrame(_ encoder: MTLRenderCommandEncoder, _ left: Float, _ top: Float, _ width: Float,
                            _ height: Float, _ viewWidth: Int, _ viewHeight: Int) {
        let frame = frameWidth
        guard frame > 0 else { return }
        let x0 = max(0, Int(left) - frame)
        let y0 = max(0, Int(top) - frame)
        let x1 = min(viewWidth, Int(left + width) + frame)
        let y1 = min(viewHeight, Int(top + height) + frame)
        guard x1 > x0 && y1 > y0 else { return }
        var color = SIMD4<Float>(frameGrey, frameGrey, frameGrey, 1)
        encoder.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        encoder.setRenderPipelineState(solidPipeline)
        encoder.setFragmentBytes(&color, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: viewWidth, height: viewHeight))
    }

    /** Preview-only uniforms: the clip warning, and which pre-passes ran (denoise, the halation's gather). */
    private func uniforms(denoised: Bool, haloPre: Bool = false) -> (inout UniformBlock) -> Void {
        let on: Float = clipWarning ? 1 : 0
        let clip = clipLevels
        let pre: Float = denoised ? 1 : 0
        let halo: Float = haloPre ? 1 : 0
        return {
            $0.float("uClipWarn", on)
            $0.vec3("uClipWhite", [clip.white.x, clip.white.y, clip.white.z])
            $0.vec3("uClipBlack", [clip.black.x, clip.black.y, clip.black.z])
            $0.float("uDenoisePre", pre)
            $0.float("uHaloPre", halo)
        }
    }

    static func sameImage(_ a: PreviewImage?, _ b: PreviewImage?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): same(a.pixels, b.pixels)
        default: false
        }
    }

    private static func same(_ a: [UInt16], _ b: [UInt16]) -> Bool {
        a.withUnsafeBufferPointer { $0.baseAddress } == b.withUnsafeBufferPointer { $0.baseAddress }
    }
}
