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
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RawBoy Desktop", isDirectory: true)
        let url = folder.appendingPathComponent("video-filler-v1.mov")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? await write(url)) != nil else { return nil }
        }
        guard let m = try? await VideoMedia.load(url), m.video != nil else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        cached = m
        return m
    }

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

/** One layer of a stretch of the timeline: which clip, from where, graded and framed how. */
struct VideoLayerSpec: @unchecked Sendable {
    let trackID: CMPersistentTrackID
    /** A photo clip's file (drawn from its texture), nil for video. */
    let photoPath: String?
    let photoSide: Int
    /** The clip's file is missing: nothing is drawn. */
    let missing: Bool
    let grade: ResolvedVideoGrade
    let turns: Int
    let flip: Bool
    let rect: SIMD4<Float>
    let motion: VideoMotion?
    /** The clip's span on the timeline, seconds (for the move's progress). */
    let clipStart: Double
    let clipEnd: Double
}

/** A stretch of the timeline where the same one or two clips show: how the compositor draws its frames. */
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

    init(timeRange: CMTimeRange, layers: [VideoLayerSpec], transition: VideoTransitionKind, transitionStart: Double,
         transitionEnd: Double, fadeIn: Double, fadeOut: Double, total: Double, fps: Double) {
        self.timeRange = timeRange
        self.layers = layers
        var ids: [NSValue] = []
        for l in layers where !l.missing && l.trackID != kCMPersistentTrackID_Invalid {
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
    }
}

/**
 * The custom compositor behind playback and export: each output frame is its one or two clips through
 * [VideoGradeRenderer] (crossfaded, dipped or pushed during a transition), faded from and to black at the ends. It takes
 * HDR and wide-colour frames untouched (log and HLG clips are decoded by the grade, not by AVFoundation's tone mapping)
 * and hands back BT.709 frames.
 */
final class VideoGradeCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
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
        let frame = Int((t * inst.fps).rounded())
        let p = VideoTimeline.transitionProgress(t, start: inst.transitionStart, end: inst.transitionEnd)
        var mix = VideoTimeline.layerMix(inst.transition, progress: p, layers: inst.layers.count)
        let fade = Float(VideoTimeline.fadeGain(t, fadeIn: inst.fadeIn, fadeOut: inst.fadeOut, total: inst.total))
        var draws: [VideoLayerDraw] = []
        for (k, layer) in inst.layers.enumerated() where !layer.missing && k < mix.count {
            let source: VideoLayerSource
            if let path = layer.photoPath {
                guard let texture = renderer.photo(path, maxSide: layer.photoSide) else { continue }
                source = .photo(texture)
            } else {
                guard let buffer = request.sourceFrame(byTrackID: layer.trackID) else { continue }
                source = .frame(buffer)
            }
            var rect = layer.rect
            if let m = layer.motion {
                let r = m.at((t - layer.clipStart) / max(1e-6, layer.clipEnd - layer.clipStart))
                rect = SIMD4(Float(r.x), Float(r.y), Float(r.w), Float(r.h))
            }
            mix[k].gain *= fade
            draws.append(VideoLayerDraw(source: source, grade: layer.grade, turns: layer.turns, flip: layer.flip, rect: rect,
                                        opacity: mix[k].opacity, gain: mix[k].gain, offsetX: mix[k].offset))
        }
        renderer.render(layers: draws, into: out, frame: frame) { error in
            if let error {
                request.finish(with: error)
            } else {
                request.finish(withComposedVideoFrame: out)
            }
        }
    }
}

/** The project laid into AVFoundation's objects: what the player plays and the exporter reads. */
struct BuiltTimeline: @unchecked Sendable {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition?
    let audioMix: AVMutableAudioMix
    let videoTracks: [AVMutableCompositionTrack]
    /** The two alternating video tracks' ids (invalid where a track held nothing), for [VideoTimeline.videoComposition]. */
    let trackIDs: [CMPersistentTrackID]
    let audioTracks: [AVMutableCompositionTrack]
    let duration: CMTime
}

