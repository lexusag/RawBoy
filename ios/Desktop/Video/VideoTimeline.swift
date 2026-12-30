import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/** What the editor knows about one source file once AVFoundation has opened it. */
struct VideoMedia: @unchecked Sendable {
    let url: URL
    let asset: AVURLAsset
    let video: AVAssetTrack?
    let audio: AVAssetTrack?
    let duration: Double
    /** Clockwise quarter turns that make the stored frames upright (the track's preferred transform). */
    let turns: Int
    /** The upright picture size in pixels. */
    let width: Double
    let height: Double
    let fps: Double
    /** The transfer function tag of the first format description (CoreVideo's string), nil when untagged. */
    let transfer: String?

    /** Opens [url] and reads its tracks, length, turn and colour tags. */
    static func load(_ url: URL) async throws -> VideoMedia {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video).first
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        var turns = 0, width = 0.0, height = 0.0, fps = 0.0
        var transfer: String?
        if let video {
            let (transform, size, rate, formats) = try await video.load(.preferredTransform, .naturalSize, .nominalFrameRate,
                                                                        .formatDescriptions)
            turns = quarterTurns(transform)
            width = Double(abs(size.width))
            height = Double(abs(size.height))
            if turns % 2 == 1 { swap(&width, &height) }
            fps = Double(rate)
            if let f = formats.first {
                transfer = CMFormatDescriptionGetExtension(f, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            }
        }
        return VideoMedia(url: url, asset: asset, video: video, audio: audio, duration: duration.isFinite ? duration : 0,
                          turns: turns, width: width, height: height, fps: fps, transfer: transfer)
    }

    /** Clockwise quarter turns of a preferred transform (phone clips: 0, 90, 180 or 270 degrees); mirrors are ignored. */
    static func quarterTurns(_ t: CGAffineTransform) -> Int {
        let q = Int((atan2(Double(t.b), Double(t.a)) / (Double.pi / 2)).rounded())
        return ((q % 4) + 4) % 4
    }
}

/** A photo on the timeline: its upright size, read without decoding it. */
struct VideoStill: Sendable {
    let url: URL
    let width: Double
    let height: Double

    /** File types a photo clip may be (ImageIO reads them, raws included). */
    static func isPhoto(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image)
    }

    /** Reads [url]'s upright pixel size (EXIF orientation applied). */
    static func load(_ url: URL) -> VideoStill? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
                  let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
            else { return nil }
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            return orientation >= 5 ? VideoStill(url: url, width: h, height: w) : VideoStill(url: url, width: w, height: h)
        }
    }

    /** The photo upright, its long side at most [maxSide] pixels. */
    static func image(_ url: URL, maxSide: Int) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(64, maxSide),
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

/**
 * A short black clip the composition plays under photos, so every moment of the timeline has a source frame for the
 * compositor (which draws the photo instead). Written once into the caches folder.
 */
enum VideoFiller {
    private static var cached: VideoMedia?

    @MainActor
    static func media() async -> VideoMedia? {
        if let cached { return cached }
        let m = await media(in: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RawBoy Desktop", isDirectory: true))
        cached = m
        return m
    }

    /**
     * The clip in [folder], made there if it isn't yet. The preview and a described or exported frame can ask at the same moment,
     * and so can two RawBoys: each writes under a name of its own and moves the whole file into place, so nobody ever reads a
     * half-written one (or takes it for broken and deletes it).
     */
    @MainActor
    static func media(in folder: URL) async -> VideoMedia? {
        if let m = making[folder] { return await m.value }
        let task = Task { () -> VideoMedia? in
            let url = folder.appendingPathComponent("video-filler-v1.mov")
            if let m = try? await VideoMedia.load(url), m.video != nil { return m }
            let own = folder.appendingPathComponent("video-filler-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: own) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? await write(own)) != nil, rename(own.path, url.path) == 0,
                  let m = try? await VideoMedia.load(url), m.video != nil else { return nil }
            return m
        }
        making[folder] = task
        defer { making[folder] = nil }
        return await task.value
    }

    @MainActor private static var making: [URL: Task<VideoMedia?, Never>] = [:]

    /** 2 s of 64 x 64 black at 30 fps, H.264. */
    private static func write(_ url: URL) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CancellationError() }
        writer.startSession(atSourceTime: .zero)
        var frame = 0
        while frame < 60 {
            if !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CancellationError() }
                try await Task.sleep(nanoseconds: 2_000_000)
                continue
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { break }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0, CVPixelBufferGetBytesPerRow(buffer) * 64)
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            _ = adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
            frame += 1
        }
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CancellationError() }
    }
}

/** One clip or picture above in a stretch of the timeline: where its frames come from, and how they are graded and framed. */
struct VideoLayerSpec: @unchecked Sendable {
    let trackID: CMPersistentTrackID
    let clip: VideoClip
    /** Pixels a photo is read at; 0 for video. */
    let photoSide: Int
    /** The clip's file is missing: nothing is drawn. */
    let missing: Bool
    let grade: ResolvedVideoGrade
    /** Quarter turns that make the stored frame upright, the person's own included. */
    let turns: Int
    /** The displayed picture's size. */
    let width: Double
    let height: Double
    /** The subject's path with its jitter out, when the frame follows it. */
    let follow: VideoTrack?
    let steady: VideoStabiliser?
    /** The file shown has pictures for the moments between the recorded ones. */
    var between = false
    /** The faces whose skin is smoothed. */
    let faces: VideoFaces?
    let covers: [VideoCover]
    /** Where the covers' light lies: the paths without their jitter, which a beam as long as the picture would enlarge. */
    let lights: [VideoTrack]
    /** The clip's span on the timeline, seconds. */
    let start: Double
    let end: Double

