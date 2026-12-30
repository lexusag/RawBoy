import Accelerate
import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import SoundAnalysis
import Vision

// What Video mode finds out from the files themselves: who is where, how the camera shook, when someone speaks, and the
// small pictures and sound outlines the timeline shows. Everything runs on this Mac; nothing is sent anywhere.

/** A long job's progress and its Cancel, shared between the job and the window. */
final class VideoWork: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var done = 0.0

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
    var progress: Double {
        get { lock.withLock { done } }
        set { lock.withLock { done = min(1, max(0, newValue)) } }
    }

    func check() throws { if isCancelled { throw CancellationError() } }
}

/** Decoding frames outside the player. */
enum VideoFrames {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /**
     * Hands the frames of [from]…[to] to [each] with their times, scaled so the long side is at most [longSide] (0 = as they
     * are), as stored (not turned upright), at most [rate] a second. [each] returns false to stop.
     */
    static func read(_ media: VideoMedia, from: Double, to: Double, longSide: Int, format: OSType, rate: Double = 1000,
                     each: (CVPixelBuffer, Double) throws -> Bool) throws {
        guard let track = media.video else { throw Failure(message: "\(media.url.lastPathComponent) has no picture") }
        let reader = try AVAssetReader(asset: media.asset)
        reader.timeRange = CMTimeRange(start: VideoTimeline.time(max(0, from)), end: VideoTimeline.time(max(from + 0.05, to)))
        var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: format,
                                       kCVPixelBufferMetalCompatibilityKey as String: true]
        // Stored frames lie on their side when the clip is turned.
        var w = media.width, h = media.height
        if media.turns % 2 == 1 { swap(&w, &h) }
        if longSide > 0, max(w, h) > Double(longSide) {
            let k = Double(longSide) / max(w, h)
            settings[kCVPixelBufferWidthKey as String] = max(16, Int(w * k / 2) * 2)
            settings[kCVPixelBufferHeightKey as String] = max(16, Int(h * k / 2) * 2)
        }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        out.alwaysCopiesSampleData = false
        guard reader.canAdd(out) else { throw Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        var next = -Double.infinity
        var go = true
        while go {
            try autoreleasepool {
                guard let sample = out.copyNextSampleBuffer() else {
                    go = false
                    return
                }
                let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard t >= next - 1e-4, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
                next = t + 1 / rate - 0.002
                go = try each(buffer, t)
            }
        }
        if reader.status == .failed { throw reader.error ?? Failure(message: "Cannot read \(media.url.lastPathComponent)") }
        reader.cancelReading()
    }

    /** The frame shown at [t], or nil. */
    static func one(_ media: VideoMedia, at t: Double, longSide: Int, format: OSType = kCVPixelFormatType_64RGBAHalf) -> CVPixelBuffer? {
        var found: CVPixelBuffer?
        let at = min(max(0, t), max(0, media.duration - 0.1))
        try? read(media, from: at, to: at + 0.5, longSide: longSide, format: format) { b, _ in
            found = b
            return false
        }
        return found
    }
}

/** Finding and following people, faces and things. */
enum VideoFinder {
    enum Subject: String, Sendable {
        case person, face, chest, groin, thing

        init(_ part: VideoBodyPart) {
            switch part {
            case .face: self = .face
            case .chest: self = .chest
            case .groin: self = .groin
            }
        }

        /** The part this is, nil for a person or a thing. */
        var part: VideoBodyPart? {
            switch self {
            case .face: .face
            case .chest: .chest
            case .groin: .groin
            case .person, .thing: nil
            }
        }

        var label: String { part?.label ?? (self == .person ? "Person" : "Something") }
    }

    struct Found: Equatable, Identifiable, Sendable {
        var subject: Subject
        /** In the upright picture, fractions, y down. */
        var rect: VideoRect
        var id: String { "\(subject.rawValue)-\(rect.x)-\(rect.y)" }
    }

    /** What Vision has to be told about a frame that needs [turns] clockwise quarter turns to be upright. */
    static func orientation(_ turns: Int) -> CGImagePropertyOrientation {
        switch ((turns % 4) + 4) % 4 {
        case 1: .right
        case 2: .down
        case 3: .left
        default: .up
        }
    }

