import AVFoundation
import CoreImage
import CoreVideo
import Foundation

/**
 * The renders the plain composition cannot do, picture by picture: Boomerang (the clip and then its pictures backwards),
 * Motion blur (the source pictures of one output picture blended), Stabilize (each picture moved onto the smoothed
 * camera path and zoomed to hide the border) and a Film look (RawBoy's film develop over each picture). Reads the same
 * composition an export would, writes an MP4 and holds only a few pictures at a time. A cancelled task stops at the next
 * picture and removes what it wrote. No UIKit.
 *
 * Stages, each one file the next reads: the picture by picture render (or the plain export when only Boomerang asks),
 * the boomerang, the loop (the finished clip repeated, no re-encode).
 */
enum TimelapseFrames {
    /** Develops one picture (a film look): sRGB in, sRGB out, the same size. */
    typealias FilmStage = @Sendable (CGImage) async throws -> CGImage

    /** Bits per pixel per picture of the finished file and of a file the next stage reads again. */
    static let finalBpp = 0.12
    static let tempBpp = 0.25
    /** A film look is worked out at this long side at most: a 4K picture takes four times longer for no gain on a phone. */
    static let filmMaxSide = 1920
    /** Memory a boomerang chunk of reversed pictures may take. */
    static let reverseChunkBytes = 120 << 20
    /** Memory the pictures of one motion blur blend may take: 32 pictures at 1080p, 12 at 4K. */
    static let blendBudgetBytes = 400 << 20

    private static let ci = CIContext(options: [.cacheIntermediates: false])
    private static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Entry

    /**
     * Renders [edits] of [source] into an MP4 at [url]. [film] is the develop for `edits.film` (nil = none).
     * [progress] 0...1 from any thread.
     */
    static func export(source: URL, edits: TimelapseEdits, film: FilmStage?, to url: URL, fps override: Int? = nil,
                       maxSide: Int? = nil, progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        var temps: [URL] = []
        defer { for t in temps { try? fm.removeItem(at: t) } }
        func temp() -> URL {
            let t = fm.temporaryDirectory.appendingPathComponent("tl-\(UUID().uuidString).mp4")
            temps.append(t)
            return t
        }

        var cut = edits
        cut.loop = false  // the loop comes last, over whatever the other stages make
        let plan = try await TimelapseRender.plan(source: source, edits: cut, forVideo: false)
        // A GIF is made at its own rate: the blur window is then the gap between two of its pictures.
        if let override { plan.videoComposition.frameDuration = CMTime(value: 1, timescale: Int32(override)) }
        let fps = Int(plan.videoComposition.frameDuration.timescale)

        // The share of the bar each stage takes.
        let render = edits.isHeavy ? 6.0 : 3.0
        let boom = edits.boomerang ? 3.0 : 0
        let loop = edits.loop ? 1.0 : 0
        let total = render + boom + loop
        var base = 0.0
        func window(_ weight: Double) -> @Sendable (Double) -> Void {
            let from = base, span = weight
            base += weight
            return { p in progress((from + span * min(1, max(0, p))) / total) }
        }

        var current = (edits.boomerang || edits.loop) ? temp() : url
        let forward = window(render)
        if edits.isHeavy {
            try await renderFrames(plan: plan, edits: cut, film: film, fps: fps, maxSide: maxSide, to: current, progress: forward)
        } else {
            try await TimelapseRender.exportVideo(plan, to: current, progress: forward)
        }
        if edits.boomerang {
            let next = edits.loop ? temp() : url
            try await boomerang(forward: current, fps: fps, to: next, progress: window(boom))
            current = next
        }
        if edits.loop {
            try await repeatClip(current, times: TimelapseEdits.loopRepeats, to: url, progress: window(loop))
        }
        progress(1)
    }

    // MARK: - Picture by picture