    /** Where the picture lies at timeline time [t] in a frame of [outW] × [outH]. */
    func placement(at t: Double, outW: Double, outH: Double) -> VideoPlacement {
        if let m = clip.motion, clip.isPhoto {
            return VideoPlacement(source: m.at((t - start) / max(1e-6, end - start)), frame: .full)
        }
        let source = clip.sourceTime(at: t - start)
        var crop = clip.crop
        if let p = follow?.at(source) {
            crop.centerX = p.x
            crop.centerY = p.y
        }
        guard let steady, clip.fill == .crop else {
            return VideoPlacement.of(crop, fill: clip.fill, sourceWidth: width, sourceHeight: height, outWidth: outW, outHeight: outH)
        }
        // A little closer, so the frame has room to move against the shake.
        crop.zoom = max(crop.zoom, 1) * VideoStabiliser.zoom
        let p = VideoPlacement.of(crop, fill: .crop, sourceWidth: width, sourceHeight: height, outWidth: outW, outHeight: outH)
        return steady.steadied(p, at: source, between: between, aspect: width / max(1, height))
    }

    /** Sets [draw] to be denoised as the clip says, as its frame at timeline time [t]. */
    func denoise(_ draw: inout VideoLayerDraw, at t: Double) {
        draw.denoise = clip.denoise
        draw.denoiseFrame = VideoDenoiseFrame(source: clip.path, time: clip.sourceTime(at: t - start))
    }

    /** The faces to retouch at timeline time [t]. */
    func faces(at t: Double) -> [VideoFaceDraw] { faces?.at(clip.sourceTime(at: t - start)) ?? [] }

    /** The clip's covers at timeline time [t]. */
    func covers(at t: Double) -> [VideoCoverDraw] {
        let source = clip.sourceTime(at: t - start)
        return zip(covers, lights).compactMap { c, light in c.draw(at: source, light: light) }
    }
}

/** Everything above the clips, for the whole timeline (shared by all its stretches). */
final class VideoStage: @unchecked Sendable {
    let overlays: [(overlay: VideoOverlay, layer: VideoLayerSpec?)]
    let titles: [VideoTitle]
    let captions: [VideoCaption]
    let captionSettings: VideoCaptionSettings
    let background: SIMD3<Float>
    let aids: VideoPreviewAids
    let width: Double
    let height: Double

    init(overlays: [(overlay: VideoOverlay, layer: VideoLayerSpec?)], project: VideoProject, aids: VideoPreviewAids) {
        self.overlays = overlays
        titles = project.titles
        captions = project.captions.burnIn ? VideoCaptions.of(project) : []
        captionSettings = project.captions
        background = VideoText.colour(project.background)
        self.aids = aids
        width = Double(project.width)
        height = Double(project.height)
    }
}

/** A stretch of the timeline where the same clips show: how the compositor draws its frames. */
final class VideoGradeInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    /** Grain moves every frame, so no frame may be reused. */
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    /** Older clip first; two during a transition. */
    let layers: [VideoLayerSpec]
    /** The incoming clip's transition and its span (seconds), when two layers show. */
    let transition: VideoTransitionKind
    let transitionStart: Double
    let transitionEnd: Double
    let fadeIn: Double
    let fadeOut: Double
    let total: Double
    let fps: Double
    let stage: VideoStage

    init(timeRange: CMTimeRange, layers: [VideoLayerSpec], above: [VideoLayerSpec], transition: VideoTransitionKind,
         transitionStart: Double, transitionEnd: Double, fadeIn: Double, fadeOut: Double, total: Double, fps: Double, stage: VideoStage) {
        self.timeRange = timeRange
        self.layers = layers
        var ids: [NSValue] = []
        for l in layers + above where !l.missing && l.trackID != kCMPersistentTrackID_Invalid {
            let id = NSNumber(value: l.trackID)
            if !ids.contains(id) { ids.append(id) }
        }
        self.requiredSourceTrackIDs = ids
        self.transition = transition
        self.transitionStart = transitionStart
        self.transitionEnd = transitionEnd
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.total = total
        self.fps = fps
        self.stage = stage
    }
}

/**
 * The custom compositor behind playback and export: each output frame is its one or two clips through
 * [VideoGradeRenderer] (mixed during a transition), the pictures, lights, titles and captions above them, faded from and to
 * black at the ends. It takes HDR and wide-colour frames untouched (log and HLG clips are decoded by the grade, not by
 * AVFoundation's tone mapping) and hands back BT.709 frames.
 */
class VideoGradeCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    /** Tells the denoise whose frames follow on from each other. */
    private let stream = UUID()

    deinit { VideoGradeRenderer.shared?.forget(stream) }

    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }

    var supportsWideColorSourceFrames: Bool { true }
    var supportsHDRSourceFrames: Bool { true }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        guard let inst = request.videoCompositionInstruction as? VideoGradeInstruction,
              let out = request.renderContext.newPixelBuffer()
        else {
            request.finish(with: NSError(domain: "RawBoyVideo", code: 1, userInfo: [NSLocalizedDescriptionKey: "No frame to draw"]))
            return
        }
        guard let renderer = VideoGradeRenderer.shared else {
            request.finish(with: NSError(domain: "RawBoyVideo", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal is not available"]))
            return
        }
        CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let t = request.compositionTime.seconds
        var isEarly = false
        let draws = Self.draws(inst, at: t, renderer: renderer) { id in
            let frame = self.sourceFrame(request, id)
            if let frame, Self.isEarly(frame, at: request.compositionTime) { isEarly = true }
            return frame
        }
        // The buffers come from a pool and may still have the mark of the frame before.
        if isEarly {
            CVBufferSetAttachment(out, Self.earlyKey, kCFBooleanTrue, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(out, Self.earlyKey)
        }
        renderer.render(layers: draws, into: out, frame: Int((t * inst.fps).rounded()), aids: inst.stage.aids,
                        stream: stream) { error in
            if let error {
                request.finish(with: error)
            } else {
                inst.stage.aids.tap?.put(out)
                request.finish(withComposedVideoFrame: out)
            }
        }
    }

    /** The decoded picture of track [id] (tests put another in its place). */
    func sourceFrame(_ request: AVAsynchronousVideoCompositionRequest, _ id: CMPersistentTrackID) -> CVPixelBuffer? {
        request.sourceFrame(byTrackID: id)
    }

    private static let earlyKey = "RawBoyEarlySource" as CFString

    /**
     * Whether [frame] belongs to a later moment than [time]. A few times in a million AVFoundation hands a request the picture after the
     * one it asked for. Each picture comes with the composition time it is shown from, which is never later than the request's (a
     * millisecond allows for rounding); without that time nothing can be said.
     */
    static func isEarly(_ frame: CVPixelBuffer, at time: CMTime) -> Bool {
        guard let from = CVBufferCopyAttachment(frame, kCVBufferMovieTimeKey, nil) as? [CFString: Any],
              let value = from[kCVBufferTimeValueKey] as? Int64, let scale = from[kCVBufferTimeScaleKey] as? Int32, scale > 0
        else { return false }
        return CMTime(value: value, timescale: scale).seconds > time.seconds + 0.001
    }

    /** Whether the drawn frame [sample] was made from a picture that [isEarly]. */
    static func hasEarlySource(_ sample: CMSampleBuffer) -> Bool {
        CMSampleBufferGetImageBuffer(sample).map { CVBufferCopyAttachment($0, earlyKey, nil) != nil } ?? false
    }

    /** What the frame at [t] is made of, bottom first; [frame] gives a track's decoded picture. */
    static func draws(_ inst: VideoGradeInstruction, at t: Double, renderer: VideoGradeRenderer,
                      frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> [VideoLayerDraw] {
        let stage = inst.stage
        let p = VideoTimeline.transitionProgress(t, start: inst.transitionStart, end: inst.transitionEnd)
        let mix = VideoTimeline.layerMix(inst.transition, progress: p, layers: inst.layers.count)
        let fade = Float(VideoTimeline.fadeGain(t, fadeIn: inst.fadeIn, fadeOut: inst.fadeOut, total: inst.total))

        func source(_ layer: VideoLayerSpec) -> VideoLayerSource? {
            if layer.missing { return nil }
            if layer.clip.isPhoto { return renderer.photo(layer.clip.path, maxSide: layer.photoSide).map { .photo($0) } }
            return frame(layer.trackID).map { .frame($0) }
        }
        var draws: [VideoLayerDraw] = []
        for (k, layer) in inst.layers.enumerated() where k < mix.count && mix[k].opacity > 0 {
            guard let source = source(layer) else { continue }
            let m = mix[k]
            /** The transition's zoom and slide on a place in the frame. */
            func moved(_ r: VideoRect) -> SIMD4<Float> {
                let x = Float(r.x) * m.zoom + (1 - m.zoom) / 2 + m.offset, y = Float(r.y) * m.zoom + (1 - m.zoom) / 2
                return SIMD4(x, y, Float(r.w) * m.zoom, Float(r.h) * m.zoom)
            }
            func finish(_ d: inout VideoLayerDraw) {
                d.opacity = m.opacity
                d.gain = m.gain * fade
                d.white = m.white * fade
                d.wipe = m.wipe
            }
            let place = layer.placement(at: t, outW: stage.width, outH: stage.height)
            let covers = layer.covers(at: t)
            if place.frame != .full {
                var behind = VideoLayerDraw(source: .colour(stage.background))
                if layer.clip.fill == .blur {
                    let r = VideoCrop.full.sampleRect(sourceWidth: layer.width, sourceHeight: layer.height, outWidth: stage.width, outHeight: stage.height)
                    behind = VideoLayerDraw(source: source, grade: layer.grade, turns: layer.turns, flip: layer.clip.flip,
                                            rect: SIMD4(Float(r.x), Float(r.y), Float(r.width), Float(r.height)))
                    behind.blurred = true
                    layer.denoise(&behind, at: t)
                    behind.covers = covers
                }
                behind.place = moved(.full)
                finish(&behind)
                // Darker than the picture on it, so the eye stays there.
                if layer.clip.fill == .blur { behind.gain *= 0.7 }
                draws.append(behind)
            }
            let s = place.source
            var d = VideoLayerDraw(source: source, grade: layer.grade, turns: layer.turns, flip: layer.clip.flip,
                                   rect: SIMD4(Float(s.x), Float(s.y), Float(s.w), Float(s.h)))
            d.place = moved(place.frame)
            d.tilt = Float(place.turn)
            d.covers = covers
            d.faces = layer.faces(at: t)
            d.retouch = Float(layer.clip.retouch)
            layer.denoise(&d, at: t)
            finish(&d)
            draws.append(d)
        }
        func light(_ kind: VideoLightKind, _ progress: Double, _ opacity: Double, seed: Int) {
            var d = VideoLayerDraw(source: .light(kind, progress: Float(progress), seed: seed))
            d.opacity = Float(opacity)
            d.gain = fade
            d.screen = true
            draws.append(d)
        }
        if inst.layers.count > 1, inst.transition == .leak || inst.transition == .flare {
            // At its brightest over the cut under it.
            let seed = Int(inst.transitionStart * 10) + 1
            light(inst.transition == .leak ? .leak : .flare, p, pow(sin(.pi * p), 0.7), seed: seed)
        }
        for (o, layer) in stage.overlays {
            let opacity = o.opacity(at: t)
            guard opacity > 0 else { continue }
            if let kind = o.light {
                light(kind, (t - o.start) / max(0.01, o.duration), opacity, seed: o.seed)
                continue
            }
            guard let layer, let source = source(layer) else { continue }
            let r = layer.clip.crop.sampleRect(sourceWidth: layer.width, sourceHeight: layer.height, outWidth: layer.width, outHeight: layer.height)
            var d = VideoLayerDraw(source: source, grade: layer.grade, turns: layer.turns, flip: layer.clip.flip,
                                   rect: SIMD4(Float(r.x), Float(r.y), Float(r.width), Float(r.height)))
            let h = o.place.width * stage.width / stage.height * layer.height / max(1, layer.width)
            d.place = SIMD4(Float(o.place.x - o.place.width / 2), Float(o.place.y - h / 2), Float(o.place.width), Float(h))
            d.covers = layer.covers(at: t)
            d.faces = layer.faces(at: t)
            d.retouch = Float(layer.clip.retouch)
            layer.denoise(&d, at: t)
            d.opacity = Float(opacity)
            d.gain = fade
            d.screen = o.blend == .screen
            draws.append(d)
        }
        func words(_ picture: VideoText.Picture, x: Double, y: Double, opacity: Double) {
            var d = VideoLayerDraw(source: .picture(picture.texture))
            d.place = SIMD4(Float(x - picture.width / 2), Float(y - picture.height / 2), Float(picture.width), Float(picture.height))
            d.opacity = Float(opacity)
            d.gain = fade
            draws.append(d)
        }
        if let c = stage.captions.last(where: { $0.from <= t + 1e-6 && $0.to > t + 1e-6 }) {
            let word = stage.captionSettings.highlight ? c.word(at: t) : nil
            if let picture = VideoText.caption(c, word: word, settings: stage.captionSettings, width: stage.width, height: stage.height, renderer: renderer) {
                words(picture, x: 0.5, y: stage.captionSettings.y, opacity: 1)
            }
        }
        for title in stage.titles {
            guard let pose = title.pose(at: t), pose.opacity > 0,
                  let picture = VideoText.title(title, letters: pose.letters, width: stage.width, height: stage.height, renderer: renderer)
            else { continue }
            words(picture, x: title.place.x, y: title.place.y + pose.drop * picture.letter, opacity: pose.opacity)
        }
        return draws
    }
}

/** The same for 10-bit exports: frames leave in half floats and are cut to 10 bits only by the encoder. */
final class VideoGradeDeepCompositor: VideoGradeCompositor, @unchecked Sendable {
    override var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_64RGBAHalf],
         kCVPixelBufferMetalCompatibilityKey as String: true]
    }
}

