import AVFoundation
import CoreVideo
import Foundation

/**
 * Exports a [BuiltTimeline]: AVAssetReader runs the composition through the grade compositor and mixes the sound,
 * AVAssetWriter encodes with VideoToolbox (H.264 / HEVC with a quality or an average bitrate, or ProRes 422 HQ) and AAC.
 * Multi-pass asks VideoToolbox for as many passes as it wants (`performsMultiPassEncodingIfSupported`), re-reading the
 * time ranges it names; where the encoder does only one, the editor's own second pass corrects a size target
 * ([VideoExportMath.correctedBitrate]).
 */
final class VideoExporter: @unchecked Sendable {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private let lock = NSLock()
    private var cancelled = false

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    /** The writer's video settings for [settings] at [width] x [height]; [writer] says which it accepts. */
    static func videoSettings(_ settings: VideoExportSettings, width: Int, height: Int, fps: Int, duration: Double,
                              bitrate override: Double? = nil, writer: AVAssetWriter) -> [String: Any] {
        let colour: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        var base: [String: Any] = [AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoColorPropertiesKey: colour]
        switch settings.codec {
        case .proRes422HQ:
            base[AVVideoCodecKey] = AVVideoCodecType.proRes422HQ
            return base
        case .h264:
            base[AVVideoCodecKey] = AVVideoCodecType.h264
        case .hevc:
            base[AVVideoCodecKey] = AVVideoCodecType.hevc
        }
        var compression: [String: Any] = [AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps * 2]
        if settings.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if let bitrate = override ?? VideoExportMath.videoBitrate(settings, duration: duration) {
            compression[AVVideoAverageBitRateKey] = max(100_000, Int(bitrate))
        } else {
            // Quality mode: VideoToolbox's quality where the writer takes it, else a bitrate standing in for it.
            var q = compression
            q[AVVideoQualityKey] = min(max(settings.quality, 0), 1)
            var withQuality = base
            withQuality[AVVideoCompressionPropertiesKey] = q
            if writer.canApply(outputSettings: withQuality, forMediaType: .video) { return withQuality }
            compression[AVVideoAverageBitRateKey] = Int(VideoExportMath.bitrateForQuality(settings.quality, width: width,
                                                                                         height: height, fps: fps))
        }
        base[AVVideoCompressionPropertiesKey] = compression
        return base
    }

    /** What an export did: how many passes the encoder ran and the file's size. */
    struct Result: Sendable {
        let passes: Int
        let bytes: Int64
    }