    private static func renderFrames(plan: TimelapseRender.Plan, edits: TimelapseEdits, film: FilmStage?, fps: Int,
                                     maxSide: Int?, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        var width = Int(plan.size.width.rounded()), height = Int(plan.size.height.rounded())
        // The pictures of one blend are held at once: bound them by memory, not only by the shutter's length.
        let k = max(1, min(edits.blurFrames, blendBudgetBytes / max(1, width * height * 4)))
        let count = max(1, Int((plan.seconds * Double(fps)).rounded()))

        var scale = 1.0
        let limit = maxSide ?? (film != nil ? filmMaxSide : nil)
        if let limit, max(width, height) > limit {
            scale = Double(limit) / Double(max(width, height))
            width = max(2, Int(Double(width) * scale) / 2 * 2)
            height = max(2, Int(Double(height) * scale) / 2 * 2)
        }

        // Stabilize needs the whole path before the first picture can move.
        var corrections: [CGPoint] = []
        let analysisShare = edits.stabilize == .off ? 0.0 : 0.15
        if edits.stabilize != .off {
            let steps = try await pathSteps(plan: plan, fps: fps) { progress(analysisShare * $0) }
            corrections = stabilizationCorrections(steps: steps, mode: edits.stabilize)
        }

        plan.videoComposition.frameDuration = CMTime(value: 1, timescale: Int32(fps * k))
        let reader = try AVAssetReader(asset: plan.composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: plan.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = plan.videoComposition
        reader.add(output)
        guard reader.startReading() else { throw Failure(message: reader.error?.localizedDescription ?? "Cannot read the clip") }
        defer { reader.cancelReading() }

        let writer = try FrameWriter(url: url, width: width, height: height, fps: fps, bitsPerPixel: maxSide == nil ? finalBpp : tempBpp,
                                     format: kCVPixelFormatType_32BGRA)
        let frameRect = CGRect(x: 0, y: 0, width: width, height: height)
        var group: [CIImage] = []
        var index = 0

        func emit() async throws {
            var image = blend(group)
            group.removeAll(keepingCapacity: true)
            if scale != 1 { image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) }
            if !corrections.isEmpty {
                let c = corrections[min(index, corrections.count - 1)]
                image = stabilized(image, shift: c, zoom: edits.stabilize.zoom, rect: frameRect)
            }
            if let film {
                guard let cg = ci.createCGImage(image, from: frameRect, format: .RGBA8, colorSpace: srgb) else {
                    throw Failure(message: "Cannot read a picture")
                }
                image = CIImage(cgImage: try await film(cg))
            }
            guard let buffer = writer.makeBuffer() else { throw Failure(message: "Out of memory for a picture") }
            ci.render(image, to: buffer, bounds: frameRect, colorSpace: srgb)
            try await writer.append(buffer, index: index)
            index += 1
            progress(analysisShare + (1 - analysisShare) * min(1, Double(index) / Double(count)))
        }

        do {
            while let sample = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                group.append(CIImage(cvPixelBuffer: pixels))
                if group.count == k { try await emit() }
            }
            if !group.isEmpty { try await emit() }
            if reader.status == .failed { throw Failure(message: reader.error?.localizedDescription ?? "Cannot read the clip") }
            try await writer.finish()
        } catch {
            reader.cancelReading()
            writer.cancel()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /** The pictures averaged (in linear light, which is what Core Image blends in): a longer shutter. */
    static func blend(_ images: [CIImage]) -> CIImage {
        guard var acc = images.first else { return CIImage.empty() }
        for (i, image) in images.enumerated().dropFirst() {
            let a = CGFloat(1) / CGFloat(i + 1)
            let layer = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: a, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a),
            ])
            acc = layer.composited(over: acc)
        }
        return acc
    }

    /** [image] moved by [shift] (fractions of [rect]; y up) and zoomed about the middle, cut to [rect]. */
    static func stabilized(_ image: CIImage, shift: CGPoint, zoom: Double, rect: CGRect) -> CIImage {
        let cx = rect.midX, cy = rect.midY
        let t = CGAffineTransform(translationX: cx + shift.x * rect.width, y: cy + shift.y * rect.height)
            .scaledBy(x: zoom, y: zoom)
            .translatedBy(x: -cx, y: -cy)
        return image.transformed(by: t).cropped(to: rect)
    }

    /** The shift each picture moves by to sit on the smoothed camera path, capped by what the zoom's border can hide. */
    static func stabilizationCorrections(steps: [CGPoint], mode: TimelapseEdits.Stabilize) -> [CGPoint] {
        let spare = CGFloat((mode.zoom - 1) / (2 * mode.zoom))
        return TimelapseStabilizer.corrections(steps: steps, radius: mode.radius, limit: CGPoint(x: spare, y: spare))
    }

    /** The content shifts between each two output pictures of [plan] (the first one has none). */
    static func pathSteps(plan: TimelapseRender.Plan, fps: Int,
                                  progress: @escaping @Sendable (Double) -> Void) async throws -> [CGPoint] {
        plan.videoComposition.frameDuration = CMTime(value: 1, timescale: Int32(fps))
        let reader = try AVAssetReader(asset: plan.composition)
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: plan.composition.tracks(withMediaType: .video),
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = plan.videoComposition
        reader.add(output)
        guard reader.startReading() else { throw Failure(message: reader.error?.localizedDescription ?? "Cannot read the clip") }
        defer { reader.cancelReading() }
        let expected = max(1, Int((plan.seconds * Double(fps)).rounded()))
        var steps: [CGPoint] = []
        var previous: CGImage?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            let small = smallImage(CIImage(cvPixelBuffer: pixels))
            if let previous, let small {
                steps.append(TimelapseStabilizer.step(from: previous, to: small) ?? .zero)
            } else {
                steps.append(.zero)
            }
            previous = small
            progress(min(1, Double(steps.count) / Double(expected)))
        }
        return steps
    }

    private static func smallImage(_ image: CIImage) -> CGImage? {
        let long = max(image.extent.width, image.extent.height)
        let s = min(1, CGFloat(TimelapseStabilizer.analysisSide) / max(1, long))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return ci.createCGImage(scaled, from: scaled.extent, format: .RGBA8, colorSpace: srgb)
    }

    // MARK: - Boomerang

    /** [forward] and then its pictures backwards, into [url]. Reverse is read in chunks so memory stays bounded. */
    static func boomerang(forward: URL, fps: Int, to url: URL,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: forward)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(message: "The clip has no picture")
        }
        let size = try await track.load(.naturalSize)
        let seconds = try await asset.load(.duration).seconds
        let expected = max(2, Int((seconds * Double(fps)).rounded()))
        let width = Int(size.width), height = Int(size.height)
        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: format]

        let writer = try FrameWriter(url: url, width: width, height: height, fps: fps, bitsPerPixel: finalBpp, format: format)
        do {
            // The pictures forwards, remembering when each one is.
            var times: [CMTime] = []
            var index = 0
            do {
                let reader = try AVAssetReader(asset: asset)
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                reader.add(out)
                guard reader.startReading() else { throw Failure(message: reader.error?.localizedDescription ?? "Cannot read the clip") }
                defer { reader.cancelReading() }
                while let sample = out.copyNextSampleBuffer() {
                    try Task.checkCancellation()
                    guard let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
                    times.append(CMSampleBufferGetPresentationTimeStamp(sample))
                    try await writer.append(pixels, index: index)
                    index += 1
                    progress(0.5 * min(1, Double(index) / Double(expected)))
                }
            }
            let n = times.count
            guard n > 0 else { throw Failure(message: "The clip has no pictures") }
            // One or two pictures have no reverse half (the first and last are not repeated): the plain clip is the result.
            // Backwards, a chunk at a time: the last picture is not repeated, nor the first (the loop closes there).
            let frameBytes = width * height * 3 / 2
            let chunk = max(6, min(60, reverseChunkBytes / max(1, frameBytes)))
            let half = n > 1 ? CMTimeMultiplyByRatio(CMTimeSubtract(times[1], times[0]), multiplier: 1, divisor: 2) : .zero
            var end = n - 1  // exclusive: picture n-1 was just shown
            var written = 0
            while end > 1 {
                try Task.checkCancellation()
                let start = max(1, end - chunk)
                let reader = try AVAssetReader(asset: asset)
                reader.timeRange = CMTimeRange(start: times[start], end: CMTimeAdd(times[end - 1], half))
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                reader.add(out)
                guard reader.startReading() else { throw Failure(message: reader.error?.localizedDescription ?? "Cannot read the clip") }
                defer { reader.cancelReading() }
                var pictures: [CVPixelBuffer] = []
                while let sample = out.copyNextSampleBuffer() {
                    if let pixels = CMSampleBufferGetImageBuffer(sample) { pictures.append(pixels) }
                }
                for pixels in pictures.reversed() {
                    try Task.checkCancellation()
                    try await writer.append(pixels, index: index)
                    index += 1
                }
                written += end - start
                end = start
                progress(0.5 + 0.5 * Double(written) / Double(max(1, n - 2)))
            }
            try await writer.finish()
        } catch {
            writer.cancel()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    // MARK: - Loop

    /** The finished clip [times] times in a row, copied (no re-encode). */
    static func repeatClip(_ clip: URL, times: Int, to url: URL,
                           progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: clip)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw Failure(message: "The clip has no picture")
        }
        let duration = try await asset.load(.duration)
        let composition = AVMutableComposition()
        guard let out = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure(message: "Could not build the clip")
        }
        for _ in 0..<max(1, times) {
            try out.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: composition.duration)
        }
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw Failure(message: "The phone can't export this clip")
        }
        try await TimelapseRender.run(session, to: url, progress: progress)
    }
}

