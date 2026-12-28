import Accelerate
import AVFoundation
import Foundation
import VideoToolbox

/**
 * The frames a changed speed lacks or leaves out: a copy of a clip's used part that holds one frame for each one the
 * sequence shows, either mixed from the recorded ones or drawn by Apple's frame interpolation (Apple silicon, macOS 15.4 or
 * later). The frames keep the original's times, so the timeline only takes its pictures from the copy; it is ProRes in
 * `RawBoy Proxies`, made again whenever the speed or the part changes.
 */
enum VideoRetime {
    /** Whether this Mac can draw frames. */
    static var canDraw: Bool {
        guard #available(macOS 15.4, *), !isVirtual else { return false }
        return VTFrameRateConversionConfiguration.isSupported
    }

    /** A virtual Mac says it can draw frames, but has no scaler, and then every session fails. */
    private static let isVirtual: Bool = {
        var on: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &on, &size, nil, 0) == 0 && on != 0
    }()

    /** Seconds of the file a copy holds beyond the clip's ends, so that a small trim doesn't need a new one. */
    static let handle = 0.25
    /** A moment this near a recorded frame (in frames) shows that frame. */
    static let near = 0.02

    /** What a job leaves free on the disk it writes to. */
    static let spare: Int64 = 2_000_000_000

    /** About how large [frames] frames of this size are as a copy: ProRes 422 takes some 0.3 bytes a pixel. */
    static func bytes(width: Double, height: Double, frames: Double) -> Int64 { Int64(width * height * frames * 0.35) }

    /** The free bytes on the disk that holds [folder]; nil when it can't be told. */
    static func freeSpace(_ folder: URL) -> Int64? {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first counts what macOS would clear away for it, and says 0 on many external disks.
        if let n = values?.volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    /** Throws when a copy of [bytes] doesn't fit into [free] with [spare] left over. */
    static func checkRoom(_ bytes: Int64, free: Int64?, for name: String) throws {
        guard let free, free < bytes + spare else { return }
        func text(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
        throw VideoFrames.Failure(message: "\(name): not enough free space. It needs \(text(bytes + spare)) and the disk has \(text(free)).")
    }

    /**
     * Writes the frames of [media] at [times] (ascending) to [url]; its 0 is [from] in the file. Where frames are missing in
     * it ([holes]), those round them stand in as they do anywhere between two recorded ones.
     */
    static func make(_ media: VideoMedia, _ between: VideoBetween, times: [Double], from: Double, to: Double, holes: [VideoHole] = [],
                     to url: URL, work: VideoWork) async throws {
        guard let track = media.video, let start = times.first, let end = times.last else {
            throw VideoFrames.Failure(message: "\(media.url.lastPathComponent) has no picture")
        }
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let width = Int(abs(size.width)), height = Int(abs(size.height))
        let writer = try VideoRetimeWriter(url, of: media.url, width: width, height: height, transform: transform, format: formats.first, work: work)
        let frame = 1 / max(1, media.fps > 0 ? media.fps : 30)
        // Drawing goes by the frames' times, so a gap is filled by itself; mixing would hold the frame before it.
        let reader = try VideoRetimeReader(media, track, from: start - 3 * frame, to: end + 2 * frame, holes: holes, mixes: between == .blend)

        /** The time in the copy of moment [n]: a little early, so that rounding never shows the frame before it. */
        func place(_ n: Int) -> Double {
            guard n > 0 else { return 0 }
            return max(0, times[n] - (times[n] - times[n - 1]) * 0.25 - from)
        }
        do {
            if between == .drawn {
                guard #available(macOS 15.4, *), canDraw else {
                    throw VideoFrames.Failure(message: "Drawing frames in needs macOS 15.4 or later on Apple silicon")
                }
                let drawer = try VideoFrameDrawer(width: width, height: height)
                defer { drawer.end() }
                try reader.start(format: drawer.format)
                try await draw(times, reader, drawer) { b, n in
                    try await writer.write(b, at: place(n))
                    work.progress = Double(n + 1) / Double(times.count)
                }
            } else {
                try reader.start(format: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
                try await blend(times, reader, frame: frame) { b, n in
                    try await writer.write(b, at: place(n))
                    work.progress = Double(n + 1) / Double(times.count)
                }
            }
            try await writer.finish(at: to - from)
        } catch {
            writer.cancel()
            throw error
        }
    }

    /**
     * Writes [copy]: its stretches of [media] with new frames in the holes, drawn where this Mac can and mixed otherwise.
     * Across a cut nothing is made up: the nearer frame is shown.
     */
    static func patch(_ media: VideoMedia, _ copy: VideoPatchCopy, to url: URL, work: VideoWork) async throws {
        guard let track = media.video, let step = copy.holes.map(\.step).min(), let end = copy.stretches.last?.to else {
            throw VideoFrames.Failure(message: "\(media.url.lastPathComponent) has nothing to patch")
        }
        let (size, transform, formats) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions)
        let width = Int(abs(size.width)), height = Int(abs(size.height)), start = copy.start
        let writer = try VideoRetimeWriter(url, of: media.url, width: width, height: height, transform: transform, format: formats.first, work: work)
        let filler = makeFiller(width: width, height: height)
        defer { filler.end() }
        let whole = max(1e-3, copy.stretches.reduce(0) { $0 + $1.to - $1.from })
        var done = 0.0
        /** The frame before, in the file's time: every frame begins a little early, so that rounding never shows that one. */
        var written: Double?
        func write(_ b: CVPixelBuffer, at t: Double) async throws {
            let gap = written.map { min(step, t - $0) } ?? 0
            try await writer.write(b, at: max(0, t - gap / 4 - start))
            written = t
        }
        do {
            for s in copy.stretches {
                let reader = try VideoRetimeReader(media, track, from: s.from - step / 2, to: s.to + step, holes: copy.holes)
                try reader.start(format: filler.format)
                var last: (buffer: CVPixelBuffer, time: Double)?
                while true {
                    try reader.hold(1)
                    guard let f = reader.held.first else { break }
                    reader.drop()
                    // The reader may begin with the frame before.
                    if f.time < s.from - VideoDrops.same { continue }
                    if f.time > s.to + VideoDrops.same { break }
                    if let a = last, let h = copy.holes.first(where: { abs($0.from - a.time) < VideoDrops.same && abs($0.to - f.time) < VideoDrops.same }) {
                        let isCut = VideoFrameBlender.change(a.buffer, f.buffer) > VideoFrameBlender.cut
                        // A few at a time, for the memory's sake.
                        for part in stride(from: 0, to: h.missing, by: 4).map({ h.moments[$0..<min(h.missing, $0 + 4)] }) {
                            let phases = part.map { Float(($0 - h.from) / (h.to - h.from)) }
                            let made = isCut ? phases.map { $0 < 0.5 ? a.buffer : f.buffer } : try await filler.between(a, f, phases)
                            for (b, t) in zip(made, part) { try await write(b, at: t) }
                        }
                    }
                    try await write(f.buffer, at: f.time)
                    last = f
                    work.progress = (done + f.time - s.from) / whole
                }
                guard let last, abs(last.time - s.to) < VideoDrops.same else {
                    throw VideoFrames.Failure(message: "\(media.url.lastPathComponent) can't be read at \(Int(s.from)) s")
                }
                done += s.to - s.from
            }
            try await writer.finish(at: end + step - start)
        } catch {
            writer.cancel()
            throw error
        }
    }

    /** What makes frames of this size: a size the system can't draw is mixed. */
    private static func makeFiller(width: Int, height: Int) -> VideoHoleFiller {
        if #available(macOS 15.4, *), canDraw, let d = try? VideoFrameDrawer(width: width, height: height) { return d }
        return VideoFrameMixer()
    }

    /**
     * Each recorded frame lasts until the next one. A shown frame gathers them over the time to the next shown one, as an
     * open shutter would, and over at least one recorded frame: that mixes two neighbours by nearness in slow motion.
     */
    private static func blend(_ times: [Double], _ reader: VideoRetimeReader, frame: Double, _ write: (CVPixelBuffer, Int) async throws -> Void) async throws {
        let blender = VideoFrameBlender()
        for (n, t) in times.enumerated() {
            let step = n + 1 < times.count ? times[n + 1] - t : n > 0 ? t - times[n - 1] : frame
            let end = t + max(step, frame)
            let next = n + 1 < times.count ? times[n + 1] : .infinity
            var k = 0
            while true {
                try reader.hold(k + 2)
                guard k < reader.held.count else { break }
                let f = reader.held[k]
                let isLast = k + 1 == reader.held.count
                let until = isLast ? .infinity : reader.held[k + 1].time
                let share = (min(until, end) - max(f.time, t)) / (end - t)
                if share > near { try blender.add(f.buffer, Float(share)) }
                if until >= end { break }
                if k == 0, until <= next { reader.drop() } else { k += 1 }
            }
            guard let made = try blender.finish() else { throw VideoFrames.Failure(message: "No picture at \(Int(t)) s") }
            try await write(made, n)
        }
    }

    /** Draws every moment that isn't a recorded frame from the two around it; across a cut the nearer one is shown. */
    @available(macOS 15.4, *)
    private static func draw(_ times: [Double], _ reader: VideoRetimeReader, _ drawer: VideoFrameDrawer,
                             _ write: (CVPixelBuffer, Int) async throws -> Void) async throws {
        var n = 0
        var usual: Double?
        while n < times.count {
            try reader.hold(2)
            while reader.held.count > 1, reader.held[1].time <= times[n] {
                reader.drop()
                try reader.hold(2)
            }
            guard let a = reader.held.first else { throw VideoFrames.Failure(message: "No picture at \(Int(times[n])) s") }
            guard reader.held.count > 1 else {
                try await write(a.buffer, n)
                n += 1
                continue
            }
            let b = reader.held[1]
            let change = VideoFrameBlender.change(a.buffer, b.buffer)
            let isCut = change > 0.12 && change > 5 * (usual ?? 0.025)
            if !isCut { usual = change }
            while n < times.count, times[n] < b.time {
                // A few at a time: twenty frames of 4K in one go would take half a gigabyte.
                var part: [Float] = []
                while part.count < 6, n + part.count < times.count, times[n + part.count] < b.time {
                    part.append(Float(min(1, max(0, (times[n + part.count] - a.time) / (b.time - a.time)))))
                }
                func isMade(_ p: Float) -> Bool { !isCut && p > Float(near) && p < Float(1 - near) }
                var made = try await drawer.between(a, b, part.filter(isMade))[...]
                for p in part {
                    let shown = isMade(p) ? made.removeFirst() : p < 0.5 ? a.buffer : b.buffer
                    try await write(shown, n)
                    n += 1
                }
            }
        }
    }
}

