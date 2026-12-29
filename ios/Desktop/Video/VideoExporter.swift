import AVFoundation
import CoreVideo
import Foundation
import VideoToolbox

/**
 * Exports a [BuiltTimeline]: AVAssetReader runs the composition through the grade compositor and mixes the sound,
 * AVAssetWriter encodes with VideoToolbox (H.264 / HEVC with a quality or an average bitrate, or ProRes 422 HQ) and AAC.
 * Multi-pass asks VideoToolbox for as many passes as it wants (`performsMultiPassEncodingIfSupported`), re-reading the
 * time ranges it names, each with a reader of its own ([PassFrames]); where the encoder does only one, the editor's own second pass corrects a size target
 * ([VideoExportMath.correctedBitrate]). 10-bit exports take the compositor's half-float frames and only the encoder cuts
 * them. With even loudness the mix is listened to once first, then brought to the target with its peaks held.
 */
final class VideoExporter: @unchecked Sendable {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /** The reader stopped answering: worth another try, unlike a [Failure]. */
    struct Stalled: LocalizedError {
        var errorDescription: String? { "The export stopped moving." }
    }

    private let lock = NSLock()
    private var cancelled = false
    /** One pump was given up: the other has to end too. */
    private var stopped = false
    /** How many seconds one frame may take, and how long a cancelled export waits for the frame it is at. */
    var patience = 60.0, cancelPatience = 5.0

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }
    private var isStopped: Bool { lock.withLock { cancelled || stopped } }

    /** The writer's video settings for [settings] at [width] x [height]; [writer] says which it accepts. */
    static func videoSettings(_ settings: VideoExportSettings, width: Int, height: Int, fps: Double, duration: Double,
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
        var compression: [String: Any] = [AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                                          AVVideoMaxKeyFrameIntervalKey: Int((fps * 2).rounded())]
        if settings.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        if settings.codec == .hevc, settings.writesTenBit {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
        }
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
     * [settings] say), with [evenLoudness] brought to [VideoLoudness.target]. [onProgress] gets 0...1 of the current pass and the pass number from a background thread.
     * Throws when cancelled, leaving no file behind.
     */
    func export(_ timeline: BuiltTimeline, project: VideoProject, settings: VideoExportSettings, range: CMTimeRange,
                bitrate: Double? = nil, evenLoudness: Bool = false, to url: URL,
                onProgress: @escaping @Sendable (Double, Int) -> Void) async throws -> Result {
        guard !timeline.videoTracks.isEmpty, let videoComposition = timeline.videoComposition else {
            throw Failure(message: "The timeline has no video")
        }
        let duration = range.duration.seconds
        guard duration > 0 else { throw Failure(message: "The timeline is empty") }
        try? FileManager.default.removeItem(at: url)
        let multiPass = settings.multiPass && settings.codec.hasRateControl

        var limiter: VideoLimiter?
        if evenLoudness, !timeline.audioTracks.isEmpty {
            let gain = try measure(timeline, range: range)
            if isCancelled { throw CancellationError() }
            limiter = VideoLimiter(gain: gain)
        }

        let format = !settings.writesTenBit ? kCVPixelFormatType_32BGRA
            : settings.codec == .proRes422HQ ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        let pictures = try PassFrames(range: range) { part in
            let reader = try AVAssetReader(asset: timeline.composition)
            reader.timeRange = part
            let out = AVAssetReaderVideoCompositionOutput(
                videoTracks: timeline.videoTracks, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
            out.videoComposition = videoComposition
            out.alwaysCopiesSampleData = false
            guard reader.canAdd(out) else { throw Failure(message: "Cannot read the timeline's video") }
            reader.add(out)
            return (reader, out)
        }
        // The sound has a reader of its own: the pictures' are replaced from pass to pass.
        var soundReader: AVAssetReader?
        var audioOut: AVAssetReaderAudioMixOutput?
        if !timeline.audioTracks.isEmpty {
            let r = try AVAssetReader(asset: timeline.composition)
            r.timeRange = range
            let out = Self.soundOutput(timeline, float: limiter != nil)
            if r.canAdd(out) {
                r.add(out)
                soundReader = r
                audioOut = out
            }
        }

        let writer = try AVAssetWriter(outputURL: url, fileType: settings.codec == .proRes422HQ ? .mov : .mp4)
        // The index goes first, so a site can start on the file before it has all of it.
        writer.shouldOptimizeForNetworkUse = true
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
                // More than the encoder takes for 48 kHz stereo fails only when the file is finished.
                AVEncoderBitRateKey: Int(min(320_000, max(64_000, settings.audioBitsPerSecond))),
            ])
            a.expectsMediaDataInRealTime = false
            if writer.canAdd(a) {
                writer.add(a)
                audioIn = a
            }
        }

        guard writer.startWriting() else { throw writer.error ?? Failure(message: "Cannot start writing") }
        if let soundReader, !soundReader.startReading() {
            writer.cancelWriting()
            throw soundReader.error ?? Failure(message: "Cannot read the sound")
        }
        writer.startSession(atSourceTime: range.start)
        let start = range.start.seconds
        let passes = Flag()

        let group = DispatchGroup()
        group.enter()
        let video = Pump(videoIn) { group.leave() }
        var pumps = [video]
        let onSample: @Sendable (CMSampleBuffer, Int) -> Void = { sample, pass in
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds - start
            if t.isFinite { onProgress(min(1, max(0, t / duration)), pass) }
        }
        let videoQueue = DispatchQueue(label: "RawBoy-video-export-v")
        if multiPass {
            pumpPasses(video, pictures, queue: videoQueue, passes: passes, onSample: onSample)
        } else {
            passes.count = 1
            pump(video, queue: videoQueue, next: { pictures.next() }) { onSample($0, 1) }
        }
        if let audioIn, let audioOut {
            group.enter()
            let audio = Pump(audioIn) { group.leave() }
            pumps.append(audio)
            let queue = DispatchQueue(label: "RawBoy-video-export-a")
            if let limiter {
                pumpLimited(audio, audioOut, limiter: limiter, queue: queue)
            } else {
                pump(audio, queue: queue, next: { audioOut.copyNextSampleBuffer() }) { _ in }
            }
        }
        let watcher = watch(pumps)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: .global()) { continuation.resume() }
        }
        watcher.cancel()

        let stalled = pumps.contains { $0.isGivenUp }
        // An abandoned reader still belongs to the thread that waits in it.
        let error = stalled ? Stalled() : pictures.error ?? (soundReader?.status == .failed ? soundReader?.error ?? Failure(message: "Cannot read the sound") : nil)
        if isCancelled || error != nil {
            if !stalled {
                pictures.close()
                soundReader?.cancelReading()
            }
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

    /** The timeline's mixed sound, 48 kHz stereo. */
    private static func soundOutput(_ timeline: BuiltTimeline, float: Bool) -> AVAssetReaderAudioMixOutput {
        let out = AVAssetReaderAudioMixOutput(audioTracks: timeline.audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: float ? 32 : 16, AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        out.audioMix = timeline.audioMix
        out.audioTimePitchAlgorithm = .spectral
        return out
    }

    /** Listens to the mix of [range] and returns the gain that evens its loudness out. */
    private func measure(_ timeline: BuiltTimeline, range: CMTimeRange) throws -> Float {
        let reader = try AVAssetReader(asset: timeline.composition)
        reader.timeRange = range
        let out = Self.soundOutput(timeline, float: true)
        guard reader.canAdd(out) else { return 1 }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? Failure(message: "Cannot read the sound") }
        var meter = VideoLoudness()
        while !isCancelled, let sample = out.copyNextSampleBuffer() {
            autoreleasepool { meter.add(Self.floats(sample)) }
        }
        if reader.status == .failed { throw reader.error ?? Failure(message: "Cannot read the sound") }
        reader.cancelReading()
        return meter.gain
    }

    /** A float PCM buffer's samples. */
    static func floats(_ sample: CMSampleBuffer) -> [Float] {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return [] }
        let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        let status = out.withUnsafeMutableBytes { raw in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: raw.baseAddress!)
        }
        return status == kCMBlockBufferNoErr ? out : []
    }

    /** [samples] (interleaved stereo) as a buffer starting at frame [at] after [origin]. */
    private static func buffer(_ samples: [Float], format: CMAudioFormatDescription, origin: CMTime, at: Int64) -> CMSampleBuffer? {
        let bytes = samples.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let block,
              samples.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) })
                == kCMBlockBufferNoErr
        else { return nil }
        var out: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: samples.count / 2,
            presentationTimeStamp: CMTimeAdd(origin, CMTime(value: at, timescale: 48_000)), packetDescriptions: nil, sampleBufferOut: &out)
        return out
    }

    /** As [pump], through the limiter; its look-ahead is taken out again, so sound and picture stay together. */
    private func pumpLimited(_ pump: Pump, _ output: AVAssetReaderOutput, limiter: VideoLimiter, queue: DispatchQueue) {
        final class State: @unchecked Sendable {
            var limiter: VideoLimiter
            var skip: Int
            var written: Int64 = 0
            var origin: CMTime?
            var format: CMAudioFormatDescription?
            init(_ l: VideoLimiter) {
                limiter = l
                skip = l.delay * 2
            }
        }
        let state = State(limiter)
        let input = pump.input
        input.requestMediaDataWhenReady(on: queue) { [self] in
            while !pump.hasEnded, input.isReadyForMoreMediaData {
                if isStopped { return pump.finish() }
                var samples: [Float]
                let last: Bool
                let sample = pump.read { output.copyNextSampleBuffer() }
                if pump.hasEnded { return }
                if let sample {
                    if state.origin == nil {
                        state.origin = CMSampleBufferGetPresentationTimeStamp(sample)
                        state.format = CMSampleBufferGetFormatDescription(sample)
                    }
                    samples = Self.floats(sample)
                    state.limiter.process(&samples)
                    last = false
                } else {
                    samples = state.limiter.flush()
                    last = true
                }
                let drop = min(state.skip, samples.count)
                state.skip -= drop
                samples.removeFirst(drop)
                if !samples.isEmpty, let origin = state.origin, let format = state.format,
                   let b = Self.buffer(samples, format: format, origin: origin, at: state.written) {
                    state.written += Int64(samples.count / 2)
                    if !input.append(b) { return pump.finish() }
                }
                if last { return pump.finish() }
            }
        }
    }

    /**
     * Multi-pass: the input describes each pass (the first covers everything; later ones the ranges the encoder wants
     * again); each is read and appended, then marked finished; no description means done. An encoder that can't do more
     * than one pass describes just the first.
     */
    private func pumpPasses(_ pump: Pump, _ pictures: PassFrames, queue: DispatchQueue, passes: Flag,
                            onSample: @escaping (CMSampleBuffer, Int) -> Void) {
        let input = pump.input
        input.respondToEachPassDescription(on: queue) { [self] in
            guard !pump.hasEnded else { return }
            guard !isStopped, let description = input.currentPassDescription else { return pump.finish() }
            passes.count += 1
            let pass = passes.count
            if pass > 1, !pictures.readAgain(description.sourceTimeRanges.map(\.timeRangeValue)) {
                return input.markCurrentPassAsFinished()
            }
            let ended = Flag()
            input.requestMediaDataWhenReady(on: queue) { [self] in
                while !ended.value, !pump.hasEnded, input.isReadyForMoreMediaData {
                    if isStopped { return pump.finish() }
                    let sample = pump.read { pictures.next() }
                    if pump.hasEnded { return }
                    guard let sample else {
                        ended.value = true
                        if pictures.error != nil { return pump.finish() }
                        return input.markCurrentPassAsFinished()
                    }
                    if !input.append(sample) { return pump.finish() }
                    onSample(sample, pass)
                }
            }
        }
    }

    /** Copies samples from [next] to the input as fast as the encoder takes them, until there are none or the export is cancelled. */
    private func pump(_ pump: Pump, queue: DispatchQueue, next: @escaping () -> CMSampleBuffer?, onSample: @escaping (CMSampleBuffer) -> Void) {
        let input = pump.input
        input.requestMediaDataWhenReady(on: queue) { [self] in
            while !pump.hasEnded, input.isReadyForMoreMediaData {
                if isStopped { return pump.finish() }
                let sample = pump.read(next)
                if pump.hasEnded { return }
                guard let sample, input.append(sample) else { return pump.finish() }
                onSample(sample)
            }
        }
    }

    /**
     * Gives up a pump whose reader doesn't answer: `copyNextSampleBuffer` has no time limit, and `cancelReading` must not be called
     * while another thread waits in it. The waiting thread is left behind; the export ends without it, and so does the other pump.
     */
    private func watch(_ pumps: [Pump]) -> Task<Void, Never> {
        Task.detached { [self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                for pump in pumps where pump.giveUp(after: isStopped ? cancelPatience : patience) { lock.withLock { stopped = true } }
            }
        }
    }

    /** One track on its way from its reader to the writer: ends once, and knows how long it has waited for the reader. */
    private final class Pump: @unchecked Sendable {
        let input: AVAssetWriterInput
        private let done: () -> Void
        private let lock = NSLock()
        private var ended = false, givenUp = false
        private var waitingSince: DispatchTime?

        init(_ input: AVAssetWriterInput, done: @escaping () -> Void) {
            self.input = input
            self.done = done
        }

        var hasEnded: Bool { lock.withLock { ended } }
        var isGivenUp: Bool { lock.withLock { givenUp } }

        /** [next]'s answer; look at [hasEnded] afterwards, the pump may have been given up meanwhile. */
        func read(_ next: () -> CMSampleBuffer?) -> CMSampleBuffer? {
            lock.withLock { waitingSince = .now() }
            let sample = next()
            lock.withLock { waitingSince = nil }
            return sample
        }

        func finish() {
            guard lock.withLock({ () -> Bool in
                defer { ended = true }
                return !ended
            }) else { return }
            input.markAsFinished()
            done()
        }

        /** Ends the pump if it has waited longer than [seconds] for one sample; true if it did. */
        func giveUp(after seconds: Double) -> Bool {
            let late = lock.withLock { () -> Bool in
                guard !ended, let since = waitingSince,
                      Double(DispatchTime.now().uptimeNanoseconds - since.uptimeNanoseconds) / 1e9 > seconds else { return false }
                ended = true
                givenUp = true
                return true
            }
            guard late else { return false }
            input.markAsFinished()
            done()
            return true
        }
    }

    /**
     * The timeline's frames, for one pass after another. Every pass, and every range of it, gets a new reader. Two exports stood still
     * for good in `copyNextSampleBuffer` of a reader that `reset(forReadingTimeRanges:)` had sent back, one of them after the pass's
     * last frame. So nothing is sent back here, and a later pass, whose frames are known from the first, never asks for one more.
     */
    private final class PassFrames: @unchecked Sendable {
        typealias Open = (reader: AVAssetReader, output: AVAssetReaderOutput)
        private let range: CMTimeRange
        private let make: (CMTimeRange) throws -> Open
        private var open: Open?
        /** When the first pass's frames were. */
        private var times: [CMTime] = []
        private var isFirst = true
        /** The runs of [times] still to be read in this pass, and how many frames the open reader still owes. */
        private var runs: [Range<Int>] = []
        private var owed = 0
        private(set) var error: Error?

        /** Starts reading [range] for the first pass. */
        init(range: CMTimeRange, make: @escaping (CMTimeRange) throws -> Open) throws {
            self.range = range
            self.make = make
            open = try start(range)
        }

        private func start(_ part: CMTimeRange) throws -> Open {
            let o = try make(part)
            guard o.reader.startReading() else { throw o.reader.error ?? Failure(message: "Cannot start reading") }
            return o
        }

        /** The next pass reads the frames in [ranges]; false if there are none. */
        func readAgain(_ ranges: [CMTimeRange]) -> Bool {
            close()
            isFirst = false
            // The writer's clock may round a frame's time a little; no two frames are this close.
            let slack = 0.002
            runs = ranges.compactMap { r in
                let from = times.firstIndex { $0.seconds >= r.start.seconds - slack } ?? times.count
                let to = times.firstIndex { $0.seconds >= r.end.seconds - slack } ?? times.count
                return from < to ? from..<to : nil
            }
            return !runs.isEmpty
        }

        /** The pass's next frame; nil at its end, or when reading failed ([error]). */
        func next() -> CMSampleBuffer? {
            while error == nil {
                if open == nil {
                    guard !runs.isEmpty else { return nil }
                    let run = runs.removeFirst()
                    owed = run.count
                    let end = run.upperBound < times.count ? times[run.upperBound] : range.end
                    do { open = try start(CMTimeRange(start: times[run.lowerBound], end: end)) } catch { self.error = error }
                    continue
                }
                guard let (reader, output) = open else { return nil }
                guard let sample = output.copyNextSampleBuffer() else {
                    if reader.status == .failed { error = reader.error ?? Failure(message: "Reading the timeline failed") }
                    open = nil
                    continue
                }
                if isFirst {
                    times.append(CMSampleBufferGetPresentationTimeStamp(sample))
                } else {
                    owed -= 1
                    if owed == 0 { close() }
                }
                return sample
            }
            return nil
        }

        func close() {
            open?.reader.cancelReading()
            open = nil
        }
    }

    /** A flag the reader/writer callback sets (a box: the callback may not mutate a captured var). */
    private final class Flag: @unchecked Sendable {
        var value = false
        var count = 0
    }
}
