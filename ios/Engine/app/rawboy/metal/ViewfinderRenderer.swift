import CoreMedia
import CoreVideo
import Foundation
import Metal
import MetalKit
import os
import UIKit

/**
 * A live camera preview developed by the same shader as a raw: each camera frame is turned back into
 * scene-linear Rec.2020 (pass 1, into a half-float texture), then developed with [params] (pass 2) and drawn
 * aspect-fit. Port of Android's ViewfinderRenderer.
 *
 * AVFoundation delivers the frames upright (and mirrored for the selfie camera) in sRGB, so pass 1 only undoes the
 * sRGB curve and primaries; [Frame.scale] brings the result to raw units (1.0 = sensor clip), learned per lens from
 * shots. The whole-image effects (high-pass contrast, bloom) sample small copies made on the GPU from every frame;
 * every [baseInterval] the 512 px one is also read back (without waiting for the GPU) for analysis, see [onBase].
 */
public final class ViewfinderRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    /** How camera frames map to the developed image. */
    public struct Frame: Equatable, Sendable {
        /** Full-resolution (raw) size of the upright image, which sizes grain and denoise like the final. */
        public var fullWidth: Int
        public var fullHeight: Int
        /** Gain from linearised preview values to raw units (1.0 = sensor clip). */
        public var scale: Float
        /** Clockwise quarter turns that make a camera buffer upright. */
        public var rotation: Int
        /** Show a mirror image (selfie camera). */
        public var mirror: Bool
        /**
         * Undo the camera's own rendering of the frames, towards the raw: the iPhone's measured tone curve
         * (Helpers.metal kCameraCurve) and saturation (power of each channel over luminance, 1 = none).
         */
        public var toneCurve: Bool
        public var saturation: Float
        /**
         * The frames are Display P3 (sRGB curve, P3 primaries), not sRGB: a lens without RAW captures in P3 so its
         * photo keeps colours past sRGB (CameraController.framesDisplayP3).
         */
        public var displayP3: Bool

        public init(fullWidth: Int, fullHeight: Int, scale: Float, rotation: Int = 0, mirror: Bool = false,
                    toneCurve: Bool = false, saturation: Float = 1, displayP3: Bool = false) {
            self.fullWidth = fullWidth
            self.fullHeight = fullHeight
            self.scale = scale
            self.rotation = rotation
            self.mirror = mirror
            self.toneCurve = toneCurve
            self.saturation = saturation
            self.displayP3 = displayP3
        }
    }

    /**
     * A magnified inset over the viewfinder (the camera's focus loupe): the image around (x, y) drawn `zoom` times
     * larger in a square `size` of the view's width, centred at (centerX, centerY). All in fractions of the view
     * (upright, y down); the square is kept inside the view. Port of ViewfinderRenderer.Loupe.
     */
    public struct Loupe: Equatable, Sendable {
        public var x: Float
        public var y: Float
        public var centerX: Float
        public var centerY: Float
        public var size: Float
        public var zoom: Float

        public init(x: Float, y: Float, centerX: Float, centerY: Float, size: Float, zoom: Float) {
            self.x = x
            self.y = y
            self.centerX = centerX
            self.centerY = centerY
            self.size = size
            self.zoom = zoom
        }
    }

    public static let baseMaxDimension = 512
    /** The linear frame's long side: plenty for a phone screen, and a quarter of a 48 MP frame's work. */
    private static let linearMaxDimension = 1920
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyViewfinder")

    private let ctx = MetalContext.shared
    private let textures = DevelopTextures()
    private let lock = NSLock()
    private var cache: CVMetalTextureCache?
    private let linearizePipeline: MTLRenderPipelineState
    private let copyPipeline: MTLRenderPipelineState
    private let boostPipeline: MTLRenderPipelineState
    private let boxDownPipeline: MTLRenderPipelineState
    private let tailScatterPipeline: MTLRenderPipelineState
    private let turnPipeline: MTLRenderPipelineState
    private let mipSampler: MTLSamplerState

    private weak var attachedView: MTKView?
    private var pendingBuffer: CVPixelBuffer?
    private var pendingTime = CMTime.invalid
    private var videoSinkValue: VideoSink?
    private var animateGrainValue = false
    private var pausedValue = false
    /** Camera frames drawn so far: the video's grain moves with it. */
    private var frameIndex: UInt32 = 0
    private var frameValue: Frame?
    private var paramsValue: ShaderParams?
    private var loupeValue: Loupe?
    private var linear: MTLTexture?
    private var small: MTLTexture?
    private var halo: MTLTexture?
    private var tailRaw: MTLTexture?
    private var tail: MTLTexture?
    private var videoTurned: MTLTexture?
    private var lastBase = Date.distantPast
    private var readbackInFlight = false
    private var stats = FrameStats()
    /** The GPU governor (guarded by lock): fed each frame's GPU time from the command buffer's completion. */
    private var qualityValue = ViewfinderQuality()
    private var qualityCallback: ((ViewfinderQuality.Level) -> Void)?
    /** GPU time (ms) of the last camera frame's linearisation and copies, until the screen pass that follows it reports. */
    private var fixedGpuMs = 0.0
    private var holdValue = false
    /** Frames finishing before this (system uptime) are skipped too: the GPU work queued during a hold drains first. */
    private var holdUntil: TimeInterval = 0

    /**
     * How much of the develop the viewfinder draws (ViewfinderQuality): older iPhones step down by themselves when
     * the GPU can't keep up. The view model drops the viewfinder's colour denoise from `noColorDenoise`; the drawable
     * shrinks from `scale75` here.
     */
    public var quality: ViewfinderQuality.Level { lock.withLock { qualityValue.level } }
    /** The last two seconds' mean GPU time per drawn frame (ms), for the tuning data. */
    public var meanGpuMs: Double { lock.withLock { qualityValue.meanGpuMs } }
    /**
     * While true (a shot is being developed on the same GPU), the governor ignores the viewfinder's GPU times: its frames
     * wait for the photo's passes, which says nothing about what the viewfinder costs. Also for a second after.
     */
    public var holdQuality: Bool {
        get { lock.withLock { holdValue } }
        set {
            lock.withLock {
                if holdValue && !newValue { holdUntil = ProcessInfo.processInfo.systemUptime + 1 }
                holdValue = newValue
            }
        }
    }

    /** Called on the main thread when [quality] changes. */
    public var onQualityChange: ((ViewfinderQuality.Level) -> Void)? {
        get { lock.withLock { qualityCallback } }
        set { lock.withLock { qualityCallback = newValue } }
    }

    public var baseInterval: TimeInterval = 0.3
    /**
     * A ~512 px linear copy of the current frame (RGB half floats, row 0 = top) with the full size it stands for;
     * called on a Metal completion thread. Hand it off quickly.
     */
    public var onBase: ((PreviewImage) -> Void)?

    public var frame: Frame? {
        get { lock.withLock { frameValue } }
        set { lock.withLock { frameValue = newValue } }
    }

    public var params: ShaderParams? {
        get { lock.withLock { paramsValue } }
        set { lock.withLock { paramsValue = newValue } }
    }

    public var loupe: Loupe? {
        get { lock.withLock { loupeValue } }
        set { lock.withLock { loupeValue = newValue } }
    }

    /**
     * While set, every new camera frame's develop is drawn a second time into the sink's buffers (the video file),
     * cropped to the file's aspect, and the grain moves with the frame counter (it is position-only for photos, a
     * frozen pattern in a video).
     */
    public var videoSink: VideoSink? {
        get { lock.withLock { videoSinkValue } }
        set {
            lock.withLock {
                videoSinkValue = newValue
                if newValue == nil && pausedValue {
                    pendingBuffer = nil
                    pendingTime = .invalid
                }
            }
            updateViewPause()
        }
    }

    /**
     * While true (e.g. Settings is open), stops rendering viewfinder frames to the screen: when no video recording is
     * active, pauses the attached MTKView and drops incoming frames so no GPU work or base readbacks run; while
     * recording, keeps encoding video frames without drawing to the screen.
     */
    public var paused: Bool {
        get { lock.withLock { pausedValue } }
        set {
            let changed = lock.withLock { () -> Bool in
                guard pausedValue != newValue else { return false }
                pausedValue = newValue
                if newValue && videoSinkValue == nil {
                    pendingBuffer = nil
                    pendingTime = .invalid
                }
                return true
            }
            if changed { updateViewPause() }
        }
    }

    /** True when viewfinder rendering is fully paused (paused and not actively recording video). */
    public var isRenderingPaused: Bool {
        lock.withLock { pausedValue && videoSinkValue == nil }
    }

    /** Grain moves on the screen too (video mode), so the viewfinder's grain looks as the file's. */
    public var animateGrain: Bool {
        get { lock.withLock { animateGrainValue } }
        set { lock.withLock { animateGrainValue = newValue } }
    }

    public override init() {
        let context = MetalContext.shared
        func pipeline(_ fragment: String, _ format: MTLPixelFormat) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = context.library.makeFunction(name: "passVertex")
            d.fragmentFunction = context.library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try! context.device.makeRenderPipelineState(descriptor: d)
        }
        linearizePipeline = pipeline("linearizeFragment", .rgba16Float)
        copyPipeline = pipeline("copyFragment", .rgba16Float)
        boostPipeline = pipeline("boostFragment", .rgba16Float)
        boxDownPipeline = pipeline("boxDownFragment", .rgba16Float)
        tailScatterPipeline = pipeline("tailScatterFragment", .rgba16Float)
        turnPipeline = pipeline("turnFragment", MetalContext.previewPixelFormat)
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        mipSampler = context.device.makeSamplerState(descriptor: s)!
        super.init()
        CVMetalTextureCacheCreate(nil, nil, ctx.device, nil, &cache)
    }

    /** Sets up [view] to draw the viewfinder at the display's rate. */
    public func attach(_ view: MTKView) {
        view.device = ctx.device
        view.colorPixelFormat = MetalContext.previewPixelFormat
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 30
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.enableSetNeedsDisplay = false
        view.delegate = self
        lock.withLock { attachedView = view }
        updateViewPause()
        let level = quality
        if level != .full { DispatchQueue.main.async { [weak self] in self?.applyRenderScale(level) } }
    }

    /**
     * One drawn frame's GPU time (any thread): [developMs] of the screen pass plus the camera frame's own passes before
     * it ([fixedGpuMs]); steps the quality, and applies a change on the main thread.
     */
    private func gpuFrame(developMs: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let changed: (ViewfinderQuality.Level, Double, Double)? = lock.withLock {
            let fixed = fixedGpuMs
            fixedGpuMs = 0
            if holdValue || now < holdUntil {
                qualityValue.skip()
                return nil
            }
            guard qualityValue.frame(gpuMs: fixed + developMs, scalableMs: developMs, now: now) else { return nil }
            return (qualityValue.level, qualityValue.meanGpuMs, qualityValue.meanScalableMs)
        }
        guard let c = changed else { return }
        let (level, mean, scalable) = c
        let gpu = String(format: "%.1f ms/frame, develop %.1f", mean, scalable)
        Self.log.notice("viewfinder quality \(String(describing: level), privacy: .public) (GPU \(gpu, privacy: .public))")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyRenderScale(level)
            self.onQualityChange?(level)
        }
    }

    /** Draws the develop at [level]'s share of the screen's pixels (main thread); Core Animation scales it up. */
    private func applyRenderScale(_ level: ViewfinderQuality.Level) {
        guard let view = lock.withLock({ attachedView }) else { return }
        let display = view.traitCollection.displayScale
        let native = display > 0 ? display : (view.window?.windowScene?.screen.scale ?? 0)
        guard native > 0 else { return }
        let scale = native * CGFloat(level.renderScale)
        if abs(view.contentScaleFactor - scale) > 0.01 {
            view.contentScaleFactor = scale
            view.setNeedsLayout()
        }
    }

    private func updateViewPause() {
        let (view, pause) = lock.withLock { (attachedView, pausedValue && videoSinkValue == nil) }
        guard let view else { return }
        if Thread.isMainThread {
            view.isPaused = pause
        } else {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                view.isPaused = self.lock.withLock { self.pausedValue && self.videoSinkValue == nil }
            }
        }
    }

    /** A new camera frame (any thread): drawn with the next display refresh; older undrawn frames are dropped. */
    public func enqueue(_ buffer: CVPixelBuffer, time: CMTime = .invalid) {
        lock.withLock {
            if pausedValue && videoSinkValue == nil { return }
            pendingBuffer = buffer
            pendingTime = time
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        let start = Date()
        let (buffer, time, f, p, loupe, sink, animate, isPaused): (CVPixelBuffer?, CMTime, Frame?, ShaderParams?, Loupe?, VideoSink?, Bool, Bool) = lock.withLock {
            if pausedValue && videoSinkValue == nil {
                pendingBuffer = nil
                pendingTime = .invalid
                return (nil, .invalid, nil, nil, nil, nil, false, true)
            }
            let b = pendingBuffer
            pendingBuffer = nil
            if b != nil { frameIndex &+= 1 }
            return (b, pendingTime, frameValue, paramsValue, loupeValue, videoSinkValue, animateGrainValue, pausedValue)
        }
        if isPaused && sink == nil { return }
        // The camera frame's own passes (and the video's develop) go in a buffer of their own, timed apart from the
        // screen's develop: only the latter grows with the viewfinder's quality level (ViewfinderQuality).
        if let buffer, let f, let camera = cameraTexture(buffer), let frameCommands = ctx.queue.makeCommandBuffer() {
            linearizeFrame(frameCommands, camera, f)
            // Only a new camera frame goes into the video, once.
            if let sink, let p, time.isValid { encodeVideo(frameCommands, sink, p, f, time: time, grain: Float(frameIndex & 0xFFFF)) }
            frameCommands.addCompletedHandler { [weak self] cb in
                let gpu = cb.gpuEndTime - cb.gpuStartTime
                guard let self, gpu > 0 else { return }
                self.lock.withLock { self.fixedGpuMs += gpu * 1000 }
            }
            frameCommands.commit()
        }
        if isPaused { return }
        guard let commands = ctx.queue.makeCommandBuffer() else { return }
        let grainFrame: Float = (animate || sink != nil) ? Float(frameIndex & 0xFFFF) : 0
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            commands.commit()
            return
        }
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        // Pass 2: develop to the screen, aspect-fit. The first params come from the first readback.
        if let p, let f, let linear, let small, let halo, let tail {
            textures.bind(p)
            let viewW = max(1, Int(view.drawableSize.width))
            let viewH = max(1, Int(view.drawableSize.height))
            let outW = p.lens.outputWidth
            let outH = p.lens.outputHeight
            let r = ZoomMath.fitRect(viewW: viewW, viewH: viewH, imgW: outW, imgH: outH, frame: 0)
            let geometry = SampleGeometry(
                textureWidth: linear.width, textureHeight: linear.height,
                input: PixelRect(x: 0, y: 0, width: f.fullWidth, height: f.fullHeight),
                output: PixelRect(x: 0, y: 0, width: outW, height: outH),
                imageWidth: f.fullWidth, imageHeight: f.fullHeight)
            let liveCopies: (inout UniformBlock) -> Void = { u in
                DevelopProgram.liveCopies(&u, p, baseWidth: small.width, baseHeight: small.height,
                                          tailWidth: tail.width, tailHeight: tail.height)
                u.float("uGrainFrame", grainFrame)
            }
            let overrides = ["uBase": small, "uBloomHalo": halo, "uBloomTail": tail]
            DevelopProgram.draw(
                encoder, pipeline: ctx.previewPipeline, params: p, geometry: geometry, image: linear, inputs: textures,
                scaleX: r[2] / Float(viewW), scaleY: r[3] / Float(viewH), flipY: true, overrides: overrides,
                configure: liveCopies)
            if let l = loupe {
                // The same develop again, into a square viewport, sampling only the region around the point.
                let side = min(max(1, (l.size * Float(viewW)).rounded()), Float(min(viewW, viewH)))
                let x0 = min(max(0, l.centerX * Float(viewW) - side / 2), Float(viewW) - side)
                let y0 = min(max(0, l.centerY * Float(viewH) - side / 2), Float(viewH) - side)
                let uw = min(1, side / (l.zoom * r[2]))
                let uh = min(1, side / (l.zoom * r[3]))
                let uv = [min(max(0, l.x - uw / 2), 1 - uw), min(max(0, l.y - uh / 2), 1 - uh), uw, uh]
                // Metal's viewport origin is the top left.
                encoder.setViewport(MTLViewport(originX: Double(x0), originY: Double(y0), width: Double(side),
                                                height: Double(side), znear: 0, zfar: 1))
                DevelopProgram.draw(
                    encoder, pipeline: ctx.previewPipeline, params: p, geometry: geometry, image: linear, inputs: textures,
                    flipY: true, uvRect: uv, overrides: overrides, configure: liveCopies)
            }
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.addCompletedHandler { [weak self] cb in
            let gpu = cb.gpuEndTime - cb.gpuStartTime
            if gpu > 0 { self?.gpuFrame(developMs: gpu * 1000) }
        }
        commands.commit()
        let (gpuMs, level) = lock.withLock { (qualityValue.meanGpuMs, qualityValue.level) }
        stats.frame(Date().timeIntervalSince(start), gpuMs: gpuMs, level: level)
    }

    /**
     * The develop again, into a buffer of [sink]: the picture fills it (cover fit, centred crop), upright and mirrored as
     * on the screen, then rotated clockwise by [VideoSink.turns] quarter turns when recording sideways or upside down.
     * Handed over when the GPU has finished it. Skipped when the sink has no free buffer.
     */
    private func encodeVideo(_ commands: MTLCommandBuffer, _ sink: VideoSink, _ p: ShaderParams, _ f: Frame,
                             time: CMTime, grain: Float) {
        guard let cache, let linear, let small, let halo, let tail, let buffer = sink.makeBuffer() else { return }
        var cv: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, MetalContext.previewPixelFormat,
                                                  sink.width, sink.height, 0, &cv)
        guard let keep = cv, let target = CVMetalTextureGetTexture(keep) else { return }
        textures.bind(p)
        let turns = ((sink.turns % 4) + 4) % 4
        let odd = turns % 2 == 1
        // Upright (portrait) draw dimensions before any quarter-turn rotation into the sink's coded size.
        let pw = odd ? sink.height : sink.width
        let ph = odd ? sink.width : sink.height
        let outW = p.lens.outputWidth
        let outH = p.lens.outputHeight
        // Cover fit: the part of the developed image the file shows, as fractions of it.
        let imageAspect = Float(outW) / Float(max(1, outH))
        let fileAspect = Float(pw) / Float(max(1, ph))
        let uw = min(1, fileAspect / imageAspect)
        let uh = min(1, imageAspect / fileAspect)
        let uv = [(1 - uw) / 2, (1 - uh) / 2, uw, uh]
        let geometry = SampleGeometry(
            textureWidth: linear.width, textureHeight: linear.height,
            input: PixelRect(x: 0, y: 0, width: f.fullWidth, height: f.fullHeight),
            output: PixelRect(x: 0, y: 0, width: outW, height: outH),
            imageWidth: f.fullWidth, imageHeight: f.fullHeight)
        let developTarget = turns == 0 ? target : videoTarget(pw, ph)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = developTarget
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        DevelopProgram.draw(
            e, pipeline: ctx.previewPipeline, params: p, geometry: geometry, image: linear, inputs: textures,
            flipY: true, uvRect: uv, overrides: ["uBase": small, "uBloomHalo": halo, "uBloomTail": tail]
        ) { u in
            DevelopProgram.liveCopies(&u, p, baseWidth: small.width, baseHeight: small.height,
                                      tailWidth: tail.width, tailHeight: tail.height)
            u.float("uGrainFrame", grain)
        }
        e.endEncoding()
        if turns != 0 {
            var k = Int32(turns)
            draw(commands, turnPipeline, into: target, from: developTarget) { encoder in
                encoder.setFragmentBytes(&k, length: MemoryLayout<Int32>.stride, index: 0)
            }
        }
        commands.addCompletedHandler { _ in
            // Keeps the texture cache's reference alive until the GPU is done with the buffer.
            withExtendedLifetime(keep) { sink.deliver(buffer, time) }
        }
    }

    private func cameraTexture(_ buffer: CVPixelBuffer) -> MTLTexture? {
        guard let cache else { return nil }
        var texture: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &texture)
        return texture.flatMap(CVMetalTextureGetTexture)
    }

    /** Pass 1 and the small copies, from [camera]; starts a base readback when one is due. */
    private func linearizeFrame(_ commands: MTLCommandBuffer, _ camera: MTLTexture, _ f: Frame) {
        let scale = min(1, Double(Self.linearMaxDimension) / Double(max(camera.width, camera.height)))
        // Turn only landscape buffers: the back lenses' frames come in the sensor's landscape orientation, the selfie
        // camera's already upright (measured on the iPhone 17 Pro Max against the saved photos).
        let rotation = camera.width > camera.height ? f.rotation : 0
        let turned = rotation % 2 == 1
        let w = max(1, Int((Double(turned ? camera.height : camera.width) * scale).rounded()))
        let h = max(1, Int((Double(turned ? camera.width : camera.height) * scale).rounded()))
        let linear = target(&self.linear, w, h, mipmapped: true)
        var params = LinearizeParams(scale: f.scale, rotation: Int32(rotation), mirror: f.mirror ? 1 : 0,
                                     toneCurve: f.toneCurve ? 1 : 0, saturation: f.saturation, displayP3: f.displayP3)
        draw(commands, linearizePipeline, into: linear, from: camera) { e in
            e.setFragmentBytes(&params, length: MemoryLayout<LinearizeParams>.stride, index: 0)
        }

        // The whole-image copies, from this frame: built from a readback instead, they lagged the image by
        // a few hundred ms and bright lights left a trailing glow when the camera moved.
        let baseScale = Float(Self.baseMaxDimension) / Float(max(w, h))
        let sw = max(1, Int((Float(w) * baseScale).rounded()))
        let sh = max(1, Int((Float(h) * baseScale).rounded()))
        let tailScale = Float(PhotoSession.bloomTailMaxDimension) / Float(max(sw, sh))
        let tw = max(1, Int(Float(sw) * tailScale))
        let th = max(1, Int(Float(sh) * tailScale))
        if let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: linear)
            blit.endEncoding()
        }
        let small = target(&self.small, sw, sh, mipmapped: false)
        draw(commands, copyPipeline, into: small, from: linear)
        let halo = target(&self.halo, sw, sh, mipmapped: false)
        draw(commands, boostPipeline, into: halo, from: small)
        let tailRaw = target(&self.tailRaw, tw, th, mipmapped: false)
        var texel = SIMD2<Float>(1 / Float(sw), 1 / Float(sh))
        draw(commands, boxDownPipeline, into: tailRaw, from: halo) { e in
            e.setFragmentBytes(&texel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        }
        let tail = target(&self.tail, tw, th * BloomTail.bands, mipmapped: false)
        var tailTexel = SIMD2<Float>(1 / Float(tw), 1 / Float(th))
        draw(commands, tailScatterPipeline, into: tail, from: tailRaw) { e in
            e.setFragmentBytes(&tailTexel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        }

        // Every so often the 512 px copy is read back for the auto develop, once the GPU has finished it: the
        // render thread never waits (a blocking read here dropped frames on Android).
        let now = Date()
        if !readbackInFlight && now.timeIntervalSince(lastBase) >= baseInterval, let onBase {
            lastBase = now
            readbackInFlight = true
            let full = (f.fullWidth, f.fullHeight)
            commands.addCompletedHandler { [weak self] _ in
                var rgba = [UInt16](repeating: 0, count: sw * sh * 4)
                small.getBytes(&rgba, bytesPerRow: sw * 8, from: MTLRegionMake2D(0, 0, sw, sh), mipmapLevel: 0)
                var rgb = [UInt16](repeating: 0, count: sw * sh * 3)
                for i in 0..<(sw * sh) {
                    // Negative values (from the sRGB -> Rec.2020 matrix) are clamped, as Android's ViewfinderBase does.
                    for c in 0..<3 { rgb[i * 3 + c] = rgba[i * 4 + c] & 0x8000 != 0 ? 0 : rgba[i * 4 + c] }
                }
                onBase(PreviewImage(width: sw, height: sh, pixels: rgb, fullWidth: full.0, fullHeight: full.1))
                self?.lock.withLock { self?.readbackInFlight = false }
            }
        }
    }

    private struct LinearizeParams {
        /** Plain sRGB (or, displayP3, P3) -> Rec.2020 primaries (columns, each padded to 16 bytes as in MSL's float3x3). */
        var color = (SIMD4<Float>(0.6274040, 0.0690970, 0.0163916, 0),
                     SIMD4<Float>(0.3292820, 0.9195400, 0.0880132, 0),
                     SIMD4<Float>(0.0433136, 0.0113612, 0.8955950, 0))
        var scale: Float
        var rotation: Int32
        var mirror: Float
        var toneCurve: Float
        var saturation: Float

        init(scale: Float, rotation: Int32, mirror: Float, toneCurve: Float, saturation: Float, displayP3: Bool = false) {
            if displayP3 {
                // Display P3 -> Rec.2020 primaries (both D65).
                color = (SIMD4<Float>(0.7538330, 0.0457438, -0.0012103, 0),
                         SIMD4<Float>(0.1985974, 0.9417772, 0.0176017, 0),
                         SIMD4<Float>(0.0475696, 0.0124789, 0.9836086, 0))
            }
            self.scale = scale
            self.rotation = rotation
            self.mirror = mirror
            self.toneCurve = toneCurve
            self.saturation = saturation
        }
    }

    /** A half-float target, reallocated when its size changes; shared storage so the base can be read back. */
    private func target(_ slot: inout MTLTexture?, _ w: Int, _ h: Int, mipmapped: Bool) -> MTLTexture {
        if let t = slot, t.width == w, t.height == h { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mipmapped)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let t = ctx.device.makeTexture(descriptor: d)!
        slot = t
        return t
    }

    /** A BGRA target for the upright video frame before [turnPipeline] turns it into the sink's buffer. */
    private func videoTarget(_ w: Int, _ h: Int) -> MTLTexture {
        if let t = videoTurned, t.width == w, t.height == h { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: MetalContext.previewPixelFormat, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = ctx.device.makeTexture(descriptor: d)!
        videoTurned = t
        return t
    }

    private func draw(_ commands: MTLCommandBuffer, _ pipeline: MTLRenderPipelineState, into target: MTLTexture,
                      from source: MTLTexture, configure: ((MTLRenderCommandEncoder) -> Void)? = nil) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setRenderPipelineState(pipeline)
        e.setFragmentTexture(source, index: 0)
        e.setFragmentSamplerState(mipSampler, index: 0)
        configure?(e)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    /** Logs frame rate and render-thread time every few seconds (category RawBoyViewfinder), for tuning on the phone. */
    private struct FrameStats {
        var frames = 0
        var cpu = 0.0
        var worst = 0.0
        var since = Date()

        mutating func frame(_ seconds: TimeInterval, gpuMs: Double, level: ViewfinderQuality.Level) {
            frames += 1
            cpu += seconds
            worst = max(worst, seconds)
            let elapsed = Date().timeIntervalSince(since)
            if elapsed >= 5 {
                let line = String(format: "%.1f fps, render thread %.1f ms/frame (worst %.1f), GPU %.1f ms/frame",
                                  Double(frames) / elapsed, cpu / Double(frames) * 1000, worst * 1000, gpuMs)
                    + ", quality \(level)"
                ViewfinderRenderer.log.notice("\(line, privacy: .public)")
                frames = 0
                cpu = 0
                worst = 0
                since = Date()
            }
        }
    }
}