/** Makes the frames between two recorded ones. */
private protocol VideoHoleFiller: AnyObject {
    /** What it reads. */
    var format: OSType { get }
    /** The frames between [a] and [b] at [phases] (0 = a, 1 = b). */
    func between(_ a: (buffer: CVPixelBuffer, time: Double), _ b: (buffer: CVPixelBuffer, time: Double), _ phases: [Float]) async throws -> [CVPixelBuffer]
    func end()
}

/** Mixes the two by nearness. */
private final class VideoFrameMixer: VideoHoleFiller {
    let format = kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
    private let blender = VideoFrameBlender()

    func between(_ a: (buffer: CVPixelBuffer, time: Double), _ b: (buffer: CVPixelBuffer, time: Double), _ phases: [Float]) async throws -> [CVPixelBuffer] {
        try phases.map { try blender.mix(a.buffer, b.buffer, $0) }
    }

    func end() {}
}

/**
 * Reads a stretch of a file, holding the frames that are still needed. Frames that only repeat the one before a hole are
 * left out; with [mixes] the holes are filled with mixed ones.
 */
private final class VideoRetimeReader {
    private let reader: AVAssetReader
    private let track: AVAssetTrack
    private let name: String
    private var out: AVAssetReaderTrackOutput?
    private(set) var held: [(buffer: CVPixelBuffer, time: Double)] = []
    private var holes: ArraySlice<VideoHole>
    private let blender: VideoFrameBlender?
    private var last: (buffer: CVPixelBuffer, time: Double)?

