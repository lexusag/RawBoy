import CoreGraphics
import CryptoKit
import Foundation

/**
 * All a photo needs to be developed at preview size, without its full-resolution pixels: the preview, the whole-image
 * copies, lens data, as-shot white and skin mask, plus how it renders (RenderContext). RawBoy Camera's editor works on
 * this and keeps it on disk (WorkingCopyCache), so a photo opens without decoding its raw again. Knows nothing of a
 * screen: `image` develops any params to a picture, which is what a series of frames needs too.
 */
public final class WorkingCopy: @unchecked Sendable {
    /** Bump when the decode, the copies or the noise estimate change: older files on disk are then made again. */
    public static let version = 1

    public let preview: PreviewImage
    public let snapshot: AnalysisSnapshot
    public let context: RenderContext
    /** The file's own white balance as slider defaults, as PhotoSession.asShotDefaults. */
    public let defaults: DevelopParams
    private let localTone: LocalToneMap?
    /** The layers' painted masks. */
    public let rasters: LayerRasters
    private let lock = NSLock()
    private var lens: (key: [AnyHashable], crop: CropRect, transform: LensTransform)?

    public convenience init(preview: PreviewImage, snapshot: AnalysisSnapshot, context: RenderContext) {
        self.init(preview: preview, snapshot: snapshot, context: context, localTone: LocalToneMap.build(base: snapshot.base, strength: context.localTone))
    }

    private init(preview: PreviewImage, snapshot: AnalysisSnapshot, context: RenderContext, localTone: LocalToneMap?,
                 rasters: LayerRasters? = nil) {
        self.preview = preview
        self.snapshot = snapshot
        self.context = context
        self.rasters = rasters ?? LayerRasters(preview)
        var d = DevelopParams()
        d.temperature = snapshot.temperature
        d.tint = snapshot.tint
        d.displaySource = snapshot.displaySource
        d.clipLevel = snapshot.clipLevel
        d.depthFocus = snapshot.depthFocus
        defaults = d
        self.localTone = localTone
    }

    /** From a decoded photo ([context] is what it was opened with). [skin]: its mask, when the develop smooths skin. */
    public convenience init(_ image: RawImage, context: RenderContext, skin: SkinMask? = nil) {
        let base = image.createPreview(maxDimension: PhotoSession.baseMaxDimension)
        image.lens.fisheyeCircle = FisheyeCircle.detect(base)
        self.init(image, base: base, bloom: PhotoSession.bloomSourcesOf(image), noise: image.measureNoise(), context: context, skin: skin)
    }

    /** As above with the copies already made (the camera's own develop has them). */
    public convenience init(_ image: RawImage, base: PreviewImage, bloom: BloomSources, noise: NoiseLevel,
                            context: RenderContext, skin: SkinMask?) {
        let d = PhotoSession.asShotDefaults(image)
        self.init(preview: image.createPreview(maxDimension: PhotoSession.previewMaxDimension),
                  snapshot: AnalysisSnapshot(base: base, halo: bloom.halo, tail: bloom.tail, lens: image.lens, iso: image.iso,
                                             temperature: d.temperature, tint: d.tint, displaySource: d.displaySource,
                                             clipLevel: d.clipLevel,
                                             cameraMetered: AutoTone.cameraMetered(make: image.make, baselineExposure: image.baselineExposure),
                                             noise: noise, skin: skin, skinDone: skin != nil, depthFocus: d.depthFocus),
                  context: context)
    }

    /** The preview's pixels to heal in place of the raw's (RawImage.syncHeal), for [healed]. */
    public func pixels() -> RawImage? { RawImage.of(preview, displayReferred: snapshot.displaySource) }

    /** This copy, with the same painted masks, after [image], made by [pixels], was healed within [dirty] (pixels of the preview). */
    public func healed(_ image: RawImage, dirty: PixelRect) -> WorkingCopy {
        var s = snapshot
        s.base = image.patchPreview(s.base, dirty: dirty)
        s.halo = image.patchPreview(s.halo, dirty: dirty, boostHighlights: true)
        return WorkingCopy(preview: image.patchPreview(preview, dirty: dirty), snapshot: s, context: context, localTone: localTone,
                           rasters: rasters)
    }

    /** What the Halation effect takes its light from: made when it is first turned on, or ahead of that with `prepareHalo`. */
    private lazy var madeHalo = FilmHalo.source(preview, clip: snapshot.clipLevel, display: snapshot.displaySource)
    private let haloLock = NSLock()
    private var haloSource: PreviewImage { haloLock.withLock { madeHalo } }

    /** ~25 ms of work that the first turn of Halation would otherwise wait for. Call off the main thread. */
    public func prepareHalo() { _ = haloSource }

    public var bloom: BloomSources { BloomSources(halo: snapshot.halo, tail: snapshot.tail) }

    /** Lens geometry for [p], kept while the geometry stays the same. */
    public func lensFor(_ p: DevelopParams) -> LensTransform {
        let crop = p.crop
        let key = PhotoSession.lensKey(snapshot.lens, p)
        lock.lock()
        defer { lock.unlock() }
        if let lens, lens.key == key, lens.crop == crop { return lens.transform }
        // Only the crop changed: the auto scale is computed on the full frame, so reuse it.
        let t = LensTransform(info: snapshot.lens, params: p, knownZoom: lens?.key == key ? lens?.transform.zoom : nil)
        lens = (key, crop, t)
        return t
    }