    /**
     * Writes [range] of [timeline] to [url] (replaced if it exists), the video at [bitrate] bits/s when given (else as
     * [settings] say). [onProgress] gets 0...1 of the current pass and the pass number from a background thread.
     * Throws when cancelled, leaving no file behind.
     */
    func export(_ timeline: BuiltTimeline, project: VideoProject, settings: VideoExportSettings, range: CMTimeRange,
                bitrate: Double? = nil, to url: URL,
                onProgress: @escaping @Sendable (Double, Int) -> Void) async throws -> Result {
        guard !timeline.videoTracks.isEmpty, let videoComposition = timeline.videoComposition else {
            throw Failure(message: "The timeline has no video")
        }
        let duration = range.duration.seconds
        guard duration > 0 else { throw Failure(message: "The timeline is empty") }
        try? FileManager.default.removeItem(at: url)
        let multiPass = settings.multiPass && settings.codec.hasRateControl

        let reader = try AVAssetReader(asset: timeline.composition)
        reader.timeRange = range
        let videoOut = AVAssetReaderVideoCompositionOutput(
            videoTracks: timeline.videoTracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOut.videoComposition = videoComposition
        videoOut.alwaysCopiesSampleData = false
        // Later passes re-read the ranges the encoder names.
        videoOut.supportsRandomAccess = multiPass
        guard reader.canAdd(videoOut) else { throw Failure(message: "Cannot read the timeline's video") }
        reader.add(videoOut)
        var audioOut: AVAssetReaderAudioMixOutput?
        if !timeline.audioTracks.isEmpty {
            let out = AVAssetReaderAudioMixOutput(audioTracks: timeline.audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            out.audioMix = timeline.audioMix
            out.audioTimePitchAlgorithm = .spectral
            if reader.canAdd(out) {
                reader.add(out)
                audioOut = out
            }
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: settings.codec == .proRes422HQ ? .mov : .mp4)
        let vSettings = Self.videoSettings(settings, width: project.width, height: project.height, fps: project.fps,
                                           duration: duration, bitrate: bitrate, writer: writer)
        guard writer.canApply(outputSettings: vSettings, forMediaType: .video) else {
            throw Failure(message: "This Mac cannot encode \(settings.codec.label) at \(project.width) × \(project.height)")
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
        videoIn.expectsMediaDataInRealTime = false
        videoIn.performsMultiPassEncodingIfSupported = multiPass
        guard writer.canAdd(videoIn) else { throw Failure(message: "Cannot write the video track") }
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: Int(settings.audioBitsPerSecond),
            ])
            a.expectsMediaDataInRealTime = false
            if writer.canAdd(a) {
                writer.add(a)
                audioIn = a
            }
        }

        guard writer.startWriting() else { throw writer.error ?? Failure(message: "Cannot start writing") }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? Failure(message: "Cannot start reading")
        }
        writer.startSession(atSourceTime: range.start)
        let start = range.start.seconds
        let passes = Flag()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            group.enter()
            let queue = DispatchQueue(label: "RawBoy-video-export-v")
            if multiPass {
                pumpPasses(videoIn, videoOut, reader: reader, queue: queue, passes: passes, done: { group.leave() }) { sample, pass in
                    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
                    if t.isFinite { onProgress(min(1, max(0, t / duration)), pass) }
                }
            } else {
                passes.count = 1
                pump(videoIn, videoOut, queue: queue, done: { group.leave() }) { sample in
                    let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
                    if t.isFinite { onProgress(min(1, max(0, t / duration)), 1) }
                }
            }
            if let audioIn, let audioOut {
                group.enter()
                pump(audioIn, audioOut, queue: DispatchQueue(label: "RawBoy-video-export-a"), done: { group.leave() }) { _ in }
            }
            group.notify(queue: .global()) { continuation.resume() }
        }

        if isCancelled || reader.status == .failed {
            let error = reader.error
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            if isCancelled { throw CancellationError() }
            throw error ?? Failure(message: "Reading the timeline failed")
        }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: url)
            throw writer.error ?? Failure(message: "Writing the file failed")
        }
        onProgress(1, passes.count)
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
        return Result(passes: max(1, passes.count), bytes: bytes)
    }

    /**
     * Multi-pass: the input describes each pass (the first covers everything; later ones the ranges the encoder wants
     * again); each is read and appended, then marked finished; no description means done. An encoder that can't do more
     * than one pass describes just the first.
     */
    private func pumpPasses(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, reader: AVAssetReader,
                            queue: DispatchQueue, passes: Flag, done: @escaping () -> Void,
                            onSample: @escaping (CMSampleBuffer, Int) -> Void) {
        let left = Flag()
        func finish() {
            guard !left.value else { return }
            left.value = true
            input.markAsFinished()
            if output.supportsRandomAccess { output.markConfigurationAsFinal() }
            done()
        }
        input.respondToEachPassDescription(on: queue) { [self] in
            guard !left.value else { return }
            if isCancelled || reader.status != .reading { return finish() }
            guard let description = input.currentPassDescription else { return finish() }
            passes.count += 1
            let pass = passes.count
            if pass > 1 { output.reset(forReadingTimeRanges: description.sourceTimeRanges) }
            let ended = Flag()
            input.requestMediaDataWhenReady(on: queue) { [self] in
                guard !ended.value, !left.value else { return }
                while input.isReadyForMoreMediaData {
                    if isCancelled {
                        ended.value = true
                        return finish()
                    }
                    guard let sample = output.copyNextSampleBuffer() else {
                        ended.value = true
                        if reader.status == .failed { return finish() }
                        input.markCurrentPassAsFinished()
                        return
                    }
                    if !input.append(sample) {
                        ended.value = true
                        return finish()
                    }
                    onSample(sample, pass)
                }
            }
        }
    }

    /** Copies samples from [output] to [input] as fast as the encoder takes them; [done] once, at the end or on cancel. */
    private func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, queue: DispatchQueue,
                      done: @escaping () -> Void, onSample: @escaping (CMSampleBuffer) -> Void) {
        let finished = Flag()
        input.requestMediaDataWhenReady(on: queue) { [self] in
            guard !finished.value else { return }
            while input.isReadyForMoreMediaData {
                if isCancelled {
                    finished.value = true
                    input.markAsFinished()
                    done()
                    return
                }
                guard let sample = output.copyNextSampleBuffer() else {
                    finished.value = true
                    input.markAsFinished()
                    done()
                    return
                }
                if !input.append(sample) {
                    finished.value = true
                    input.markAsFinished()
                    done()
                    return
                }
                onSample(sample)
            }
        }
    }

    /** A flag the reader/writer callback sets (a box: the callback may not mutate a captured var). */
    private final class Flag: @unchecked Sendable {
        var value = false
        var count = 0
    }
}
