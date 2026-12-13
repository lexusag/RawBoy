import Foundation

/**
 * ISO and shutter speed set by hand (photo and video keep their own): both are held once either is set, the other at the value it had.
 *
 * The develop holds the exposure it had when the hand took over (`developEv`) and never meters again, so a frame made
 * darker or brighter by hand stays so, in the viewfinder and in the photo. It reaches the develop the way AE LOCK's
 * does: as a value the frame's `compensationEv` (what the raw carries over AE's metering) is taken out of, so it is
 * added here (`lockedEv`).
 */
struct ManualExposure: Equatable {
    /** The scales' third stops; every third one (from the first) is a full stop. */
    static let isoStops: [Int] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250,
                                  1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10_000, 12_800, 16_000, 20_000, 25_600]
    static let shutterStopsNs: [Int64] = shutterDivisors.map { Int64((1e9 / $0).rounded()) }
    /** The stops as cameras name them: the time is 1 / divisor s. */
    private static let shutterDivisors: [Double] = [8000, 6400, 5000, 4000, 3200, 2500, 2000, 1600, 1250, 1000, 800, 640, 500,
                                          400, 320, 250, 200, 160, 125, 100, 80, 60, 50, 40, 30, 25, 20, 15, 13, 10, 8,
                                          6, 5, 4, 3.3333333333, 2.5, 2, 1.6666666667, 1.25, 1, 0.7692307692, 0.625, 0.5]

    private(set) var exposureNs: Int64
    private(set) var iso: Float
    /** AE's metered exposure when the hand took over (s x ISO): what the raw's EV is counted from. */
    let meteredGain: Double
    /** The develop's exposure (EV) from then on. */
    let developEv: Float
    /** The current camera's ISO and time ranges (another lens: `moved`). */
    private(set) var isoRange: ClosedRange<Float>
    private(set) var exposureRangeNs: ClosedRange<Int64>
    /** Video only: the ISO follows the metering while the shutter stays. */
    var autoIso = false
    /** The shutter as video's angle, when it was set as one: it keeps over a frame rate change. */
    private(set) var angle: Double?
    /** What the user set: kept while a camera with a narrower range holds the nearest it can. */
    private(set) var wantedIso: Float
    private(set) var wantedExposureNs: Int64

    /**
     * Takes over without changing the picture. `shown`: the ISO and time the readout shows (the next photo's, with the
     * Exposure setting in them). `meteredGain`: AE's own exposure (s x ISO). `autoEv`: the auto develop's exposure for
     * a frame at AE's exposure; `exposureEv`: the Exposure setting it showed on top, which ends here. nil before the
     * camera has said what it meters.
     */
    init?(shown: ExposureProgram.Exposure, meteredGain: Double, autoEv: Float, exposureEv: Float,
          isoRange: ClosedRange<Float>, exposureRangeNs: ClosedRange<Int64>) {
        guard shown.exposureNs > 0, shown.iso > 0, meteredGain > 0, meteredGain.isFinite,
              isoRange.upperBound > 0, exposureRangeNs.upperBound > 0 else { return nil }
        self.isoRange = isoRange
        self.exposureRangeNs = exposureRangeNs
        self.meteredGain = meteredGain
        exposureNs = min(max(shown.exposureNs, exposureRangeNs.lowerBound), exposureRangeNs.upperBound)
        iso = min(max(Float(shown.iso), isoRange.lowerBound), isoRange.upperBound)
        wantedIso = iso
        wantedExposureNs = exposureNs
        developEv = autoEv + exposureEv
            - ExposureProgram.capturedEv(exposureNs: exposureNs, iso: iso, meteredGain: meteredGain)
    }

    /** The ISO scale moved: the shutter stays where it is. */
    mutating func setIso(_ value: Float) {
        guard value.isFinite else { return }
        iso = min(max(value, isoRange.lowerBound), isoRange.upperBound)
        wantedIso = iso
        autoIso = false
    }

    /** The shutter scale moved: the ISO stays where it is. */
    mutating func setShutter(_ ns: Int64) {
        exposureNs = min(max(ns, exposureRangeNs.lowerBound), exposureRangeNs.upperBound)
        wantedExposureNs = exposureNs
        angle = nil
    }

    mutating func setAngle(_ value: Double, fps: Int) {
        let ns = ShutterAngle.ns(value, fps: fps)
        setShutter(ns)
        // Wanted unclamped: the range here may still be the old frame rate's (moved clamps to the new one).
        wantedExposureNs = ns
        angle = value
    }

    /**
     * The same hand on another camera: the wanted ISO and time, each at the nearest that camera takes. The develop's
     * held exposure stays, so the same values give the same development. nil where the ranges say nothing yet.
     */
    func moved(isoRange: ClosedRange<Float>, exposureRangeNs: ClosedRange<Int64>) -> ManualExposure? {
        guard isoRange.upperBound > 0, exposureRangeNs.upperBound > 0 else { return nil }
        var m = self
        m.isoRange = isoRange
        m.exposureRangeNs = exposureRangeNs
        m.iso = min(max(wantedIso, isoRange.lowerBound), isoRange.upperBound)
        m.exposureNs = min(max(wantedExposureNs, exposureRangeNs.lowerBound), exposureRangeNs.upperBound)
        return m
    }

    /** This camera can't take what was set: it holds the nearest it can. */
    var isClamped: Bool { iso != wantedIso || exposureNs != wantedExposureNs }

    /** EV the raw gets over the metered exposure at these values. */
    var capturedEv: Float { ExposureProgram.capturedEv(exposureNs: exposureNs, iso: iso, meteredGain: meteredGain) }

    /**
     * The develop's held exposure for a raw carrying `compensationEv`, as AE LOCK holds its own (the develop takes the
     * compensation out of it again): what is left is `developEv`, whatever the hand set.
     */
    func lockedEv(compensationEv: Float) -> Float { developEv + compensationEv }

    /**
     * The viewfinder's develop exposure: `developEv`, whatever the frames carry. The frames' own light already moves with
     * the ISO and time the camera applies, as the raw's does, and the photo develops at `developEv` too (`lockedEv`
     * minus what the raw carries), so the viewfinder shows the photo with no metering of its own.
     *
     * It used to be `developEv + capturedEv - frameEv`, darkening ahead of the camera, with `frameEv` the compensation
     * the camera's completion handler reported. While the scale was dragged only the last value's handler ran (the
     * others were superseded), so the frames darkened with the camera and the develop darkened them again: twice the
     * change until the drag ended, then it brightened back to it (owner's report on an iPhone 15 Pro Max, 2026-12-12).
     */
    var liveEv: Float { developEv }

    /**
     * EV a frame at `exposureSeconds` and `iso` (what the camera reports for it) carries over the metered exposure: the
     * live auto develop's `captureEv` (its tone sliders read the frame as if uncompensated). nil before the camera says.
     */
    func frameEv(exposureSeconds: Float, iso: Float) -> Float? {
        guard exposureSeconds > 0, iso > 0 else { return nil }
        return ExposureProgram.capturedEv(exposureNs: Int64((Double(exposureSeconds) * 1e9).rounded()), iso: iso,
                                          meteredGain: meteredGain)
    }

    /** The stops within `range` (the nearest one beyond each end, which `set` clamps), as indices into `stops`. */
    static func indices<T: Comparable>(of stops: [T], in range: ClosedRange<T>) -> ClosedRange<Int> {
        let low = stops.lastIndex { $0 <= range.lowerBound } ?? 0
        let high = stops.firstIndex { $0 >= range.upperBound } ?? stops.count - 1
        return low...max(low, high)
    }
}