    /** Vision's box (from the bottom left) in our coordinates, mirrored like the clip when [flip]. */
    static func rect(_ b: CGRect, flip: Bool) -> VideoRect {
        VideoRect(x: flip ? 1 - b.maxX : b.minX, y: 1 - b.maxY, w: b.width, h: b.height)
    }

    static func box(_ r: VideoRect, flip: Bool) -> CGRect {
        let c = CGRect(x: flip ? 1 - r.x - r.w : r.x, y: 1 - r.y - r.h, width: r.w, height: r.h)
        return c.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /** People and faces in a frame, the largest first. */
    static func subjects(in frame: CVPixelBuffer, turns: Int, flip: Bool) -> [Found] {
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let faces = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: frame, orientation: orientation(turns)).perform([people, faces])
        let found = (people.results ?? []).map { Found(subject: .person, rect: rect($0.boundingBox, flip: flip)) }
            + (faces.results ?? []).map { Found(subject: .face, rect: rect($0.boundingBox, flip: flip)) }
        return found.sorted { $0.rect.w * $0.rect.h > $1.rect.w * $1.rect.h }
    }

    /** The part of a frame that draws the eye, when there is nobody in it. */
    static func salient(in frame: CVPixelBuffer, turns: Int, flip: Bool) -> VideoRect? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cvPixelBuffer: frame, orientation: orientation(turns)).perform([request])
        return request.results?.first?.salientObjects?.max { $0.confidence < $1.confidence }.map { rect($0.boundingBox, flip: flip) }
    }

    /**
     * Follows [box] (in the upright, turned and mirrored picture) from [start] to both ends of [from]…[to], about 15 times a
     * second. Each point says how sure it is; a person or a face that was lost is looked for again near where it was.
     */
    static func track(_ media: VideoMedia, turns: Int, flip: Bool, from: Double, to: Double, start: Double, box: VideoRect,
                      subject: Subject, work: VideoWork) throws -> VideoTrack {
        let o = orientation(media.turns + turns)
        var points = [VideoTrackPoint(t: start, x: box.midX, y: box.midY, w: box.w, h: box.h)]
        let whole = max(0.1, to - from)
        var covered = 0.0

        final class Follower {
            var sequence = VNSequenceRequestHandler()
            var last: VNDetectedObjectObservation
            init(_ r: CGRect) { last = VNDetectedObjectObservation(boundingBox: r) }
        }

        func follow(_ f: Follower, _ buffer: CVPixelBuffer) -> (CGRect, Double) {
            let request = VNTrackObjectRequest(detectedObjectObservation: f.last)
            request.trackingLevel = .accurate
            try? f.sequence.perform([request], on: buffer, orientation: o)
            if let r = request.results?.first as? VNDetectedObjectObservation, r.confidence >= 0.3 {
                f.last = r
                return (r.boundingBox, Double(r.confidence))
            }
            // Lost: the nearest one like it, if there is one about where it was.
            let was = f.last.boundingBox
            var again: CGRect?
            if subject == .face || subject == .person {
                let look: VNImageBasedRequest = subject == .face ? VNDetectFaceRectanglesRequest() : VNDetectHumanRectanglesRequest()
                try? VNImageRequestHandler(cvPixelBuffer: buffer, orientation: o).perform([look])
                let near = (look.results as? [VNDetectedObjectObservation] ?? []).map(\.boundingBox).min {
                    hypot($0.midX - was.midX, $0.midY - was.midY) < hypot($1.midX - was.midX, $1.midY - was.midY)
                }
                if let near, hypot(near.midX - was.midX, near.midY - was.midY) < 0.25 { again = near }
            }
            f.sequence = VNSequenceRequestHandler()
            f.last = VNDetectedObjectObservation(boundingBox: again ?? was)
            return (again ?? was, again == nil ? 0.1 : 0.6)
        }

        func add(_ r: CGRect, _ sure: Double, _ t: Double) {
            let v = rect(r, flip: flip)
            points.append(VideoTrackPoint(t: t, x: v.midX, y: v.midY, w: v.w, h: v.h, sure: sure))
        }

        let format = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let first = Follower(Self.box(box, flip: flip))
        if to - start > 0.02 {
            try VideoFrames.read(media, from: start, to: to, longSide: 640, format: format, rate: 15) { b, t in
                try work.check()
                let (r, sure) = follow(first, b)
                if t > start + 1e-3 { add(r, sure, t) }
                work.progress = (covered + t - start) / whole
                return true
            }
        }
        covered = to - start
        // Backwards a few seconds at a time: files are only read forwards.
        let back = Follower(Self.box(box, flip: flip))
        var end = start
        while end - from > 0.02 {
            try work.check()
            let begin = max(from, end - 6)
            var frames: [(CVPixelBuffer, Double)] = []
            try VideoFrames.read(media, from: begin, to: end, longSide: 480, format: format, rate: 15) { b, t in
                if t < end - 1e-3 { frames.append((b, t)) }
                return true
            }
            for (b, t) in frames.reversed() {
                try work.check()
                let (r, sure) = follow(back, b)
                add(r, sure, t)
                work.progress = (covered + end - t) / whole
            }
            covered += end - begin
            end = begin
        }
        return VideoTrack(points: points.sorted { $0.t < $1.t }.map(\.rounded))
    }

    /**
     * Finds the largest person or face (or salient region when nobody is there) in [clip]'s frame at source time [at],
     * then tracks it across [clip]'s used span (with a 1 s margin for trims). Returns nil when nothing is found.
     */
    static func followSubject(
        in media: VideoMedia,
        clip: VideoClip,
        at sourceTime: Double,
        work: VideoWork
    ) throws -> (subject: Subject, track: VideoTrack)? {
        try work.check()
        guard let frame = VideoFrames.one(media, at: sourceTime, longSide: 1280, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else {
            return nil
        }
        try work.check()
        let turns = media.turns + clip.turns
        let start = subjects(in: frame, turns: turns, flip: clip.flip).first
            ?? salient(in: frame, turns: turns, flip: clip.flip).map { Found(subject: .thing, rect: $0) }
        guard let start else { return nil }
        let from = max(0, clip.sourceIn - 1)
        let to = min(media.duration, clip.sourceOut + 1)
        let track = try track(media, turns: clip.turns, flip: clip.flip, from: from, to: to, start: sourceTime, box: start.rect, subject: start.subject, work: work)
        return (start.subject, track)
    }
}