    /**
     * [live]: for the screen; a painted mask that has to be drawn all over again follows (LayerRasters.onReady). Else this waits for it:
     * not on the main thread. [maskView]: the layer whose mask is shown in red.
     * [faces]: the map that [p]'s retouch of faces makes of this photo, or nil.
     * [colorView]: the colour of the Color Editor (the photo's for a nil layer) whose range is shown, all else grey.
     */
    public func shaderParams(_ p: DevelopParams, lut: LutData?, film: FilmData?, live: Bool = false, maskView: String? = nil,
                             faces: RetouchMap? = nil, colorView: (layer: String?, index: Int)? = nil) -> ShaderParams {
        let s = ShaderParams.from(p, asShot: defaults, lut: lut, lens: lensFor(p), base: snapshot.base, bloomSources: bloom,
                                  skinMask: snapshot.skin, grainSizeScale: context.grainSizeScale,
                                  grainStrength: context.grainStrength, maskView: maskView,
                                  brushFor: { [rasters] in live ? rasters.live($0) : rasters.now($0) }, film: film, retouchMap: faces,
                                  colorView: colorView)
        s.localTone = localTone
        if p.filmHalo > 0 || p.extremeHalation { s.haloSource = haloSource }
        return s
    }

    /** The auto develop of this copy, metered as RawBoy Camera meters its shots (see AutoAnalysis.analyze). */
    public func analyze(noiseIsoScale: Float, meter: MeterArea, captureEv: Float = 0) -> Analysis {
        AutoAnalysis.redevelop(AutoAnalysis.restore(snapshot, "working copy"), label: "working copy", noiseIsoScale: noiseIsoScale,
                               meter: meter, captureEv: captureEv, splitLuma: false)
    }

    /** The whole photo developed with [p], at most [maxDimension] px long. [imprint]: with its film frame or date stamp; a histogram, say, is without. */
    public func image(_ p: DevelopParams, lut: LutData?, film: FilmData?, faces: RetouchMap? = nil, maxDimension: Int, imprint: Bool = true, renderer: ThumbnailRenderer) async throws -> CGImage {
        try await renderer.render(shaderParams(p, lut: lut, film: film, faces: faces), preview: preview, maxDimension: maxDimension, imprint: imprint)
    }
}

/**
 * Working copies on disk (~20 MB each at 2048 px), the least recently used dropped past [maxBytes]. In Caches: the system
 * may empty it, and a photo is then decoded again. Thread-safe; reads and writes block.
 */
public final class WorkingCopyCache: @unchecked Sendable {
    public static let maxBytes = 500_000_000
    private static let magic = Data("RBWC".utf8)

    private let dir: URL
    private let maxBytes: Int
    private let lock = NSLock()

    public init(dir: URL, maxBytes: Int = WorkingCopyCache.maxBytes) {
        self.dir = dir
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(_ id: String, _ context: RenderContext) -> URL {
        let key = "v\(WorkingCopy.version)|\(AnalysisCache.version)|\(id)|\(context.decodeKey)"
        return dir.appendingPathComponent(SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".work")
    }

    /** [id]: the photo and its version (its modification date). */
    public func get(_ id: String, context: RenderContext) -> WorkingCopy? {
        let url = file(id, context)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 24, data.prefix(4) == Self.magic else { return nil }
        let head = data.withUnsafeBytes { raw in (0..<5).map { Int(raw.loadUnaligned(fromByteOffset: 4 + $0 * 4, as: Int32.self)) } }
        let (length, w, h) = (head[0], head[1], head[2])
        guard length > 0, w > 0, h > 0, data.count == 24 + length + w * h * 6,
              let snapshot = AnalysisCache.decode(data.subdata(in: 24..<(24 + length))) else { return nil }
        let pixels = data.withUnsafeBytes { raw in
            [UInt16](unsafeUninitializedCapacity: w * h * 3) { buf, n in
                memcpy(buf.baseAddress!, raw.baseAddress! + 24 + length, w * h * 6)
                n = w * h * 3
            }
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)  // recently used
        return WorkingCopy(preview: PreviewImage(width: w, height: h, pixels: pixels, fullWidth: head[3], fullHeight: head[4]),
                           snapshot: snapshot, context: context)
    }

    public func put(_ id: String, _ copy: WorkingCopy) {
        guard let plist = AnalysisCache.encode(copy.snapshot) else { return }
        let p = copy.preview
        var data = Data(capacity: 24 + plist.count + p.pixels.count * 2)
        data.append(Self.magic)
        for v in [plist.count, p.width, p.height, p.fullWidth, p.fullHeight] {
            withUnsafeBytes(of: Int32(v)) { data.append(contentsOf: $0) }
        }
        data.append(plist)
        p.pixels.withUnsafeBytes { data.append(contentsOf: $0) }
        lock.lock()
        defer { lock.unlock() }
        // Disk full or similar: this photo just isn't kept.
        do { try data.write(to: file(id, copy.context), options: .atomic) } catch { return }
        trim()
    }

    /** Call with [lock] held. */
    private func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []).compactMap { u -> (URL, Int, Date)? in
            guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
            return (u, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.1 }
        for f in files.sorted(by: { $0.2 < $1.2 }) where total > maxBytes {
            try? FileManager.default.removeItem(at: f.0)
            total -= f.1
        }
    }
}