    init(_ media: VideoMedia, _ track: AVAssetTrack, from: Double, to: Double, holes: [VideoHole] = [], mixes: Bool = false) throws {
        self.holes = holes[...]
        blender = mixes ? VideoFrameBlender() : nil
        reader = try AVAssetReader(asset: media.asset)
        reader.timeRange = CMTimeRange(start: VideoTimeline.time(from), end: VideoTimeline.time(to))
        self.track = track
        name = media.url.lastPathComponent
    }

    func start(format: OSType) throws {
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format,
                                                                        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()])
        o.alwaysCopiesSampleData = false
        guard reader.canAdd(o) else { throw VideoFrames.Failure(message: "Cannot read \(name)") }
        reader.add(o)
        out = o
        guard reader.startReading() else { throw reader.error ?? VideoFrames.Failure(message: "Cannot read \(name)") }
    }

    /** Reads on until [count] frames are held, or the stretch ends. */
    func hold(_ count: Int) throws {
        while held.count < count, reader.status == .reading {
            guard let sample = out?.copyNextSampleBuffer() else { break }
            if let b = CMSampleBufferGetImageBuffer(sample) { try take(b, CMSampleBufferGetPresentationTimeStamp(sample).seconds) }
        }
        if reader.status == .failed { throw reader.error ?? VideoFrames.Failure(message: "Cannot read \(name)") }
    }

    private func take(_ b: CVPixelBuffer, _ t: Double) throws {
        while let h = holes.first, h.to < t - VideoDrops.same { holes.removeFirst() }
        if let h = holes.first {
            if t > h.from + VideoDrops.same, t < h.to - VideoDrops.same { return }
            if let blender, let a = last, abs(a.time - h.from) < VideoDrops.same, abs(t - h.to) < VideoDrops.same {
                let isCut = VideoFrameBlender.change(a.buffer, b) > VideoFrameBlender.cut
                for m in h.moments {
                    let k = Float((m - h.from) / (h.to - h.from))
                    let made = isCut ? (k < 0.5 ? a.buffer : b) : try blender.mix(a.buffer, b, k)
                    held.append((made, m))
                }
            }
        }
        last = (b, t)
        held.append((b, t))
    }

    func drop() { held.removeFirst() }
}

