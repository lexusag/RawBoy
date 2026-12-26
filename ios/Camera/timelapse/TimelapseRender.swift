import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/**
 * Turns a package's source into what the editor shows and what leaves the app: one composition (trim, speed, loop) with
 * a video composition (crop), played as it is for the preview, exported to an MP4 or written as a GIF. The source is
 * never changed. No UIKit.
 */
enum TimelapseRender {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /** A render of the package under some edits. */
    struct Plan {
        let composition: AVMutableComposition
        let videoComposition: AVMutableVideoComposition
        let size: CGSize
        /** The preview's picture rules: nil when the whole frame shows and the track's own transform is enough. */
        let previewComposition: AVVideoComposition?
        var seconds: Double { composition.duration.seconds }
    }

    /** What a source file is: read once when the take ends and kept in the manifest. */
    struct Probe {
        var duration: Double
        var width: Int
        var height: Int
        var fps: Double
        var frames: Int
    }

    static func probe(_ source: URL) async -> Probe? {
        let asset = AVURLAsset(url: source)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform, fps) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        else { return nil }
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        let rate = Double(fps) > 1 ? Double(fps) : 30
        return Probe(duration: duration.seconds, width: Int(abs(shown.width).rounded()), height: Int(abs(shown.height).rounded()),
                     fps: rate, frames: Int((duration.seconds * rate).rounded()))
    }

    /** The composition for `edits`. [forVideo]: a loop repeats the clip (a GIF has its own loop flag). */
    static func plan(source: URL, edits: TimelapseEdits, forVideo: Bool = true) async throws -> Plan {
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration)
        guard duration.seconds > 0, let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(message: "The recording has no picture")
        }
        let (natural, transform, nominal) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let shown = CGRect(origin: .zero, size: natural).applying(transform)
        let frameW = abs(shown.width)
        let frameH = abs(shown.height)

        let trim = edits.clampedTrim(duration: duration.seconds)
        let start = CMTime(seconds: trim.start * duration.seconds, preferredTimescale: 600)
        let end = CMTime(seconds: trim.end * duration.seconds, preferredTimescale: 600)
        let range = CMTimeRange(start: start, end: min(end, duration))
        let speed = Int32(max(1, edits.speed))
        let scaled = CMTimeMultiplyByRatio(range.duration, multiplier: 1, divisor: speed)

        let composition = AVMutableComposition()
        guard let out = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure(message: "Could not build the clip")
        }
        var cursor = CMTime.zero
        let repeats = forVideo && edits.loop ? TimelapseEdits.loopRepeats : 1
        for _ in 0..<repeats {
            try out.insertTimeRange(range, of: track, at: cursor)
            out.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: scaled)
            cursor = CMTimeAdd(cursor, scaled)
        }

        let cut = edits.croppedSize(width: Int(frameW.rounded()), height: Int(frameH.rounded()))
        let renderSize = CGSize(width: cut.width, height: cut.height)
        let offset = CGAffineTransform(translationX: -(frameW - renderSize.width) / 2, y: -(frameH - renderSize.height) / 2)

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: out)
        layer.setTransform(transform.concatenating(offset), at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: composition.duration)
        instruction.layerInstructions = [layer]

        let video = AVMutableVideoComposition()
        video.renderSize = renderSize
        // A 24 fps recording stays 24; everything else is 30. The sped-up source has far more frames than that: the
        // composition picks the ones that fall on the output's grid.
        video.frameDuration = CMTime(value: 1, timescale: nominal > 0 && nominal < 27 ? 24 : 30)
        video.instructions = [instruction]
        if let format = try await track.load(.formatDescriptions).first,
           let ext = CMFormatDescriptionGetExtensions(format) as? [String: Any] {
            video.colorPrimaries = ext[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            video.colorTransferFunction = ext[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            video.colorYCbCrMatrix = ext[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String
        }
        // The player draws frames as they come: the whole frame needs no composition (it only decides what an export's
        // frame grid is, and some simulators draw black under it). The track's transform keeps a phone's portrait upright.
        out.preferredTransform = transform
        return Plan(composition: composition, videoComposition: video, size: renderSize,
                    previewComposition: edits.crop == .original ? nil : video)
    }

    // MARK: - Video

    /** Writes the MP4 (HEVC where the phone has it). [progress] 0...1, called from any thread. */
    static func exportVideo(_ plan: Plan, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let presets = AVAssetExportSession.exportPresets(compatibleWith: plan.composition)
        let preset = presets.contains(AVAssetExportPresetHEVCHighestQuality) ? AVAssetExportPresetHEVCHighestQuality
            : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: plan.composition, presetName: preset) else {
            throw Failure(message: "The phone can't export this clip")
        }
        session.videoComposition = plan.videoComposition
        try await run(session, to: url, progress: progress)
    }

    /** Runs [session] into an MP4 at [url]: progress 0...1, a cancelled task cancels the export and removes the file. */
    static func run(_ session: AVAssetExportSession, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        session.outputURL = url
        session.outputFileType = .mp4
        let box = SessionBox(session)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { poll.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                box.session.exportAsynchronously { done.resume() }
            }
        } onCancel: {
            box.session.cancelExport()
        }
        // Cancelled before `exportAsynchronously` ran (the handler fired on a session that had not started).
        if Task.isCancelled, session.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        }
        switch session.status {
        case .completed:
            progress(1)
        case .cancelled:
            try? FileManager.default.removeItem(at: url)
            throw CancellationError()
        default:
            try? FileManager.default.removeItem(at: url)
            throw Failure(message: session.error?.localizedDescription ?? "Export failed")
        }
    }

    private final class SessionBox: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    // MARK: - GIF

    /** Pictures a GIF of this plan has at `fps`: at most `TimelapseGifEstimate.maxSeconds` of it. */
    static func gifFrames(seconds: Double, fps: Int) -> Int {
        max(1, Int((min(seconds, TimelapseGifEstimate.maxSeconds) * Double(fps)).rounded()))
    }

    /** The size a GIF `width` px wide has: the plan's shape, even numbers. */
    static func gifSize(of plan: Plan, width: Int) -> (width: Int, height: Int) {
        let w = min(width, Int(plan.size.width))
        let h = Int((Double(w) * plan.size.height / max(1, plan.size.width)).rounded())
        return (w, max(2, h))
    }

    /** Writes the GIF (endless loop). Returns the number of pictures. */
    @discardableResult
    static func exportGif(_ plan: Plan, width: Int, fps: Int, to url: URL,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> Int {
        try? FileManager.default.removeItem(at: url)
        let count = gifFrames(seconds: plan.seconds, fps: fps)
        let size = gifSize(of: plan, width: width)
        let generator = AVAssetImageGenerator(asset: plan.composition)
        generator.videoComposition = plan.videoComposition
        generator.maximumSize = CGSize(width: size.width, height: size.height)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: CMTimeScale(fps * 2))
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: CMTimeScale(fps * 2))
        let times = (0..<count).map { CMTime(seconds: Double($0) / Double(fps), preferredTimescale: 600) }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw Failure(message: "Could not create the GIF")
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / Double(fps)]] as CFDictionary
        var written = 0
        var last: CGImage?
        var leadingFailed = 0  // pictures that failed before the first success: they repeat the first one that works
        do {
            for await result in generator.images(for: times) {
                try Task.checkCancellation()
                if case .success(_, let read, _) = result {
                    let image = asShown(read)
                    // The destination was told `count` pictures: leading failures take the first good one.
                    for _ in 0...leadingFailed where written < count {
                        CGImageDestinationAddImage(destination, image, frameProps)
                        written += 1
                    }
                    leadingFailed = 0
                    last = image
                } else if last == nil {
                    leadingFailed += 1
                } else if let last, written < count {
                    // A picture the generator could not make repeats the one before: the GIF keeps the count it was told.
                    CGImageDestinationAddImage(destination, last, frameProps)
                    written += 1
                }
                progress(Double(written) / Double(count))
            }
            try Task.checkCancellation()
        } catch {
            // A cancelled export leaves no partial file.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        guard written > 0, CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw Failure(message: "Could not write the GIF")
        }
        return written
    }

    // MARK: - Pictures of the source

    /** The first frame as a JPEG, for the gallery's tile. */
    static func writeCover(source: URL, to url: URL, maxSide: CGFloat = 720) async -> Bool {
        guard let image = await frame(of: source, at: 0, maxSide: maxSide),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /**
     * A frame read out of a video, as a player shows it. The camera's videos hold sRGB levels and are tagged BT.709,
     * which the screen plays as they are; the same frame as a picture is converted and came out about 10 levels lighter.
     */
    static func asShown(_ image: CGImage) -> CGImage {
        let bt709 = [CGColorSpace.itur_709 as String, "kCGColorSpaceCoreMedia709"]
        guard let name = image.colorSpace?.name as String?, bt709.contains(name),
              let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return image }
        return image.copy(colorSpace: srgb) ?? image
    }

    static func frame(of source: URL, at seconds: Double, maxSide: CGFloat) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        return (try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image).map(asShown)
    }

    /** `count` pictures spread over the source for the trim bar. */
    static func strip(of source: URL, count: Int, maxSide: CGFloat) async -> [CGImage] {
        let asset = AVURLAsset(url: source)
        guard let duration = try? await asset.load(.duration), duration.seconds > 0, count > 0 else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxSide, height: maxSide)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 2, preferredTimescale: 600)
        let times = (0..<count).map { CMTime(seconds: duration.seconds * (Double($0) + 0.5) / Double(count), preferredTimescale: 600) }
        var images: [CGImage] = []
        for await result in generator.images(for: times) {
            if case .success(_, let image, _) = result { images.append(asShown(image)) }
        }
        return images
    }
}
