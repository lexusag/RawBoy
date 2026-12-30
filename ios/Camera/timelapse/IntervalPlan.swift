import Foundation

/**
 * The rules of the long timelapse (TIMELAPSE › Interval, design page 43): how many frames a series has, what it weighs and
 * how long its clip is, when each frame is due, and how the exposure may follow the light. Pure Foundation, so the engine
 * tests compile it; the camera's side is `IntervalRecorder`.
 */
enum IntervalFormat: String, Codable, CaseIterable, Sendable {
    /** The phone's own finished 12 MP photo, the smallest file. */
    case heic
    /** The same photo as a JPEG, which every app opens. */
    case jpeg
    /** The sensor's own Bayer frame, 12 MP, packed without loss by the phone. */
    case compressed
    /** Apple ProRAW, 12 MP. */
    case proRaw

    /** What a frame weighs until a series on this phone has shown it (`IntervalSettings.frameBytes`). */
    var typicalBytes: Int64 {
        switch self {
        case .heic: 2_000_000
        case .jpeg: 4_000_000
        case .compressed: 8_500_000
        case .proRaw: 25_000_000
        }
    }

    /** The sensor's data, not a photo the phone has finished. */
    var isRaw: Bool { self == .compressed || self == .proRaw }

    var fileExtension: String {
        switch self {
        case .heic: "heic"
        case .jpeg: "jpg"
        case .compressed, .proRaw: "dng"
        }
    }

    /** Seconds a frame takes to be captured and written, so an interval no phone keeps up with isn't offered as if it did. */
    var minInterval: Int {
        switch self {
        case .heic, .jpeg, .compressed: 1
        case .proRaw: 2
        }
    }
}

/** What a RAW series is exported as. */
enum SeriesExportKind: String, CaseIterable, Sendable {
    /** 1080p, about half the time. */
    case fast
    /** 4K. */
    case final
    case gif

    /** The finished file's name in the series' package. */
    var fileName: String {
        switch self {
        case .fast: "clip-1080p.mp4"
        case .final: "clip.mov"
        case .gif: "clip.gif"
        }
    }
}

/**
 * How long an export takes: seconds a frame, as the last export of the same sort went on this phone, and before the first one as
 * an iPhone 15 Pro Max did. Only a guess: a warm phone is slower.
 */
struct SeriesPace {
    /** Frames an export needs to say anything: the first ones wait for the shaders. */
    static let enough = 60
    private static let key = "series.pace"
    let store: UserDefaults

    init(_ store: UserDefaults = .standard) { self.store = store }

    private func name(_ format: IntervalFormat, _ kind: SeriesExportKind) -> String { format.rawValue + "." + kind.rawValue }

    func perFrame(_ format: IntervalFormat, _ kind: SeriesExportKind) -> Double {
        if let known = store.dictionary(forKey: Self.key)?[name(format, kind)] as? Double, known > 0 { return known }
        return switch (format, kind) {
        case (.heic, .final): 0.05
        case (.heic, _): 0.03
        case (.jpeg, .final): 0.04
        case (.jpeg, _): 0.015
        case (.compressed, .final): 0.07
        case (.compressed, _): 0.04
        case (.proRaw, .final): 0.2
        case (.proRaw, _): 0.19
        }
    }

    func seconds(_ format: IntervalFormat, _ kind: SeriesExportKind, frames: Int) -> Int {
        Int((perFrame(format, kind) * Double(max(0, frames))).rounded(.up))
    }

    /** An export of [frames] took [seconds], waits left out. A long one counts for more than a short one: it shows the phone warm. */
    func learn(_ format: IntervalFormat, _ kind: SeriesExportKind, frames: Int, seconds: Double) {
        guard frames >= Self.enough, seconds > 0 else { return }
        let now = seconds / Double(frames), weight = min(1, Double(frames) / 600)
        var all = store.dictionary(forKey: Self.key) ?? [:]
        all[name(format, kind)] = perFrame(format, kind) * (1 - weight) + now * weight
        store.set(all, forKey: Self.key)
    }
}

/** What the person chose for the next series; remembered apart from the quick timelapse. */
struct IntervalSettings: Codable, Equatable, Sendable {
    static let intervals = [1, 2, 5, 10, 30, 60]
    /** Lengths in seconds; 0 = until stopped. */
    static let totals = [30 * 60, 3600, 2 * 3600, 5 * 3600, 0]

