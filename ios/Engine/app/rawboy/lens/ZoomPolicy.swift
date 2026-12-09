import Foundation

/**
 * Unified multi-lens zoom policy ("Zoom" mode): picks the physical lens, per-lens digital crop and whether to use
 * high-res (48/50 MP) sensor readout for a requested zoom factor normalized to the main wide lens (`W = 1.0x`).
 *
 * Bigger-sensor-first rules:
 * - Below 1.0x: use UW; switch to W as soon as zoom reaches 1.0x (never stretch UW past 1.0x).
 * - From 1.0x up to T's native optical factor: stay on W (largest sensor) and enable 48/50 MP sensor crop once
 *   `digitalZoom >= hiResMinDigitalZoom` where supported.
 * - At/above T's native factor: switch to T in normal light; in low light, stick to the lower-aperture (brighter,
 *   larger) lens when T's aperture is meaningfully slower (`tele.fNumber > wide.fNumber * lowLightApertureRatio`),
 *   unless the user explicitly tapped a lens preset.
 *
 * Pure value types so every rule is unit-tested on the host (port of `app.rawboy.lens.ZoomPolicy`).
 */
public enum ZoomPolicy {
    /** Minimum per-lens digital zoom that engages automatic 48/50 MP full-sensor crop (e.g. 2x on 48 MP = 12 MP). */
    public static let hiResMinDigitalZoom: Float = 1.4
    /** Pixel count threshold to consider a sensor high-resolution (48 MP / 50 MP) for 2x optical-quality crop. */
    public static let hiResMinPixels: Int = 36_000_000
    /** Downward hysteresis factor when zooming out across a lens boundary (avoids thrashing right on the edge). */
    public static let downHysteresis: Float = 0.94
    /** Upward tolerance so tapping or pinching right onto a lens's native factor switches cleanly. */
    public static let upTolerance: Float = 1.02
    /** In low light, stay on the wider-aperture lens when the tele f-number is at least this multiple of wide's. */
    public static let lowLightApertureRatio: Float = 1.15
    /** Hard lower bound on zoom factor. */
    public static let minFloor: Float = 0.4
    /** Default minimum upper bound on unified zoom. */
    public static let baseMaxZoom: Float = 10.0

    /** One physical camera lens on the current side. */
    public struct Lens: Equatable, Sendable {
        /** Lens label ("UW", "W", "T", "T2"...). */
        public let id: String
        /** Optical zoom factor relative to W (`1.0`). */
        public let factor: Float
        /** Lens f-number (aperture), e.g. `1.78`, `2.8`; `0` if unknown. */
        public let fNumber: Float
        /** Physical sensor area in mm²; `0` if unknown. */
        public let sensorAreaMm2: Float
        /** Largest photo pixel count the sensor offers (e.g. `48_000_000`, `12_000_000`). */
        public let maxPixels: Int
        /** True when full-res sensor crop is usable on this lens right now (e.g. ProRAW 48 MP, or good-light Android 50 MP). */
        public let supportsHiResCrop: Bool

        public init(id: String, factor: Float, fNumber: Float = 0, sensorAreaMm2: Float = 0,
                    maxPixels: Int = 12_000_000, supportsHiResCrop: Bool = false) {
            self.id = id
            self.factor = factor
            self.fNumber = fNumber
            self.sensorAreaMm2 = sensorAreaMm2
            self.maxPixels = maxPixels
            self.supportsHiResCrop = supportsHiResCrop
        }
    }

    /** A zoom preset button shown in the lens/zoom pill bar. */
    public struct Preset: Equatable, Sendable {
        /** Target unified zoom factor (relative to W = 1.0). */
        public let factor: Float
        /** Short display text without trailing "x" (e.g. "0.5", "1", "2", "5"). */
        public let label: String
        /** Physical lens this preset belongs to (used when tapped explicitly). */
        public let lensId: String
        /** True for a virtual in-sensor crop preset (e.g. 2x on a 48/50 MP W sensor). */
        public let isSensorCrop: Bool

