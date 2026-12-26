import Foundation

/**
 * The rules of the RAW timelapse (TIMELAPSE › Interval, design page 43): how many frames a series has, what it weighs and
 * how long its clip is, when each frame is due, and how the exposure may follow the light. Pure Foundation, so the engine
 * tests compile it; the camera's side is `IntervalRecorder`.
 */
enum IntervalFormat: String, Codable, CaseIterable, Sendable {
    /** The sensor's own Bayer frame, 12 MP, packed without loss by the phone. */
    case compressed
    /** Apple ProRAW, 12 MP. */
    case proRaw

    /** What a frame weighs until a series on this phone has shown it (`IntervalSettings.frameBytes`). */
    var typicalBytes: Int64 {
        switch self {
        case .compressed: 8_500_000
        case .proRaw: 25_000_000
        }
    }

    /** Seconds a frame takes to be captured and written, so an interval no phone keeps up with isn't offered as if it did. */
    var minInterval: Int {
        switch self {
        case .compressed: 1
        case .proRaw: 2
        }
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
    /** The camera adds light as it gets dark (`ExposureRamp`). Off: the exposure stays as it was at the start. */
    var smooth = false
    /** What frames of each format weighed in the last series here, by the format's raw value. */
    var frameBytes: [String: Int64] = [:]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = IntervalSettings()
        let interval = (try? c.decodeIfPresent(Int.self, forKey: .interval)) ?? nil
        self.interval = interval.flatMap { Self.intervals.contains($0) ? $0 : nil } ?? def.interval
        let total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? nil
        self.total = total.flatMap { Self.totals.contains($0) ? $0 : nil } ?? def.total
        format = ((try? c.decodeIfPresent(IntervalFormat.self, forKey: .format)) ?? nil) ?? def.format
        smooth = ((try? c.decodeIfPresent(Bool.self, forKey: .smooth)) ?? nil) ?? def.smooth
        frameBytes = ((try? c.decodeIfPresent([String: Int64].self, forKey: .frameBytes)) ?? nil) ?? [:]
    }

    func bytesPerFrame(_ format: IntervalFormat) -> Int64 { max(1, frameBytes[format.rawValue] ?? format.typicalBytes) }

    /** The interval in use: never shorter than the format can be written. */
    var step: Int { max(interval, format.minInterval) }

    var endless: Bool { total == 0 }

    /** Frames of the whole series; nil when it runs until stopped. */
    var frames: Int? { endless ? nil : max(1, total / step) }

    /** Bytes of the whole series in [format]; for an endless one, of an hour of it. */
    func bytes(_ format: IntervalFormat) -> Int64 {
        let step = max(interval, format.minInterval)
        return Int64(max(1, (endless ? 3600 : total) / step)) * bytesPerFrame(format)
    }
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
    /** The frame's file: `%05d.dng`. */
    var n: Int
    /** Seconds from the start. */
    var t: Double
    /** What the develop adds to this frame, EV (`ExposureRamp.correctionEv`); 0 without smooth exposure. */
    var ev: Double

    static func fileName(_ n: Int) -> String { String(format: "%05d.dng", n) }
}