/** How a handheld clip moves, for the steady frame. */
enum VideoShake {
    /**
     * The whole file's movement against a smooth one, in the upright picture: from the motion data the phone kept beside it,
     * else from the picture (kept in Caches, like thumbnails).
     */
    static func analyse(_ media: VideoMedia, work: VideoWork) throws -> VideoStabiliser {
        let aspect = media.width / max(1, media.height)
        if let motion = VideoMotionData.beside(media.url, duration: media.duration, width: media.width, height: media.height),
           let times = VideoDropFinder.times(media), times.count > 2 {
            return VideoStabiliser(times: times, steps: motion.steps(at: times).map { $0.turned(media.turns) }, aspect: aspect)
        }
        // v1 took pixels for fractions of the picture.
        let kept = VideoCache.file(for: media.url, kind: "steady-v2", extension: "json")
        if let data = try? Data(contentsOf: kept), let s = try? JSONDecoder().decode(VideoStabiliser.self, from: data) { return s }
        var times: [Double] = []
        var steps: [VideoShakeStep] = []
        var finder = VideoShakeFinder.Follower()
        try VideoFrames.read(media, from: 0, to: media.duration, longSide: VideoShakeFinder.side,
                             format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { b, t in
            try work.check()
            CVPixelBufferLockBaseAddress(b, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddressOfPlane(b, 0) else { return true }
            let w = CVPixelBufferGetWidthOfPlane(b, 0), h = CVPixelBufferGetHeightOfPlane(b, 0), row = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
            var grey = [UInt8](repeating: 0, count: w * h)
            grey.withUnsafeMutableBytes { out in
                for y in 0..<h { memcpy(out.baseAddress! + y * w, base + y * row, w) }
            }
            steps.append(finder.step(to: grey, w, h, at: t).turned(media.turns))
            times.append(t)
            work.progress = t / max(0.1, media.duration)
            return true
        }
        let s = VideoStabiliser(times: times, steps: steps, aspect: aspect)
        if let data = try? JSONEncoder().encode(s) { try? data.write(to: kept, options: .atomic) }
        return s
    }
}

/** Frames missing in a file. */
enum VideoDropFinder {
    /** What is missing in the whole file, frames that only repeat the last one among it (kept in Caches). */
    static func analyse(_ media: VideoMedia, work: VideoWork) throws -> VideoDrops {
        let kept = VideoCache.file(for: media.url, kind: "drops-v1", extension: "json")
        if let data = try? Data(contentsOf: kept), let d = try? JSONDecoder().decode(VideoDrops.self, from: data) { return d }
        var times: [Double] = [], changes: [Double] = []
        var before: CVPixelBuffer?
        try VideoFrames.read(media, from: 0, to: media.duration, longSide: 256, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) { b, t in
            try work.check()
            changes.append(before.map { VideoFrameBlender.change($0, b) } ?? 0)
            times.append(t)
            before = b
            work.progress = t / max(0.1, media.duration)
            return true
        }
        let d = VideoDrops(times: times, changes: changes)
        if let data = try? JSONEncoder().encode(d) { try? data.write(to: kept, options: .atomic) }
        return d
    }

    /** What the frames' times alone tell: read from the file's table in a moment, no picture is decoded. Nil when it has none. */
    static func gaps(_ media: VideoMedia) -> VideoDrops? { times(media).map { VideoDrops(times: $0) } }

    /** When each frame of the file shows, from the same table. */
    static func times(_ media: VideoMedia) -> [Double]? {
        guard let track = media.video, track.canProvideSampleCursors, let c = track.makeSampleCursorAtFirstSampleInDecodeOrder() else { return nil }
        var times: [Double] = []
        repeat {
            let t = c.presentationTimeStamp.seconds
            if t.isFinite { times.append(t) }
        } while c.stepInDecodeOrder(byCount: 1) == 1
        return times.sorted()
    }
}

/** Files Video mode can make again at any time. */
enum VideoCache {
    static let folder: URL = {
        let f = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RawBoy Desktop/Video", isDirectory: true)
        try? FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
        return f
    }()

    /** Where what was worked out about [source] is kept; another file at the same path gets another name. */
    static func file(for source: URL, kind: String, extension ext: String) -> URL {
        let a = try? FileManager.default.attributesOfItem(atPath: source.path)
        let size = (a?[.size] as? NSNumber)?.int64Value ?? 0
        let time = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in "\(source.path)|\(size)|\(time)".utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return folder.appendingPathComponent("\(String(h, radix: 16))-\(kind).\(ext)")
    }

    /** `<name> (<what>).<ext>` where [source]'s proxy would go: see `VideoConverter.proxyURL`. */
    static func derived(from source: URL, _ what: String, extension ext: String) -> URL {
        let folder = VideoConverter.proxyURL(for: source).deletingLastPathComponent()
        return folder.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent) (\(what)).\(ext)")
    }

    /** A short name for what a copy was made for. */
    static func mark(_ recipe: String) -> String {
        String(recipe.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } & 0xffff_ffff, radix: 16)
    }

