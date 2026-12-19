import Foundation

/**
 * Hand shake for Bayer burst merge, from the gyroscope (pure Foundation, unit-tested on macOS).
 *
 * Three jobs, all before any pixel is read:
 * - `MotionLog` keeps the recent rotation rate with its timestamps and answers "how far did the picture smear during
 *   this frame's exposure" (`blurPx`);
 * - `BurstMotionMeter` shortens each frame's exposure when the hands shake and takes more frames to make up the light
 *   (the idea of Google's motion metering for Night Sight: shorter frames when the scene or the hand moves);
 * - `BurstFrameFilter` says which late frames are too smeared to merge.
 */

/** A short ring of CoreMotion rotation samples (rad/s about the device axes), with the clock CoreMotion uses. */
struct MotionLog: Sendable {
    struct Sample: Sendable {
        let time: Double
        /** Rotation rate that smears the picture: about the axes in the image plane (roll adds little). */
        let rate: Double
    }

    private(set) var samples: [Sample] = []
    /** Samples older than this (seconds before the newest) are dropped. */
    let keepSeconds: Double

    init(keepSeconds: Double = 6) { self.keepSeconds = max(1, keepSeconds) }

    mutating func append(time: Double, rx: Double, ry: Double, rz: Double) {
        guard time.isFinite, rx.isFinite, ry.isFinite, rz.isFinite else { return }
        if let last = samples.last, time < last.time { samples.removeAll(keepingCapacity: true) }
        // Pitch and yaw move the whole picture; roll turns it about its centre, so it smears about a third as much
        // over the frame (mean over a frame's area).
        let rate = (rx * rx + ry * ry).squareRoot() + 0.3 * abs(rz)
        samples.append(Sample(time: time, rate: rate))
        let cutoff = time - keepSeconds
        if let keep = samples.firstIndex(where: { $0.time >= cutoff }), keep > 0 {
            samples.removeFirst(keep)
        }
    }

    mutating func reset() { samples.removeAll(keepingCapacity: true) }

    /** Mean rate (rad/s) over `[from, to]`, or nil when no sample falls inside (CoreMotion not running yet). */
    func meanRate(from: Double, to: Double) -> Double? {
        let inside = samples.filter { $0.time >= from && $0.time <= to }
        guard !inside.isEmpty else { return nil }
        return inside.reduce(0) { $0 + $1.rate } / Double(inside.count)
    }

    /** Root-mean-square rate over the last `seconds` before the newest sample, or nil with fewer than `minSamples`. */
    func recentRms(seconds: Double, minSamples: Int = 4) -> Double? {
        guard let newest = samples.last?.time else { return nil }
        let inside = samples.filter { $0.time >= newest - seconds }
        guard inside.count >= minSamples else { return nil }
        let sq = inside.reduce(0) { $0 + $1.rate * $1.rate }
        return (sq / Double(inside.count)).squareRoot()
    }

    /**
     * How many pixels the picture smeared during an exposure that started at `start` (CoreMotion's clock, seconds):
     * mean rate over the exposure (a little slack either side for the clocks' offset) x exposure x `focalPx`.
     * Nil when the gyroscope has no sample there.
     */
    func blurPx(start: Double, exposureSeconds: Double, focalPx: Double, slack: Double = 0.015) -> Double? {
        guard exposureSeconds > 0, focalPx > 0 else { return nil }
        guard let rate = meanRate(from: start - slack, to: start + exposureSeconds + slack) else { return nil }
        return rate * exposureSeconds * focalPx
    }

    /** Focal length in pixels of an image `widthPx` wide from the lens's horizontal field of view in degrees. */
    static func focalPx(widthPx: Int, fieldOfViewDegrees fov: Double) -> Double {
        let degrees = fov.isFinite && fov > 10 && fov < 170 ? fov : 70
        return Double(widthPx) / (2 * tan(degrees * .pi / 360))
    }
}

/** What the gyroscope says at the shutter, handed to the burst capture. */
struct BurstMotionSource: Sendable {
    /** Recent RMS rotation rate (rad/s): `nil` = no gyroscope data, so the plan is not touched. */
    let recentRate: Double?
    /** Smear in pixels of a frame exposed at `start` (CoreMotion's clock) for `exposureSeconds`. */
    let blurPx: @Sendable (_ start: Double, _ exposureSeconds: Double, _ focalPx: Double) -> Double?
}