        public init(factor: Float, label: String, lensId: String, isSensorCrop: Bool = false) {
            self.factor = factor
            self.label = label
            self.lensId = lensId
            self.isSensorCrop = isSensorCrop
        }
    }

    /** Resolved lens + crop + high-res state for a requested zoom. */
    public struct Decision: Equatable, Sendable {
        public let lensId: String
        public let displayZoom: Float
        public let digitalZoom: Float
        public let useHiRes: Bool

        public init(lensId: String, displayZoom: Float, digitalZoom: Float, useHiRes: Bool) {
            self.lensId = lensId
            self.displayZoom = displayZoom
            self.digitalZoom = digitalZoom
            self.useHiRes = useHiRes
        }
    }

    /** Valid unified zoom range for [lenses]. */
    public static func zoomRange(for lenses: [Lens]) -> ClosedRange<Float> {
        guard !lenses.isEmpty else { return 1.0...baseMaxZoom }
        let lo = max(minFloor, lenses.map(\.factor).min() ?? 1.0)
        let hi = max(baseMaxZoom, (lenses.map(\.factor).max() ?? 1.0) * 3.0)
        return lo...hi
    }

    /**
     * Picks the physical lens, per-lens digital crop and high-res mode for [targetZoom].
     * - [currentLensId]: currently active lens (used for downward hysteresis across boundaries).
     * - [lowLight]: when true, prefers the lower-aperture (brighter) lens over a slower telephoto lens.
     * - [explicitLensId]: non-nil when the user explicitly tapped a preset/lens pill (always honours that lens).
     */
    public static func decide(targetZoom: Float, lenses: [Lens], currentLensId: String?,
                              lowLight: Bool, explicitLensId: String? = nil) -> Decision {
        guard !lenses.isEmpty else {
            let z = max(1.0, targetZoom)
            return Decision(lensId: "W", displayZoom: z, digitalZoom: z, useHiRes: false)
        }
        let sorted = lenses.sorted { $0.factor < $1.factor }
        let range = zoomRange(for: sorted)
        let clamped = min(max(targetZoom, range.lowerBound), range.upperBound)

        if let explicit = explicitLensId, let lens = sorted.first(where: { $0.id == explicit }) {
            let z = max(clamped, lens.factor)
            let digital = max(1.0, z / max(lens.factor, 0.01))
            let hiRes = lens.supportsHiResCrop && digital >= hiResMinDigitalZoom
            return Decision(lensId: lens.id, displayZoom: z, digitalZoom: digital, useHiRes: hiRes)
        }

        let wide = sorted.first { $0.id == "W" }
            ?? sorted.min { abs($0.factor - 1.0) < abs($1.factor - 1.0) }
            ?? sorted[0]
        let current = currentLensId.flatMap { id in sorted.first { $0.id == id } }

        let chosen: Lens
        // Below 1x: use ultra-wide; switch to W as soon as we reach ~1x (no upward lag onto the bigger sensor).
        if clamped < wide.factor {
            let switchDown = (current?.id == wide.id) ? wide.factor * downHysteresis : wide.factor * 0.98
            if clamped < switchDown, let uw = sorted.last(where: { $0.factor <= clamped * upTolerance && $0.factor < wide.factor }) {
                chosen = uw
            } else if clamped < switchDown, let uw = sorted.first, uw.factor < wide.factor {
                chosen = uw
            } else {
                chosen = wide
            }
        } else {
            // 1x and above: stay on W until a tele lens's native factor is reached.
            let teleCandidates = sorted.filter { $0.factor > wide.factor * 1.05 }
            let eligibleTele = teleCandidates.last { tele in
                let threshold = (current?.id == tele.id) ? tele.factor * downHysteresis : tele.factor / upTolerance
                return clamped >= threshold
            }
            if let tele = eligibleTele {
                if lowLight && prefersWiderAperture(wide: wide, tele: tele) {
                    chosen = wide
                } else {
                    chosen = tele
                }
            } else {
                chosen = wide
            }
        }

        let digital = max(1.0, clamped / max(chosen.factor, 0.01))
        let hiRes = chosen.supportsHiResCrop && digital >= hiResMinDigitalZoom
        return Decision(lensId: chosen.id, displayZoom: clamped, digitalZoom: digital, useHiRes: hiRes)
    }