/** Writes the copy beside its final name, and puts it there when it is whole. */
private final class VideoRetimeWriter {
    private let url: URL
    private let source: URL
    private let part: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let work: VideoWork

    init(_ url: URL, of source: URL, width: Int, height: Int, transform: CGAffineTransform, format: CMFormatDescription?, work: VideoWork) throws {
        self.url = url
        self.source = source
        self.work = work
        part = url.deletingPathExtension().appendingPathExtension("\(UUID().uuidString.prefix(8)).part.mov")
        writer = try AVAssetWriter(outputURL: part, fileType: .mov)
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.proRes422, AVVideoWidthKey: width, AVVideoHeightKey: height]
        // Tagged like the original: the grade decides by these tags.
        if let format {
            func tag(_ key: CFString) -> String? { CMFormatDescriptionGetExtension(format, extensionKey: key) as? String }
            if let p = tag(kCMFormatDescriptionExtension_ColorPrimaries), let t = tag(kCMFormatDescriptionExtension_TransferFunction),
               let m = tag(kCMFormatDescriptionExtension_YCbCrMatrix) {
                settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: p, AVVideoTransferFunctionKey: t, AVVideoYCbCrMatrixKey: m]
            }
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = VideoTimeline.timescale
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw failure }
        writer.startSession(atSourceTime: .zero)
    }

    private var failure: Error { writer.error ?? VideoFrames.Failure(message: "Cannot write \(url.lastPathComponent)") }

    func write(_ b: CVPixelBuffer, at t: Double) async throws {
        try work.check()
        while !input.isReadyForMoreMediaData {
            try work.check()
            // A writer that failed never gets ready again.
            guard writer.status == .writing else { throw failure }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        guard adaptor.append(b, withPresentationTime: VideoTimeline.time(t)) else { throw failure }
    }

    func finish(at end: Double) async throws {
        input.markAsFinished()
        writer.endSession(atSourceTime: VideoTimeline.time(end))
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure }
        // An export made the same frames meanwhile and may be reading them.
        if VideoCache.isFresh(url, from: source) {
            try? FileManager.default.removeItem(at: part)
            return
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: part)
    }
}

