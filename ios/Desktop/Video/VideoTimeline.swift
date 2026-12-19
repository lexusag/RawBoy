import AVFoundation
import CoreVideo
import Foundation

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

/** One clip's part of the composition: how the compositor draws its frames. */
final class VideoGradeInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    /** Grain moves every frame, so no frame may be reused. */
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let trackID: CMPersistentTrackID
    let grade: ResolvedVideoGrade
    let turns: Int
    let rect: SIMD4<Float>
    let fps: Double

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, grade: ResolvedVideoGrade, turns: Int, rect: SIMD4<Float>, fps: Double) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.requiredSourceTrackIDs = [NSNumber(value: trackID)]
        self.grade = grade
        self.turns = turns
        self.rect = rect
        self.fps = fps
    }
}

/**
 * The custom compositor behind playback and export: each output frame is the instruction's source frame through
 * [VideoGradeRenderer]. It takes HDR and wide-colour frames untouched (log and HLG clips are decoded by the grade, not by
 * AVFoundation's tone mapping) and hands back BT.709 frames.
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
              let source = request.sourceFrame(byTrackID: inst.trackID),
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
        let frame = Int((request.compositionTime.seconds * inst.fps).rounded())
        renderer.render(source: source, into: out, grade: inst.grade, turns: inst.turns, rect: inst.rect, frame: frame) { error in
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
    let videoTrack: AVMutableCompositionTrack?
    let audioTracks: [AVMutableCompositionTrack]
    let duration: CMTime
}

enum VideoTimeline {
    static let timescale: CMTimeScale = 600

    static func time(_ seconds: Double) -> CMTime { CMTime(seconds: max(0, seconds), preferredTimescale: timescale) }

    /**
     * Lays [project] out: clips one after another on one video track and one sound track, the music on a second sound
     * track (looped, faded out at the end). [media] holds every clip's and the music's opened file by path; clips whose
     * file is missing are left out.
     */
    static func build(_ project: VideoProject, media: [String: VideoMedia]) throws -> BuiltTimeline {
        let composition = AVMutableComposition()
        let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let soundTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var soundParams: AVMutableAudioMixInputParameters?
        if let soundTrack { soundParams = AVMutableAudioMixInputParameters(track: soundTrack) }
        var cursor = CMTime.zero
        for clip in project.clips {
            guard let m = media[clip.path], let source = m.video else { continue }
            let range = CMTimeRange(start: time(clip.sourceIn), duration: time(clip.duration))
            try videoTrack?.insertTimeRange(range, of: source, at: cursor)
            if let audio = m.audio, let soundTrack {
                try soundTrack.insertTimeRange(range, of: audio, at: cursor)
            }
            soundParams?.setVolume(Float(clip.volume), at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        var audioTracks: [AVMutableCompositionTrack] = []
        var params: [AVMutableAudioMixInputParameters] = []
        if let soundTrack, !soundTrack.segments.isEmpty, let soundParams {
            audioTracks.append(soundTrack)
            params.append(soundParams)
        } else if let soundTrack {
            composition.removeTrack(soundTrack)
        }
        if let music = project.music, let m = media[music.path], let audio = m.audio, m.duration > 0.1, cursor.seconds > 0,
           let musicTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        {
            var at = CMTime.zero
            let length = time(m.duration)
            while CMTimeCompare(at, cursor) < 0 {
                let left = CMTimeSubtract(cursor, at)
                let piece = CMTimeCompare(left, length) < 0 ? left : length
                try musicTrack.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: audio, at: at)
                at = CMTimeAdd(at, piece)
            }
            let p = AVMutableAudioMixInputParameters(track: musicTrack)
            let volume = Float(music.volume)
            p.setVolume(volume, at: .zero)
            let fade = min(music.fadeOut, cursor.seconds)
            if fade > 0 {
                p.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0,
                                timeRange: CMTimeRange(start: time(cursor.seconds - fade), end: cursor))
            }
            audioTracks.append(musicTrack)
            params.append(p)
        }
        let mix = AVMutableAudioMix()
        mix.inputParameters = params
        let video = videoTrack.flatMap { $0.segments.isEmpty ? nil : videoComposition(project, media: media, trackID: $0.trackID) }
        return BuiltTimeline(composition: composition, videoComposition: video, audioMix: mix,
                             videoTrack: videoTrack, audioTracks: audioTracks, duration: cursor)
    }

    /**
     * The video composition for [project] on a composition whose video track is [trackID], laid out exactly as [build]
     * inserts the clips: grade or reframing changes swap only this, without rebuilding the composition.
     */
    static func videoComposition(_ project: VideoProject, media: [String: VideoMedia], trackID: CMPersistentTrackID)
        -> AVMutableVideoComposition
    {
        var instructions: [VideoGradeInstruction] = []
        var cursor = CMTime.zero
        for clip in project.clips {
            guard let m = media[clip.path], m.video != nil else { continue }
            let duration = time(clip.duration)
            let source = clip.grade.source == .auto ? VideoSourceFormat.guess(fileName: clip.name, transfer: m.transfer)
                                                    : clip.grade.source
            let r = clip.crop.sampleRect(sourceWidth: m.width, sourceHeight: m.height,
                                         outWidth: Double(project.width), outHeight: Double(project.height))
            instructions.append(VideoGradeInstruction(
                timeRange: CMTimeRange(start: cursor, duration: duration), trackID: trackID,
                grade: ResolvedVideoGrade(clip.grade, source: source), turns: m.turns,
                rect: SIMD4(Float(r.x), Float(r.y), Float(r.width), Float(r.height)), fps: Double(project.fps)))
            cursor = CMTimeAdd(cursor, duration)
        }
        let vc = AVMutableVideoComposition()
        vc.customVideoCompositorClass = VideoGradeCompositor.self
        vc.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, project.fps)))
        vc.renderSize = CGSize(width: project.width, height: project.height)
        vc.instructions = instructions
        return vc
    }
}