    /**
     * True when [wide] has a meaningfully wider (smaller f-number) aperture than [tele], so in low light sticking to
     * [wide] collects more light and produces less noise than switching to the darker [tele] lens.
     */
    public static func prefersWiderAperture(wide: Lens, tele: Lens) -> Bool {
        guard wide.fNumber > 0, tele.fNumber > 0 else { return false }
        return tele.fNumber >= wide.fNumber * lowLightApertureRatio
    }

    /** Standard nominal optical zoom stops shown on preset pills. */
    private static let nominalPresetStops: [Float] = [2.0, 3.0, 3.5, 5.0, 10.0]

    /**
     * Snaps a lens's optical factor to a nearby standard preset stop (e.g. `4.52` → `5`, `9.03` → `10`) when it
     * sits within 11% below (or 3% above) that nominal stop, keeping continuous pinch boundaries on the real factor.
     */
    public static func nominalPresetFactor(_ factor: Float) -> Float {
        if factor <= 0.65 { return abs(factor - 0.5) <= 0.08 ? 0.5 : factor }
        if abs(factor - 1.0) <= 0.08 { return 1.0 }
        for stop in nominalPresetStops {
            if factor >= stop * 0.89 && factor <= stop * 1.03 { return stop }
        }
        return factor
    }

    /**
     * Preset pills for Zoom mode: one per physical lens (snapped to nominal optical stops where close), plus a virtual
     * 2x sensor-crop preset on W whenever W has a 48/50 MP sensor and no physical lens already sits near 2x.
     */
    public static func presets(for lenses: [Lens]) -> [Preset] {
        let sorted = lenses.sorted { $0.factor < $1.factor }
        var out = sorted.map {
            let pf = nominalPresetFactor($0.factor)
            return Preset(factor: pf, label: formatFactor(pf), lensId: $0.id, isSensorCrop: false)
        }
        if let wide = sorted.first(where: { $0.id == "W" }),
           wide.maxPixels >= hiResMinPixels,
           !sorted.contains(where: { abs($0.factor - 2.0) < 0.35 }) {
            let twoX = Preset(factor: 2.0, label: "2", lensId: wide.id, isSensorCrop: true)
            let insertAt = out.firstIndex { $0.factor > 2.0 } ?? out.endIndex
            out.insert(twoX, at: insertAt)
        }
        return out
    }

    /** Index of the active preset pill for the current [displayZoom] (the highest preset <= displayZoom + tolerance). */
    public static func activePresetIndex(displayZoom: Float, presets: [Preset]) -> Int {
        guard !presets.isEmpty else { return 0 }
        var best = 0
        for (i, p) in presets.enumerated() {
            if displayZoom + 0.05 >= p.factor { best = i }
        }
        return best
    }

    /** Formats a zoom factor cleanly: "0.5", "1", "1.7", "2", "5", "10". */
    public static func formatFactor(_ z: Float) -> String {
        if z >= 9.95 { return String(Int(z.rounded())) }
        let rounded = (z * 10).rounded() / 10
        if abs(rounded - rounded.rounded()) < 0.05 {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.1f", rounded)
    }

    /** Maps a normalised coordinate `v` in the zoomed viewfinder back into the unzoomed sensor frame. */
    public static func unzoom(_ v: Float, digitalZoom: Float) -> Float {
        let z = max(1.0, digitalZoom)
        return 0.5 + (v - 0.5) / z
    }

    /** Centre crop rect `(left, top, right, bottom)` in normalised `0...1` coordinates for [digitalZoom]. */
    public static func cropRect(digitalZoom: Float) -> (left: Float, top: Float, right: Float, bottom: Float) {
        guard digitalZoom > 1.001 else { return (0, 0, 1, 1) }
        let half = 0.5 / digitalZoom
        return (0.5 - half, 0.5 - half, 0.5 + half, 0.5 + half)
    }
}