enum VideoTimeline {
    static let timescale: CMTimeScale = 600

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: max(0, seconds), preferredTimescale: timescale) }

    /** Each clip's span on the timeline in composition time (the same rounding everywhere). */
    static func spans(_ project: VideoProject) -> [CMTimeRange] {
        let starts = project.starts
        return project.clips.indices.map { i in
            let s = time(starts[i]), e = time(starts[i] + project.clips[i].duration)
            return CMTimeRange(start: s, end: CMTimeCompare(e, s) > 0 ? e : CMTimeAdd(s, CMTime(value: 1, timescale: timescale)))
        }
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
     * Opacity, gain and shift of each of [layers] (1 or 2, older first) at [progress] through a transition of [kind]
     * (web `compose.ts`): a crossfade lays the new clip over the old, a dip goes through black, a push slides both.
     */
    static func layerMix(_ kind: VideoTransitionKind, progress p: Double, layers: Int)
        -> [(opacity: Float, gain: Float, offset: Float)]
    {
        guard layers >= 2 else { return Array(repeating: (1, 1, 0), count: max(0, layers)) }
        let q = Float(p)
        switch kind {
        case .fade: return [(1, 1, 0), (q, 1, 0)]
        case .dip: return q < 0.5 ? [(1, 1 - q * 2, 0), (0, 0, 0)] : [(0, 0, 0), (1, q * 2 - 1, 0)]
        case .push:
            let e = q * q * (3 - 2 * q)
            return [(1, 1, -e), (1, 1, 1 - e)]
        case .cut: return [(0, 0, 0), (1, 1, 0)]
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
     * Lays [project] out: clips alternate between two video tracks and two sound tracks (so a transition can overlap
     * them), photos play the filler clip under their picture, speeds scale the pieces, and each [VideoAudio] gets a track
     * of its own (looped to the end when asked). Volumes follow each piece's fades and ducking.
     */
    static func build(_ project: VideoProject, media: [String: VideoMedia], stills: [String: VideoStill],
                      filler: VideoMedia?) throws -> BuiltTimeline {
        let composition = AVMutableComposition()
        var videoTracks: [AVMutableCompositionTrack] = []
        var clipSound: [AVMutableCompositionTrack] = []
        for _ in 0..<2 {
            if let v = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) { videoTracks.append(v) }
            if let a = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) { clipSound.append(a) }
        }
        guard videoTracks.count == 2, clipSound.count == 2 else { throw VideoGradeRenderer.Failure(message: "Cannot make tracks") }
        let spans = spans(project)
        let starts = project.starts
        var videoEnd = [CMTime.zero, CMTime.zero]
        var soundEnd = [CMTime.zero, CMTime.zero]
        var soundKeys: [[(time: Double, level: Double)]] = [[], []]
        var soundUsed = [false, false]
        var talking: [(Double, Double)] = []  // stretches where a clip's own sound plays (music ducks)
        for (i, clip) in project.clips.enumerated() {
            let k = i % 2, span = spans[i]
            let m = clip.isPhoto ? nil : media[clip.path]
            let source: AVAssetTrack?
            let range: CMTimeRange
            if let m, let v = m.video {
                source = v
                let end = min(clip.sourceOut, m.duration > 0 ? m.duration : clip.sourceOut)
                range = CMTimeRange(start: time(clip.sourceIn), end: time(max(end, clip.sourceIn + project.minimumClip)))
            } else if let f = filler?.video {
                source = f
                range = CMTimeRange(start: .zero, duration: time(min(1, max(0.1, filler?.duration ?? 1))))
            } else {
                source = nil
                range = span
            }
            if let source {
                let gap = CMTimeSubtract(span.start, videoEnd[k])
                if CMTimeCompare(gap, .zero) > 0 { videoTracks[k].insertEmptyTimeRange(CMTimeRange(start: videoEnd[k], duration: gap)) }
                try videoTracks[k].insertTimeRange(range, of: source, at: span.start)
                if CMTimeCompare(range.duration, span.duration) != 0 {
                    videoTracks[k].scaleTimeRange(CMTimeRange(start: span.start, duration: range.duration), toDuration: span.duration)
                }
                videoEnd[k] = span.end
            }
            // The clip's own sound, faded at its ends and across its transitions.
            if let m, let audio = m.audio, clip.volume > 0, m.video != nil {
                let gap = CMTimeSubtract(span.start, soundEnd[k])
                if CMTimeCompare(gap, .zero) > 0 { clipSound[k].insertEmptyTimeRange(CMTimeRange(start: soundEnd[k], duration: gap)) }
                try clipSound[k].insertTimeRange(range, of: audio, at: span.start)
                if CMTimeCompare(range.duration, span.duration) != 0 {
                    clipSound[k].scaleTimeRange(CMTimeRange(start: span.start, duration: range.duration), toDuration: span.duration)
                }
                soundEnd[k] = span.end
                soundUsed[k] = true
                let start = starts[i], end = starts[i] + clip.duration
                let fadeIn = max(clip.fadeIn, project.overlap(i))
                let fadeOut = max(clip.fadeOut, i + 1 < project.clips.count ? project.overlap(i + 1) : 0)
                soundKeys[k] += VideoSoundEnvelope.keys(start: start, end: end, volume: clip.volume, fadeIn: fadeIn, fadeOut: fadeOut)
                talking.append((start, end))
            }
        }
        let total = spans.last?.end ?? .zero
        var audioTracks: [AVMutableCompositionTrack] = []
        var params: [AVMutableAudioMixInputParameters] = []
        for k in 0..<2 {
            if soundUsed[k] {
                let p = AVMutableAudioMixInputParameters(track: clipSound[k])
                apply(soundKeys[k], to: p)
                p.audioTimePitchAlgorithm = .spectral
                audioTracks.append(clipSound[k])
                params.append(p)
            } else {
                composition.removeTrack(clipSound[k])
            }
        }
        // Sound tracks under the clips.
        let totalSeconds = total.seconds
        for a in project.audio {
            guard let m = media[a.path], let audio = m.audio, m.duration > 0.05, a.start < totalSeconds,
                  let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { continue }
            let begin = time(a.start)
            let end = a.loop ? total : min(total, time(a.start + m.duration))
            let length = time(m.duration)
            if CMTimeCompare(begin, .zero) > 0 { track.insertEmptyTimeRange(CMTimeRange(start: .zero, duration: begin)) }
            var at = begin
            while CMTimeCompare(at, end) < 0 {
                let left = CMTimeSubtract(end, at)
                let piece = CMTimeCompare(left, length) < 0 ? left : length
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: audio, at: at)
                at = CMTimeAdd(at, piece)
            }
            let p = AVMutableAudioMixInputParameters(track: track)
            apply(VideoSoundEnvelope.keys(start: a.start, end: end.seconds, volume: a.volume, fadeIn: a.fadeIn,
                                          fadeOut: a.fadeOut, duck: a.duck, duckIntervals: talking), to: p)
            audioTracks.append(track)
            params.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        for k in 0..<2 where videoTracks[k].segments.isEmpty { composition.removeTrack(videoTracks[k]) }
        let usedVideo = videoTracks.filter { !$0.segments.isEmpty }
        let ids = videoTracks.map { $0.segments.isEmpty ? kCMPersistentTrackID_Invalid : $0.trackID }
        let video = usedVideo.isEmpty ? nil : videoComposition(project, media: media, stills: stills, trackIDs: ids)
        return BuiltTimeline(composition: composition, videoComposition: video, audioMix: mix, videoTracks: usedVideo,
                             trackIDs: ids, audioTracks: audioTracks, duration: total)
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

    /**
     * The video composition for [project], laid out exactly as [build] inserts the clips ([trackIDs]: the two video
     * tracks' ids): grade, framing or fade changes swap only this, without rebuilding the composition.
     */
    static func videoComposition(_ project: VideoProject, media: [String: VideoMedia], stills: [String: VideoStill],
                                 trackIDs: [CMPersistentTrackID]) -> AVMutableVideoComposition {
        let spans = spans(project)
        let starts = project.starts
        let outW = Double(project.width), outH = Double(project.height)
        let total = project.duration
        var layers: [VideoLayerSpec] = []
        for (i, clip) in project.clips.enumerated() {
            let track = trackIDs.count > i % 2 ? trackIDs[i % 2] : kCMPersistentTrackID_Invalid
            let size = pictureSize(clip, media: media, stills: stills)
            let missing = size == nil || track == kCMPersistentTrackID_Invalid
            let (w, h) = size ?? (outW, outH)
            let r = clip.crop.sampleRect(sourceWidth: w, sourceHeight: h, outWidth: outW, outHeight: outH)
            let source: VideoSourceFormat
            if clip.grade.source != .auto {
                source = clip.grade.source
            } else if clip.isPhoto {
                source = .rec709
            } else {
                source = VideoSourceFormat.guess(fileName: clip.name, transfer: media[clip.path]?.transfer)
            }
            var side = 0
            if clip.isPhoto {
                // Enough pixels for the tightest part shown (a move's tight end or the zoom), at most 4096.
                let tight = clip.motion.map { min($0.from.w, $0.to.w, $0.from.h, $0.to.h) } ?? min(r.width, r.height)
                let need = max(outW, outH) / max(0.05, tight)
                side = Int(min(4096, need, max(w, h)).rounded(.up))
            }
            layers.append(VideoLayerSpec(
                trackID: track, photoPath: clip.isPhoto ? clip.path : nil, photoSide: side, missing: missing,
                grade: ResolvedVideoGrade(clip.grade, source: source),
                turns: (clip.isPhoto ? 0 : (media[clip.path]?.turns ?? 0)) + clip.turns, flip: clip.flip,
                rect: SIMD4(Float(r.x), Float(r.y), Float(r.width), Float(r.height)), motion: clip.isPhoto ? clip.motion : nil,
                clipStart: starts[i], clipEnd: starts[i] + clip.duration))
        }
        // Stretches between every clip start and end; each shows the clips that cover it (one, or two in a transition).
        var bounds: [CMTime] = []
        for s in spans { bounds.append(s.start); bounds.append(s.end) }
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
            instructions.append(VideoGradeInstruction(
                timeRange: CMTimeRange(start: a, end: b), layers: shown.map { layers[$0] }, transition: kind,
                transitionStart: tStart, transitionEnd: tEnd, fadeIn: project.fadeIn, fadeOut: project.fadeOut, total: total,
                fps: Double(project.fps)))
        }
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = VideoGradeCompositor.self
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, project.fps)))
        vc.renderSize = CGSize(width: project.width, height: project.height)
        vc.instructions = instructions
        return vc
    }

    /** [url]'s sound as mono float samples at [sampleRate] (for beat tracking), at most [maxSeconds] of it. */
    static func monoSamples(_ url: URL, sampleRate: Double = 44_100, maxSeconds: Double = 900) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return [] }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: maxSeconds, preferredTimescale: 600))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(out) else { return [] }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? VideoGradeRenderer.Failure(message: "Cannot read the sound") }
        var samples: [Float] = []
        while let buffer = out.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var chunk = [Float](repeating: 0, count: count)
            chunk.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                               destination: raw.baseAddress!)
            }
            samples += chunk
        }
        return samples
    }
}