// MARK: - Writer

/** An MP4 of numbered pictures at a fixed rate (HEVC where the phone has it), fed as fast as the encoder takes them. */
final class FrameWriter: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let fps: Int

    /**
     * [srgb]: the pictures are developed photos in sRGB and the file says so (iOS 18), so players show them as the
     * editor does. Said to be BT.709, as camera video is, they came out about 10 levels lighter in the middle tones.
     */
    init(url: URL, width: Int, height: Int, fps: Int, bitsPerPixel: Double, format: OSType, srgb: Bool = false) throws {
        self.fps = fps
        var transfer = AVVideoTransferFunction_ITU_R_709_2
        if srgb, #available(iOS 18.0, *) { transfer = AVVideoTransferFunction_IEC_sRGB }
        try? FileManager.default.removeItem(at: url)
        writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        let bitrate = max(2_000_000, Int(Double(width * height * fps) * bitsPerPixel))
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
            ],
        ]
        if !writer.canApply(outputSettings: settings, forMediaType: .video) {
            settings[AVVideoCodecKey] = AVVideoCodecType.h264
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        writer.add(input)
        guard writer.startWriting() else {
            throw TimelapseFrames.Failure(message: writer.error?.localizedDescription ?? "Cannot write the video")
        }
        writer.startSession(atSourceTime: .zero)
    }

    /** A blank picture from the writer's pool. */
    func makeBuffer() -> CVPixelBuffer? {
        guard let pool = adaptor.pixelBufferPool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    func append(_ buffer: CVPixelBuffer, index: Int) async throws {
        guard writer.status == .writing else {
            throw TimelapseFrames.Failure(message: writer.error?.localizedDescription ?? "Cannot write the video")
        }
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            if writer.status == .failed {
                throw TimelapseFrames.Failure(message: writer.error?.localizedDescription ?? "Cannot write the video")
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        if !adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: Int32(fps))) {
            throw TimelapseFrames.Failure(message: writer.error?.localizedDescription ?? "Cannot write the video")
        }
    }

    func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        if writer.status != .completed {
            throw TimelapseFrames.Failure(message: writer.error?.localizedDescription ?? "Cannot write the video")
        }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }
}

/**
 * The threads a series' frames are decoded on. What was asked for by a task that has been cancelled, or waits while the app is off
 * the screen (`away`: the GPU isn't ours then), ends in line instead of working through gigabytes for nobody.
 */
final class FrameLanes: @unchecked Sendable {
    /** The app was off the screen: the work has to be asked for again. */
    struct Away: Error {}

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private let queue = OperationQueue()
    private let off = Flag()

    init(_ name: String) {
        queue.name = name
        queue.qualityOfService = .userInitiated
    }

    var away: Bool {
        get { off.isSet }
        set { off.isSet = newValue }
    }

    /** Runs [work] on one of [lanes] threads. What fails is tried once more: memory may have been short for a moment. */
    func run<T: Sendable>(_ lanes: Int, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        queue.maxConcurrentOperationCount = lanes
        let stopped = Flag()
        let off = off
        @Sendable func attempt() throws -> T {
            if stopped.isSet { throw CancellationError() }
            if off.isSet { throw Away() }
            return try autoreleasepool(invoking: work)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                queue.addOperation {
                    c.resume(with: Result { do { return try attempt() } catch is CancellationError { throw CancellationError() } catch { return try attempt() } })
                }
            }
        } onCancel: {
            stopped.isSet = true
        }
    }
}
