@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os
import RawBoyEngine
import VideoToolbox

/**
 * One video file: the developed frames ([sink], rendered once per camera frame on the GPU) encoded as 10-bit HEVC
 * Main10 where supported (falling back to 8-bit HEVC, then H.264) plus the microphone's AAC, written to a temporary
 * MP4 by AVAssetWriter. Output frames are tagged BT.709.
 *
 * Time: video frames carry the camera's presentation time and the audio comes from the same capture session's clock,
 * so the writer's session starts at the first video frame and audio before it is dropped.
 */
final class VideoRecorder: @unchecked Sendable {
    /** 1080p: portrait 1080 × 1920 or landscape 1920 × 1080, rotated upright on the GPU before encoding. */
    static let size = (long: 1920, short: 1080)
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyVideo")

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let sink: VideoSink
    let url: URL
    /** The file's name without extension (`VID_<date>_<time>-camera`). */
    let name: String
    /** True when encoding 10-bit HEVC Main10 from `x420` buffers, false for 8-bit BGRA. */
    let isTenBit: Bool
    /** Human-readable codec summary for logs (`HEVC 10-bit`, `HEVC 8-bit`, `H.264 8-bit`). */
    let codecLabel: String
    let fps: Int
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audioInput: AVAssetWriterInput?
    private let lock = NSLock()
    private var sessionStarted = false
    private var firstTime = CMTime.invalid
    private var lastTime = CMTime.invalid
    private var framesWritten = 0
    private var notReady = 0
    private var outOfOrder = 0
    /** Microphone buffers not written: before the first video frame (or older than it), and while the audio input was busy. */
    private var audioEarly = 0
    private var audioBusy = 0
    private var audioWritten = 0
    private var stopped = false
    private var failureValue: String?

    /** Set once the writer failed (disk full, encoder error): the recording should be stopped and what exists kept. */
    var failure: String? { lock.withLock { failureValue } }

    private static let tenBitLabel = "HEVC 10-bit"

    /** The writer settings and codec a recording gets: HEVC Main10 where `writer` takes it, else 8-bit HEVC, else H.264. */
    private static func encoder(writer: AVAssetWriter, bitrate: Int, fps: Int, width: Int, height: Int,
                                preferTenBit: Bool) -> (settings: [String: Any], label: String) {
        func settings(_ codec: AVVideoCodecType, tenBit: Bool) -> [String: Any] {
            var compression: [String: Any] = [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                // Real-time recording: disabling B-frame reordering prevents VideoToolbox from hoarding input
                // buffers in flight and starving the pixel buffer pool.
                AVVideoAllowFrameReorderingKey: false,
            ]
            if codec == .hevc && tenBit {
                compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            } else if codec == .h264 {
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            }
            return [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
                AVVideoCompressionPropertiesKey: compression,
            ]
        }

        let hevc10 = settings(.hevc, tenBit: true)
        let hevc8 = settings(.hevc, tenBit: false)
        let h264 = settings(.h264, tenBit: false)
        if preferTenBit, writer.canApply(outputSettings: hevc10, forMediaType: .video) { return (hevc10, tenBitLabel) }
        if writer.canApply(outputSettings: hevc8, forMediaType: .video) { return (hevc8, "HEVC 8-bit") }
        return (h264, "H.264 8-bit")
    }