/** How opaque, dark, white, shifted, enlarged and wiped a clip is at one moment of a transition. */
struct VideoLayerMix: Equatable {
    var opacity: Float = 1
    var gain: Float = 1
    var offset: Float = 0
    var white: Float = 0
    var zoom: Float = 1
    var wipe: Float = 2
}

/** What of a project AVFoundation has to be told: the files opened, and what was found out about them. */
struct VideoMaterial: @unchecked Sendable {
    var media: [String: VideoMedia] = [:]
    var stills: [String: VideoStill] = [:]
    var filler: VideoMedia?
    var steady: [String: VideoStabiliser] = [:]
    var faces: [String: VideoFaces] = [:]
}

/** The project laid into AVFoundation's objects: what the player plays and the exporter reads. */
struct BuiltTimeline: @unchecked Sendable {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition?
    let audioMix: AVMutableAudioMix
    let videoTracks: [AVMutableCompositionTrack]
    /** The track each shown clip's picture is on, and each overlay's by its id, for [VideoTimeline.videoComposition]. */
    let trackIDs: [CMPersistentTrackID]
    let overlayIDs: [UUID: CMPersistentTrackID]
    let audioTracks: [AVMutableCompositionTrack]
    let duration: CMTime
    let allowStaleBetween: Bool
}

/** One clip or footage overlay visible on a version's timeline. */
struct VideoVisibleItem: Equatable, Sendable {
    let clip: VideoClip
    /** True when this item is an overlay (`VideoOverlay` with `light == nil`), false for a main-row clip. */
    let isOverlay: Bool
    /** The overlay's id when `isOverlay` is true, else `clip.id`. */
    let itemID: UUID
}