    /** Whether [made] exists and is newer than [source]. */
    static func isFresh(_ made: URL, from source: URL) -> Bool {
        let fm = FileManager.default
        guard let a = (try? fm.attributesOfItem(atPath: made.path))?[.modificationDate] as? Date else { return false }
        guard let b = (try? fm.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date else { return true }
        return a >= b
    }
}

/** Lets a few in at once; the others wait their turn without holding a thread. */
actor VideoGate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ places: Int) { free = places }

    func enter() async {
        if free > 0 {
            free -= 1
        } else {
            await withCheckedContinuation { waiting.append($0) }
        }
    }

    func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}

/**
 * A file's sound in float chunks. AVFoundation makes the caller wait for each one, and to make it needs one of the few threads
 * Swift's tasks share: with as many sounds read at once as there are threads, all of them waited and the app stood still. So
 * the waiting is done on a queue of its own, for two files at a time.
 */
final class VideoSoundReader: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "app.rawboy.desktop.video.sound", qos: .userInitiated, attributes: .concurrent)
    private static let gate = VideoGate(2)
    private let reader: AVAssetReader
    private let out: AVAssetReaderTrackOutput

    /** [url]'s sound between [range] (all of it when nil), handed to [body]; false when it has none. */
    static func read(_ url: URL, sampleRate: Double, channels: Int, range: CMTimeRange? = nil, _ body: (VideoSoundReader) async throws -> Void) async throws -> Bool {
        await gate.enter()
        do {
            let asset = AVURLAsset(url: url)
            var found = false
            if let track = try await asset.loadTracks(withMediaType: .audio).first {
                try await body(VideoSoundReader(asset, track, sampleRate, channels, range))
                found = true
            }
            await gate.leave()
            return found
        } catch {
            await gate.leave()
            throw error
        }
    }

    private init(_ asset: AVURLAsset, _ track: AVAssetTrack, _ sampleRate: Double, _ channels: Int, _ range: CMTimeRange?) throws {
        reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(out) else { throw VideoFrames.Failure(message: "Cannot read the sound") }
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? VideoFrames.Failure(message: "Cannot read the sound") }
    }

    deinit { if reader.status == .reading { reader.cancelReading() } }

    /** The next chunk and when it begins in the file; nil at the end. */
    func next() async throws -> (samples: [Float], time: Double)? {
        while true {
            let sample = await withCheckedContinuation { (c: CheckedContinuation<(samples: [Float], time: Double)?, Never>) in
                Self.queue.async { [self] in
                    c.resume(returning: out.copyNextSampleBuffer().map { (VideoExporter.floats($0), CMSampleBufferGetPresentationTimeStamp($0).seconds) })
                }
            }
            guard let sample else {
                if reader.status == .failed { throw reader.error ?? VideoFrames.Failure(message: "Cannot read the sound") }
                return nil
            }
            if !sample.samples.isEmpty { return sample }
        }
    }
}

