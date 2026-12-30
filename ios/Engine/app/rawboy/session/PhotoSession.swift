import Combine
import CoreGraphics
import Foundation
import Metal

public enum SkinState: Equatable {
    case notComputed
    case computing
    case ready(SkinMask)
    case failed

    public var mask: SkinMask? { if case let .ready(m) = self { m } else { nil } }

    public static func == (a: SkinState, b: SkinState) -> Bool {
        switch (a, b) {
        case (.notComputed, .notComputed), (.computing, .computing), (.failed, .failed): true
        case let (.ready(x), .ready(y)): x.data.withUnsafeBufferPointer { $0.baseAddress } == y.data.withUnsafeBufferPointer { $0.baseAddress }
        default: false
        }
    }
}

public struct BlemishState: Equatable, Sendable {
    public var working = false
    /** Spots currently healed in the image. */
    public var healed = 0
    /** Candidates found on this photo. */
    public var detected = 0
}

/** Where Portrait blur's depth map comes from. */
public enum DepthState: Equatable, Sendable { case none, file, estimating, estimated, failed }

/**
 * One open photo and everything the develop pipeline needs for it: the decoded raw,
 * its preview and whole-image textures, skin mask, blemish healing, the 100% view's
 * tiles, LUTs and export. Holds no UI state; apps keep their own and pass the
 * current DevelopParams in through [setParams].
 *
 * Main-actor bound; heavy work runs in detached tasks.
 */
@MainActor
public final class PhotoSession: ObservableObject {
    // GPUs on every supported iPhone take 16k textures; 2048 matches Android's preview.
    public nonisolated static let previewMaxDimension = 2048
    public nonisolated static let baseMaxDimension = 512
    public nonisolated static let bloomTailMaxDimension = 64

    /** What [open] found in the file. */
    public struct Opened {
        public let description: String
        public let defaults: DevelopParams
        public let params: DevelopParams
    }

    @Published public private(set) var preview: PreviewImage?
    /** Original unhealed preview captured on open, so Before/After compare shows unhealed pixels. */
    @Published public private(set) var unhealedPreview: PreviewImage?
    /** ~512 px copy of the whole image: the wide blur behind high-pass contrast. */
    @Published public private(set) var base: PreviewImage?
    /** Skin mask for the current photo; computed the first time Skin retouch is used. */
    @Published public private(set) var skin: SkinState = .notComputed
    /** Automatic blemish removal for the current photo. */
    @Published public private(set) var blemish = BlemishState()
    /** Resolved donor anchor (image fractions) per heal spot id, including auto-source spots. */
    @Published public private(set) var resolvedHealSources: [String: [Float]] = [:]
    /** Highlight-boosted small copies that bloom scatters light from. */
    @Published public private(set) var bloomSources: BloomSources?
    /** What the anamorphic flare scatters light from (FlareSource); made the first time the flare is on. */
    @Published public private(set) var flareSource: PreviewImage?
    /** The whole-image copy the lens blur starts from (BokehTexture), made once a layer or depth map blurs. */
    @Published public private(set) var bokehSource: PreviewImage?
    /** Portrait retouch's gains map for the preview (nil until made, or with no face), and whether one is being made. */
    @Published public private(set) var retouchMap: RetouchMap?
    /** Portrait blur's depth map estimated from the picture, for photos without one of their own (Desktop only). */
    @Published public private(set) var estimatedDepth: DepthMap?
    @Published public private(set) var depthState: DepthState = .none
    /** Called with the estimate's focus depth (0..100) when it arrives, so the editor can focus on it. */
    public var onDepthEstimated: ((Float) -> Void)?
    private var depthTask: Task<Void, Never>?
    @Published public private(set) var retouchWorking = false
    /**
     * AI denoise (Desktop) on the 100% view's tile, whose source region carries the wavelet and AI margins
     * (scheduleAiDenoise). The fit view is left alone (AI on the downscaled preview
     * would differ from the export); exports run it per export tile (OffscreenDeveloper).
     */
    @Published public private(set) var aiDenoiseWorking = false
    @Published public private(set) var aiDetail: DetailTile?
    /** The 100% view's tile as shown: AI denoised once its result is in. */
    public var displayDetail: DetailTile? { aiDetail ?? detail }
    /** AI denoise is on but the fit view can't show it. */
    public var aiDenoiseFitOnly: Bool { AiDenoiser.isAvailable && params.aiDenoise > 0 && detail == nil }
    private var aiDenoiseWork: Task<AiResult, Error>?
    /** The tile (by its texture: a new tile, after a pan or a heal, always has a new one) and sliders the work is for. */
    private var aiRunningFor: (texture: MTLTexture, key: String)?
    private var aiResult: AiResult?
    private var aiBlendGeneration = 0
    /** Centre of the zoomed view in full-resolution pixels; nil = fit to view. */
    @Published public private(set) var zoomCenter: (Float, Float)?
    /** View pixels per full-resolution pixel while zoomed: 1 = 100% (double tap), others from a pinch. */
    @Published public private(set) var zoomScale: Float = 1
    /** Full-resolution region around the zoom centre, uploaded for the 100% view. */
    @Published public private(set) var detail: DetailTile? {
        didSet { scheduleAiDenoise() }
    }
    @Published public private(set) var lensInfo = LensInfo.none()
    /** The loaded LUT for the selected id (nil while loading or when none is selected). */
    @Published public private(set) var lutData: LutData?
    /** The loaded film stock for the selected id (nil while loading or when none is selected). */
    @Published public private(set) var filmData: FilmData?

    /** Soft failures to show the user (e.g. skin detection failing). */
    private let onMessage: (String) -> Void
    private let lutCacheSize: Int
    /** Loads LUTs; apps with their own LUT cache pass it so a LUT is loaded only once. */
    private let lutLoader: ((String) async throws -> LutData)?
    /** Loads film stocks (DevelopParams.film) with both LUTs; nil = the session can't show film looks. */
    private let filmLoader: ((String) async throws -> FilmData)?
    private var selectedFilm: String?

    private var skinTask: Task<Void, Never>?
    private var flareTask: Task<Void, Never>?
    private var bokehTask: Task<Void, Never>?
    private var retouchTask: Task<Void, Never>?
    /** Cached per-preview portrait analysis basis so slider drags compose synchronously (< 5 ms). */
    private var retouchBasis: (preview: [UInt16], basis: PortraitBasis?)?
    /** What the current retouch map was made from (the preview's pixel buffer, kept alive, and composed weights). */
    private var retouchFor: (preview: [UInt16], weights: PortraitWeights)?
    /** A Stage 1 analysis is running, and whether another was asked for meanwhile (see scheduleRetouch). */
    /** Small heals skip rebuilding the bloom copies while bloom and film are off; they are made again when one turns on. */
    private var bloomStale = false
    private var retouchAnalyzing = false
    private var retouchAgain = false
    private var blemishTask: Task<Void, Never>?
    /** Heal and retouch runs scheduled and not finished: the tasks themselves stay set after they end. */
    private var pendingRepairs = 0
    /** (x, y, radius, score) per candidate, most obvious first; detected once per photo. */
    private var blemishSpots: [Float]?
    /** What the full-resolution image is healed with now: the automatic spots' count and the healing brush's strokes (`HealSpots.key`). */
    private var healedKey = "0|"
    private var selectedLut: String?
    /** Recently used LUTs, most recent last, so switching back and forth is instant. */
    private var lutCache: [(String, LutData)] = []
    private var image: RawImage?
    /** How the open photo renders besides its params, and the local tone map that follows from it. */
    private var context = RenderContext()
    private var localTone: LocalToneMap?
    private var params = DevelopParams()
    private var viewWidth = 0
    private var viewHeight = 0
    /** The frame the zoomed view keeps around the photo, pixels (ZoomMath's [frame]). */
    private var viewFrame = 0
    /** Painted masks by layer id (see brushRaster). */
    private var brushes: [String: BrushRaster] = [:]
    /** Censor layers' painted coverage by layer id (see censorRaster), and the one a stroke was drawn into last. */
    private var censorRasters: [String: CensorRaster] = [:]
    private var lastCensorRaster: CensorRaster?
    private var guide: BrushGuide?
    private var guideSource: [UInt16]?
    private var tileTask: Task<Void, Never>?
    private var lensCache: (key: [AnyHashable], crop: CropRect, transform: LensTransform)?