enum VideoTimeline {
    static let timescale: CMTimeScale = VideoRate.timescale

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: max(0, seconds), preferredTimescale: timescale) }

    /** Each clip's span on the timeline in composition time (the same rounding everywhere). */
    static func spans(_ project: VideoProject) -> [CMTimeRange] {
        let starts = project.starts
        return project.clips.indices.map { i in
            let s = time(starts[i]), e = time(starts[i] + project.clips[i].duration)
            return CMTimeRange(start: s, end: CMTimeCompare(e, s) > 0 ? e : CMTimeAdd(s, CMTime(value: 1, timescale: timescale)))
        }
    }

    /**
     * Pure rule sharing [spans] and [time]: every non-hidden clip and footage overlay that can appear in the
     * frame at timeline time [t] of [project] (already version-applied). Includes both sides of a transition,
     * clips behind fills or opaque overlays, overlays of any opacity (excluding pure lights), and neighbours
     * within one frame of [t] so frame-time rounding near a cut is always covered.
     */
    static func visibleItems(in project: VideoProject, at t: Double) -> [VideoVisibleItem] {
        let playing = project.playing
        guard !playing.clips.isEmpty else { return [] }
        let clipSpans = spans(playing)
        let total = clipSpans.last?.end ?? .zero
        let totalSec = total.seconds
        guard totalSec > 0 else { return [] }
        // Match `renderFrames` clamping AND include the raw time, widened by 1 frame + 1 ms for cut-boundary rounding.
        let clampedSec = min(max(0, t), max(0, totalSec - 0.001))
        let rawSec = min(max(0, t), totalSec)
        let cmClamped = time(clampedSec)
        let cmRaw = time(rawSec)
        let minT = CMTimeCompare(cmClamped, cmRaw) <= 0 ? cmClamped : cmRaw
        let maxT = CMTimeCompare(cmClamped, cmRaw) >= 0 ? cmClamped : cmRaw
        let margin = CMTime(value: VideoRate.frameTicks(playing.fps) + 60, timescale: timescale)
        let lo = CMTimeSubtract(minT, margin)
        let hi = CMTimeAdd(maxT, margin)

        var out: [VideoVisibleItem] = []
        for (i, clip) in playing.clips.enumerated() {
            let span = clipSpans[i]
            if CMTimeCompare(span.start, hi) <= 0 && CMTimeCompare(span.end, lo) >= 0 {
                out.append(VideoVisibleItem(clip: clip, isOverlay: false, itemID: clip.id))
            }
        }
        for o in playing.overlays where o.light == nil {
            let oStart = time(o.start)
            let oEnd = min(total, time(o.start + o.duration))
            if CMTimeCompare(oStart, hi) <= 0 && CMTimeCompare(oEnd, lo) >= 0 {
                out.append(VideoVisibleItem(clip: o.clip, isOverlay: true, itemID: o.id))
            }
        }
        return out
    }

    /**
     * Every non-hidden clip and footage overlay visible anywhere inside timeline range `[start, end)` of
     * [project] (already version-applied), using the same [spans] and [time] rules as playback and export.
     */
    static func visibleItems(in project: VideoProject, from start: Double, to end: Double) -> [VideoVisibleItem] {
        let playing = project.playing
        guard !playing.clips.isEmpty, end > start else { return [] }
        let clipSpans = spans(playing)
        let total = clipSpans.last?.end ?? .zero
        let cmStart = time(start)
        let cmEnd = min(total, time(end))
        guard CMTimeCompare(cmEnd, cmStart) > 0 else { return [] }

        var out: [VideoVisibleItem] = []
        for (i, clip) in playing.clips.enumerated() {
            let span = clipSpans[i]
            if CMTimeCompare(span.start, cmEnd) < 0 && CMTimeCompare(span.end, cmStart) > 0 {
                out.append(VideoVisibleItem(clip: clip, isOverlay: false, itemID: clip.id))
            }
        }
        for o in playing.overlays where o.light == nil {
            let oStart = time(o.start)
            let oEnd = min(total, time(o.start + o.duration))
            if CMTimeCompare(oStart, cmEnd) < 0 && CMTimeCompare(oEnd, cmStart) > 0 {
                out.append(VideoVisibleItem(clip: o.clip, isOverlay: true, itemID: o.id))
            }
        }
        return out
    }

    /** 0...1 through a transition spanning [start]..[end] seconds. */
    static func transitionProgress(_ t: Double, start: Double, end: Double) -> Double {
        end > start ? min(1, max(0, (t - start) / (end - start))) : 1
    }

    /** How dark the picture is at [t] from the fades from and to black: 1 = not at all. */
    static func fadeGain(_ t: Double, fadeIn: Double, fadeOut: Double, total: Double) -> Double {
        let a = fadeIn > 0 ? 1 - t / fadeIn : 0
        let b = fadeOut > 0 ? 1 - (total - t) / fadeOut : 0
        return min(1, max(0, 1 - max(a, b)))
    }

    /**
     * How each of [layers] (1 or 2, older first) shows at [progress] through a transition of [kind] (web `compose.ts`): a
     * crossfade lays the new clip over the old, a dip goes through black or white, a push slides both, a wipe uncovers the
     * new one from the left, a zoom moves through the cut; a light leak and a flare hide a quick crossfade.
     */
    static func layerMix(_ kind: VideoTransitionKind, progress p: Double, layers: Int) -> [VideoLayerMix] {
        guard layers >= 2 else { return Array(repeating: VideoLayerMix(), count: max(0, layers)) }
        let q = Float(p)
        let e = q * q * (3 - 2 * q)
        switch kind {
        case .fade: return [VideoLayerMix(), VideoLayerMix(opacity: q)]
        case .dip:
            return q < 0.5 ? [VideoLayerMix(gain: 1 - q * 2), VideoLayerMix(opacity: 0)] : [VideoLayerMix(opacity: 0), VideoLayerMix(gain: q * 2 - 1)]
        case .white:
            return q < 0.5 ? [VideoLayerMix(white: q * 2), VideoLayerMix(opacity: 0)] : [VideoLayerMix(opacity: 0), VideoLayerMix(white: 2 - q * 2)]
        case .push: return [VideoLayerMix(offset: -e), VideoLayerMix(offset: 1 - e)]
        case .wipe: return [VideoLayerMix(), VideoLayerMix(wipe: e * 1.04 - 0.02)]
        case .zoom: return [VideoLayerMix(zoom: 1 + 0.35 * q * q), VideoLayerMix(opacity: e, zoom: 1 + 0.35 * (1 - q) * (1 - q))]
        case .leak, .flare: return [VideoLayerMix(), VideoLayerMix(opacity: min(1, max(0, (q - 0.35) / 0.3)))]
        case .cut: return [VideoLayerMix(opacity: 0), VideoLayerMix()]
        }
    }

    /** A clip's upright picture size after its own quarter turns. */
    static func pictureSize(_ clip: VideoClip, media: [String: VideoMedia], stills: [String: VideoStill]) -> (Double, Double)? {
        var size: (Double, Double)?
        if clip.isPhoto { size = stills[clip.path].map { ($0.width, $0.height) } } else { size = media[clip.path].map { ($0.width, $0.height) } }
        guard let s = size else { return nil }
        return ((clip.turns % 2 + 2) % 2 == 1) ? (s.1, s.0) : s
    }

    /**
     * The file a clip's frames come from and how its source times map into it: its copy with the frames in between where that
     * applies at [fps] and has all of the clip's span. With [allowStale], a usable copy made for another speed or rate stands
     * in while a new one is being made. The recording comes with the frames for what is missing in it.
     */
    private static func pictureFile(_ clip: VideoClip, _ m: VideoMaterial, fps: Double, allowStale: Bool) -> (media: VideoMedia, shift: Double, patch: Lane.Patch?)? {
        if hasBetween(clip, m, fps: fps, allowStale: allowStale), let s = clip.smooth, let copy = m.media[s.path] { return (copy, -s.from, nil) }
        return m.media[clip.path].map { ($0, 0, patch(clip, m)) }
    }

    /** Whether [clip] plays from its copy with the frames in between at sequence [fps]. */
    static func hasBetween(_ clip: VideoClip, _ m: VideoMaterial, fps: Double, allowStale: Bool = false) -> Bool {
        guard let source = m.media[clip.path], let s = clip.smooth, m.media[s.path]?.video != nil else { return false }
        return clip.usesSmoothCopy(sourceFps: source.fps, fps: fps, canDraw: VideoRetime.canDraw, allowStale: allowStale)
    }

    /** The file with frames for what is missing in [clip], where it is wanted and open. */
    private static func patch(_ clip: VideoClip, _ m: VideoMaterial) -> Lane.Patch? {
        guard clip.patches, clip.hold == nil, let copy = clip.patched, !copy.holes.isEmpty, let made = m.media[copy.path], let track = made.video else { return nil }
        return Lane.Patch(copy: copy, track: track, length: made.duration)
    }

    /** One composition track being filled from left to right. */
    private struct Lane {
        /** Frames that take the place of missing ones. */
        struct Patch {
            let copy: VideoPatchCopy
            let track: AVAssetTrack
            let length: Double
        }

        let track: AVMutableCompositionTrack
        var end = CMTime.zero

        /**
         * Puts [clip]'s source on the track over [span]: piece by piece where its speed changes, one frame stretched for a
         * freeze. [shift] is added to its source times; [length] is the file's length; [patch] shows where it has frames.
         */
        mutating func add(_ clip: VideoClip, _ source: AVAssetTrack, over span: CMTimeRange, shift: Double, length: Double, frame: Double,
                          patch: Patch? = nil) throws {
            let gap = CMTimeSubtract(span.start, end)
            if CMTimeCompare(gap, .zero) > 0 { track.insertEmptyTimeRange(CMTimeRange(start: end, duration: gap)) }
            let limit = length > 0 ? length : .greatestFiniteMagnitude
            if clip.hold != nil {
                let at = min(max(0, clip.sourceIn + shift), max(0, limit - frame * 1.5))
                try place(source, from: at, to: at + frame, start: span.start, end: span.end)
            } else {
                let pieces = clip.segments.flatMap { s in
                    (patch?.copy.pieces(from: s.from, to: s.to) ?? [(s.from, s.to, false)])
                        .map { (part: VideoSpeedSegment(from: $0.from, to: $0.to, speed: s.speed), patched: $0.patched) }
                }
                var done = 0.0
                var at = span.start
                for (k, p) in pieces.enumerated() {
                    let s = p.part
                    done += s.duration
                    let next = k == pieces.count - 1 ? span.end : min(span.end, CMTimeAdd(span.start, time(done)))
                    if CMTimeCompare(next, at) <= 0 { continue }
                    var file = source, move = shift, most = limit
                    if p.patched, let patch { (file, move, most) = (patch.track, -patch.copy.start, patch.length) }
                    let from = min(s.from + move, most), to = min(s.to + move, most)
                    try place(file, from: from, to: max(to, from + 1e-3), start: at, end: next)
                    at = next
                }
            }
            end = span.end
        }

        /** Puts [source] on the track over [span] as it is, from [from] on. */
        mutating func add(_ source: AVAssetTrack, from: Double, over span: CMTimeRange) throws {
            let gap = CMTimeSubtract(span.start, end)
            if CMTimeCompare(gap, .zero) > 0 { track.insertEmptyTimeRange(CMTimeRange(start: end, duration: gap)) }
            try track.insertTimeRange(CMTimeRange(start: time(from), duration: span.duration), of: source, at: span.start)
            end = span.end
        }

        private func place(_ source: AVAssetTrack, from: Double, to: Double, start: CMTime, end: CMTime) throws {
            let range = CMTimeRange(start: time(from), end: time(to))
            try track.insertTimeRange(range, of: source, at: start)
            let wanted = CMTimeSubtract(end, start)
            if CMTimeCompare(range.duration, wanted) != 0 {
                track.scaleTimeRange(CMTimeRange(start: start, duration: range.duration), toDuration: wanted)
            }
        }
    }

    /**
     * Lays [project] out (hidden clips left out): clips alternate between two video tracks and two sound tracks (so a
     * transition can overlap them), photos play the filler clip under their picture, pictures above get tracks of their
     * own, and so does each [VideoAudio] (looped to the end when asked). Volumes follow each piece's fades and the ducking
     * under speech. With [deep] the picture leaves the compositor in half floats.
     */
    static func build(_ project: VideoProject, _ material: VideoMaterial, deep: Bool = false,
                      aids: VideoPreviewAids = VideoPreviewAids(), allowStaleBetween: Bool = false) throws -> BuiltTimeline {
        let project = project.playing
        let media = material.media
        let composition = AVMutableComposition()
        func newTrack(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let t = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw VideoGradeRenderer.Failure(message: "Cannot make tracks")
            }
            return t
        }
        var pictures = [Lane(track: try newTrack(.video)), Lane(track: try newTrack(.video))]
        // Sound: the clips as recorded, and the same with the voice cleaned, each on two alternating tracks.
        var sound = try (0..<4).map { _ in Lane(track: try newTrack(.audio)) }
        var soundKeys = [[(time: Double, level: Double)]](repeating: [], count: sound.count)
        let spans = spans(project)
        let starts = project.starts
        for (i, clip) in project.clips.enumerated() {
            let k = i % 2, span = spans[i]
            let picture = clip.isPhoto ? nil : pictureFile(clip, material, fps: project.fps, allowStale: allowStaleBetween)
            if let picture, let v = picture.media.video {
                try pictures[k].add(clip, v, over: span, shift: picture.shift, length: picture.media.duration,
                                    frame: 1 / max(1, picture.media.fps > 0 ? picture.media.fps : 30), patch: picture.patch)
            } else if let f = material.filler, let v = f.video {
                var still = clip
                still.hold = 1
                still.sourceIn = 0
                try pictures[k].add(still, v, over: span, shift: 0, length: f.duration, frame: 0.5)
            }
            // The clip's own sound, faded at its ends and across its transitions.
            guard !clip.isPhoto, clip.hold == nil, clip.volume > 0, let m = media[clip.path], m.video != nil, let own = m.audio else { continue }
            let clean = clip.voice.flatMap { media[$0.path]?.audio }
            let amount = clean == nil ? 0 : min(1, max(0, clip.voice?.amount ?? 0))
            let fadeIn = max(clip.fadeIn, project.overlap(i))
            let fadeOut = max(clip.fadeOut, i + 1 < project.clips.count ? project.overlap(i + 1) : 0)
            let tape = VideoTape(clip, length: m.duration)
            for (lane, track, path, level) in [(k, own, clip.path, clip.volume * (1 - amount)),
                                               (k + 2, clean ?? own, clip.voice?.path ?? clip.path, clip.volume * amount)] where level > 0 {
                // Until the sound with the changed pitch is made, it is heard with its own.
                if let tape, let made = media[tape.file(for: URL(fileURLWithPath: path)).path]?.audio {
                    try sound[lane].add(made, from: tape.offset(ofSource: clip.sourceIn), over: span)
                } else {
                    try sound[lane].add(clip, track, over: span, shift: 0, length: m.duration, frame: 1 / 30)
                }
                soundKeys[lane] += VideoSoundEnvelope.keys(start: starts[i], end: starts[i] + clip.duration, volume: level, fadeIn: fadeIn, fadeOut: fadeOut)
            }
        }
        let total = spans.last?.end ?? .zero
        let totalSeconds = total.seconds

        // Pictures above: as many tracks as there are files at once.
        var overlayIDs: [UUID: CMPersistentTrackID] = [:]
        let files = project.overlays.filter { o in
            o.light == nil && !o.clip.isPhoto && o.start < totalSeconds - 0.01 && media[o.clip.path]?.video != nil
        }.sorted { $0.start < $1.start }
        let rows = VideoDrag.rows(files.map { ($0.start, $0.start + $0.duration) })
        var above: [Lane] = []
        var aboveSound: [Int: Lane] = [:]
        var aboveKeys: [Int: [(time: Double, level: Double)]] = [:]
        for (o, row) in zip(files, rows) {
            while above.count <= row { above.append(Lane(track: try newTrack(.video))) }
            guard let picture = pictureFile(o.clip, material, fps: project.fps, allowStale: allowStaleBetween), let v = picture.media.video else { continue }
            var clip = o.clip
            let room = totalSeconds - o.start
            if clip.duration > room { clip.sourceOut = clip.sourceTime(at: room) }
            let span = CMTimeRange(start: time(o.start), end: min(total, time(o.start + clip.duration)))
            guard CMTimeCompare(span.duration, .zero) > 0 else { continue }
            try above[row].add(clip, v, over: span, shift: picture.shift, length: picture.media.duration, frame: 1 / max(1, picture.media.fps),
                               patch: picture.patch)
            overlayIDs[o.id] = above[row].track.trackID
            if clip.volume > 0, clip.hold == nil, let own = media[clip.path]?.audio {
                var lane = try aboveSound[row] ?? Lane(track: newTrack(.audio))
                try lane.add(clip, own, over: span, shift: 0, length: media[clip.path]?.duration ?? 0, frame: 1 / 30)
                aboveSound[row] = lane
                aboveKeys[row, default: []] += VideoSoundEnvelope.keys(start: o.start, end: span.end.seconds, volume: clip.volume,
                                                                      fadeIn: max(clip.fadeIn, o.fade), fadeOut: max(clip.fadeOut, o.fade))
            }
        }

        var audioTracks: [AVMutableCompositionTrack] = []
        var params: [AVMutableAudioMixInputParameters] = []
        func use(_ track: AVMutableCompositionTrack, _ keys: [(time: Double, level: Double)]) {
            let p = AVMutableAudioMixInputParameters(track: track)
            apply(keys, to: p)
            p.audioTimePitchAlgorithm = .spectral
            audioTracks.append(track)
            params.append(p)
        }
        for k in sound.indices {
            if soundKeys[k].isEmpty { composition.removeTrack(sound[k].track) } else { use(sound[k].track, soundKeys[k]) }
        }
        for (row, lane) in aboveSound.sorted(by: { $0.key < $1.key }) { use(lane.track, aboveKeys[row] ?? []) }
        // Sound tracks under the clips.
        let talking = project.talking
        for a in project.audio {
            guard let m = media[a.path], let audio = m.audio, a.used(of: m.duration) > 0.05, a.start < totalSeconds else { continue }
            let track = try newTrack(.audio)
            let used = a.used(of: m.duration)
            let begin = time(a.start)
            let end = a.loop ? total : min(total, time(a.start + used))
            let length = time(used)
            if CMTimeCompare(begin, .zero) > 0 { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: begin)) }
            var at = begin
            while CMTimeCompare(at, end) < 0 {
                let left = CMTimeSubtract(end, at)
                let piece = CMTimeCompare(left, length) < 0 ? left : length
                try track.insertTimeRange(CMTimeRange(start: time(a.sourceIn), duration: piece), of: audio, at: at)
                at = CMTimeAdd(at, piece)
            }
            use(track, VideoSoundEnvelope.keys(start: a.start, end: end.seconds, volume: a.volume, fadeIn: a.fadeIn, fadeOut: a.fadeOut,
                                               duck: a.isVoice ? 1 : a.duck, duckIntervals: a.isVoice ? [] : talking))
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        let ids = project.clips.indices.map { i in pictures[i % 2].track.segments.isEmpty ? kCMPersistentTrackID_Invalid : pictures[i % 2].track.trackID }
        for lane in pictures + above where lane.track.segments.isEmpty { composition.removeTrack(lane.track) }
        let used = (pictures + above).map(\.track).filter { !$0.segments.isEmpty }
        let video = used.isEmpty ? nil : videoComposition(project, material, trackIDs: ids, overlayIDs: overlayIDs, deep: deep, aids: aids,
                                                          allowStaleBetween: allowStaleBetween)
        return BuiltTimeline(composition: composition, videoComposition: video, audioMix: mix, videoTracks: used,
                             trackIDs: ids, overlayIDs: overlayIDs, audioTracks: audioTracks, duration: total, allowStaleBetween: allowStaleBetween)
    }

    /** Volume keyframes onto a track's mix parameters: held levels and linear ramps between them. */
    static func apply(_ keys: [(time: Double, level: Double)], to p: AVMutableAudioMixInputParameters) {
        let sorted = keys.sorted { $0.time < $1.time }
        guard let first = sorted.first else { return }
        p.setVolume(Float(first.level), at: time(first.time))
        var k = 0
        while k + 1 < sorted.count {
            let a = sorted[k], b = sorted[k + 1]
            let t0 = time(a.time), t1 = time(b.time)
            if CMTimeCompare(t1, t0) > 0 {
                if abs(a.level - b.level) > 1e-4 {
                    p.setVolumeRamp(fromStartVolume: Float(a.level), toEndVolume: Float(b.level),
                                    timeRange: CMTimeRange(start: t0, end: t1))
                } else {
                    p.setVolume(Float(a.level), at: t0)
                }
            }
            k += 1
        }
        if let last = sorted.last { p.setVolume(Float(last.level), at: time(last.time)) }
    }

    /** How a clip is drawn in [project]'s frame. */
    static func layer(_ clip: VideoClip, _ project: VideoProject, _ material: VideoMaterial, track: CMPersistentTrackID,
                      start: Double, allowStaleBetween: Bool = false) -> VideoLayerSpec {
        let outW = Double(project.width), outH = Double(project.height)
        let size = pictureSize(clip, media: material.media, stills: material.stills)
        let (w, h) = size ?? (outW, outH)
        let source: VideoSourceFormat
        if clip.grade.source != .auto {
            source = clip.grade.source
        } else if clip.isPhoto {
            source = .rec709
        } else {
            source = VideoSourceFormat.guess(fileName: clip.name, transfer: material.media[clip.path]?.transfer)
        }
        var side = 0
        if clip.isPhoto {
            // Enough pixels for the tightest part shown (a move's tight end or the zoom), at most 4096.
            let r = clip.crop.sampleRect(sourceWidth: w, sourceHeight: h, outWidth: outW, outHeight: outH)
            let tight = clip.motion.map { min($0.from.w, $0.to.w, $0.from.h, $0.to.h) } ?? min(r.width, r.height)
            let need = max(outW, outH) / max(0.05, tight)
            side = Int(min(4096, need, max(w, h)).rounded(.up))
        }
        let covers = project.coversShown ? clip.covers : []
        return VideoLayerSpec(
            trackID: track, clip: clip, photoSide: side, missing: size == nil || track == kCMPersistentTrackID_Invalid,
            grade: ResolvedVideoGrade(clip.grade, source: source),
            turns: (clip.isPhoto ? 0 : (material.media[clip.path]?.turns ?? 0)) + clip.turns, width: w, height: h,
            follow: clip.followOn ? clip.follow?.smoothed(seconds: 0.5) : nil,
            steady: clip.stabilise && !clip.isPhoto ? material.steady[clip.path].map {
                $0.filled(patch(clip, material)?.copy.holes ?? []).displayed(turns: clip.turns, flip: clip.flip)
            } : nil,
            between: hasBetween(clip, material, fps: project.fps, allowStale: allowStaleBetween),
            faces: clip.isRetouched ? material.faces[clip.path] : nil,
            covers: covers, lights: covers.map { $0.kind == .blur ? $0.path : $0.path.steadied(seconds: 0.15) }, start: start, end: start + clip.duration)
    }

    /**
     * The video composition for [project], laid out exactly as [build] inserts the clips ([trackIDs]: each shown clip's
     * video track, [overlayIDs]: each overlay's): grade, framing, title or fade changes swap only this, without rebuilding
     * the composition.
     */
    static func videoComposition(_ project: VideoProject, _ material: VideoMaterial, trackIDs: [CMPersistentTrackID],
                                 overlayIDs: [UUID: CMPersistentTrackID], deep: Bool = false,
                                 aids: VideoPreviewAids = VideoPreviewAids(), allowStaleBetween: Bool = false) -> AVMutableVideoComposition {
        let project = project.playing
        let spans = spans(project)
        let starts = project.starts
        let total = project.duration
        let layers = project.clips.enumerated().map { i, clip in
            layer(clip, project, material, track: trackIDs.indices.contains(i) ? trackIDs[i] : kCMPersistentTrackID_Invalid, start: starts[i],
                  allowStaleBetween: allowStaleBetween)
        }
        let overlays: [(overlay: VideoOverlay, layer: VideoLayerSpec?)] = project.overlays.map { o in
            guard o.light == nil else { return (o, nil) }
            // A photo needs no track; any valid number tells it is there.
            let track = o.clip.isPhoto ? CMPersistentTrackID(1) : overlayIDs[o.id] ?? kCMPersistentTrackID_Invalid
            var scaled = project
            scaled.width = max(2, Int(Double(project.width) * o.place.width))
            return (o, layer(o.clip, scaled, material, track: track, start: o.start, allowStaleBetween: allowStaleBetween))
        }
        let stage = VideoStage(overlays: overlays, project: project, aids: aids)
        // Stretches between every clip start and end; each shows the clips that cover it (one, or two in a transition).
        var bounds: [CMTime] = []
        for s in spans { bounds += [s.start, s.end] }
        let end = spans.last?.end ?? .zero
        for (o, l) in overlays where l != nil && !o.clip.isPhoto {
            bounds += [min(end, time(o.start)), min(end, time(o.start + o.duration))]
        }
        bounds.sort { CMTimeCompare($0, $1) < 0 }
        var unique: [CMTime] = []
        for b in bounds where unique.last.map({ CMTimeCompare($0, b) != 0 }) ?? true { unique.append(b) }
        var instructions: [VideoGradeInstruction] = []
        var k = 0
        while k + 1 < unique.count {
            let a = unique[k], b = unique[k + 1]
            k += 1
            let covering = spans.indices.filter { CMTimeCompare(spans[$0].start, a) <= 0 && CMTimeCompare(spans[$0].end, b) >= 0 }
            let shown = Array(covering.suffix(2))
            var kind = VideoTransitionKind.cut
            var tStart = 0.0, tEnd = 0.0
            if shown.count == 2 {
                let incoming = shown[1]
                kind = project.clips[incoming].transition?.kind ?? .cut
                tStart = starts[incoming]
                tEnd = starts[shown[0]] + project.clips[shown[0]].duration
            }
            let above = overlays.compactMap { o, l -> VideoLayerSpec? in
                guard let l, !o.clip.isPhoto, CMTimeCompare(time(o.start), b) < 0, CMTimeCompare(time(o.start + o.duration), a) > 0 else { return nil }
                return l
            }
            instructions.append(VideoGradeInstruction(
                timeRange: CMTimeRange(start: a, end: b), layers: shown.map { layers[$0] }, above: above, transition: kind,
                transitionStart: tStart, transitionEnd: tEnd, fadeIn: project.fadeIn, fadeOut: project.fadeOut, total: total,
                fps: VideoRate.exact(project.fps), stage: stage))
        }
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = deep ? VideoGradeDeepCompositor.self : VideoGradeCompositor.self
        vc.frameDuration = CMTime(value: VideoRate.frameTicks(project.fps), timescale: timescale)
        vc.renderSize = CGSize(width: project.width, height: project.height)
        vc.instructions = instructions
        return vc
    }

    /** [url]'s sound as mono float samples at [sampleRate] (for beat tracking), at most [maxSeconds] of it. */
    static func monoSamples(_ url: URL, sampleRate: Double = 44_100, maxSeconds: Double = 900) async throws -> [Float] {
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: maxSeconds, preferredTimescale: timescale))
        var samples: [Float] = []
        try await VideoSound.read(url, sampleRate: sampleRate, channels: 1, range: range) { samples += $0 }
        return samples
    }
}