    /** Seconds between frames. */
    var interval = 5
    /** Seconds the series runs, 0 = until stopped. */
    var total = 5 * 3600
    var format = IntervalFormat.compressed
    /**
     * The camera adds light as it gets dark (`ExposureRamp`). Off: the exposure stays as it was at the start. Asked for before
     * each series and never remembered.
     */
    var smooth = false
    /** What frames of each format weighed in the last series here, by the format's raw value. */
    var frameBytes: [String: Int64] = [:]
    /** What a compressed raw frame weighed of the original in the last compressed series here, by the format's raw value. */
    var jxlRatios: [String: Double] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = IntervalSettings()
        let interval = (try? c.decodeIfPresent(Int.self, forKey: .interval)) ?? nil
        self.interval = interval.flatMap { Self.intervals.contains($0) ? $0 : nil } ?? def.interval
        let total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? nil
        self.total = total.flatMap { Self.totals.contains($0) ? $0 : nil } ?? def.total
        format = ((try? c.decodeIfPresent(IntervalFormat.self, forKey: .format)) ?? nil) ?? def.format
        frameBytes = ((try? c.decodeIfPresent([String: Int64].self, forKey: .frameBytes)) ?? nil) ?? [:]
        jxlRatios = ((try? c.decodeIfPresent([String: Double].self, forKey: .jxlRatios)) ?? nil) ?? [:]
    }

    /** Never under the usual size: a series shot in the dark weighs half of one in daylight, which has to fit too. */
    func bytesPerFrame(_ format: IntervalFormat) -> Int64 { max(format.typicalBytes, frameBytes[format.rawValue] ?? 0) }

    /**
     * Whether a series kept here can be compressed afterwards (with the Compress RAW setting on): the raw formats, RAW and
     * ProRAW, and only on the phone. Not the front camera's RAW: the check of the compressed copy can't read its portrait
     * mosaic (`MosaicFrame`), so every frame would stay as shot.
     */
    static func compresses(_ format: IntervalFormat, onDrive: Bool, front: Bool = false) -> Bool {
        !onDrive && (format == .proRaw || (format == .compressed && !front))
    }

    /**
     * The whole series' size once compressed, going by the last one here of the same format. Before the first one: a Bayer
     * frame comes to about 0.6 of itself, a ProRAW one to 0.3.
     */
    func compressedBytes(_ bytes: Int64, _ format: IntervalFormat) -> Int64 {
        let ratio = jxlRatios[format.rawValue] ?? (format == .proRaw ? 0.3 : 0.6)
        return Int64(Double(bytes) * min(1, max(0.1, ratio)))
    }

    mutating func measured(_ ratio: Double, _ format: IntervalFormat) { jxlRatios[format.rawValue] = ratio }

    /** The interval in use: never shorter than the format can be written. */
    var step: Int { max(interval, format.minInterval) }

    var endless: Bool { total == 0 }

    /** Frames of the whole series; nil when it runs until stopped. */
    var frames: Int? { endless ? nil : max(1, total / step) }

    /** Frames of the whole series in [format]; for an endless one, of an hour of it. */
    func frameCount(_ format: IntervalFormat) -> Int { max(1, (endless ? 3600 : total) / max(interval, format.minInterval)) }

    /** What those frames weigh. */
    func bytes(_ format: IntervalFormat) -> Int64 { Int64(frameCount(format)) * bytesPerFrame(format) }
}

/** What a series comes to: frames, clip length and room. */
enum IntervalForecast {
    /** Frames per second of the finished clip until the editor says otherwise. */
    static let clipFps = 30

    /** Whole seconds of a clip of [frames]. */
    static func clipSeconds(frames: Int, fps: Int = clipFps) -> Int { frames / max(1, fps) }

    /** Frames that fit above the space the app leaves free. */
    static func framesThatFit(freeBytes: Int64, bytesPerFrame: Int64) -> Int {
        Int(max(0, freeBytes - TimelapseLimits.freeFloor) / max(1, bytesPerFrame))
    }

    /** Bytes that are missing for [bytes] more above the space the app leaves free; 0 = they fit. */
    static func missing(_ bytes: Int64, freeBytes: Int64) -> Int64 { max(0, bytes + TimelapseLimits.freeFloor - freeBytes) }