/** Reading a file's sound, and knowing when somebody speaks in it. */
enum VideoSound {
    /** Hands [url]'s sound to [each] in float chunks, interleaved when [channels] is 2. */
    static func read(_ url: URL, sampleRate: Double, channels: Int, range: CMTimeRange? = nil, each: ([Float]) throws -> Void) async throws {
        _ = try await VideoSoundReader.read(url, sampleRate: sampleRate, channels: channels, range: range) { sound in
            while let chunk = try await sound.next() { try each(chunk.samples) }
        }
    }

    private final class Listener: NSObject, SNResultsObserving {
        var sure: [(time: Double, value: Double)] = []
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let r = result as? SNClassificationResult else { return }
            sure.append((r.timeRange.start.seconds, r.classification(forIdentifier: "speech")?.confidence ?? 0))
        }
    }

    /** When somebody speaks in [url], by the Mac's own sound classifier: [from, to] in seconds. */
    static func speech(_ url: URL, duration: Double, work: VideoWork) async throws -> [[Double]] {
        let rate = 16_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return [] }
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
        request.windowDuration = CMTime(seconds: 1, preferredTimescale: 48_000)
        request.overlapFactor = 0.75
        let listener = Listener()
        try analyzer.add(request, withObserver: listener)
        var at: AVAudioFramePosition = 0
        try await read(url, sampleRate: rate, channels: 1) { samples in
            try work.check()
            guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)), let to = b.floatChannelData?[0] else { return }
            samples.withUnsafeBufferPointer { to.update(from: $0.baseAddress!, count: samples.count) }
            b.frameLength = AVAudioFrameCount(samples.count)
            analyzer.analyze(b, atAudioFramePosition: at)
            at += AVAudioFramePosition(samples.count)
            work.progress = Double(at) / rate / max(0.1, duration)
        }
        analyzer.completeAnalysis()
        return VideoProject.speechSpans(listener.sure, window: request.windowDuration.seconds)
    }

    /** The loudest sample of every 1/[perSecond] s, 0..1. */
    static func peaks(_ url: URL, perSecond: Int = 50) async throws -> [Float] {
        let rate = 16_000.0
        let step = Int(rate) / perSecond
        var out: [Float] = [], left: [Float] = []
        try await read(url, sampleRate: rate, channels: 1) { samples in
            left += samples
            var i = 0
            left.withUnsafeBufferPointer { p in
                while i + step <= p.count {
                    var m: Float = 0
                    vDSP_maxmgv(p.baseAddress! + i, 1, &m, vDSP_Length(step))
                    out.append(min(1, m))
                    i += step
                }
            }
            left.removeFirst(i)
        }
        return out
    }

    /**
     * [source]'s sound with only the voice left, by the Mac's own voice isolation, as long and as late as the original;
     * written to [url] without loss.
     */
    static func isolateVoice(_ source: URL, duration: Double, to url: URL, work: VideoWork) async throws {
        let rate = 48_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw VideoFrames.Failure(message: "No sound format") }
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-voice-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: raw) }
        var length: AVAudioFramePosition = 0
        do {
            let file = try AVAudioFile(forWriting: raw, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            try await read(source, sampleRate: rate, channels: 2) { samples in
                try work.check()
                let n = samples.count / 2
                guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let c = b.floatChannelData else { return }
                for i in 0..<n {
                    c[0][i] = samples[i * 2]
                    c[1][i] = samples[i * 2 + 1]
                }
                b.frameLength = AVAudioFrameCount(n)
                try file.write(from: b)
                length += AVAudioFramePosition(n)
                work.progress = 0.3 * Double(length) / rate / max(0.1, duration)
            }
        }
        guard length > 0 else { throw VideoFrames.Failure(message: "\(source.lastPathComponent) has no sound") }
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let isolation = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
            componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        engine.attach(player)
        engine.attach(isolation)
        engine.connect(player, to: isolation, format: format)
        engine.connect(isolation, to: engine.mainMixerNode, format: format)
        AudioUnitSetParameter(isolation.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, 100, 0)
        AudioUnitSetParameter(isolation.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0,
                              AudioUnitParameterValue(kAUSoundIsolationSoundType_Voice), 0)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(try AVAudioFile(forReading: raw), at: nil, completionHandler: nil)
        player.play()
        let part = url.deletingPathExtension().appendingPathExtension("part.m4a")
        try? FileManager.default.removeItem(at: part)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { throw VideoFrames.Failure(message: "No memory") }
        do {
            let file = try AVAudioFile(forWriting: part, settings: [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate,
                                                                    AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16],
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            // The unit answers late; that much of its start is dropped.
            var skip = Int((isolation.auAudioUnit.latency * rate).rounded())
            var written: AVAudioFramePosition = 0
            while written < length {
                try work.check()
                switch try engine.renderOffline(4096, to: buffer) {
                case .success, .insufficientDataFromInputNode:
                    guard let c = buffer.floatChannelData else { break }
                    let n = Int(buffer.frameLength), drop = min(skip, n)
                    skip -= drop
                    let keep = min(n - drop, Int(length - written))
                    guard keep > 0, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(keep)), let to = b.floatChannelData else { break }
                    for k in 0..<2 { to[k].update(from: c[k] + drop, count: keep) }
                    b.frameLength = AVAudioFrameCount(keep)
                    try file.write(from: b)
                    written += AVAudioFramePosition(keep)
                    work.progress = 0.3 + 0.7 * Double(written) / Double(length)
                case .cannotDoInCurrentContext: continue
                case .error: throw VideoFrames.Failure(message: "Voice isolation stopped")
                @unknown default: throw VideoFrames.Failure(message: "Voice isolation stopped")
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: part, to: url)
    }
}

extension VideoTape {
    private static let mark = "tape-v1-"

    /** Where the sound made from [source] is kept. */
    func file(for source: URL) -> URL { VideoCache.file(for: source, kind: Self.mark + recipe, extension: "caf") }

    /** Works the sound out from [source] and keeps it. */
    func make(from source: URL) async throws {
        let to = file(for: source), fm = FileManager.default
        guard !fm.fileExists(atPath: to.path) else {
            // Used again: [tidy] leaves it.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: to.path)
            return
        }
        let rate = Self.rate
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw VideoFrames.Failure(message: "No sound format") }
        let start = max(0, from - 0.1)
        let part = to.deletingPathExtension().appendingPathExtension("\(UUID().uuidString.prefix(8)).part.caf")
        defer { try? fm.removeItem(at: part) }
        do {
            let file = try AVAudioFile(forWriting: part, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            /** Reads the sound whose first sample is at [first] seconds of the file. */
            func resampler(first: Double) -> VideoTapeResampler {
                // A little silence at the end, so that rounding never asks for more than there is.
                VideoTapeResampler(count: Int((duration + 0.1) * rate)) { n in
                    let at = Double(n) / rate
                    return (sourceTime(at: at) + max(0, at - duration) - first) * rate
                }
            }
            var tape: VideoTapeResampler?
            func write(_ samples: [Float]) throws {
                let n = samples.count / 2
                guard n > 0 else { return }
                guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let c = b.floatChannelData else {
                    throw VideoFrames.Failure(message: "No memory for sound")
                }
                for i in 0..<n {
                    c[0][i] = samples[i * 2]
                    c[1][i] = samples[i * 2 + 1]
                }
                b.frameLength = AVAudioFrameCount(n)
                try file.write(from: b)
            }
            let range = CMTimeRange(start: VideoTimeline.time(start), end: VideoTimeline.time(self.to + 0.1))
            let found = try await VideoSoundReader.read(source, sampleRate: rate, channels: 2, range: range) { sound in
                while let chunk = try await sound.next() {
                    try Task.checkCancellation()
                    // A track may begin later than its file does.
                    if tape == nil { tape = resampler(first: chunk.time.isFinite ? chunk.time : start) }
                    try write(tape?.feed(chunk.samples) ?? [])
                }
            }
            guard found else { throw VideoFrames.Failure(message: "\(source.lastPathComponent) has no sound") }
            // Silence, where the sound ends before the picture does.
            var rest = tape ?? resampler(first: start)
            try write(rest.feed([], last: true))
        }
        if !fm.fileExists(atPath: to.path) { try fm.moveItem(at: part, to: to) }
        Self.tidy()
    }

    /** Sounds not used for some days go; they are made again in a moment. */
    private static func tidy() {
        let fm = FileManager.default
        for f in (try? fm.contentsOfDirectory(at: VideoCache.folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where f.lastPathComponent.contains("-" + mark) {
            let made = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if made.timeIntervalSinceNow < -3 * 86_400 { try? fm.removeItem(at: f) }
        }
    }

    /** The files [p]'s clips take their sound from and what it is made into; [m] knows how long they are. */
    static func wanted(_ p: VideoProject, _ m: VideoMaterial) -> [(tape: VideoTape, source: URL)] {
        p.clips.filter { !$0.hidden && $0.volume > 0 }.flatMap { clip -> [(tape: VideoTape, source: URL)] in
            guard let media = m.media[clip.path], media.audio != nil, let tape = VideoTape(clip, length: media.duration) else { return [] }
            return [clip.path, clip.voice?.path].compactMap { $0 }.filter { m.media[$0]?.audio != nil }.map { (tape, URL(fileURLWithPath: $0)) }
        }
    }
}

/** Colour statistics of a clip's own frame, to bring one clip to another. */
enum VideoColour {
    static func stats(_ frame: CVPixelBuffer, source: VideoSourceFormat) -> VideoColourStats? {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_64RGBAHalf else { return nil }
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        let step = max(1, max(w, h) / 160)
        let m = VideoLogCurve.toRec2020(source)
        var pixels: [SIMD3<Float>] = []
        for y in stride(from: 0, to: h, by: step) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float16.self)
            for x in stride(from: 0, to: w, by: step) {
                let c = (0..<3).map { VideoLogCurve.decode(Double(line[x * 4 + $0]), source) }
                func to(_ r: Int) -> Float { Float(m[r][0] * c[0] + m[r][1] * c[1] + m[r][2] * c[2]) }
                pixels.append(SIMD3(to(0), to(1), to(2)))
            }
        }
        return VideoColourStats(linear: pixels)
    }

    /** Whether a frame taken for normal video is more likely a flat (log) recording: see [isFlat]. */
    static func looksFlat(_ frame: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_64RGBAHalf else { return false }
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { return false }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        let step = max(1, max(w, h) / 160)
        var pixels: [SIMD3<Float>] = []
        for y in stride(from: 0, to: h, by: step) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: Float16.self)
            for x in stride(from: 0, to: w, by: step) { pixels.append(SIMD3(Float(line[x * 4]), Float(line[x * 4 + 1]), Float(line[x * 4 + 2]))) }
        }
        return isFlat(pixels)
    }

    /**
     * A log curve lifts black to a tenth or more, keeps white well below the top and leaves colours pale. [pixels] are as
     * recorded, 0 to 1. Fog looks the same, so this is only good for asking.
     */
    static func isFlat(_ pixels: [SIMD3<Float>]) -> Bool {
        guard pixels.count > 100 else { return false }
        let luma = pixels.map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z }.sorted()
        let dark = luma[luma.count / 100], light = luma[luma.count * 99 / 100]
        let colour = pixels.reduce(Float(0)) { $0 + ($1.max() - $1.min()) / max(0.05, $1.max()) } / Float(pixels.count)
        return dark >= 0.07 && light <= 0.8 && light - dark > 0.12 && colour < 0.3
    }
}

