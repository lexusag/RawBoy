import AVFoundation
import Foundation
import VideoToolbox

/**
 * Smooth slow motion: a copy of a clip's used part with frames worked out between the recorded ones by Apple's frame
 * interpolation (Apple silicon, macOS 15.4 or later). The copy keeps the original's times, so the timeline only takes its
 * pictures from it; it is ProRes in `RawBoy Proxies`, made again whenever the part changes.
 */
enum VideoSlowMotion {
    static var isAvailable: Bool {
        guard #available(macOS 15.4, *) else { return false }
        return VTFrameRateConversionConfiguration.isSupported
    }

    /** How many frames for each recorded one a clip slowed to [speed] needs at [fps]: 2, 4 or 8; 1 when it has enough. */
    static func times(sourceFps: Double, speed: Double, fps: Double) -> Int {
        guard sourceFps > 0, speed > 0 else { return 1 }
        let need = fps / (sourceFps * speed)
        return need <= 1.05 ? 1 : need <= 2.1 ? 2 : need <= 4.2 ? 4 : 8
    }

    /** Writes [from]…[to] of [media] to [url] with [times] frames for each recorded one; its first frame is at 0 = [from]. */
    static func make(_ media: VideoMedia, from: Double, to: Double, times: Int, to url: URL, work: VideoWork) async throws {
        guard #available(macOS 15.4, *), isAvailable else {
            throw VideoFrames.Failure(message: "Smooth slow motion needs macOS 15.4 or later on Apple silicon")
        }
        try await interpolate(media, from: from, to: to, times: times, to: url, work: work)
    }

    @available(macOS 15.4, *)
    private static func interpolate(_ media: VideoMedia, from: Double, to: Double, times: Int, to url: URL, work: VideoWork) async throws {
        guard let track = media.video else { throw VideoFrames.Failure(message: "\(media.url.lastPathComponent) has no picture") }
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let width = Int(abs(size.width)), height = Int(abs(size.height))
        guard let configuration = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height, usePrecomputedFlow: false,
                                                                    qualityPrioritization: .normal, revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw VideoFrames.Failure(message: "This picture size can't be interpolated (\(width) × \(height))") }
        let processor = VTFrameProcessor()
        try processor.startSession(configuration: configuration)
        defer { processor.endSession() }

        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, configuration.destinationPixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { throw VideoFrames.Failure(message: "No memory for frames") }

        let part = url.deletingPathExtension().appendingPathExtension("part.mov")
        try? FileManager.default.removeItem(at: part)
        let writer = try AVAssetWriter(outputURL: part, fileType: .mov)
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: width, AVVideoHeightKey: height]
        // Tagged like the original: the grade decides by these tags.
        if let f = formats.first {
            func tag(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(f, extensionKey: key) as? String }
            if let p = tag(kCMFormatDescriptionExtension_ColorPrimaries), let t = tag(kCMFormatDescriptionExtension_TransferFunction),
               let m = tag(kCMFormatDescriptionExtension_YCbCrMatrix) {
                settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m]
            }
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = VideoTimeline.timescale
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VideoFrames.Failure(message: "Cannot write \(url.lastPathComponent)") }
        writer.startSession(atSourceTime: .zero)

        func write(_ b: CVPixelBuffer, _ t: Double) async throws {
            while !input.isReadyForMoreMediaData {
                try work.check()
                // A writer that failed never gets ready again.
                guard writer.status == .writing else {
                    throw writer.error ?? VideoFrames.Failure(message: "Cannot write \(url.lastPathComponent)")
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard adaptor.append(b, withPresentationTime: VideoTimeline.time(max(0, t - from))) else {
                throw writer.error ?? VideoFrames.Failure(message: "Cannot write \(url.lastPathComponent)")
            }
        }

        let reader = try AVAssetReader(asset: media.asset)
        reader.timeRange = CMTimeRange(start: VideoTimeline.time(from), end: VideoTimeline.time(to))
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: configuration.sourcePixelBufferAttributes as [String: Any])
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw VideoFrames.Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? VideoFrames.Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        do {
            var before: (CVPixelBuffer, Double)?
            let phases = (1..<max(2, times)).map { Float($0) / Float(times) }
            while let sample = out.copyNextSampleBuffer() {
                try work.check()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if let (last, was) = before, times > 1 {
                    let made: [CVPixelBuffer] = try phases.map { _ in
                        var b: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
                        guard let b else { throw VideoFrames.Failure(message: "No memory for frames") }
                        return b
                    }
                    let at = phases.map { was + (t - was) * Double($0) }
                    guard let a = VTFrameProcessorFrame(buffer: last, presentationTimeStamp: VideoTimeline.time(was)),
                          let b = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: VideoTimeline.time(t)),
                          let parameters = VTFrameRateConversionParameters(
                              sourceFrame: a, nextFrame: b, opticalFlow: nil, interpolationPhase: phases, submissionMode: .sequential,
                              destinationFrames: zip(made, at).compactMap { VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: VideoTimeline.time($1)) })
                    else { throw VideoFrames.Failure(message: "These frames can't be interpolated") }
                    _ = try await processor.process(parameters: parameters)
                    for (m, when) in zip(made, at) { try await write(m, when) }
                }
                try await write(buffer, t)
                before = (buffer, t)
                work.progress = (t - from) / max(0.01, to - from)
            }
            if reader.status == .failed { throw reader.error ?? VideoFrames.Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VideoFrames.Failure(message: "Cannot write \(url.lastPathComponent)") }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }
}