/** Mixes 10-bit frames (`x422`) by weight, on the processor: a 4K frame takes a few milliseconds. */
final class VideoFrameBlender {
    private var planes: [[Float]] = []
    private var weight: Float = 0
    /** The first frame, kept as it is until a second one comes: a frame shown alone isn't touched. */
    private var first: (buffer: CVPixelBuffer, weight: Float)?
    private var mixed = false
    private var pool: CVPixelBufferPool?

    func add(_ b: CVPixelBuffer, _ w: Float) throws {
        guard let f = first else {
            first = (b, w)
            return
        }
        if !mixed {
            mixed = true
            weight = 0
            mix(f.buffer, f.weight)
        }
        mix(b, w)
    }

    /** [a] and [b] mixed: [phase] of [b]. */
    func mix(_ a: CVPixelBuffer, _ b: CVPixelBuffer, _ phase: Float) throws -> CVPixelBuffer {
        try add(a, 1 - phase)
        try add(b, phase)
        guard let made = try finish() else { throw VideoFrames.Failure(message: "No memory for frames") }
        return made
    }

    /** The mix of what was added since the last time, nil when nothing was. */
    func finish() throws -> CVPixelBuffer? {
        defer {
            first = nil
            mixed = false
        }
        guard let first else { return nil }
        guard mixed else { return first.buffer }
        if pool == nil {
            let size: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: CVPixelBufferGetPixelFormatType(first.buffer),
                                       kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(first.buffer),
                                       kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(first.buffer),
                                       kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
            CVPixelBufferPoolCreate(nil, nil, size as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
        guard let made else { throw VideoFrames.Failure(message: "No memory for frames") }
        CVBufferPropagateAttachments(first.buffer, made)
        // The ten bits are the upper ones of each sixteen: half a step more, and whoever cuts the lower six off has rounded.
        let scale = 1 / max(1e-6, weight), half: Float = 32, low: Float = 0, high: Float = 65535
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        for p in planes.indices {
            Self.rows(made, p) { samples, y, n in
                planes[p].withUnsafeBufferPointer { sum in
                    var scale = scale, half = half, low = low, high = high
                    var line = [Float](repeating: 0, count: n)
                    vDSP_vsmsa(sum.baseAddress! + y * n, 1, &scale, &half, &line, 1, vDSP_Length(n))
                    vDSP_vclip(line, 1, &low, &high, &line, 1, vDSP_Length(n))
                    vDSP_vfixu16(line, 1, samples, 1, vDSP_Length(n))
                }
            }
        }
        return made
    }

    private func mix(_ b: CVPixelBuffer, _ w: Float) {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let isFirst = weight == 0
        weight += w
        for p in 0..<CVPixelBufferGetPlaneCount(b) {
            let count = CVPixelBufferGetWidthOfPlane(b, p) * (p == 0 ? 1 : 2) * CVPixelBufferGetHeightOfPlane(b, p)
            if planes.count <= p { planes.append([]) }
            if planes[p].count != count { planes[p] = [Float](repeating: 0, count: count) }
            planes[p].withUnsafeMutableBufferPointer { sum in
                let base = sum.baseAddress!
                Self.rows(b, p) { samples, y, n in
                    var w = w
                    var line = [Float](repeating: 0, count: n)
                    vDSP_vfltu16(samples, 1, &line, 1, vDSP_Length(n))
                    let to = base + y * n
                    if isFirst { vDSP_vsmul(line, 1, &w, to, 1, vDSP_Length(n)) } else { vDSP_vsma(line, 1, &w, to, 1, to, 1, vDSP_Length(n)) }
                }
            }
        }
    }

    /** Hands every row of plane [p] to [body] (samples, row, how many), on all cores. */
    private static func rows(_ b: CVPixelBuffer, _ p: Int, _ body: (UnsafeMutablePointer<UInt16>, Int, Int) -> Void) {
        guard let base = CVPixelBufferGetBaseAddressOfPlane(b, p) else { return }
        let h = CVPixelBufferGetHeightOfPlane(b, p), stride = CVPixelBufferGetBytesPerRowOfPlane(b, p)
        let n = CVPixelBufferGetWidthOfPlane(b, p) * (p == 0 ? 1 : 2), bands = 16
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            for y in h * band / bands..<h * (band + 1) / bands {
                body(base.advanced(by: y * stride).assumingMemoryBound(to: UInt16.self), y, n)
            }
        }
    }

    /** Two frames more different than this are two scenes ([change]). */
    static let cut = 0.125

    /**
     * How different two frames are: the mean changes of brightness and of both colour differences over a coarse grid, added
     * up. The interpolation picks its own format, so planes and packed colours are both read.
     */
    static func change(_ a: CVPixelBuffer, _ b: CVPixelBuffer) -> Double {
        let x = samples(a), y = samples(b)
        guard x.count == y.count, !x.isEmpty else { return 0 }
        return zip(x, y).reduce(0) { $0 + abs($1.0.x - $1.1.x) + abs($1.0.y - $1.1.y) + abs($1.0.z - $1.1.z) } / Double(x.count)
    }

    /** Brightness and the two colour differences at 64 × 36 places, each on a scale of 1. */
    private static func samples(_ f: CVPixelBuffer) -> [SIMD3<Double>] {
        CVPixelBufferLockBaseAddress(f, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(f, .readOnly) }
        /** Reads channel [c] of [channels] in plane [p] ([size] bytes each) at a place of the grid. */
        func reader(_ p: Int?, channels: Int, size: Int) -> ((_ i: Int, _ j: Int, _ c: Int) -> Double)? {
            guard let base = p.map({ CVPixelBufferGetBaseAddressOfPlane(f, $0) }) ?? CVPixelBufferGetBaseAddress(f) else { return nil }
            let w = p.map { CVPixelBufferGetWidthOfPlane(f, $0) } ?? CVPixelBufferGetWidth(f)
            let h = p.map { CVPixelBufferGetHeightOfPlane(f, $0) } ?? CVPixelBufferGetHeight(f)
            let row = p.map { CVPixelBufferGetBytesPerRowOfPlane(f, $0) } ?? CVPixelBufferGetBytesPerRow(f)
            let isFloat = p == nil && size == 2
            return { i, j, c in
                let line = (j * 2 + 1) * h / 72, x = (i * 2 + 1) * w / 128
                let at = base + (line * row + (x * channels + c) * size)
                if isFloat { return Double(at.load(as: Float16.self)) }
                return size == 2 ? Double(at.load(as: UInt16.self)) / 65535 : Double(at.load(as: UInt8.self)) / 255
            }
        }
        func grid(_ at: (Int, Int) -> SIMD3<Double>) -> [SIMD3<Double>] { (0..<36).flatMap { j in (0..<64).map { i in at(i, j) } } }
        func packed(_ size: Int, _ r: Int, _ b: Int) -> [SIMD3<Double>] {
            guard let read = reader(nil, channels: 4, size: size) else { return [] }
            return grid { i, j in
                let red = read(i, j, r), blue = read(i, j, b), y = 0.2126 * red + 0.7152 * read(i, j, 1) + 0.0722 * blue
                return SIMD3(y, (blue - y) / 1.8556, (red - y) / 1.5748)
            }
        }
        switch CVPixelBufferGetPixelFormatType(f) {
        case kCVPixelFormatType_64RGBAHalf: return packed(2, 0, 2)
        case kCVPixelFormatType_32BGRA: return packed(1, 2, 0)
        default:
            guard CVPixelBufferGetPlaneCount(f) == 2 else { return [] }
            let size = CVPixelBufferGetBytesPerRowOfPlane(f, 0) >= CVPixelBufferGetWidthOfPlane(f, 0) * 2 ? 2 : 1
            guard let light = reader(0, channels: 1, size: size), let colour = reader(1, channels: 2, size: size) else { return [] }
            return grid { i, j in SIMD3(light(i, j, 0), colour(i, j, 0), colour(i, j, 1)) }
        }
    }
}

/** Apple's frame interpolation: draws the frames between two recorded ones. */
@available(macOS 15.4, *)
private final class VideoFrameDrawer: VideoHoleFiller {
    typealias Frame = (buffer: CVPixelBuffer, time: Double)
    private let processor = VTFrameProcessor()
    private let pool: CVPixelBufferPool
    /** What it reads and writes: ten bits where it can, or flat clips would show steps. */
    let format: OSType
    /** Where the last pair began and ended: it goes faster and steadier when it is told that a pair follows the last one. */
    private var last: (from: Double, to: Double)?