/** The small pictures and sound outlines on the timeline, made when first asked for. */
@MainActor
final class VideoThumbs {
    /** Called when something asked for earlier is there. */
    var onChange: () -> Void = {}
    private let pictures = NSCache<NSString, CGImage>()
    private var asked = Set<String>()
    private var outlines: [String: [Float]] = [:]
    private var generators: [String: AVAssetImageGenerator] = [:]
    private var telling = false

    init() { pictures.countLimit = 1500 }

    /** A picture about 90 pixels high of [path] at [time] seconds (rounded to half seconds), nil until it is made. */
    func picture(_ path: String, photo: Bool, at time: Double) -> CGImage? {
        let slot = photo ? 0 : Int((time * 2).rounded())
        let key = "\(path)|\(slot)"
        if let p = pictures.object(forKey: key as NSString) { return p }
        guard asked.insert(key).inserted else { return nil }
        let url = URL(fileURLWithPath: path)
        if photo {
            Task.detached(priority: .utility) { [weak self] in
                let image = VideoStill.image(url, maxSide: 200)
                await self?.keep(image, key)
            }
        } else {
            let g = generators[path] ?? {
                let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                g.appliesPreferredTrackTransform = true
                g.maximumSize = CGSize(width: 200, height: 200)
                g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
                g.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
                generators[path] = g
                return g
            }()
            Task { [weak self] in
                let image = try? await g.image(at: CMTime(value: CMTimeValue(slot), timescale: 2)).image
                self?.keep(image, key)
            }
        }
        return nil
    }