    public init(lutCacheSize: Int = 4, lutLoader: ((String) async throws -> LutData)? = nil,
                filmLoader: ((String) async throws -> FilmData)? = nil, onMessage: @escaping (String) -> Void) {
        self.lutCacheSize = lutCacheSize
        self.lutLoader = lutLoader
        self.filmLoader = filmLoader
        self.onMessage = onMessage
    }

    public var hasImage: Bool { image != nil }

    /** True while skin segmentation, healing, portrait retouch, AI denoise or depth estimation is pending or running. */
    public var isHealingOrRetouching: Bool {
        pendingRepairs > 0 || blemish.working || retouchWorking || retouchAnalyzing
            || skin == .computing || aiDenoiseWorking || depthState == .estimating
    }

    /** The open photo, for exports run elsewhere; nil when nothing is open. */
    public var rawImage: RawImage? { image }

    /** ISO of the open photo, 0 if unknown or nothing is open. */
    public var iso: Float { image?.iso ?? 0 }

    /** Cached noise level for the currently open image; cleared when another photo opens or closes. */
    public private(set) var cachedNoise: NoiseLevel?

    /** The open photo's measured noise (see RawImage.measureNoise); cached per photo (~30 ms on first call). */
    public func measureNoise() async -> NoiseLevel {
        if let cachedNoise { return cachedNoise }
        guard let img = image else { return .none }
        let n = await Task.detached(priority: .userInitiated) { img.measureNoise() }.value
        if image === img { cachedNoise = n }
        return n
    }

    /** Whether the open photo carries the camera's own exposure (see AutoTone.cameraMetered). */
    public var cameraMetered: Bool {
        image.map { AutoTone.cameraMetered(make: $0.make, baselineExposure: $0.baselineExposure) } ?? false
    }

    /** Starts skin segmentation immediately (e.g. when the user turns on "Show skin mask"). */
    public func requestSkinMask() {
        ensureSkinMask(force: true)
    }

    /** The skin mask, computed now if it hasn't been (for face metering); nil if there is none or it failed. */
    public func skinMask() async -> SkinMask? {
        ensureSkinMask(force: true)
        await skinTask?.value
        return skin.mask
    }

    /**
     * Decodes [url] and swaps it in. [initialParams] maps the file's as-shot defaults
     * to the params to start with (e.g. carrying edits over from the previous photo).
     * [context]: how the file is decoded and rendered besides the params (RawBoy Camera's own shots).
     * Throws on failure; the previous photo stays open then. [stops]: also when the caller is cancelled, as soon as that can be.
     */
    public func open(_ url: URL, context: RenderContext = RenderContext(), stops: Bool = false,
                     initialParams: (DevelopParams) -> DevelopParams) async throws -> Opened {
        let loaded = try await Self.detached(stops: stops) { try Self.load(url, context) }
        if stops, Task.isCancelled {
            loaded.image.close()
            throw CancellationError()
        }
        return adopt(loaded, initialParams: initialParams)
    }

    /**
     * Decodes [url] with its previews without showing it (web's `prepare`): Auto decodes the next photo ahead this way.
     * Blocking: call off the main thread. Hand the result to [adopt], or close its [Prepared.image] if it isn't needed;
     * until then it holds a second full-resolution image.
     */
    public nonisolated static func prepare(_ url: URL) throws -> Prepared { try load(url, RenderContext()) }

    /** Swaps in a photo made by [prepare] (what [open] does after decoding). */
    public func adopt(_ loaded: Prepared, initialParams: (DevelopParams) -> DevelopParams) -> Opened {
        exitZoom()
        image?.close()
        image = loaded.image
        cachedNoise = nil
        depthTask?.cancel()
        depthTask = nil
        estimatedDepth = nil
        depthState = loaded.image.depth != nil ? .file : .none
        lensInfo = loaded.image.lens
        context = loaded.context
        localTone = LocalToneMap.build(base: loaded.base, strength: loaded.context.localTone)

        let defaults = Self.asShotDefaults(loaded.image)
        preview = loaded.preview
        unhealedPreview = loaded.preview
        base = loaded.base
        bloomSources = loaded.bloom
        flareTask?.cancel()
        flareSource = nil
        bokehTask?.cancel()
        bokehTask = nil
        bokehSource = nil
        retouchTask?.cancel()
        retouchTask = nil
        retouchBasis = nil
        bloomStale = false
        retouchFor = nil
        retouchMap = nil
        retouchWorking = false
        skinTask?.cancel()
        skin = .notComputed
        blemishTask?.cancel()
        blemishSpots = nil
        healedKey = "0|"
        blemish = BlemishState()
        resolvedHealSources = [:]
        brushes.removeAll()
        censorRasters.removeAll()
        lastCensorRaster = nil
        guide = nil
        guideSource = nil
        aiDenoiseWork?.cancel()
        aiDenoiseWork = nil
        aiRunningFor = nil
        aiDenoiseWorking = false
        aiDetail = nil
        aiResult = nil
        params = initialParams(defaults)
        ensureSkinMask()
        if !params.healSpots.isEmpty { scheduleBlemishes(wait: 0) } // restored from a sidecar
        ensureDepthMap() // Portrait blur restored from a sidecar
        ensureBokehSource()
        ensureFlareSource()
        // Camera and exposure (ISO, shutter, aperture, focal length); the decoder's summary if none of it is known.
        let line = loaded.image.shotInfo.line()
        return Opened(description: line.isEmpty ? loaded.image.description : line, defaults: defaults, params: params)
    }

    /** Applies new slider values: starts skin detection / blemish healing and keeps the zoom tile valid. */
    public func setParams(_ newParams: DevelopParams) {
        let before = params
        params = newParams
        let nextW = Self.effectiveRetouchWeights(newParams)
        let prevW = Self.effectiveRetouchWeights(before)
        if newParams.skinRetouch > 0 || newParams.blemishRemoval > 0 || newParams.bumpRemoval > 0 || nextW != nil { ensureSkinMask() }
        if nextW != prevW { scheduleRetouch() }
        if bloomStale && (newParams.bloom > 0 || newParams.film != nil) { refreshBloom() }
        if newParams.blemishRemoval != before.blemishRemoval || newParams.bumpRemoval != before.bumpRemoval || newParams.healSpots != before.healSpots { scheduleBlemishes() }
        ensureFlareSource()
        ensureDepthMap()
        ensureBokehSource()
        if newParams.aiDenoise != before.aiDenoise || newParams.denoise.rounded() != before.denoise.rounded()
            || newParams.effectiveColorDenoise.rounded() != before.effectiveColorDenoise.rounded() {
            scheduleAiDenoise(debounceMs: newParams.aiDenoise != before.aiDenoise ? 0 : 250)
        }
        // A 90 degree turn or a new crop changes the output shape, and a flip moves the content, so the zoom position
        // no longer applies.
        let flipChanged = newParams.flipHorizontal != before.flipHorizontal || newParams.flipVertical != before.flipVertical
        if newParams.rotation != before.rotation || newParams.crop != before.crop || flipChanged { exitZoom() } else { recheckZoomTile() }
    }