    init(width: Int, height: Int) throws {
        guard let c = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height, usePrecomputedFlow: false,
                                                         qualityPrioritization: .normal, revision: VTFrameRateConversionConfiguration.defaultRevision)
        else { throw VideoFrames.Failure(message: "Frames of this size can't be drawn (\(width) × \(height)); blend them instead") }
        let known = c.frameSupportedPixelFormats.map(\.uint32Value)
        let wanted = [kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                      kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        format = wanted.first { known.contains($0) } ?? known.first ?? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        var attributes = c.destinationPixelBufferAttributes
        attributes[kCVPixelBufferPixelFormatTypeKey as String] = format
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard let pool else { throw VideoFrames.Failure(message: "No memory for frames") }
        self.pool = pool
        do {
            try processor.startSession(configuration: c)
        } catch {
            // The system gives a bare number here.
            throw VideoFrames.Failure(message: "This Mac couldn't start drawing frames (\((error as NSError).code)); blend them instead")
        }
    }

    func end() { processor.endSession() }

    /** The frames between [a] and [b] at [phases] (0 = a, 1 = b). */
    func between(_ a: Frame, _ b: Frame, _ phases: [Float]) async throws -> [CVPixelBuffer] {
        guard !phases.isEmpty else { return [] }
        let made: [CVPixelBuffer] = try phases.map { _ in
            var f: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &f)
            guard let f else { throw VideoFrames.Failure(message: "No memory for frames") }
            CVBufferPropagateAttachments(a.buffer, f)
            return f
        }
        let mode: VTFrameRateConversionParameters.SubmissionMode
        if let l = last, l == (a.time, b.time) {
            mode = .sequentialReferencesUnchanged
        } else {
            mode = last.map { $0.to == a.time } == true ? .sequential : .random
        }
        let into = zip(made, phases).compactMap { f, p in
            VTFrameProcessorFrame(buffer: f, presentationTimeStamp: VideoTimeline.time(a.time + (b.time - a.time) * Double(p)))
        }
        guard into.count == made.count, let from = VTFrameProcessorFrame(buffer: a.buffer, presentationTimeStamp: VideoTimeline.time(a.time)),
              let next = VTFrameProcessorFrame(buffer: b.buffer, presentationTimeStamp: VideoTimeline.time(b.time)),
              let parameters = VTFrameRateConversionParameters(sourceFrame: from, nextFrame: next, opticalFlow: nil, interpolationPhase: phases,
                                                               submissionMode: mode, destinationFrames: into)
        else { throw VideoFrames.Failure(message: "These frames can't be interpolated") }
        _ = try await processor.process(parameters: parameters)
        last = (a.time, b.time)
        return made
    }
}