    /** The codec a recording made now would have, by the same question to a writer that records nothing (Settings). */
    static let expectedCodecLabel: String = {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("codec-probe.mp4")
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return "HEVC" }
        return encoder(writer: writer, bitrate: VideoQuality.optimal.bitrate, fps: 30, width: size.short,
                       height: size.long, preferTenBit: true).label
    }()

    /**
     * [inApp]: the video stays in RawBoy (UnsavedStore.staysInApp). [degrees] is the phone's rotation (clockwise from portrait) when recording starts: frames are rotated upright on
     * the GPU into portrait 1080 x 1920 or landscape 1920 x 1080 so the file carries upright pixels with an identity
     * transform. [bitrate] in bit/s (VideoQuality). [fps]: 24 or 30. [preferTenBit]: tries HEVC Main10 (`x420`) first.
     * [audioSettings]: the microphone output's recommended writer settings, or nil for a silent video.
     * [mirror]: flips each frame left to right in the file (the selfie camera's true image; the viewfinder stays mirrored).
     */
    init(name: String, inApp: Bool, bitrate: Int, fps: Int = 30, degrees: Int, preferTenBit: Bool = true,
         audioSettings: [String: Any]?, mirror: Bool = false) throws {
        // Not the temporary folder: the system may empty it, and a recording cut off by a crash is recovered from here.
        let folder = inApp ? UnsavedStore.recordingInApp : UnsavedStore.recording
        url = folder.appendingPathComponent(name + ".mp4")
        try? FileManager.default.removeItem(at: url)
        self.name = name
        self.fps = fps
        let turns = CameraOrientation.videoTurns(deviceDegrees: degrees)
        let (width, height) = CameraOrientation.videoSize(turns: turns, long: Self.size.long, short: Self.size.short)
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // A movie fragment every 2 s: the index is written as the recording goes, not only at the end, so a file cut
        // off by a crash, a kill or a dead battery still plays up to the last fragment.
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)

        let (chosen, label) = Self.encoder(writer: writer, bitrate: bitrate, fps: fps, width: width, height: height,
                                           preferTenBit: preferTenBit)
        codecLabel = label
        isTenBit = label == Self.tenBitLabel
        sink = VideoSink(width: width, height: height, turns: turns, tenBit: isTenBit, mirror: mirror)
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: chosen)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = .identity
        adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: sink.pixelFormat,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        guard writer.canAdd(videoInput) else { throw Failure(message: "the video encoder can't be set up") }
        writer.add(videoInput)

        if let audioSettings, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioInput = nil
            }
        } else {
            audioInput = nil
        }
        guard writer.startWriting() else {
            throw Failure(message: writer.error?.localizedDescription ?? "the file can't be written")
        }
        sink.onFrame = { [weak self] buffer, time in self?.appendVideo(buffer, time) }
        Self.log.notice("recording \(name, privacy: .public): \(width)x\(height) @ \(fps) fps, \(self.codecLabel, privacy: .public), turns \(turns), audio \(self.audioInput != nil), \(bitrate / 1_000_000) Mbit/s")
    }

    private func appendVideo(_ buffer: CVPixelBuffer, _ time: CMTime) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, failureValue == nil, writer.status == .writing else {
            if writer.status == .failed, failureValue == nil {
                failureValue = writer.error?.localizedDescription ?? "the video encoder failed"
            }
            return
        }
        if !sessionStarted {
            writer.startSession(atSourceTime: time)
            sessionStarted = true
            firstTime = time
        }
        // Frames arrive in order; a repeated or earlier time would fail the writer.
        if lastTime.isValid, time <= lastTime { outOfOrder += 1; return }
        guard videoInput.isReadyForMoreMediaData else { notReady += 1; return }
        if adaptor.append(buffer, withPresentationTime: time) {
            lastTime = time
            framesWritten += 1
        } else if writer.status == .failed {
            failureValue = writer.error?.localizedDescription ?? "the video encoder failed"
        }
    }

    /**
     * A microphone buffer (audio queue). Dropped before the first video frame and while the writer is busy; both are
     * counted and end up in the "recording ended" log line (a busy drop is an audible gap).
     */
    func appendAudio(_ sample: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let audioInput, !stopped, writer.status == .writing else { return }
        guard sessionStarted, CMSampleBufferGetPresentationTimeStamp(sample) >= firstTime else { audioEarly += 1; return }
        if audioInput.isReadyForMoreMediaData {
            if audioInput.append(sample) { audioWritten += 1 }
        } else {
            audioBusy += 1
        }
    }

    /**
     * Ends the file. Returns its URL, or nil when nothing was recorded (the file is deleted). A recording the writer
     * lost part of through a failure is still finished, and kept when it plays.
     */
    func stop(gpuDropped: Int = 0, meanGpuMs: Double = 0) async -> URL? {
        let wrote: Bool = lock.withLock {
            stopped = true
            sink.onFrame = nil
            let gpuLine = String(format: "%.1f ms/frame, %d GPU dropped", meanGpuMs, gpuDropped)
            Self.log.notice("recording ended (\(self.codecLabel, privacy: .public)): \(self.framesWritten) written, \(self.sink.framesSent) sent, \(self.sink.framesDropped) pool dropped, \(self.notReady) encoder busy, \(self.outOfOrder) out of order, audio \(self.audioWritten) written / \(self.audioBusy + self.audioEarly) dropped (\(self.audioBusy) input busy, \(self.audioEarly) before first frame), GPU \(gpuLine, privacy: .public)")
            return sessionStarted && framesWritten > 0
        }
        guard wrote else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        // A writer that already failed (disk full, encoder error) raises an Objective-C exception on markAsFinished /
        // finishWriting. The fragmented MP4 keeps what was written, so hand that file on instead of deleting it.
        guard writer.status == .writing else {
            Self.log.error("video writer \(self.writer.status.rawValue) before stop: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)")
            // No cancelWriting here: it deletes the output file.
            return await playableOrDeleted()
        }
        lock.withLock {
            videoInput.markAsFinished()
            audioInput?.markAsFinished()
        }
        await writer.finishWriting()
        if writer.status == .completed { return url }
        Self.log.error("video not finished: \(self.writer.error?.localizedDescription ?? "unknown", privacy: .public)")
        // Finishing itself failed (often the disk filling up on the last fragment): the fragmented MP4 still plays up to
        // its last fragment, so a playable file is handed on (Photos, or Retry) instead of being deleted.
        return await playableOrDeleted()
    }

    /** The file of a writer that failed, when it plays; one that doesn't would never get into Photos, so it goes. */
    private func playableOrDeleted() async -> URL? {
        if await UnsavedStore.isPlayable(url) { return url }
        try? FileManager.default.removeItem(at: url)
        return nil
    }
}