    /** "2:00", "1:05:00". */
    static func clock(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/**
 * When frames are due. Every frame has its slot at `start + n x interval`, counted from the start and not from the frame
 * before, so a long series doesn't drift; a slot the camera was still busy in is skipped and not made up for.
 */
struct IntervalClock: Equatable {
    let interval: Double
    /** Slots of the series, nil = until stopped. */
    let slots: Int?

    func time(of slot: Int) -> Double { Double(slot) * interval }

    /** The next slot to shoot [elapsed] seconds in, after [last] was shot (-1 = none yet); nil once the series is over. */
    func next(after last: Int, elapsed: Double) -> Int? {
        // A slot is still good shortly after its time; the first one is due at once.
        let due = Int(((elapsed - Self.grace * interval) / interval).rounded(.up))
        let slot = max(last + 1, due)
        if let slots, slot >= slots { return nil }
        return slot
    }

    /** How late a frame may be, as a share of the interval, before its slot is given up. */
    static let grace = 0.35
}

/**
 * Smooth exposure: the camera follows the light in steps too small to see. What it aims for (`targetEv`, over the
 * exposure at the start) moves slowly and evenly; the shutter and ISO the phone really applied differ a little, and that
 * rest is what the develop takes out of each frame (`correctionEv`). The aim itself is never taken out: that would make
 * the sunset dark again.
 */
struct ExposureRamp: Equatable {
    struct Exposure: Equatable {
        var seconds: Double
        var iso: Double
        var gain: Double { seconds * iso }
    }

    let start: Exposure
    let isoRange: ClosedRange<Double>
    /** Longest shutter the ramp uses: motion between frames shouldn't smear, and the frame has to fit in its interval. */
    let secondsRange: ClosedRange<Double>
    /** The largest change per frame, in EV. */
    let maxStep: Double
    /** The metering's offset at the start: a series set darker on purpose stays that much darker. */
    private var home: Double?
    /** The light's change, averaged over a few frames, so a cloud or a passer-by doesn't move the exposure. */
    private var wanted = 0.0
    /** EV over the start the series aims for now. */
    private(set) var targetEv = 0.0

    /** Light falls at up to about one EV in 100 s after sunset near the equator; faster than this is a lamp going out. */
    static let evPerSecond = 0.012
    /** Changes smaller than this are noise of the metering. */
    static let deadBand = 0.04
    static let smoothing = 0.25
    static let longestShutter = 0.5

    init(start: Exposure, isoRange: ClosedRange<Double>, secondsRange: ClosedRange<Double>, interval: Double) {
        self.start = start
        self.isoRange = min(isoRange.lowerBound, start.iso)...max(isoRange.upperBound, start.iso)
        let longest = max(start.seconds, min(secondsRange.upperBound, Self.longestShutter, interval * 0.4))
        self.secondsRange = min(secondsRange.lowerBound, start.seconds)...longest
        maxStep = min(max(interval * Self.evPerSecond, 0.015), 1.0 / 3)
    }

    /** One frame on: [offset] is how much brighter (+) or darker (-) the scene meters now than the camera's own aim, EV. */
    mutating func advance(offset: Double) -> Exposure {
        guard offset.isFinite else { return exposure }
        guard let home else {
            self.home = offset
            return exposure
        }
        // The light over the start's: what the metering is off by, on top of what the ramp has added already.
        let light = targetEv - (offset - home)
        wanted += (light - wanted) * Self.smoothing
        let change = wanted - targetEv
        if abs(change) > Self.deadBand { targetEv += min(max(change, -maxStep), maxStep) }
        let low = log2(isoRange.lowerBound * secondsRange.lowerBound / start.gain)
        let high = log2(isoRange.upperBound * secondsRange.upperBound / start.gain)
        targetEv = min(max(targetEv, low), high)
        return exposure
    }

    /** The shutter and ISO for the aim: darker light lengthens the shutter first, then raises the ISO; brighter light the other way. */
    var exposure: Exposure {
        let ratio = exp2(targetEv)
        if ratio >= 1 {
            let seconds = min(start.seconds * ratio, secondsRange.upperBound)
            return Exposure(seconds: seconds, iso: min(max(start.gain * ratio / seconds, isoRange.lowerBound), isoRange.upperBound))
        }
        let iso = max(start.iso * ratio, isoRange.lowerBound)
        return Exposure(seconds: min(max(start.gain * ratio / iso, secondsRange.lowerBound), secondsRange.upperBound), iso: iso)
    }

    /** EV the develop adds to a frame taken at [applied] so that it is exactly as bright as the ramp aimed for. */
    static func correctionEv(targetEv: Double, applied: Exposure, start: Exposure) -> Double {
        guard applied.gain > 0, start.gain > 0 else { return 0 }
        return targetEv - log2(applied.gain / start.gain)
    }
}

/** Why a series ended. The frames taken are kept whatever it was. */
enum IntervalEnd: String, Codable, Sendable {
    /** All planned frames, or an endless one stopped by hand. */
    case done
    case stopped, space, disk, heat, battery
    /** The app was left or closed, or something else took the camera. */
    case interrupted

    /** The tile says "412 / 3600, interrupted" then. */
    var isEarly: Bool { self != .done }
}

/** A line of `frames.jsonl`, written after its frame: the slot, when it was taken, and the light the ramp aimed for and got. */
struct IntervalFrame: Codable, Equatable, Sendable {
    /** The frame's file: `%05d.dng` (or .heic, .jpg). */
    var n: Int
    /** Seconds from the start. */
    var t: Double
    /** What the develop adds to this frame, EV (`ExposureRamp.correctionEv`); 0 without smooth exposure. */
    var ev: Double
    /** How light the phone made a finished photo, log2 (`PictureFrame.light`); nil for a raw. */
    var light: Double? = nil
    /** The file's size: a series on a drive that isn't connected is weighed by these. */
    var bytes: Int64? = nil

    static func fileName(_ n: Int, _ format: IntervalFormat = .compressed) -> String { String(format: "%05d.", n) + format.fileExtension }
}

/**
 * Evens out a series of finished photos: at the same ISO and shutter the phone makes one or another up to 15% lighter, which blinks
 * in a clip. Each frame is brought to the median of its neighbours, so a sunset stays and so does a lamp switched on: both last.
 */
enum SeriesLevel {
    /** Neighbours on each side: half a second of the clip. */
    static let reach = 15
    /** A bigger difference is light that was there, not the phone's doing. */
    static let limit = 0.4

    /** EV to add to each frame that was measured, by its number, on top of its own `ev`. */
    static func corrections(_ log: [Int: IntervalFrame]) -> [Int: Double] {
        let frames = log.values.filter { $0.light?.isFinite == true }.sorted { $0.n < $1.n }
        // As the develop shows them, the ramp's own correction included.
        let light = frames.map { $0.light! + $0.ev }
        var out: [Int: Double] = [:]
        for i in light.indices {
            // As many on both sides, so that a slow change isn't pulled to one of them at the ends.
            let side = min(reach, i, light.count - 1 - i)
            // The very ends have too few of their own: the nearest full neighbourhood of 5 decides.
            let around = side >= 2 ? light[(i - side)...(i + side)] : i < 2 ? light.prefix(5) : light.suffix(5)
            let d = around.sorted()[around.count / 2] - light[i]
            if abs(d) <= limit { out[frames[i].n] = d }
        }
        return out
    }
}

/**
 * A frame of a series that can't be read doesn't fail its export: the picture before it stands in, so the clip keeps its
 * length. Frames lost before the first readable one are owed to that one. Several in a row, or more than a small share,
 * mean something else is wrong (the drive, the look): the export fails with what that frame said.
 */
struct SeriesGaps<Picture> {
    static var inARow: Int { 5 }
    private let limit: Int
    private(set) var missing = 0
    private var run = 0
    private var owed = 0
    private var last: Picture?
    private var failure: Error?

    init(frames: Int) { limit = max(5, frames / 20) }

    /** What to write for the next frame, given its [picture] or why there is none: nothing while none has been read yet. */
    mutating func next(_ picture: Result<Picture, Error>) throws -> [Picture] {
        switch picture {
        case let .success(made):
            defer { owed = 0 }
            run = 0
            last = made
            return Array(repeating: made, count: owed + 1)
        case let .failure(error):
            if error is CancellationError { throw error }
            failure = error
            missing += 1
            run += 1
            if run > Self.inARow || missing > limit { throw error }
            if let last { return [last] }
            owed += 1
            return []
        }
    }

    /** Throws when not one frame could be read. */
    func end() throws {
        if last == nil, let failure { throw failure }
    }
}