/** Shorter frames and more of them when the hands shake. Auto exposure only: manual and locked settings win. */
enum BurstMotionMeter {
    /** The smear a frame may have, in pixels at the raw's size: the merge aligns whole frames, not smear within one. */
    static let targetBlurPx = 1.5
    /** A frame never goes shorter than this, however hard the shake (1/250 s). */
    static let floorNs: Int64 = 4_000_000
    /** More frames than planned, at most this multiple and this many in all. */
    static let maxFrameFactor = 2.0
    static let maxFrames = 12
    /** Night's own limits: in the dark the ISO is already at its ceiling, so a hand-held frame can only get shorter by being darker. */
    static let nightMaxDarkerEv: Float = 1
    static let nightMaxFrames = 16

    struct Advice: Equatable, Sendable {
        let exposureNs: Int64
        let iso: Float
        /** Frames to take for the base exposure (the highlight bracket's tail frames come on top). */
        let baseFrames: Int
    }

    /**
     * The shortened exposure and frame count for a shake of `rate` rad/s, or nil to keep the plan (steady hands, no
     * gyroscope, or nothing to gain). The light of the frames together stays as planned: gain (time x ISO) is kept per
     * frame, and frames are added in the proportion the time was cut, up to `maxFrameFactor`.
     *
     * `maxDarkerEv` > 0 lets a frame go that many stops darker than the light asked for once the ISO is at its ceiling
     * (Night, hand-held in the dark: 1/15 s at the highest ISO smeared more than 3 px and the merge dropped half the
     * frames); the develop lifts the merge back (`compensationEv`), and the extra frames win some of the light back.
     */
    static func advice(
        rate: Double?,
        focalPx: Double,
        meteredNs: Int64,
        meteredIso: Float,
        baseFrames: Int,
        limits: BurstExposureLimits,
        maxDarkerEv: Float = 0,
        maxFrames frameCeiling: Int = BurstMotionMeter.maxFrames
    ) -> Advice? {
        guard let rate, rate.isFinite, rate > 0, focalPx > 0, meteredNs > 0, meteredIso > 0, limits.maxIso > 0, baseFrames >= 1 else { return nil }
        let capSeconds = targetBlurPx / (rate * focalPx)
        let capNs = Int64(min(capSeconds * 1e9, Double(Int64.max / 4)))
        guard capNs < meteredNs else { return nil }
        let gainNsIso = Double(meteredNs) * Double(meteredIso)
        // The ISO ceiling bounds how short a frame can go without darkening the picture.
        let darker = Double(exp2(max(0, maxDarkerEv)))
        let byIsoNs = Int64((gainNsIso / (Double(limits.maxIso) * darker)).rounded(.up))
        let target = max(capNs, floorNs, limits.minDurationNs, byIsoNs)
        guard Double(target) < 0.9 * Double(meteredNs) else { return nil }
        let iso = Float(min(max(gainNsIso / Double(target), Double(limits.minIso)), Double(limits.maxIso)))
        let factor = min(maxFrameFactor, Double(meteredNs) / Double(target))
        let frames = min(max(frameCeiling, baseFrames), Int((Double(baseFrames) * factor).rounded()))
        return Advice(exposureNs: target, iso: iso, baseFrames: max(baseFrames, frames))
    }
}

/** Which frames of a running burst are left out before they reach the merger. */
enum BurstFrameFilter {
    /** A frame smeared more than this many pixels may be left out ... */
    static let rejectPx = 3.0
    /** ... when it is also this many times the reference's smear (a shaky burst keeps what it has) ... */
    static let rejectRatio = 2.0
    /** ... and enough frames are already in the merge. */
    static let keepAtLeast = 3

    static func shouldReject(blurPx: Double?, referenceBlurPx: Double?, kept: Int) -> Bool {
        guard let blurPx, blurPx.isFinite, kept >= keepAtLeast else { return false }
        guard blurPx > rejectPx else { return false }
        return blurPx > rejectRatio * max(referenceBlurPx ?? 0, 0.5)
    }
}