    /** [path]'s loudest samples, 50 a second, nil until they are read. */
    func outline(_ path: String) -> [Float]? {
        if let o = outlines[path] { return o }
        guard asked.insert("sound|\(path)").inserted else { return nil }
        let url = URL(fileURLWithPath: path)
        Task.detached(priority: .utility) { [weak self] in
            let kept = VideoCache.file(for: url, kind: "peaks-v1", extension: "dat")
            var peaks: [Float]
            if let data = try? Data(contentsOf: kept) {
                peaks = data.map { Float($0) / 255 }
            } else {
                peaks = (try? await VideoSound.peaks(url)) ?? []
                try? Data(peaks.map { UInt8(($0 * 255).rounded()) }).write(to: kept, options: .atomic)
            }
            await self?.keep(peaks, path)
        }
        return nil
    }

    private func keep(_ image: CGImage?, _ key: String) {
        guard let image else { return }
        pictures.setObject(image, forKey: key as NSString)
        tell()
    }

    private func keep(_ peaks: [Float], _ path: String) {
        outlines[path] = peaks
        tell()
    }

    /** Several pictures arriving together redraw the timeline once. */
    private func tell() {
        guard !telling else { return }
        telling = true
        Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            telling = false
            onChange()
        }
    }
}

/** Recording a voice-over from the Mac's microphone. */
@MainActor
final class VideoRecorder {
    private var recorder: AVAudioRecorder?
    private(set) var url: URL?

    /** Asks for the microphone (once, by the system) and starts recording to [url]. */
    func start(to url: URL) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw VideoFrames.Failure(message: "RawBoy may not use the microphone. Allow it in System Settings › Privacy & Security › Microphone.")
        }
        let r = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                                                         AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 192_000])
        r.isMeteringEnabled = true
        guard r.record() else { throw VideoFrames.Failure(message: "No microphone to record from") }
        recorder = r
        self.url = url
    }

    /** The microphone's level, 0..1. */
    var level: Double {
        guard let recorder else { return 0 }
        recorder.updateMeters()
        return pow(10, Double(recorder.peakPower(forChannel: 0)) / 40)
    }

    /** Ends the recording; its file, unless nothing was recorded. */
    func stop() -> URL? {
        let seconds = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        defer { url = nil }
        return seconds > 0.2 ? url : nil
    }
}