    /** Estimates a depth map once Portrait blur is raised on a photo that has none of its own ([DepthEstimator]). */
    private func ensureDepthMap(_ p: DevelopParams? = nil) {
        guard let img = image, let small = base, depthState == .none, DepthEstimator.isAvailable,
              (p ?? params).depthBlur > 0 else { return }
        depthState = .estimating
        depthTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try DepthEstimator.estimate(small) }
            }.value
            guard image === img, !Task.isCancelled else { return }
            switch result {
            case .success(let map):
                estimatedDepth = map
                depthState = .estimated
                ensureBokehSource()
                onDepthEstimated?(min(max(map.focusDepth, 0), 1) * 100)
            case .failure(let error):
                onMessage("Depth estimate failed: \(error.localizedDescription)")
                depthState = .failed
            }
        }
    }

    /** Starts making the anamorphic flare's source once the flare is on (see FlareSource). */
    private func ensureFlareSource(_ p: DevelopParams? = nil) {
        guard let img = image, flareSource == nil, flareTask == nil, (p ?? params).anamorphic > 0 else { return }
        flareTask = Task {
            let source = await Task.detached(priority: .userInitiated) {
                FlareSource.make(img.createPreview(maxDimension: FlareSource.sourceMaxDimension, boostHighlights: true))
            }.value
            flareTask = nil
            guard image === img else { ensureFlareSource(); return }
            flareSource = source
        }
    }

    /** [p] asks for lens blur: a mask layer's, or Portrait blur on a photo with a depth map. */
    private nonisolated static func blurs(_ p: DevelopParams, depth: Bool) -> Bool {
        p.masks.contains(where: { $0.enabled && $0.adjust.lensBlur > 0 }) || (depth && p.depthBlur > 0)
    }

    /** Starts making the lens blur's source copy once a mask layer of [p] or Portrait blur blurs (see BokehTexture). */
    private func ensureBokehSource(_ p: DevelopParams? = nil) {
        guard let img = image, bokehSource == nil, bokehTask == nil,
              Self.blurs(p ?? params, depth: depthMap != nil) else { return }
        bokehTask = Task {
            let source = await Task.detached(priority: .userInitiated) {
                img.createPreview(maxDimension: BokehTexture.sourceMaxDimension)
            }.value
            bokehTask = nil
            guard image === img else { ensureBokehSource(); return }
            bokehSource = source
        }
    }

    /** What the Halation effect takes its light from (FilmHalo.source), and the preview's pixels it was made of: a healed preview makes it anew. */
    private var madeHalo: (of: [UInt16], source: PreviewImage)?

    private func haloSource(clip: Float, display: Bool) -> PreviewImage? {
        guard let preview else {
            madeHalo = nil
            return nil
        }
        if let madeHalo, madeHalo.of.withUnsafeBufferPointer({ $0.baseAddress }) == preview.pixels.withUnsafeBufferPointer({ $0.baseAddress }) {
            return madeHalo.source
        }
        let source = FilmHalo.source(preview, clip: clip, display: display)
        madeHalo = (preview.pixels, source)
        return source
    }

    /** The retouch of single faces, made by RawBoy Camera's editor from the photo's preview: drawn and exported in place of Portrait retouch. */
    public var faceMap: RetouchMap?

    /** Uniforms for [p] with this photo's current textures; [maskView]: the layer whose mask is shown in red, [censorView]: the censor layers' cover is. */
    public func shaderParams(_ p: DevelopParams, defaults: DevelopParams, lut: LutData? = nil, useSelectedLut: Bool = true,
                             maskView: String? = nil, film: FilmData? = nil, retouch: RetouchMap? = nil,
                             checkView: Int = 0, censorView: Bool = false, colorView: (layer: String?, index: Int)? = nil) -> ShaderParams {
        let p = EditSections.effective(p, defaults: defaults)
        let s = ShaderParams.from(p, asShot: defaults, lut: lut ?? (useSelectedLut ? lutData : nil), lens: lensFor(p), base: base,
                          bloomSources: bloomSources, skinMask: skin.mask, grainSizeScale: context.grainSizeScale,
                          grainStrength: context.grainStrength, maskView: maskView,
                          brushFor: { [unowned self] in self.brushRaster($0) }, film: film ?? (useSelectedLut ? filmData : nil),
                          flareSource: flareSource, bokehSource: bokehSource, retouchMap: faceMap ?? retouch ?? retouchMap,
                          depthMap: depthMap, checkView: checkView, censorFor: { [unowned self] in self.censorRaster($0) },
                          censorSource: preview, censorView: censorView, colorView: colorView)
        s.localTone = localTone
        if p.filmHalo > 0 || p.extremeHalation { s.haloSource = haloSource(clip: defaults.clipLevel, display: defaults.displaySource) }
        return s
    }

    /**
     * AI denoise on the 100% view's tile, as an export tile gets it: wavelet (Luma/Colour) denoise, the network on its
     * output, Strength blending the two into [aiDetail] (marked `preDenoised`, so the renderer skips its own wavelet pass
     * and keeps the shader's chroma stages: Strength 0 = the render without AI). One result is kept per tile + Luma +
     * Colour; a Luma/Colour change re-runs the network after [debounceMs].
     */
    private func scheduleAiDenoise(debounceMs: UInt64 = 0) {
        aiBlendGeneration &+= 1  // a blend still running for an older Strength or tile is dropped
        guard AiDenoiser.isAvailable, params.aiDenoise > 0, let tile = detail else {
            aiDenoiseWork?.cancel()
            aiDenoiseWork = nil
            aiRunningFor = nil
            aiDenoiseWorking = false
            aiDetail = nil
            aiResult = nil
            return
        }
        let luma = Float(params.denoise.rounded()) / 100
        let color = Float(params.effectiveColorDenoise.rounded()) / 100
        let key = "\(luma)|\(color)"
        if let r = aiResult, r.texture === tile.texture, r.key == key {
            // Blend and upload off the main thread: a Strength drag at 100% sends one per step.
            let generation = aiBlendGeneration, strength = params.aiDenoise, rect = tile.rect
            Task.detached(priority: .userInitiated) { [weak self] in
                let blended = Self.makeDetailTile(rect: rect, pixels: AiDenoiser.blendHalfRgb(r.base, r.ai, strength: strength),
                                                  preDenoised: r.pre)
                await MainActor.run {
                    guard let self, self.aiBlendGeneration == generation else { return }
                    self.aiDetail = blended
                }
            }
            return
        }
        aiDetail = nil
        if let running = aiRunningFor, running.texture === tile.texture, running.key == key { return }  // Strength moved meanwhile
        aiResult = nil
        aiDenoiseWork?.cancel()
        aiRunningFor = (tile.texture, key)
        aiDenoiseWorking = true
        let img = image
        let work = Task.detached(priority: .userInitiated) { () async throws -> AiResult in
            if debounceMs > 0 { try await Task.sleep(nanoseconds: debounceMs * 1_000_000) }
            let base = WaveletDenoise.denoiseHalfRgb(tile.pixels, width: tile.rect.width, height: tile.rect.height, pixelScale: 1,
                                                     denoise: luma, colorDenoise: color)
            let ai = try AiDenoiser.denoise(base, width: tile.rect.width, height: tile.rect.height)
            return AiResult(texture: tile.texture, key: key, base: base, ai: ai, pre: WaveletDenoise.active(luma, color))
        }
        aiDenoiseWork = work
        Task { [weak self] in
            let result = await work.result
            guard let self, self.aiDenoiseWork == work else { return }
            self.aiDenoiseWork = nil
            self.aiRunningFor = nil
            self.aiDenoiseWorking = false
            guard self.image === img else { return }
            switch result {
            case .success(let r):
                self.aiResult = r
                self.scheduleAiDenoise()  // blends it if the tile and the sliders still match, else starts again
            case .failure(let error):
                if !(error is CancellationError) { self.onMessage("AI denoise failed: \(error.localizedDescription)") }
            }
        }
    }

    /** The network's result for one tile at one Luma/Colour setting; [pre]: [base] went through the wavelet pre-pass. */
    private struct AiResult: @unchecked Sendable {
        let texture: MTLTexture
        let key: String
        let base: [UInt16]
        let ai: [UInt16]
        let pre: Bool
    }

    nonisolated private static func makeDetailTile(rect: PixelRect, pixels: [UInt16], preDenoised: Bool) -> DetailTile {
        let tex = pixels.withUnsafeBufferPointer {
            DevelopTextures.halfRgbTexture(rect.width, rect.height, $0.baseAddress!)
        }
        return DetailTile(rect: rect, pixels: pixels, texture: tex, preDenoised: preDenoised)
    }

    /** The photo's portrait depth map (RawBoy Camera DNG), or nil: the Portrait blur controls need one. */
    public var depthMap: DepthMap? { image?.depth ?? estimatedDepth }

    /**
     * The painted mask of [layer] brought up to its strokes (incrementally while a stroke grows), or nil without
     * strokes. Rasters are the preview's size and live as long as the photo.
     */
    public func brushRaster(_ layer: MaskLayer) -> BrushRaster? {
        guard let preview, !layer.strokes.isEmpty else {
            brushes[layer.id] = nil
            return nil
        }
        var r = brushes[layer.id]
        if r == nil || r!.width != preview.width || r!.height != preview.height {
            r = BrushRaster(width: preview.width, height: preview.height) { [unowned self] in
                MainActor.assumeIsolated { self.brushGuide(preview) }
            }
            brushes[layer.id] = r
        }
        r!.sync(layer.strokes)
        return r
    }

    /** Forgets a deleted layer's painted mask. */
    public func dropBrush(_ layerId: String) {
        brushes[layerId] = nil
        censorRasters[layerId] = nil
    }

    /**
     * The painted coverage of censor [layer] brought up to its strokes (only the changed spans while a stroke grows), or
     * nil without strokes. The preview's size, as brushRaster's.
     */
    private func censorRaster(_ layer: CensorLayer) -> CensorRaster? {
        guard let preview, !layer.strokes.isEmpty else {
            censorRasters[layer.id] = nil
            return nil
        }
        let r: CensorRaster
        if let kept = censorRasters[layer.id], kept.width == preview.width, kept.height == preview.height {
            r = kept
        } else {
            r = CensorRaster(width: preview.width, height: preview.height)
            censorRasters[layer.id] = r
        }
        let before = r.version
        r.sync(layer.strokes)
        if r.version != before {
            // Only the layer being painted needs its work buffers.
            if let last = lastCensorRaster, last !== r { last.rest() }
            lastCensorRaster = r
        }
        return r
    }

    /**
     * Censor layers' coverage rasterised on [image] (a whole-image copy) for a develop outside a session: Auto's
     * thumbnails and cached preview.
     */
    public nonisolated static func censorLookup(_ image: PreviewImage, _ layers: [CensorLayer]) -> (CensorLayer) -> CensorRaster? {
        var rasters: [String: CensorRaster] = [:]
        for l in layers where l.enabled && !l.strokes.isEmpty {
            let r = CensorRaster(width: image.width, height: image.height)
            r.sync(l.strokes)
            r.rest()
            rasters[l.id] = r
        }
        return { rasters[$0.id] }
    }

    /** Auto mask guide, made from the preview the first time an Auto mask stroke needs it (blemish healing replaces the preview). */
    private func brushGuide(_ preview: PreviewImage) -> BrushGuide {
        let sameSource = guideSource.map { $0.withUnsafeBufferPointer { $0.baseAddress } == preview.pixels.withUnsafeBufferPointer { $0.baseAddress } } ?? false
        if let guide, sameSource { return guide }
        let g = BrushGuide.of(preview)
        guide = g
        guideSource = preview.pixels
        return g
    }

    public func setViewSize(_ width: Int, _ height: Int, frame: Int = 0) {
        viewWidth = width
        viewHeight = height
        viewFrame = frame
        if let c = zoomCenter { setZoomCenter(c.0, c.1) }
    }

    /** Fit-view position -> full-resolution output pixel, or nil outside the photo. */
    public func fitToImage(_ viewX: Float, _ viewY: Float, frameWidth: Int) -> (Float, Float)? {
        guard image != nil, viewWidth > 0, viewHeight > 0 else { return nil }
        let lens = lensFor(params)
        return ZoomMath.fitToImage(px: viewX, py: viewY, viewW: viewWidth, viewH: viewHeight, imgW: lens.outputWidth,
                                   imgH: lens.outputHeight, frame: frameWidth)
    }

    /**
     * White balance picker at a point of the preview (fit or 100% view; [frameWidth] as for [fitToImage]): the decoded
     * pixels shown there, found through crop, rotation and lens correction, averaged before any develop step.
     * Nil when the point is outside the photo or nothing is open.
     */
    public func pickWhite(_ viewX: Float, _ viewY: Float, frameWidth: Int, defaults: DevelopParams) async -> WhitePicker.Pick? {
        guard let img = image, viewWidth > 0, viewHeight > 0 else { return nil }
        let lens = lensFor(params)
        let w = lens.outputWidth
        let h = lens.outputHeight
        let r: [Float]
        if let z = zoomCenter {
            r = ZoomMath.zoomedRect(cx: z.0, cy: z.1, viewW: viewWidth, viewH: viewHeight, imgW: w, imgH: h,
                                    scale: zoomScale, frame: viewFrame)
        } else {
            r = ZoomMath.fitRect(viewW: viewWidth, viewH: viewHeight, imgW: w, imgH: h, frame: frameWidth)
        }
        let outX = (viewX - r[0]) / r[2] * Float(w)
        let outY = (viewY - r[1]) / r[3] * Float(h)
        guard outX >= 0, outX <= Float(w), outY >= 0, outY <= Float(h) else { return nil }
        let src = lens.source(Double(outX), Double(outY))
        if lens.clipFrame && (src[0] < 0 || src[1] < 0 || src[0] > Double(img.width) || src[1] > Double(img.height)) { return nil }
        let b = WhitePicker.box(Float(src[0]), Float(src[1]), img.width, img.height)
        let kelvin = defaults.temperature
        let tint = defaults.tint
        return await Task.detached(priority: .userInitiated) { () -> WhitePicker.Pick? in
            let bw = b.x1 - b.x0
            let bh = b.y1 - b.y0
            var halves = [UInt16](repeating: 0, count: bw * bh * 3)
            // Closed meanwhile (the photo changed): no pick rather than one from blank pixels.
            guard img.copyTile(x: b.x0, y: b.y0, w: bw, h: bh, out: &halves) else { return nil }
            let rgb = halves.map { Float(Float16(bitPattern: $0)) }
            return WhitePicker.pick(rgb, asShotKelvin: kelvin, asShotTint: tint)
        }.value
    }

    /**
     * Auto white balance for an area of the photo ([rect], fractions 0..1 of the visible output picture): the
     * temperature and tint that render its unclipped pixels neutral grey. Nil with no photo or an empty area.
     */
    public func autoWhite(_ rect: CropRect, defaults: DevelopParams) -> WhitePicker.Pick? {
        guard let img = image, let base else { return nil }
        return WhitePicker.area(base: base, imageWidth: img.width, imageHeight: img.height, lens: lensFor(params), rect: rect,
                                asShotKelvin: defaults.temperature, asShotTint: defaults.tint)
    }

    /** Double tap: zoom to 100% at the tapped point of the fit view, or back out. */
    public func toggleZoom(_ viewX: Float, _ viewY: Float, frameWidth: Int) {
        guard image != nil else { return }
        if zoomCenter != nil {
            exitZoom()
            return
        }
        guard let p = fitToImage(viewX, viewY, frameWidth: frameWidth) else { return }
        setZoomCenter(p.0, p.1, scale: 1)
    }

    /**
     * Pinch: scales the view by [factor] keeping the photo point under ([viewX], [viewY]) in place, from the fit view
     * up to ZoomMath.maxScale and down to ZoomMath.minOut times the fit scale. Passing 100% or the fit view stops there once. Port of
     * Android's PhotoSession.zoomBy.
     */
    public func zoomBy(_ viewX: Float, _ viewY: Float, factor: Float, frameWidth: Int) {
        let vw = viewWidth
        let vh = viewHeight
        guard image != nil, vw > 0, vh > 0 else { return }
        let lens = lensFor(params)
        guard let to = ZoomMath.pinched(zoomCenter, scale: zoomScale, viewX: viewX, viewY: viewY, factor: factor, viewW: vw, viewH: vh,
                                        imgW: lens.outputWidth, imgH: lens.outputHeight, frame: frameWidth, zoomFrame: viewFrame) else { return }
        setZoom(to.center, scale: to.scale)
    }

    /**
     * Shows [center] (full-resolution output pixels) at [scale], or the fit view for nil: for a view that does its own
     * zooming (RawBoy Camera's editor, whose photo is on screen before its raw is decoded) and wants the tiles.
     */
    public func setZoom(_ center: (Float, Float)?, scale: Float) {
        if let center { setZoomCenter(center.0, center.1, scale: scale) } else { exitZoom() }
    }

    /** Drag in the zoomed view, in view pixels. */
    public func pan(_ dx: Float, _ dy: Float) {
        guard let c = zoomCenter else { return }
        let s = zoomScale
        setZoomCenter(c.0 - dx / s, c.1 - dy / s)
    }

    public func exitZoom() {
        tileTask?.cancel()
        tileTask = nil
        zoomCenter = nil
        zoomScale = 1
        detail = nil
    }

    private func setZoomCenter(_ cx: Float, _ cy: Float, scale: Float? = nil) {
        guard let img = image else { return }
        let s = scale ?? zoomScale
        let lens = lensFor(params)
        let c = ZoomMath.clampCenter(cx: cx, cy: cy, viewW: viewWidth, viewH: viewHeight, imgW: lens.outputWidth,
                                     imgH: lens.outputHeight, scale: s, frame: viewFrame)
        if zoomScale != s { zoomScale = s }
        zoomCenter = c
        ensureDetail(img, c)
    }

    /** Loads a new tile only when the visible region leaves the current one (none while the preview is enough). */
    private func ensureDetail(_ img: RawImage, _ c: (Float, Float)) {
        if tileTask != nil { return }
        if let preview, ZoomMath.previewSuffices(zoomScale, previewWidth: preview.width, fullWidth: preview.fullWidth) {
            return
        }
        let lens = lensFor(params)
        let view = ZoomMath.viewRect(cx: c.0, cy: c.1, viewW: viewWidth, viewH: viewHeight, imgW: lens.outputWidth,
                                     imgH: lens.outputHeight, scale: zoomScale, frame: viewFrame)
        // Source pixels the view needs, through rotation and lens geometry, plus the denoise halo.
        let needed = lens.sourceBounds(view, margin: spatialMargin(params))
        if let current = detail, current.rect.contains(needed) { return }

        let rect = ZoomMath.tileAround(needed, imgW: img.width, imgH: img.height)
        tileTask = Task {
            let tile = await Task.detached(priority: .userInitiated) { img.createTile(rect) }.value
            tileTask = nil
            guard !Task.isCancelled, image === img, zoomCenter != nil, let tile else { return }
            detail = tile
            // The user may have panned past this tile while it loaded.
            if let c = zoomCenter { ensureDetail(img, c) }
        }
    }

    /** Lens geometry changes can move the view's source outside the loaded tile. */
    private func recheckZoomTile() {
        guard let img = image, let c = zoomCenter else { return }
        ensureDetail(img, c)
    }

    /** Runs skin segmentation once per photo, when Skin retouch is first non-zero (or when [force]d). */
    private func ensureSkinMask(force: Bool = false) {
        let p = params
        if (!force && p.skinRetouch <= 0 && p.blemishRemoval <= 0 && p.bumpRemoval <= 0 && Self.effectiveRetouchWeights(p) == nil) || skin != .notComputed { return }
        guard let img = image, let base else { return }
        skin = .computing
        skinTask = Task {
            do {
                let mask = try await Task.detached(priority: .userInitiated) {
                    #if canImport(MediaPipeTasksVision)
                    let source = base
                    #else
                    // Vision finds faces better on a bigger copy than the 512 px base.
                    let source = img.createPreview(maxDimension: SkinSegmenter.preferredDimension)
                    #endif
                    return try SkinSegmenter.segment(source, fullWidth: img.width, fullHeight: img.height)
                }.value
                guard image === img, !Task.isCancelled else { return }
                skin = .ready(mask)
            } catch {
                // Fail softly, never crash: the photo is treated as having no face.
                guard image === img, !Task.isCancelled else { return }
                onMessage("Skin detection failed: \(error.localizedDescription)")
                skin = .failed
            }
            recheckZoomTile()  // the skin smoothing radius widens the tiles the view needs
            scheduleBlemishes()
            scheduleRetouch(wait: 0)
        }
    }

    /**
     * Heals what the open params ask for (healing brush strokes, Blemish removal) and waits for it: a photo opened only to
     * export (Auto's batch, with RawBoy edits) never had a slider move to start it.
     */
    public func healNow() async {
        guard params.blemishRemoval > 0 || params.bumpRemoval > 0 || !params.healSpots.isEmpty else { return }
        if params.blemishRemoval > 0 || params.bumpRemoval > 0 {
            ensureSkinMask()
            await skinTask?.value
        }
        scheduleBlemishes(wait: 0)
        await blemishTask?.value
    }

    /**
     * Heals the user's retouch strokes (and any automatic spots/bumps) incrementally ~100 ms after edits settle,
     * patching only the dirty rectangle of the previews and 100% zoom tile instead of rebuilding the whole image.
     */
    private func scheduleBlemishes(wait: UInt64 = 100_000_000) {
        // Runs wait for the one before: each patches the previews it finds after healing, so starting before the
        // previous run stored its patched previews would put that run's area back to unhealed pixels.
        let previous = blemishTask
        blemishTask?.cancel()
        pendingRepairs += 1
        blemishTask = Task {
            defer { repairEnded() }
            await previous?.value
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            guard !Task.isCancelled, let img = image else { return }
            let spotLevel = params.blemishRemoval
            let bumpLevel = params.bumpRemoval
            let brush = params.healSpots
            let skinMask = skin.mask
            var wanted: [Float] = []
            if spotLevel > 0 || bumpLevel > 0 {
                if let mask = skinMask, mask.hasSkin {
                    let spots: [Float]
                    if let known = blemishSpots {
                        spots = known
                    } else {
                        blemish.working = true
                        spots = await Task.detached(priority: .userInitiated) { img.detectBlemishes(mask) }.value
                        guard !Task.isCancelled else { return }
                        blemishSpots = spots
                    }
                    wanted = blemishesToHeal(spots, level: spotLevel, bumpLevel: bumpLevel)
                } else if brush.isEmpty {
                    return  // runs again when the mask is ready
                }
            }
            let count = wanted.count / 4
            var bumps = 0
            for i in 0..<count where wanted[i * 4 + 2] < 0 { bumps += 1 }
            let key = "\(count - bumps)|\(bumps)|\(HealSpots.key(brush))"
            if key == healedKey {
                blemish.working = false
                return
            }
            let packed = HealSpots.packStrokes(brush, width: img.width, height: img.height)
            let curPreview = preview
            let curBase = base
            let curBloom = bloomSources
            let curDetail = detail
            let hasBloom = params.bloom > 0 || params.film != nil || curBloom == nil
            blemish.working = true
            // Not cancelled midway: the full-resolution image and its previews must stay in step.
            let rebuilt = await Task.detached(priority: .userInitiated) {
                let res = img.syncHeal(wanted, packedStrokes: packed, strokeCount: brush.count, skin: skinMask)
                guard let dirty = res.dirty else {
                    return (dirty: false, preview: curPreview, base: curBase, bloom: curBloom, rebuiltBloom: false,
                            detail: curDetail, resolved: res.resolvedSources)
                }
                let small = dirty.width * dirty.height < (img.width * img.height * 45) / 100
                let nextPreview = (small ? curPreview.map { img.patchPreview($0, dirty: dirty) } : nil)
                    ?? img.createPreview(maxDimension: Self.previewMaxDimension)
                let nextBase = (small ? curBase.map { img.patchPreview($0, dirty: dirty) } : nil)
                    ?? img.createPreview(maxDimension: Self.baseMaxDimension)
                let nextBloom = (!small || hasBloom) ? Self.bloomSourcesOf(img) : curBloom
                var nextDetail = curDetail
                if let d = curDetail, Self.rectsOverlap(d.rect, dirty) {
                    // Nil only when the image was closed meanwhile; the result is dropped below then.
                    if let t = img.createTile(d.rect) { nextDetail = t }
                }
                return (dirty: true, preview: Optional(nextPreview), base: Optional(nextBase), bloom: nextBloom,
                        rebuiltBloom: !small || hasBloom, detail: nextDetail, resolved: res.resolvedSources)
            }.value
            guard image === img else { return }
            healedKey = key
            var resolvedMap: [String: [Float]] = [:]
            for i in 0..<min(brush.count, rebuilt.resolved.count) {
                resolvedMap[brush[i].id] = rebuilt.resolved[i]
            }
            resolvedHealSources = resolvedMap
            if rebuilt.dirty {
                bloomStale = !rebuilt.rebuiltBloom
                preview = rebuilt.preview
                base = rebuilt.base
                bloomSources = rebuilt.bloom
                flareTask?.cancel()
                flareTask = nil
                flareSource = nil
                bokehTask?.cancel()
                bokehTask = nil
                bokehSource = nil  // made again from the healed image
                ensureFlareSource()
                ensureBokehSource()
                detail = rebuilt.detail
                scheduleRetouch(wait: 0)  // the healed preview changes what's left to retouch
                recheckZoomTile()
            }
            blemish = BlemishState(working: false, healed: count, detected: (blemishSpots?.count ?? 0) / 4)
        }
    }

    /** A cancelled or unneeded run changes nothing published, so whoever watches [isHealingOrRetouching] is told here. */
    private func repairEnded() {
        pendingRepairs -= 1
        if pendingRepairs == 0 { objectWillChange.send() }
    }

    /** Makes the bloom copies again from the healed image (see bloomStale), after any heal run in flight. */
    private func refreshBloom() {
        bloomStale = false
        let previous = blemishTask
        guard let img = image else { return }
        Task {
            await previous?.value
            let bloom = await Task.detached(priority: .userInitiated) { Self.bloomSourcesOf(img) }.value
            if image === img { bloomSources = bloom }
        }
    }

    private nonisolated static func rectsOverlap(_ a: PixelRect, _ b: PixelRect) -> Bool {
        a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y
    }

    /**
     * Effective Portrait retouch weights to compose. With modular sliders set, those (mask layers scale that map). With
     * the master slider only, the master mix at max(master, strongest mask layer), as the single-strength map was made
     * before, so a layer stronger than the global slider still gets its own strength (see PortraitRetouch.skinFix).
     */
    static func effectiveRetouchWeights(_ p: DevelopParams) -> PortraitWeights? {
        if PortraitRetouch.hasModular(p) { return PortraitWeights.of(p) }
        let s = max(p.portraitRetouch, Masks.maxLayerRetouch(p.masks))
        return s > 0 ? PortraitWeights.fromMaster(s) : nil
    }

    /** [basis] composed at [w], with the reference strength [p] needs: 100 for modular weights, else the master's. */
    static func composeFor(_ basis: PortraitBasis, _ w: PortraitWeights, _ p: DevelopParams) -> RetouchMap {
        let m = PortraitRetouch.compose(basis, weights: w)
        let strength: Float = PortraitRetouch.hasModular(p) ? 100 : w.blemishes
        return RetouchMap(width: m.width, height: m.height, data: m.data, strength: strength)
    }

    private static func samePixels(_ a: [UInt16], _ b: [UInt16]) -> Bool {
        a.withUnsafeBufferPointer { $0.baseAddress } == b.withUnsafeBufferPointer { $0.baseAddress }
    }

    /**
     * Composes the Portrait retouch map for the current modular weights.
     * Once Stage 1 [PortraitBasis] is cached for the current preview, every slider move composes synchronously (< 5 ms)
     * with zero debounce; only the initial per-photo analysis runs off the main actor.
     */
    private func scheduleRetouch(wait: UInt64 = 0) {
        guard let img = image, let preview, let weights = Self.effectiveRetouchWeights(params), let mask = skin.mask else { return }
        if let f = retouchFor, f.weights == weights, Self.samePixels(f.preview, preview.pixels) { return }

        // Fast path: cached basis for this preview -> synchronous real-time composition!
        if let cached = retouchBasis, Self.samePixels(cached.preview, preview.pixels) {
            retouchTask?.cancel()
            retouchTask = nil
            retouchMap = cached.basis.map { Self.composeFor($0, weights, params) }
            retouchFor = (preview.pixels, weights)
            retouchWorking = false
            return
        }

        // Slow path (once per photo or after healing updates preview): analyze off-thread, then compose latest weights.
        // One analysis at a time: cancelling a task doesn't stop its detached analysis, so slider events (no debounce)
        // and heals started one each in parallel. A request meanwhile marks retouchAgain; the running one re-checks.
        if retouchAnalyzing {
            retouchAgain = true
            return
        }
        retouchTask?.cancel()
        pendingRepairs += 1
        retouchTask = Task {
            defer { repairEnded() }
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            guard !Task.isCancelled, image === img, let curPreview = self.preview,
                  Self.samePixels(curPreview.pixels, preview.pixels) else { return }
            retouchWorking = true
            retouchAnalyzing = true
            retouchAgain = false
            let basis = await Task.detached(priority: .userInitiated) { PortraitRetouch.analyze(preview, mask) }.value
            retouchAnalyzing = false
            defer {
                if retouchAgain {
                    retouchAgain = false
                    scheduleRetouch(wait: 0)
                }
            }
            guard image === img, let nowPreview = self.preview, Self.samePixels(nowPreview.pixels, preview.pixels) else { return }
            retouchBasis = (preview.pixels, basis)
            guard let latest = Self.effectiveRetouchWeights(params) else {
                retouchWorking = false
                return
            }
            retouchMap = basis.map { Self.composeFor($0, latest, params) }
            retouchFor = (preview.pixels, latest)
            retouchWorking = false
        }
    }

    /** The Portrait retouch map for exporting [p]: the current one if it fits, else composed from cached basis or built now. */
    private func retouchMapFor(_ p: DevelopParams) async -> RetouchMap? {
        guard let weights = Self.effectiveRetouchWeights(p), let mask = await skinMask(), mask.hasSkin, let preview else { return nil }
        if let f = retouchFor, f.weights == weights, Self.samePixels(f.preview, preview.pixels) {
            return retouchMap
        }
        if let cached = retouchBasis, Self.samePixels(cached.preview, preview.pixels) {
            return cached.basis.map { Self.composeFor($0, weights, p) }
        }
        let strength: Float = PortraitRetouch.hasModular(p) ? 100 : weights.blemishes
        let map = await Task.detached(priority: .userInitiated) { PortraitRetouch.buildMap(preview, mask, weights: weights) }.value
        return map.map { RetouchMap(width: $0.width, height: $0.height, data: $0.data, strength: strength) }
    }

    /** Source pixels needed around a region for the spatial effects (see ShaderParams.spatialMargin). */
    private func spatialMargin(_ params: DevelopParams) -> Int {
        var retouch = 0
        if params.skinRetouch > 0, let mask = skin.mask, mask.hasSkin { retouch = Int(mask.sigmaPx * 2.4) + 4 }
        let wide = ShaderParams.wideDenoise(max(params.denoise, params.effectiveColorDenoise)) > 0 ? ShaderParams.wideDenoiseMargin : 0
        let prePass = max(params.denoise, params.effectiveColorDenoise) > 0 ? WaveletDenoise.margin : 0
        // AI denoise runs on the tile itself first (scheduleAiDenoise), so its reach adds to the rest.
        let ai = params.aiDenoise > 0 ? AiDenoiser.margin : 0
        return max(ZoomMath.halo, retouch, wide) + prePass + ai
    }

    /** The open photo's EXIF (camera, lens, focal length, aperture), nil with no photo. */
    public var metadata: PhotoMetadata? { image?.metadata }

    /**
     * Puts a Lensfun profile (distortion/CA warp, vignette) in place of the file's own, or takes it off again (nil). The
     * file's shading stays; [label] names the profile in the Lens tab. Opening another photo clears it.
     */
    public func setLensfun(_ profile: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)?) {
        guard let img = image else { return }
        if profile == nil && lensInfo === img.lens { return }
        lensInfo = profile.map { img.lens.withLensfun(warp: $0.warp, vignette: $0.vignette, label: $0.label) } ?? img.lens
        recheckZoomTile()
    }

    /** What lens geometry depends on, the crop aside. */
    nonisolated static func lensKey(_ info: LensInfo, _ params: DevelopParams) -> [AnyHashable] {
        [
            ObjectIdentifier(info), params.lensProfile, params.lensDistortion, params.lensAnamorphic, params.lensCrop,
            params.lensFisheye, params.lensFisheyeFov, params.lensFisheyeAuto, info.fisheyeCircle?.radius, info.fisheyeCircle?.offsetX, info.fisheyeCircle?.offsetY, params.lensFisheyeCircle, params.lensFisheyeX, params.lensFisheyeY,
            params.caRed, params.caBlue, params.vignetteAmount,
            params.vignetteMidpoint, params.rotation, params.flipHorizontal, params.flipVertical, params.straighten, params.perspectiveVertical, params.perspectiveHorizontal, params.scale,
        ]
    }

    /** Lens geometry for [params] on the current image; cached while the lens sliders are unchanged. */
    public func lensFor(_ params: DevelopParams) -> LensTransform {
        let info = lensInfo
        let key = Self.lensKey(info, params)
        let crop = params.crop
        if let c = lensCache {
            if c.key == key && c.crop == crop { return c.transform }
            // Only the crop changed: the auto scale is computed on the full frame, so reuse it.
            if c.key == key {
                let t = LensTransform(info: info, params: params, knownZoom: c.transform.zoom)
                lensCache = (key, crop, t)
                return t
            }
        }
        let t = LensTransform(info: info, params: params)
        lensCache = (key, crop, t)
        return t
    }

    /**
     * Shows LUT [id] (nil = none) once it is loaded. On failure [onError] runs, unless
     * another LUT was selected meanwhile.
     */
    public func selectLut(_ id: String?, onError: @escaping (String) -> Void) {
        if id == selectedLut && (id == nil || lutData?.id == id) { return }  // already shown
        selectedLut = id
        guard let id else { return }
        Task {
            do {
                let data = try await loadLut(id)
                if selectedLut == id { lutData = data }
            } catch {
                if selectedLut == id { onError("Could not load LUT: \(error.localizedDescription)") }
            }
        }
    }

    /** Shows film stock [id] (nil = none) once it is loaded, as [selectLut]. Needs a filmLoader. */
    public func selectFilm(_ id: String?, onError: @escaping (String) -> Void) {
        if id == selectedFilm && (id == nil || filmData?.stock.id == id) { return }
        selectedFilm = id
        guard let id, let filmLoader else { return }
        Task {
            do {
                let data = try await filmLoader(id)
                if selectedFilm == id { filmData = data }
            } catch {
                if selectedFilm == id { onError("Could not load film: \(error.localizedDescription)") }
            }
        }
    }

    public func loadLut(_ id: String) async throws -> LutData {
        if let lutLoader { return try await lutLoader(id) }
        if let i = lutCache.firstIndex(where: { $0.0 == id }) {
            let hit = lutCache.remove(at: i)
            lutCache.append(hit)
            return hit.1
        }
        let data = try await Task.detached(priority: .userInitiated) { try LutLoader.load(id) }.value
        lutCache.removeAll { $0.0 == id }
        lutCache.append((id, data))
        if lutCache.count > lutCacheSize { lutCache.removeFirst() }
        return data
    }

    /**
     * Develops the full-resolution photo with [p] and writes it into [directory]; returns the file (iOS: move it to Photos next).
     * [stops]: cancelled, it ends at the next tile with a CancellationError; otherwise the file is finished all the same.
     */
    public func export(_ p: DevelopParams, defaults: DevelopParams, sourceName: String, settings: ExportSettings,
                       naming: OutputNaming = OutputNaming(), directory: URL = ProcessScratch.temporary, stops: Bool = false,
                       onProgress: @escaping @Sendable (Float) -> Void) async throws -> URL {
        let (img, params) = try await exportParams(p, defaults: defaults)
        return try await Self.detached(stops: stops) {
            let exporter = Exporter()
            if stops { exporter.stopped = { Task.isCancelled } }
            return try exporter.export(img, sourceName: sourceName, params: params, settings: settings, naming: naming,
                                       directory: directory, onProgress: onProgress)
        }
    }

    /** Part of the picture [export] would write, to weigh its file in any format (ExportSample). Cancelled, it stops. */
    public func exportSample(_ p: DevelopParams, defaults: DevelopParams, settings: ExportSettings) async throws -> ExportSample {
        let (img, params) = try await exportParams(p, defaults: defaults)
        return try await Self.detached(stops: true) {
            let exporter = Exporter()
            exporter.stopped = { Task.isCancelled }
            return try exporter.sample(img, params: params, settings: settings)
        }
    }

    /**
     * Full-pipeline rendered sRGB CGImage (with healing, retouch, Censor, AI denoise, masks, lens blur, LUT/film) at
     * most [maxLongSide] pixels on the long side. Throws if skin segmentation failed while auto-healing or retouch is
     * active so no picture is returned with healing or retouch silently missing.
     */
    public func renderLookCGImage(_ p: DevelopParams, defaults: DevelopParams, maxLongSide: Int,
                                  stops: Bool = true) async throws -> CGImage {
        let effective = EditSections.effective(p, defaults: defaults)
        let needsSkin = effective.blemishRemoval > 0 || effective.bumpRemoval > 0 || effective.skinRetouch > 0
            || Self.effectiveRetouchWeights(effective) != nil
        let (img, shader) = try await exportParams(p, defaults: defaults)
        if needsSkin, case .failed = skin {
            throw RawImageError(message: "Skin detection failed while preparing healing or portrait retouch.")
        }
        return try await Self.detached(stops: stops) {
            let exporter = Exporter()
            if stops { exporter.stopped = { Task.isCancelled } }
            return try exporter.renderCGImage(img, params: shader, maxLongSide: maxLongSide, srgb: true)
        }
    }

    /** The open photo and all [p] needs for a full-size develop. */
    private func exportParams(_ p: DevelopParams, defaults: DevelopParams) async throws -> (RawImage, ShaderParams) {
        guard let img = image else { throw RawImageError(message: "No photo open") }
        let p = EditSections.effective(p, defaults: defaults)
        if let task = blemishTask {
            await task.value
        } else if !p.healSpots.isEmpty || p.blemishRemoval > 0 || p.bumpRemoval > 0 {
            await healNow()
        }
        ensureFlareSource(p)
        await flareTask?.value
        ensureBokehSource(p)
        await bokehTask?.value
        let lut = try await (p.film == nil ? p.lut : nil).asyncMap { try await loadLut($0) }
        var film: FilmData?
        if let id = p.film, let filmLoader { film = try await filmLoader(id) }
        let retouch = await retouchMapFor(p)
        return (img, shaderParams(p, defaults: defaults, lut: lut, useSelectedLut: false, film: film, retouch: retouch))
    }

    public func close() {
        depthTask?.cancel()
        aiDenoiseWork?.cancel()
        aiDenoiseWork = nil
        aiRunningFor = nil
        aiDenoiseWorking = false
        aiDetail = nil
        aiResult = nil
        image?.close()
        image = nil
        faceMap = nil
        cachedNoise = nil
    }

    /** The file's own white balance as slider defaults; everything else untouched. */
    public nonisolated static func asShotDefaults(_ image: RawImage) -> DevelopParams {
        let white = image.asShotWhite
        let tt = WhiteBalance.tempTintFromXY(white[0], white[1])
        var p = DevelopParams()
        p.temperature = Float(tt[0])
        p.tint = Float(tt[1])
        p.displaySource = image.displayReferred
        p.clipLevel = image.clipLevel
        if let depth = image.depth { p.depthFocus = (depth.focusDepth.clamped(0, 1) * 100).rounded() }
        return p
    }

    /** The highlight-boosted halo (512 px) and tail (64 px, already scattered) copies bloom scatters light from. */
    public nonisolated static func bloomSourcesOf(_ image: RawImage) -> BloomSources {
        BloomSources(halo: image.createPreview(maxDimension: baseMaxDimension, boostHighlights: true),
                     tail: BloomTail.scatter(image.createPreview(maxDimension: bloomTailMaxDimension, boostHighlights: true)))
    }

    /** The highlight-boosted copy the Halation effect spreads light from (FilmHalo.source), for a shot being developed. */
    public nonisolated static func haloSourceOf(_ image: RawImage, clip: Float, display: Bool) -> PreviewImage {
        FilmHalo.source(image.createPreview(maxDimension: FilmHalo.sourceMaxDimension), clip: clip, display: display)
    }

    /** Same as `haloSourceOf(_:clip:display:)` from an existing preview image (e.g. long-exposure review). */
    public nonisolated static func haloSourceOf(_ preview: PreviewImage, clip: Float, display: Bool) -> PreviewImage {
        FilmHalo.source(preview, clip: clip, display: display)
    }

    /** A decoded photo with its previews, not yet shown ([prepare]). */
    public struct Prepared: @unchecked Sendable {
        public let image: RawImage
        let preview: PreviewImage
        let base: PreviewImage
        let bloom: BloomSources
        let context: RenderContext
    }

    /** [work] off the main thread. [stops]: it is cancelled with whoever waits for it, which it has to ask for itself (Task.isCancelled). */
    private nonisolated static func detached<T: Sendable>(stops: Bool, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated, operation: work)
        guard stops else { return try await task.value }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private nonisolated static func load(_ url: URL, _ context: RenderContext) throws -> Prepared {
        try Task.checkCancellation()
        let img = try context.open(url)
        // The decoder itself can't be stopped, the copies made of its picture can.
        if Task.isCancelled {
            img.close()
            throw CancellationError()
        }
        let base = img.createPreview(maxDimension: baseMaxDimension)
        img.lens.fisheyeCircle = FisheyeCircle.detect(base)
        return Prepared(image: img, preview: img.createPreview(maxDimension: previewMaxDimension),
                      base: base, bloom: bloomSourcesOf(img), context: context)
    }
}

/**
 * The detected [spots] (x, y, radius, score; strongest first) that Auto spots [level] and Auto bumps [bumpLevel]
 * (each 0..100) heal: dark/red spots (radius >= 0) follow [level], shadowed bumps (radius < 0) follow [bumpLevel],
 * each with threshold 5..3 standard deviations from surrounding skin texture.
 */
public func blemishesToHeal(_ spots: [Float], level: Float, bumpLevel: Float = 0) -> [Float] {
    let spotMin: Float = level > 0 ? 5 - 2 * level / 100 : .infinity
    let bumpMin: Float = bumpLevel > 0 ? 5 - 2 * bumpLevel / 100 : .infinity
    return (0..<(spots.count / 4))
        .filter {
            let isBump = spots[$0 * 4 + 2] < 0
            return spots[$0 * 4 + 3] >= (isBump ? bumpMin : spotMin)
        }
        .flatMap { spots[($0 * 4)..<($0 * 4 + 4)] }
}

public extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
