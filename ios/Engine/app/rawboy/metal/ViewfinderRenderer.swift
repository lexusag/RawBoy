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
 * Two modes:
 * - Photo mode (`Frame.videoPipeline == false`): driven by `MTKView.draw(in:)` at 24 fps; BGRA sRGB/P3 frames are
 *   linearised with `kCameraCurve` + `scale` (learned per lens from shots), and the 512 px copy is read back every
 *   `baseInterval` for `AutoTone` (`onBase`).
 * - Video mode (`Frame.videoPipeline == true`): driven directly by camera frame arrival on a dedicated serial GPU
 *   queue (decoupled from `MTKView` and main-thread UI stalls). Supports 10-bit bi-planar YUV (`x420` Apple Log or
 *   HLG BT.2020) and 8-bit SDR (`DisplayInverse`). Runs the full develop shader ONCE per frame into a half-float
 *   1080p texture, writes directly to `VideoSink` (10-bit `x420` or 8-bit BGRA) when recording, and `MTKView` simply
 *   blits the finished texture to screen.
 */
public final class ViewfinderRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    /** How camera frames map to the developed image. */
    public struct Frame: Equatable, Sendable {
        /** Input transfer curve and pixel layout delivered by AVFoundation. */
        public enum InputTransfer: Equatable, Sendable {
            /** Photo viewfinder: 8-bit BGRA sRGB/P3 with optional kCameraCurve + saturation undo. */
            case srgb
            /** Video Tier 1: 10-bit BT.2020 Apple Log (`x420`), decoded directly to scene-linear Rec.2020. */
            case appleLog
            /** Video Tier 2: 10-bit BT.2020 HLG (`x420`), decoded directly to scene-linear Rec.2020. */
            case hlg
            /** Video Tier 3: 8-bit SDR BGRA (P3/sRGB), decoded via DisplayInverse (`uDisplaySource = 1`). */
            case displayInverse
        }

        /** Full-resolution size of the upright image, which sizes grain and denoise like the final. */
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
         * Rec.2020 colour a neutral scene object has in the frames (1, 1, 1 = none): with white balance set by hand the
         * camera bakes the gains' cast into the frames, and `saturation` is undone around it instead of around grey, or
         * the cast came out ~10-15% weaker than in the photo.
         */
        public var cast: SIMD3<Float> = SIMD3(1, 1, 1)
        /**
         * The frames are Display P3 (sRGB curve, P3 primaries), not sRGB: a lens without RAW or Tier 3 SDR video
         * keeps colours past sRGB instead of the ISP clipping them.
         */
        public var displayP3: Bool
        /** Input transfer curve and buffer format. */
        public var transfer: InputTransfer
        /** True in video mode: camera-driven single-pass develop on a background queue, screen blits the result. */
        public var videoPipeline: Bool
        /** Monotonic session generation bumped on lens/session switches for atomic frame + zoom handoff. */
        public var generation: Int

        public init(fullWidth: Int, fullHeight: Int, scale: Float, rotation: Int = 0, mirror: Bool = false,
                    toneCurve: Bool = false, saturation: Float = 1, displayP3: Bool = false,
                    transfer: InputTransfer = .srgb, videoPipeline: Bool = false, generation: Int = 0) {
            self.fullWidth = fullWidth
            self.fullHeight = fullHeight
            self.scale = scale
            self.rotation = rotation
            self.mirror = mirror
            self.toneCurve = toneCurve
            self.saturation = saturation
            self.displayP3 = displayP3
            self.transfer = transfer
            self.videoPipeline = videoPipeline
            self.generation = generation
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
    private let texturesLock = NSLock()
    private let lock = NSLock()
    private let cacheLock = NSLock()
    private var cache: CVMetalTextureCache?

    private let linearizePipeline: MTLRenderPipelineState
    private let linearizeYuv10Pipeline: MTLRenderPipelineState
    private let copyPipeline: MTLRenderPipelineState
    private let boostPipeline: MTLRenderPipelineState
    private let boxDownPipeline: MTLRenderPipelineState
    private let tailScatterPipeline: MTLRenderPipelineState
    private let turnPipeline: MTLRenderPipelineState
    private let encodeYuv10LumaPipeline: MTLRenderPipelineState
    private let encodeYuv10ChromaPipeline: MTLRenderPipelineState
    private let blitFitPipeline: MTLRenderPipelineState
    /** The develop shader with only what each picture uses, for the photo's screen pass and for the video. */
    private let screenPipelines = LivePipelines(MetalContext.previewPixelFormat, whole: MetalContext.shared.previewPipeline)
    let videoPipelines = LivePipelines(.rgba16Float, whole: MetalContext.shared.develop16Pipeline)
    /** Film halation gathered once per drawn frame. */
    private let halation = try! HalationPrepass()
    /** Wide halation (Extreme halation in FX) spread once per drawn frame from `small`. */
    private let filmHalo = FilmHalo()
    /** Linear clip level of `small` for the current viewfinder frame, so live halation lifts clipped lamps like FilmHalo.source. */
    private static func liveHaloClip(_ f: Frame) -> Float {
        switch f.transfer {
        case .displayInverse: return 2.5
        case .srgb: return max((f.toneCurve ? 1.47 : 1.0) * f.scale, 1e-3)
        case .appleLog, .hlg: return max(f.scale, 1e-3)
        }
    }
    /** DOUBLE mode's held first shot over the linear frame: Mix, Lighten, Screen, or Darken. */
    private let heldMixPipeline: MTLRenderPipelineState
    private let heldLightenPipeline: MTLRenderPipelineState
    private let heldScreenPipeline: MTLRenderPipelineState
    private let heldDarkenPipeline: MTLRenderPipelineState
    private let mipSampler: MTLSamplerState

    /** Camera-driven serial queue for video mode so recording never drops frames on main-thread UI stalls. */
    private let videoQueue = DispatchQueue(label: "RawBoy-video-gpu", qos: .userInteractive)
    /** At most 2 video command buffers in flight: keeps GPU busy without starving AVFoundation's buffer pool. */
    private let videoInFlight = DispatchSemaphore(value: 2)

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
    private var videoDeveloped: MTLTexture?
    private var latestVideoTexture: MTLTexture?
    /** Active 30 fps GPU long-exposure accumulator (Wave 6 / T5.2); guarded by `lock`. */
    private var longExposureState: (accumulator: LongExposureAccumulator, look: LongExposureLook, onFrame: (Int) -> Void)?
    /**
     * Bumped (under `lock`) whenever `latestVideoTexture` is cleared for a pipeline or format change: a video frame
     * completing after that must not put its texture back.
     */
    private var videoTextureEpoch = 0
    private var readbackTex: MTLTexture?
    /** Built develop uniforms of the photo screen pass (main thread) and of the video develop (`videoQueue`). */
    private let screenUniforms = FragmentUniformCache()
    private let videoUniforms = FragmentUniformCache()
    /**
     * Which of `halo` and `tail` hold this frame's copies (guarded by `lock`). A camera frame makes only those its params
     * read: the screen pass makes the others first if params changed since.
     */
    private var bloomCopiesMade = BloomCopies.none
    /**
     * The screen pass runs only when something changed (a new camera frame, new params, loupe, zoom, view size, ...),
     * not on every display tick: a camera that delivers 15 fps in the dark, or video at 24/30 fps on a 60 Hz view,
     * no longer costs a full develop per tick. A heartbeat redraws at least every `redrawHeartbeat` so a missed
     * trigger can't freeze the picture. Guarded by `lock`.
     */
    private var needsDrawValue = true
    private var lastDrawAt: TimeInterval = 0
    private var lastDrawSize: CGSize = .zero
    private static let redrawHeartbeat: TimeInterval = 0.25
    /**
     * A camera frame arrived since the last screen pass (guarded by `lock`). The heartbeat redraws only then: without a
     * new frame (interruption, camera starting up, lens switch) it would develop the same frozen frame four times a second.
     */
    private var frameSinceDraw = false
    /** The previous photo-mode screen command buffer hasn't completed yet (guarded by `lock`): the next pass waits. */
    private var screenInFlight = false
    private var lastBase = Date.distantPast
    private var readbackInFlight = false
    private var stats = FrameStats()
    private var videoGpuDroppedValue = 0
    private var videoGpuSumMs = 0.0
    private var videoGpuCount = 0
    /**
     * Video's own GPU governor (guarded by lock): the develop target steps to 75% / 50% of the encoded size when the
     * frames' GPU time passes the frame budget (an iPhone 11 Pro's A13 dropped 15-30% of a recording's frames at full 1080p).
     * The encode passes scale it back up with a linear sampler, so the file keeps its size.
     */
    private var videoQualityValue = ViewfinderQuality()
    /** The GPU governor (guarded by lock): fed each frame's GPU time from the command buffer's completion. */
    private var qualityValue = ViewfinderQuality(floor: .scale75)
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
    /** Frames skipped by the video GPU pipeline because 2 frames were already in flight. */
    public var videoGpuDropped: Int { lock.withLock { videoGpuDroppedValue } }
    /** Resets per-recording GPU counters (called when starting a recording). */
    public func resetVideoStats() {
        lock.withLock {
            videoGpuDroppedValue = 0
            videoGpuSumMs = 0
            videoGpuCount = 0
        }
    }
    /** Mean GPU time per video frame during the current/last recording (ms), or 0 if none. */
    public var meanVideoGpuMs: Double {
        lock.withLock { videoGpuCount > 0 ? videoGpuSumMs / Double(videoGpuCount) : 0 }
    }

    /**
     * Attaches a live 30 fps `LongExposureAccumulator` to the viewfinder pipeline (Wave 6 / T5.2): each incoming
     * linearized Rec.2020 frame is accumulated on GPU and composed back into the viewfinder preview with [previewLook].
     */
    public func startLongExposure(
        _ accumulator: LongExposureAccumulator,
        previewLook: LongExposureLook,
        onFrame: @escaping (Int) -> Void
    ) {
        lock.withLock {
            longExposureState = (accumulator, previewLook, onFrame)
        }
    }

    /** Detaches the live `LongExposureAccumulator` and drains `videoQueue` so no further frames are encoded. */
    public func stopLongExposure() {
        lock.withLock {
            longExposureState = nil
        }
        videoQueue.sync {}
    }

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
     * A ~512 px linear copy of the current frame (RGB half floats, row 0 = top) with the full size it stands for, and
     * the presentation time `enqueue` got with that frame (invalid if none), so the consumer can look up what the camera
     * reported for that very frame; called on a Metal completion thread. Hand it off quickly. Nil disables readbacks.
     * The flag says the copy has [heldFrame] blended in (DOUBLE mode's preview), so it isn't the scene alone.
     */
    public var onBase: ((PreviewImage, CMTime, Bool) -> Void)? {
        get { lock.withLock { onBaseValue } }
        set { lock.withLock { onBaseValue = newValue } }
    }
    private var onBaseValue: ((PreviewImage, CMTime, Bool) -> Void)?

    /**
     * DOUBLE mode's first shot, held while the second is framed: [image] is the viewfinder's 512 px linear copy at its
     * shutter (RGB half floats, row 0 = top, pass 1's units). Each frame it is blended into pass 1's linear frame as the
     * merge lays the two raws (`HeldBlend`: Mix, Lighten, Screen, or Darken), before the copies and the develop,
     * so the viewfinder's tone, film look and auto exposure see the merged picture as the photo's develop will. [uvMap]
     * places it: the held point under live point (u, v) is (m[0] + u m[2] + v m[4], m[1] + u m[3] + v m[5]) (fractions,
     * y down); outside 0...1 the live frame stays. [imageId] changes only with [image] (a new texture).
     */
    public struct HeldFrame: Sendable {
        public let image: PreviewImage
        public let imageId: Int
        public let blend: HeldBlend
        public let uvMap: [Float]

        public init(image: PreviewImage, imageId: Int, blend: HeldBlend, uvMap: [Float]) {
            self.image = image
            self.imageId = imageId
            self.blend = blend
            self.uvMap = uvMap
        }
    }

    /** DOUBLE mode's held first shot, blended into every frame while set; nil costs nothing and lets its texture go. */
    public var heldFrame: HeldFrame? {
        get { lock.withLock { heldFrameValue } }
        set { lock.withLock { heldFrameValue = newValue; needsDrawValue = true } }
    }
    private var heldFrameValue: HeldFrame?
    /** [heldFrame]'s texture and the image id it holds (under `texturesLock`). */
    private var heldTexture: MTLTexture?
    private var heldTextureId = Int.min

    public var frame: Frame? {
        get { lock.withLock { frameValue } }
        set {
            let video = lock.withLock { () -> Bool in
                let changed = frameValue?.videoPipeline != newValue?.videoPipeline
                    || frameValue?.fullWidth != newValue?.fullWidth
                    || frameValue?.fullHeight != newValue?.fullHeight
                    || frameValue?.transfer != newValue?.transfer
                frameValue = newValue
                needsDrawValue = true
                if changed { latestVideoTexture = nil; videoTextureEpoch &+= 1 }
                return newValue?.videoPipeline == true
            }
            updateViewFrameRate(video: video)
            updateViewPause()
        }
    }

    public var params: ShaderParams? {
        get { lock.withLock { paramsValue } }
        set { lock.withLock { paramsValue = newValue; needsDrawValue = true } }
    }

    public var loupe: Loupe? {
        get { lock.withLock { loupeValue } }
        set { lock.withLock { loupeValue = newValue; needsDrawValue = true } }
    }

    /**
     * Digital zoom on the active lens, 1 = the whole frame: pass 1 samples the centre 1/zoom of the camera frame, so
     * the viewfinder, 512 px AutoTone base, focus loupe and video recording all see the same framed crop.
     */
    public var zoom: Float {
        get { lock.withLock { zoomValue } }
        set { lock.withLock { zoomValue = max(1, newValue); needsDrawValue = true } }
    }
    private var zoomValue: Float = 1
    /** Frame that produced the currently displayed [linear] texture (main thread). */
    private var drawnFrame: Frame?

    /**
     * Atomically updates [frame] and [zoom] for a lens or pipeline switch: discards any queued buffer from the
     * previous lens and resets the base readback timer so the first frame of the new lens is analysed immediately,
     * while Pass 2 keeps showing the last graded frame until that first new frame arrives.
     */
    public func setFrame(_ newFrame: Frame, zoom newZoom: Float) {
        let video = lock.withLock { () -> Bool in
            let changed = frameValue?.videoPipeline != newFrame.videoPipeline
                || frameValue?.fullWidth != newFrame.fullWidth
                || frameValue?.fullHeight != newFrame.fullHeight
                || frameValue?.transfer != newFrame.transfer
            frameValue = newFrame
            zoomValue = max(1, newZoom)
            needsDrawValue = true
            pendingBuffer = nil
            pendingTime = .invalid
            lastBase = .distantPast
            if changed { latestVideoTexture = nil; videoTextureEpoch &+= 1 }
            return newFrame.videoPipeline
        }
        updateViewFrameRate(video: video)
        updateViewPause()
    }

    /**
     * While set, every new camera frame's develop is written into the sink's buffers (the video file),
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
                needsDrawValue = true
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
        func pipeline(_ fragment: String, _ format: MTLPixelFormat, vertex: String = "passVertex") -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = context.library.makeFunction(name: vertex)
            d.fragmentFunction = context.library.makeFunction(name: fragment)
            d.colorAttachments[0].pixelFormat = format
            return try! context.device.makeRenderPipelineState(descriptor: d)
        }
        linearizePipeline = pipeline("linearizeFragment", .rgba16Float)
        linearizeYuv10Pipeline = pipeline("linearizeYuv10Fragment", .rgba16Float)
        copyPipeline = pipeline("copyFragment", .rgba16Float)
        boostPipeline = pipeline("boostFragment", .rgba16Float)
        boxDownPipeline = pipeline("boxDownFragment", .rgba16Float)
        tailScatterPipeline = pipeline("tailScatterFragment", .rgba16Float)
        turnPipeline = pipeline("turnFragment", MetalContext.previewPixelFormat)
        encodeYuv10LumaPipeline = pipeline("encodeYuv10LumaFragment", .r16Unorm)
        encodeYuv10ChromaPipeline = pipeline("encodeYuv10ChromaFragment", .rg16Unorm)
        blitFitPipeline = pipeline("blitFitFragment", MetalContext.previewPixelFormat, vertex: "blitFitVertex")
        func heldPipeline(for blend: HeldBlend) -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = context.library.makeFunction(name: "passVertex")
            d.fragmentFunction = context.library.makeFunction(name: "heldBlendFragment")
            let c = d.colorAttachments[0]!
            c.pixelFormat = .rgba16Float
            c.isBlendingEnabled = true
            // The alpha keeps the frame's own; min/max ignore the factors.
            switch blend {
            case .mix:
                c.rgbBlendOperation = .add
                c.sourceRGBBlendFactor = .blendAlpha
                c.destinationRGBBlendFactor = .oneMinusBlendAlpha
            case .lighten:
                c.rgbBlendOperation = .max
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .one
            case .screen:
                // 1 - (1 - a)(1 - b) = a + (1 - a) * b; heldBlendFragment clamps source `a` to 0...1.
                c.rgbBlendOperation = .add
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .oneMinusSourceColor
            case .darken:
                c.rgbBlendOperation = .min
                c.sourceRGBBlendFactor = .one
                c.destinationRGBBlendFactor = .one
            }
            c.alphaBlendOperation = .add
            c.sourceAlphaBlendFactor = .zero
            c.destinationAlphaBlendFactor = .one
            return try! context.device.makeRenderPipelineState(descriptor: d)
        }
        heldMixPipeline = heldPipeline(for: .mix)
        heldLightenPipeline = heldPipeline(for: .lighten)
        heldScreenPipeline = heldPipeline(for: .screen)
        heldDarkenPipeline = heldPipeline(for: .darken)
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
        let video = lock.withLock { frameValue?.videoPipeline == true }
        // The camera delivers 24/30 fps in video mode too, so a faster display beat only wakes the main thread.
        view.preferredFramesPerSecond = displayFps
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.enableSetNeedsDisplay = false
        view.delegate = self
        lock.withLock { attachedView = view }
        updateViewPause()
        let level = quality
        if level != .full && !video { DispatchQueue.main.async { [weak self] in self?.applyRenderScale(level) } }
    }

    /**
     * The phone is hot (serious or worse): the screen draws at 24 fps in video mode too (photo always does). The camera, the
     * recording and the photos keep their rate and quality; only how often the display is refreshed drops.
     */
    public var thermalLimited: Bool {
        get { lock.withLock { thermalLimitedValue } }
        set {
            let (changed, video) = lock.withLock { () -> (Bool, Bool) in
                let changed = thermalLimitedValue != newValue
                thermalLimitedValue = newValue
                needsDrawValue = true
                return (changed, frameValue?.videoPipeline == true)
            }
            if changed { updateViewFrameRate(video: video) }
        }
    }
    private var thermalLimitedValue = false

    /** Nobody is using the camera: the screen draws at this rate (never above the heat's); nil = as usual. */
    public var idleFps: Int? {
        get { lock.withLock { idleFpsValue } }
        set {
            let (changed, video) = lock.withLock { () -> (Bool, Bool) in
                let changed = idleFpsValue != newValue
                idleFpsValue = newValue
                needsDrawValue = true
                return (changed, frameValue?.videoPipeline == true)
            }
            if changed { updateViewFrameRate(video: video) }
        }
    }
    private var idleFpsValue: Int?

    /** The photo viewfinder runs at 24 fps (heat); video at 30, at 24 on a hot phone. */
    private var displayFps: Int {
        lock.withLock {
            let usual = frameValue?.videoPipeline == true && !thermalLimitedValue ? 30 : 24
            return min(usual, idleFpsValue ?? usual)
        }
    }

    private func updateViewFrameRate(video: Bool) {
        let apply = { [weak self] in
            guard let self, let view = self.lock.withLock({ self.attachedView }) else { return }
            let fps = self.displayFps
            if view.preferredFramesPerSecond != fps { view.preferredFramesPerSecond = fps }
            if video {
                // Video blits an already-developed 1080p texture: always show at full display sharpness.
                let display = view.traitCollection.displayScale
                let native = display > 0 ? display : (view.window?.windowScene?.screen.scale ?? 0)
                if native > 0 && abs(view.contentScaleFactor - native) > 0.01 {
                    view.contentScaleFactor = native
                    view.setNeedsLayout()
                }
            } else {
                self.applyRenderScale(self.quality)
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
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
            if self.lock.withLock({ self.frameValue?.videoPipeline != true }) {
                self.applyRenderScale(level)
            }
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

    /**
     * Whether the display link may stop (call with `lock` held): paused and nothing needs its ticks. A recording in the
     * video pipeline is encoded on `videoQueue` from the camera's own frames, so the screen can stop under it. A sink
     * outside the video pipeline (no app does this; a unit test) is not encoded by anything, but keeps the ticks running.
     */
    private func viewShouldPauseLocked() -> Bool {
        pausedValue && (videoSinkValue == nil || frameValue?.videoPipeline == true)
    }

    private func updateViewPause() {
        let (view, pause) = lock.withLock { (attachedView, viewShouldPauseLocked()) }
        guard let view else { return }
        if Thread.isMainThread {
            view.isPaused = pause
        } else {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view else { return }
                view.isPaused = self.lock.withLock { self.viewShouldPauseLocked() }
            }
        }
    }

    /**
     * A new camera frame (any thread).
     * - Video mode: processed immediately on `videoQueue` (camera-clocked, never dropped by main-thread display beat).
     * - Photo mode: queued for the next `MTKView` refresh; older undrawn frames are dropped.
     */
    public func enqueue(_ buffer: CVPixelBuffer, time: CMTime = .invalid) {
        let routeToVideo: Bool = lock.withLock {
            if pausedValue && videoSinkValue == nil { return false }
            if frameValue?.videoPipeline == true { return true }
            pendingBuffer = buffer
            pendingTime = time
            needsDrawValue = true
            frameSinceDraw = true
            return false
        }
        guard routeToVideo else { return }
        guard videoInFlight.wait(timeout: .now()) == .success else {
            lock.withLock { videoGpuDroppedValue += 1 }
            return
        }
        let sem = videoInFlight
        videoQueue.async { [weak self] in
            guard let self else {
                sem.signal()
                return
            }
            self.processVideoFrame(buffer, time: time)
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        lock.withLock { needsDrawValue = true }
    }

    /**
     * True when this display tick should draw the screen pass (see `needsDrawValue`); consumes the request. Explicit
     * requests (params, loupe, zoom, view size, pause changes) always draw; the heartbeat only when a new camera frame
     * arrived since the last pass.
     */
    private func consumeRedraw(_ view: MTKView) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let size = view.drawableSize
        return lock.withLock {
            let beat = frameSinceDraw && now - lastDrawAt >= Self.redrawHeartbeat
            guard needsDrawValue || size != lastDrawSize || beat else { return false }
            needsDrawValue = false
            frameSinceDraw = false
            lastDrawAt = now
            lastDrawSize = size
            return true
        }
    }

    // MARK: - Video mode (camera-driven single-pass develop)

    private enum CameraInput {
        case bgra(MTLTexture, CVMetalTexture)
        case yuv10(luma: MTLTexture, chroma: MTLTexture, keepLuma: CVMetalTexture, keepChroma: CVMetalTexture)

        var width: Int {
            switch self {
            case let .bgra(t, _): t.width
            case let .yuv10(luma, _, _, _): luma.width
            }
        }

        var height: Int {
            switch self {
            case let .bgra(t, _): t.height
            case let .yuv10(luma, _, _, _): luma.height
            }
        }

        var isYuv10: Bool {
            if case .yuv10 = self { return true }
            return false
        }
    }

    /**
     * Video mode: runs on `videoQueue` once per incoming camera frame.
     * Linearises (10-bit YUV Apple Log / HLG or 8-bit SDR DisplayInverse) -> whole-image copies -> single develop pass
     * into half-float 1080p -> writes directly into `VideoSink` (10-bit `x420` or 8-bit BGRA) when recording.
     */
    private func processVideoFrame(_ buffer: CVPixelBuffer, time: CMTime) {
        var committed = false
        defer { if !committed { videoInFlight.signal() } }

        let (f, p, sink, animate, idx, epoch): (Frame?, ShaderParams?, VideoSink?, Bool, UInt32, Int) = lock.withLock {
            if pausedValue && videoSinkValue == nil { return (nil, nil, nil, false, 0, 0) }
            frameIndex &+= 1
            return (frameValue, paramsValue, videoSinkValue, animateGrainValue, frameIndex, videoTextureEpoch)
        }
        guard let f, f.videoPipeline else { return }
        guard let input = cameraInput(buffer) else { return }
        // Ignore a transient frame from the previous session format during a Photo <-> Video or tier switch.
        let expectsYuv10 = f.transfer == .appleLog || f.transfer == .hlg
        guard input.isYuv10 == expectsYuv10 else { return }
        guard let commands = ctx.queue.makeCommandBuffer() else { return }

        linearizeFrame(commands, input, f, time: time, allowReadback: true, bloomCopies: Self.neededCopies(p))

        var encodedFrame: (sink: VideoSink, buffer: CVPixelBuffer, keepA: CVMetalTexture, keepB: CVMetalTexture?)?
        var developedFrame: MTLTexture?
        if let p, let set = textureSet() {
            let (linear, small, halo, tail) = set
            let pw = max(1, f.fullWidth)
            let ph = max(1, f.fullHeight)
            let videoScale = lock.withLock { videoQualityValue.level.renderScale }
            let developed = videoDevelopedTarget(max(2, Int((Double(pw) * videoScale).rounded())),
                                                 max(2, Int((Double(ph) * videoScale).rounded())))
            let outW = p.lens.outputWidth
            let outH = p.lens.outputHeight
            let imageAspect = Float(outW) / Float(max(1, outH))
            let targetAspect = Float(pw) / Float(max(1, ph))
            let uw = min(1, targetAspect / imageAspect)
            let uh = min(1, imageAspect / targetAspect)
            let uv = [(1 - uw) / 2, (1 - uh) / 2, uw, uh]
            let geometry = SampleGeometry(
                textureWidth: linear.width, textureHeight: linear.height,
                input: PixelRect(x: 0, y: 0, width: f.fullWidth, height: f.fullHeight),
                output: PixelRect(x: 0, y: 0, width: outW, height: outH),
                imageWidth: f.fullWidth, imageHeight: f.fullHeight)
            let grainFrame: Float = (animate || sink != nil) ? Float(idx & 0xFFFF) : 0
            let gathered = halation.encode(commands, boosted: halo, imageWidth: f.fullWidth, imageHeight: f.fullHeight, params: p)
            let wideHalo = p.filmHalo[0] > 0
                ? filmHalo.encode(commands, source: small, stamp: Int(idx), exposure: p.exposure,
                                  extreme: p.extremeHalation, live: true, liveClip: Self.liveHaloClip(f))
                : nil

            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = developed
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let e = commands.makeRenderCommandEncoder(descriptor: pass) {
                texturesLock.withLock {
                    // The live copies below stand in for the base, halo and tail: skip uploading the readback's.
                    textures.bind(p, liveCopies: true)
                    var overrides = ["uBase": small, "uBloomHalo": gathered ?? halo, "uBloomTail": tail]
                    if let wideHalo { overrides["uHaloMap"] = wideHalo }
                    // The block is built once per params and frame size (video params change rarely); only the grain's
                    // frame counter is written per frame.
                    DevelopProgram.draw(
                        e, pipeline: videoPipelines.pipeline(for: p), params: p, geometry: geometry, image: linear,
                        inputs: textures, flipY: true, uvRect: uv,
                        overrides: overrides,
                        cache: videoUniforms,
                        cacheKey: [small.width, small.height, tail.width, tail.height, gathered == nil ? 0 : 1, wideHalo == nil ? 0 : 1],
                        configure: { u in
                            DevelopProgram.liveCopies(&u, p, baseWidth: small.width, baseHeight: small.height,
                                                      tailWidth: tail.width, tailHeight: tail.height,
                                                      halationReady: gathered != nil, filmHaloReady: wideHalo != nil)
                        },
                        perFrame: { u in u.float("uGrainFrame", grainFrame) })
                }
                e.endEncoding()
            }
            // Shown once this buffer has completed (see the completion handler): set before `commit()`, the screen
            // could blit the target before this frame was in it.
            developedFrame = developed

            if let sink, time.isValid, let outBuffer = sink.makeBuffer() {
                // Bit 2 = mirror the upright frame (see `uprightUv` in Helpers.metal).
                var turns = Int32(((sink.turns % 4) + 4) % 4) | (sink.mirror ? 4 : 0)
                if sink.tenBit {
                    if let (yTex, cbcrTex, keepY, keepCbCr) = makeYuv10OutputTextures(outBuffer) {
                        draw(commands, encodeYuv10LumaPipeline, into: yTex, from: developed) { encoder in
                            encoder.setFragmentBytes(&turns, length: MemoryLayout<Int32>.stride, index: 0)
                        }
                        draw(commands, encodeYuv10ChromaPipeline, into: cbcrTex, from: developed) { encoder in
                            encoder.setFragmentBytes(&turns, length: MemoryLayout<Int32>.stride, index: 0)
                        }
                        encodedFrame = (sink, outBuffer, keepY, keepCbCr)
                    } else {
                        // No textures over the encoder's buffer: the frame is missing from the file, so count it.
                        lock.withLock { videoGpuDroppedValue += 1 }
                    }
                } else if let (bgraTex, keepBgra) = makeBgraOutputTexture(outBuffer, width: sink.width, height: sink.height) {
                    draw(commands, turnPipeline, into: bgraTex, from: developed) { encoder in
                        encoder.setFragmentBytes(&turns, length: MemoryLayout<Int32>.stride, index: 0)
                    }
                    encodedFrame = (sink, outBuffer, keepBgra, nil)
                } else {
                    lock.withLock { videoGpuDroppedValue += 1 }
                }
            }
        }

        let sem = videoInFlight
        let delivered = encodedFrame
        let shown = developedFrame
        commands.addCompletedHandler { [weak self] cb in
            sem.signal()
            // Keep input camera buffer & CVMetalTexture wrappers alive until the GPU has finished reading them.
            withExtendedLifetime((buffer, input)) {}
            // A buffer that never ran (the app went to the background, a GPU error) holds garbage or an old frame:
            // it must not reach the file. It counts as a GPU-dropped frame.
            let completed = cb.status == .completed
            if completed, let shown, let self {
                self.lock.withLock {
                    guard self.videoTextureEpoch == epoch else { return }
                    self.latestVideoTexture = shown
                    self.needsDrawValue = true
                    self.frameSinceDraw = true
                }
            }
            if let encoded = delivered {
                withExtendedLifetime((encoded.keepA, encoded.keepB)) {
                    if completed {
                        encoded.sink.deliver(encoded.buffer, time)
                    } else {
                        self?.lock.withLock { self?.videoGpuDroppedValue += 1 }
                    }
                }
            }
            guard let self else { return }
            self.flushTextureCache()
            let gpuMs = (cb.gpuEndTime - cb.gpuStartTime) * 1000
            if completed && gpuMs > 0 {
                let now = ProcessInfo.processInfo.systemUptime
                let changed: (ViewfinderQuality.Level, Double)? = self.lock.withLock {
                    self.videoGpuSumMs += gpuMs
                    self.videoGpuCount += 1
                    guard self.videoQualityValue.frame(gpuMs: gpuMs, scalableMs: gpuMs * 0.85, now: now) else { return nil }
                    return (self.videoQualityValue.level, self.videoQualityValue.meanGpuMs)
                }
                if let (level, mean) = changed {
                    Self.log.notice("video quality \(String(describing: level), privacy: .public) (GPU \(String(format: "%.1f", mean), privacy: .public) ms/frame)")
                }
            }
        }
        commands.commit()
        committed = true
    }

    // MARK: - MTKView display

    public func draw(in view: MTKView) {
        let start = Date()
        let isVideo: Bool = lock.withLock { frameValue?.videoPipeline == true }
        if isVideo {
            // The photo develop's held frame doesn't match the textures any more once the video pipeline reuses them.
            drawnFrame = nil
            drawVideoBlit(in: view)
            return
        }

        let (buffer, bufferTime, latestFrame, latestParams, loupe, sink, animate, isPaused): (CVPixelBuffer?, CMTime, Frame?, ShaderParams?, Loupe?, VideoSink?, Bool, Bool) = lock.withLock {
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
        // Paused with a sink outside the video pipeline: the screen is left alone (`paused` asks for a redraw when it
        // lifts; nothing encodes such a sink, recording runs in `processVideoFrame`). Otherwise at most one screen pass
        // is in flight: while the last one is still on the GPU (a shot is being developed there) the request stays set
        // and the next tick draws, so the main thread never blocks on `currentDrawable`.
        let busy = lock.withLock { screenInFlight }
        let redraw = !isPaused && !busy && consumeRedraw(view)
        // Photo mode: the camera frame's own passes go in a buffer of their own, timed apart from the screen's develop.
        // A leftover buffer of the other bit depth (the video session's 10-bit format after a switch) is skipped, as in
        // `processVideoFrame`: decoded as the wrong format it would feed AutoTone a garbage copy.
        if let buffer, let latestFrame, let input = cameraInput(buffer),
           input.isYuv10 == (latestFrame.transfer == .appleLog || latestFrame.transfer == .hlg),
           let frameCommands = ctx.queue.makeCommandBuffer() {
            linearizeFrame(frameCommands, input, latestFrame, time: bufferTime, allowReadback: true,
                           bloomCopies: Self.neededCopies(latestParams))
            drawnFrame = latestFrame
            frameCommands.addCompletedHandler { [weak self] cb in
                withExtendedLifetime((buffer, input)) {}
                self?.flushTextureCache()
                let gpu = cb.gpuEndTime - cb.gpuStartTime
                // Only a frame a screen pass follows adds to that pass's time.
                guard let self, gpu > 0, redraw else { return }
                self.lock.withLock { self.fixedGpuMs += gpu * 1000 }
            }
            frameCommands.commit()
        }
        if !redraw { return }
        // Nothing matched to draw (no params yet, or no photo frame since the last mode switch): leave the layer's
        // last image on the screen instead of presenting a cleared drawable.
        guard let p = latestParams, let f = drawnFrame, let set = textureSet() else { return }
        let index = lock.withLock { frameIndex }  // `processVideoFrame` writes it on `videoQueue`
        let grainFrame: Float = (animate || sink != nil) ? Float(index & 0xFFFF) : 0
        ColorProfiles.tag(view.layer, wide: p.wide > 0)
        guard let commands = ctx.queue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            // No drawable this tick: keep the request, and don't let this frame's fixed GPU time carry into the next.
            lock.withLock { needsDrawValue = true; fixedGpuMs = 0 }
            return
        }
        let (linear, small, halo, tail) = set
        // The camera frame's pass skipped the copies its params didn't read; params that turned bloom or halation on
        // since (a look, a slider) get them from `small` here, before the screen encoder opens.
        let copies = Self.neededCopies(p)
        if copies > lock.withLock({ bloomCopiesMade }) {
            encodeBloomCopies(commands, copies, from: small, halo: halo, tail: tail,
                              scatterUnit: f.transfer == .displayInverse ? 2.5 : 1.0)
            lock.withLock { bloomCopiesMade = copies }
        }
        let gathered = halation.encode(commands, boosted: halo, imageWidth: f.fullWidth, imageHeight: f.fullHeight, params: p)
        let wideHalo = p.filmHalo[0] > 0
            ? filmHalo.encode(commands, source: small, stamp: Int(index), exposure: p.exposure,
                              extreme: p.extremeHalation, live: true, liveClip: Self.liveHaloClip(f))
            : nil
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        // Pass 2: develop to the screen, aspect-fit. Keep drawing with [drawnFrame] while waiting for a new lens's
        // first frame so the held image stays matched to the texture that built it.
        texturesLock.withLock {
            // The viewfinder binds its own live copies (`overrides`), so the readback's 512 px base needn't be uploaded.
            textures.bind(p, liveCopies: true)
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
            // Same params, geometry and copy sizes frame after frame: the block is built once and only the grain's
            // frame counter is written per draw (the loupe below shares it).
            let liveCopies: (inout UniformBlock) -> Void = { u in
                DevelopProgram.liveCopies(&u, p, baseWidth: small.width, baseHeight: small.height,
                                          tailWidth: tail.width, tailHeight: tail.height,
                                          halationReady: gathered != nil, filmHaloReady: wideHalo != nil)
            }
            let perFrame: (inout UniformBlock) -> Void = { u in u.float("uGrainFrame", grainFrame) }
            let cacheKey = [small.width, small.height, tail.width, tail.height, gathered == nil ? 0 : 1, wideHalo == nil ? 0 : 1]
            var overrides = ["uBase": small, "uBloomHalo": gathered ?? halo, "uBloomTail": tail]
            if let wideHalo { overrides["uHaloMap"] = wideHalo }
            let pipeline = screenPipelines.pipeline(for: p)
            DevelopProgram.draw(
                encoder, pipeline: pipeline, params: p, geometry: geometry, image: linear, inputs: textures,
                scaleX: r[2] / Float(viewW), scaleY: r[3] / Float(viewH), flipY: true, overrides: overrides,
                cache: screenUniforms, cacheKey: cacheKey, configure: liveCopies, perFrame: perFrame)
            if let l = loupe {
                let side = min(max(1, (l.size * Float(viewW)).rounded()), Float(min(viewW, viewH)))
                let x0 = min(max(0, l.centerX * Float(viewW) - side / 2), Float(viewW) - side)
                let y0 = min(max(0, l.centerY * Float(viewH) - side / 2), Float(viewH) - side)
                let uw = min(1, side / (l.zoom * r[2]))
                let uh = min(1, side / (l.zoom * r[3]))
                let uv = [min(max(0, l.x - uw / 2), 1 - uw), min(max(0, l.y - uh / 2), 1 - uh), uw, uh]
                encoder.setViewport(MTLViewport(originX: Double(x0), originY: Double(y0), width: Double(side),
                                                height: Double(side), znear: 0, zfar: 1))
                DevelopProgram.draw(
                    encoder, pipeline: pipeline, params: p, geometry: geometry, image: linear, inputs: textures,
                    flipY: true, uvRect: uv, overrides: overrides, cache: screenUniforms, cacheKey: cacheKey,
                    configure: liveCopies, perFrame: perFrame)
            }
        }
        encoder.endEncoding()
        commands.present(drawable)
        lock.withLock { screenInFlight = true }
        commands.addCompletedHandler { [weak self] cb in
            guard let self else { return }
            self.lock.withLock { self.screenInFlight = false }
            let gpu = cb.gpuEndTime - cb.gpuStartTime
            if gpu > 0 { self.gpuFrame(developMs: gpu * 1000) }
        }
        commands.commit()
        let (gpuMs, level) = lock.withLock { (qualityValue.meanGpuMs, qualityValue.level) }
        stats.frame(Date().timeIntervalSince(start), gpuMs: gpuMs, level: level)
    }

    /** Video mode display pass: blits the latest already-developed 1080p frame to screen (<0.2 ms on main thread). */
    @MainActor private func drawVideoBlit(in view: MTKView) {
        let (latest, loupe, isPaused) = lock.withLock { (latestVideoTexture, loupeValue, pausedValue) }
        guard !isPaused, consumeRedraw(view) else { return }
        // No developed frame yet (a mode switch cleared it): leave the layer's last image instead of presenting black;
        // the first frame's `needsDrawValue` brings us back.
        guard let tex = latest else { return }
        ColorProfiles.tag(view.layer, wide: false)  // video is developed in sRGB
        guard let commands = ctx.queue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            lock.withLock { needsDrawValue = true }
            return
        }
        let encoder = commands.makeRenderCommandEncoder(descriptor: pass)!
        let viewW = max(1, Int(view.drawableSize.width))
        let viewH = max(1, Int(view.drawableSize.height))
        let r = ZoomMath.fitRect(viewW: viewW, viewH: viewH, imgW: tex.width, imgH: tex.height, frame: 0)
        var fit = BlitFitParams(uvRect: SIMD4<Float>(0, 0, 1, 1),
                                scale: SIMD2<Float>(r[2] / Float(viewW), r[3] / Float(viewH)))
        encoder.setRenderPipelineState(blitFitPipeline)
        encoder.setVertexBytes(&fit, length: MemoryLayout<BlitFitParams>.stride, index: 0)
        encoder.setFragmentTexture(tex, index: 0)
        encoder.setFragmentSamplerState(mipSampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        if let l = loupe {
            let side = min(max(1, (l.size * Float(viewW)).rounded()), Float(min(viewW, viewH)))
            let x0 = min(max(0, l.centerX * Float(viewW) - side / 2), Float(viewW) - side)
            let y0 = min(max(0, l.centerY * Float(viewH) - side / 2), Float(viewH) - side)
            let uw = min(1, side / (l.zoom * r[2]))
            let uh = min(1, side / (l.zoom * r[3]))
            var loupeFit = BlitFitParams(
                uvRect: SIMD4<Float>(min(max(0, l.x - uw / 2), 1 - uw),
                                     min(max(0, l.y - uh / 2), 1 - uh), uw, uh),
                scale: SIMD2<Float>(1, 1))
            encoder.setViewport(MTLViewport(originX: Double(x0), originY: Double(y0), width: Double(side),
                                            height: Double(side), znear: 0, zfar: 1))
            encoder.setVertexBytes(&loupeFit, length: MemoryLayout<BlitFitParams>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        commands.present(drawable)
        commands.commit()
    }

    // MARK: - CoreVideo <-> Metal texture helpers

    private func cameraInput(_ buffer: CVPixelBuffer) -> CameraInput? {
        cacheLock.withLock {
            guard let cache else { return nil }
            let fmt = CVPixelBufferGetPixelFormatType(buffer)
            if fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange {
                var cvY: CVMetalTexture?
                var cvCbCr: CVMetalTexture?
                let yW = CVPixelBufferGetWidthOfPlane(buffer, 0)
                let yH = CVPixelBufferGetHeightOfPlane(buffer, 0)
                let cW = CVPixelBufferGetWidthOfPlane(buffer, 1)
                let cH = CVPixelBufferGetHeightOfPlane(buffer, 1)
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .r16Unorm, yW, yH, 0, &cvY)
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .rg16Unorm, cW, cH, 1, &cvCbCr)
                guard let keepY = cvY, let keepC = cvCbCr,
                      let texY = CVMetalTextureGetTexture(keepY),
                      let texC = CVMetalTextureGetTexture(keepC) else { return nil }
                return .yuv10(luma: texY, chroma: texC, keepLuma: keepY, keepChroma: keepC)
            } else {
                var cv: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm,
                                                          CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cv)
                guard let keep = cv, let tex = CVMetalTextureGetTexture(keep) else { return nil }
                return .bgra(tex, keep)
            }
        }
    }

    private func makeYuv10OutputTextures(_ buffer: CVPixelBuffer) -> (MTLTexture, MTLTexture, CVMetalTexture, CVMetalTexture)? {
        cacheLock.withLock {
            guard let cache else { return nil }
            var cvY: CVMetalTexture?
            var cvCbCr: CVMetalTexture?
            let yW = CVPixelBufferGetWidthOfPlane(buffer, 0)
            let yH = CVPixelBufferGetHeightOfPlane(buffer, 0)
            let cW = CVPixelBufferGetWidthOfPlane(buffer, 1)
            let cH = CVPixelBufferGetHeightOfPlane(buffer, 1)
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .r16Unorm, yW, yH, 0, &cvY)
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .rg16Unorm, cW, cH, 1, &cvCbCr)
            guard let keepY = cvY, let keepC = cvCbCr,
                  let texY = CVMetalTextureGetTexture(keepY),
                  let texC = CVMetalTextureGetTexture(keepC) else { return nil }
            return (texY, texC, keepY, keepC)
        }
    }

    private func makeBgraOutputTexture(_ buffer: CVPixelBuffer, width: Int, height: Int) -> (MTLTexture, CVMetalTexture)? {
        cacheLock.withLock {
            guard let cache else { return nil }
            var cv: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, MetalContext.previewPixelFormat,
                                                      width, height, 0, &cv)
            guard let keep = cv, let tex = CVMetalTextureGetTexture(keep) else { return nil }
            return (tex, keep)
        }
    }

    private func flushTextureCache() {
        cacheLock.withLock {
            if let cache { CVMetalTextureCacheFlush(cache, 0) }
        }
    }

    // MARK: - Pass 1 (linearise) & whole-image copies

    /** The highlight-boosted copies of a camera frame, each case with those before it. */
    private enum BloomCopies: Int, Comparable {
        case none, halo, haloAndTail

        static func < (a: BloomCopies, b: BloomCopies) -> Bool { a.rawValue < b.rawValue }
    }

    /**
     * The copies the develop reads: film halation (`uFormHalation`) the halo, bloom (`uBloom`) the halo and the tail.
     * Without params all are made, as before. Everything else, including the auto exposure's readback, works from `small`.
     */
    private static func neededCopies(_ p: ShaderParams?) -> BloomCopies {
        guard let p else { return .haloAndTail }
        if p.bloom > 0 { return .haloAndTail }
        return p.film != nil && p.filmAmount != 0 && p.halation != 0 ? .halo : .none
    }

    /** The bloom halo and, for bloom, its scattered tail from [small]; the passes the develop's bloom and halation read. */
    private func encodeBloomCopies(_ commands: MTLCommandBuffer, _ copies: BloomCopies, from small: MTLTexture,
                                   halo: MTLTexture, tail: MTLTexture, scatterUnit: Float) {
        guard copies >= .halo else { return }
        var scatterUnit = scatterUnit
        draw(commands, boostPipeline, into: halo, from: small) { e in
            e.setFragmentBytes(&scatterUnit, length: MemoryLayout<Float>.stride, index: 0)
        }
        guard copies == .haloAndTail else { return }
        let tw = tail.width
        let th = tail.height / BloomTail.bands
        let tailRaw = target(&self.tailRaw, tw, th, mipmapped: false, shared: false)
        var texel = SIMD2<Float>(1 / Float(small.width), 1 / Float(small.height))
        draw(commands, boxDownPipeline, into: tailRaw, from: halo) { e in
            e.setFragmentBytes(&texel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        }
        var tailTexel = SIMD2<Float>(1 / Float(tw), 1 / Float(th))
        draw(commands, tailScatterPipeline, into: tail, from: tailRaw) { e in
            e.setFragmentBytes(&tailTexel, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        }
    }

    /**
     * Pass 1 and the small copies, from [input]; starts a base readback when one is due and [onBase] is set.
     * [bloomCopies]: which of the halo and tail passes to run (the textures stay allocated for `textureSet`): the caller
     * knows what its params read (`neededCopies`).
     */
    private func linearizeFrame(_ commands: MTLCommandBuffer, _ input: CameraInput, _ f: Frame, time: CMTime,
                                allowReadback: Bool,
                                bloomCopies: BloomCopies) {
        let scale = min(1, Double(Self.linearMaxDimension) / Double(max(input.width, input.height)))
        // Turn only landscape buffers: the back lenses' frames come in the sensor's landscape orientation, the selfie
        // camera's already upright (measured on the iPhone 17 Pro Max against the saved photos).
        let rotation = input.width > input.height ? f.rotation : 0
        let turned = rotation % 2 == 1
        let w = max(1, Int((Double(turned ? input.height : input.width) * scale).rounded()))
        let h = max(1, Int((Double(turned ? input.width : input.height) * scale).rounded()))
        let linear = target(&self.linear, w, h, mipmapped: true, shared: false, shaderWrite: true)

        let digitalZoom = lock.withLock { zoomValue }
        switch input {
        case let .yuv10(luma, chroma, _, _):
            var params = LinearizeYuv10Params(
                scale: f.scale,
                rotation: Int32(rotation),
                mirror: f.mirror ? 1 : 0,
                transfer: f.transfer == .hlg ? 1 : 0,
                zoom: digitalZoom)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = linear
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            if let e = commands.makeRenderCommandEncoder(descriptor: pass) {
                e.setRenderPipelineState(linearizeYuv10Pipeline)
                e.setFragmentTexture(luma, index: 0)
                e.setFragmentTexture(chroma, index: 1)
                e.setFragmentSamplerState(mipSampler, index: 0)
                e.setFragmentBytes(&params, length: MemoryLayout<LinearizeYuv10Params>.stride, index: 0)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                e.endEncoding()
            }
        case let .bgra(camera, _):
            var params = LinearizeParams(
                scale: f.scale,
                rotation: Int32(rotation),
                mirror: f.mirror ? 1 : 0,
                toneCurve: f.toneCurve ? 1 : 0,
                saturation: f.saturation,
                displayP3: f.displayP3,
                displayInverse: f.transfer == .displayInverse ? 1 : 0,
                zoom: digitalZoom,
                cast: f.cast)
            draw(commands, linearizePipeline, into: linear, from: camera) { e in
                e.setFragmentBytes(&params, length: MemoryLayout<LinearizeParams>.stride, index: 0)
            }
        }

        // Live 30 fps long exposure: fold the linearized frame into the running GPU accumulator and show the evolving
        // result right through the normal develop pipeline.
        if let le = lock.withLock({ longExposureState }) {
            let count = le.accumulator.encodeAccumulate(commandBuffer: commands, input: linear,
                                                        time: time.isValid ? time.seconds : .nan, zoom: Double(digitalZoom))
            if count > 0 {
                le.accumulator.encodeCompose(commandBuffer: commands, into: linear, look: le.look)
                let cb = le.onFrame
                commands.addCompletedHandler { _ in cb(count) }
            }
        }

        let blended = blendHeld(commands, into: linear)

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
        let baseCallback = allowReadback ? lock.withLock({ onBaseValue }) : nil
        // `small` stays GPU-private: the readback blits it into `readbackTexture`, nothing reads it on the CPU.
        let small = target(&self.small, sw, sh, mipmapped: false, shared: false)
        draw(commands, copyPipeline, into: small, from: linear)
        let halo = target(&self.halo, sw, sh, mipmapped: false, shared: false)
        let tail = target(&self.tail, tw, th * BloomTail.bands, mipmapped: false, shared: false)
        encodeBloomCopies(commands, bloomCopies, from: small, halo: halo, tail: tail,
                          scatterUnit: f.transfer == .displayInverse ? 2.5 : 1.0)
        lock.withLock { bloomCopiesMade = bloomCopies }

        // Every so often the 512 px copy is read back when a consumer (`onBase`) wants it.
        if let onBase = baseCallback {
            let now = Date()
            let shouldRead: Bool = lock.withLock {
                guard !readbackInFlight && now.timeIntervalSince(lastBase) >= baseInterval else { return false }
                lastBase = now
                readbackInFlight = true
                return true
            }
            if shouldRead {
                let full = (f.fullWidth, f.fullHeight)
                // The lens or session this frame belongs to: a copy that completes after a switch would meter the new
                // lens by the old one's frame, so it is dropped then.
                let generation = f.generation
                // Read a copy made inside this command buffer: `small` is already the target of the next frame's
                // passes when this buffer completes, which mixed two frames into one base (AE flicker).
                let snapshot = readbackTexture(sw, sh)
                if let blit = commands.makeBlitCommandEncoder() {
                    blit.copy(from: small, to: snapshot)
                    blit.endEncoding()
                }
                commands.addCompletedHandler { [weak self] cb in
                    // A buffer that never ran (backgrounded, GPU error) leaves the snapshot empty: AutoTone would read black.
                    // The in-flight flag clears either way, or no readback would ever start again.
                    defer { self?.lock.withLock { self?.readbackInFlight = false } }
                    guard cb.status == .completed, let self,
                          self.lock.withLock({ self.frameValue?.generation }) == generation else { return }
                    var rgba = [UInt16](repeating: 0, count: sw * sh * 4)
                    snapshot.getBytes(&rgba, bytesPerRow: sw * 8, from: MTLRegionMake2D(0, 0, sw, sh), mipmapLevel: 0)
                    var rgb = [UInt16](repeating: 0, count: sw * sh * 3)
                    for i in 0..<(sw * sh) {
                        for c in 0..<3 { rgb[i * 3 + c] = rgba[i * 4 + c] & 0x8000 != 0 ? 0 : rgba[i * 4 + c] }
                    }
                    onBase(PreviewImage(width: sw, height: sh, pixels: rgb, fullWidth: full.0, fullHeight: full.1), time, blended)
                }
            }
        }
    }

    /**
     * Blends [heldFrame] (if any) into pass 1's [linear] frame with the pipeline's blending: Mix (mean), Lighten
     * (max), Screen (`a + (1 - a) * b`), or Darken (min), matching `HeldBlend` used by the raw merge. One draw of a
     * 512 px texture; nothing while unset, and its texture goes as soon as it is. True when it blended.
     */
    private func blendHeld(_ commands: MTLCommandBuffer, into linear: MTLTexture) -> Bool {
        guard let held = lock.withLock({ heldFrameValue }) else {
            texturesLock.withLock {
                heldTexture = nil
                heldTextureId = .min
            }
            return false
        }
        guard let texture = makeHeldTexture(for: held) else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = linear
        pass.colorAttachments[0].loadAction = .load
        pass.colorAttachments[0].storeAction = .store
        guard let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        let pipeline: MTLRenderPipelineState
        switch held.blend {
        case .mix: pipeline = heldMixPipeline
        case .lighten: pipeline = heldLightenPipeline
        case .screen: pipeline = heldScreenPipeline
        case .darken: pipeline = heldDarkenPipeline
        }
        e.setRenderPipelineState(pipeline)
        if held.blend == .mix { e.setBlendColor(red: 0, green: 0, blue: 0, alpha: 0.5) }
        e.setFragmentTexture(texture, index: 0)
        e.setFragmentSamplerState(mipSampler, index: 0)
        let m = held.uvMap.count >= 6 ? held.uvMap : [0, 0, 1, 0, 0, 1]
        var map = HeldMap(origin: SIMD2(m[0], m[1]), alongX: SIMD2(m[2], m[3]), alongY: SIMD2(m[4], m[5]),
                          clampToUnit: held.blend == .screen ? 1 : 0)
        e.setFragmentBytes(&map, length: MemoryLayout<HeldMap>.stride, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
        return true
    }

    /** [held]'s image as a half-float texture, made again only when its image changes. */
    private func makeHeldTexture(for held: HeldFrame) -> MTLTexture? {
        texturesLock.withLock {
            if let t = heldTexture, heldTextureId == held.imageId { return t }
            let image = held.image
            let w = image.width, h = image.height
            guard w > 0, h > 0, image.pixels.count >= w * h * 3 else { return nil }
            var rgba = [UInt16](repeating: 0x3C00, count: w * h * 4) // alpha 1.0 in half floats
            for i in 0..<(w * h) {
                rgba[i * 4] = image.pixels[i * 3]
                rgba[i * 4 + 1] = image.pixels[i * 3 + 1]
                rgba[i * 4 + 2] = image.pixels[i * 3 + 2]
            }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            guard let t = ctx.device.makeTexture(descriptor: d) else { return nil }
            t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: rgba, bytesPerRow: w * 8)
            heldTexture = t
            heldTextureId = held.imageId
            return t
        }
    }

    // MARK: - Uniform structs (matching Helpers.metal layout exactly)

    private struct HeldMap {
        var origin: SIMD2<Float>
        var alongX: SIMD2<Float>
        var alongY: SIMD2<Float>
        var clampToUnit: UInt32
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
        var displayInverse: Float
        var zoom: Float
        var cast: SIMD4<Float>

        init(scale: Float, rotation: Int32, mirror: Float, toneCurve: Float, saturation: Float,
             displayP3: Bool = false, displayInverse: Float = 0, zoom: Float = 1, cast: SIMD3<Float> = SIMD3(1, 1, 1)) {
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
            self.displayInverse = displayInverse
            self.zoom = zoom
            self.cast = SIMD4(cast, 0)
        }
    }

    private struct LinearizeYuv10Params {
        var scale: Float
        var rotation: Int32
        var mirror: Float
        var transfer: Int32
        var zoom: Float
    }

    private struct BlitFitParams {
        var uvRect: SIMD4<Float>
        var scale: SIMD2<Float>
        var pad: SIMD2<Float> = .zero
    }

    // MARK: - Targets & draw helper

    /** A half-float target, reallocated when its size changes. */
    private func target(_ slot: inout MTLTexture?, _ w: Int, _ h: Int, mipmapped: Bool, shared: Bool,
                        shaderWrite: Bool = false) -> MTLTexture {
        // Slots are read from the display thread and the video queue: replace them under the same lock.
        texturesLock.withLock {
            if let t = slot, t.width == w, t.height == h { return t }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mipmapped)
            d.usage = shaderWrite ? [.renderTarget, .shaderRead, .shaderWrite] : [.renderTarget, .shaderRead]
            d.storageMode = shared ? .shared : .private
            let t = ctx.device.makeTexture(descriptor: d)!
            slot = t
            return t
        }
    }

    /** CPU-readable copy of the 512 px base for the readback; only one readback is in flight, so one texture is enough. */
    private func readbackTexture(_ w: Int, _ h: Int) -> MTLTexture {
        texturesLock.withLock {
            if let t = readbackTex, t.width == w, t.height == h { return t }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            let t = ctx.device.makeTexture(descriptor: d)!
            readbackTex = t
            return t
        }
    }

    /** The four whole-image textures as one consistent set (they are replaced together when the frame size changes). */
    private func textureSet() -> (MTLTexture, MTLTexture, MTLTexture, MTLTexture)? {
        texturesLock.withLock {
            guard let linear, let small, let halo, let tail else { return nil }
            return (linear, small, halo, tail)
        }
    }

    /** Half-float upright developed frame in video mode (written once by DevelopProgram, read by screen blit & encoder). */
    private func videoDevelopedTarget(_ w: Int, _ h: Int) -> MTLTexture {
        if let t = videoDeveloped, t.width == w, t.height == h { return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let t = ctx.device.makeTexture(descriptor: d)!
        videoDeveloped = t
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
