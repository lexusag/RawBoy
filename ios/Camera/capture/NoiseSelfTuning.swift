import Foundation
import RawBoyEngine

/**
 * The camera's luma denoise for iPhones nobody here has tuned: the ISO table's noise scale (how much noisier the
 * phone's sensor is than the camera raws the table was measured on) learned per lens from the shots' own measured
 * noise, instead of the fixed guesses (`backDefault` 4, `frontDefault` 8) set on the owner's iPhone 17 Pro Max.
 *
 * Each shot's measured colour noise (RawImage.measureNoise) is turned into the ISO at which the ISO table gives the
 * same denoise (both were calibrated on the same camera raws, Auto's "1x right"), at the develop's neutral exposure.
 * That ISO over the shot's ISO is the shot's estimate; the lens's scale is the running mean (in stops) of the default
 * and every estimate, each new one weighing at least `minWeight`, so one textured scene can't swing it.
 *
 * Only Bayer RAW is tuned (an iPhone 11 has nothing else); ProRAW is the camera's own multi-frame merge, already
 * clean, and keeps the defaults on every phone. The owner's phone (`tunedModels`) keeps them in both formats, so its
 * photos don't move. Pure (UserDefaults aside): tests in NoiseSelfTuningTests.
 */
enum NoiseSelfTuning {
    static let backDefault: Float = 4
    static let frontDefault: Float = 8
    static let minScale: Float = 1
    static let maxScale: Float = 32
    static let minWeight: Float = 0.2
    /**
     * Phones whose noise scales were set by hand on the phone: never self-tuned. iPhone18,2 = iPhone 17 Pro Max (the
     * device report's first line shows a phone's identifier).
     */
    static let tunedModels: Set<String> = ["iPhone18,2"]

    /** A lens's learned scale and how many shots it has seen. */
    struct Entry: Equatable {
        var scale: Float
        var shots: Int
    }

    static func defaultScale(front: Bool) -> Float { front ? frontDefault : backDefault }

    /** Whether shots of [model] in this format learn and use their own scale. */
    static func applies(model: String, proRaw: Bool) -> Bool { !proRaw && !tunedModels.contains(model) }

    /**
     * The noise scale one shot suggests: nil when the noise wasn't measured, the ISO is unknown, or the measured noise
     * lies where the ISO table is flat (below its first step or at its top), so it says nothing about the ISO.
     */
    static func estimate(_ noise: NoiseLevel, iso: Float) -> Float? {
        guard noise.measured, noise.chroma > 0, iso > 0 else { return nil }
        let target = AutoTone.measuredNoiseSettings(noise, exposure: 0).1
        guard let equivalent = tableIso(for: target) else { return nil }
        return min(max(equivalent / iso, minScale), maxScale)
    }

    /**
     * The ISO at which the ISO table (Camera's: luma = the table value) reaches [value]; nil outside its sloped part.
     * The table rises monotonically in stops between 400 and 25600: bisected in stops.
     */
    static func tableIso(for value: Float) -> Float? {
        func at(_ stops: Float) -> Float { AutoTone.noiseSettings(400 * exp2f(stops), splitLuma: false).0 }
        let top = log2f(25600 / 400)
        guard value >= 2, value <= at(top) - 2 else { return nil }
        var lo: Float = 0
        var hi = top
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            if at(mid) < value { lo = mid } else { hi = mid }
        }
        return 400 * exp2f((lo + hi) / 2)
    }

    /** [known] (nil = none yet: the default counts as one shot) moved towards [estimate], in stops. */
    static func update(_ known: Entry?, estimate: Float, defaultScale: Float) -> Entry {
        let start = known ?? Entry(scale: defaultScale, shots: 0)
        let w = max(1 / Float(start.shots + 2), minWeight)
        let stops = log2f(start.scale) * (1 - w) + log2f(estimate) * w
        return Entry(scale: min(max(exp2f(stops), minScale), maxScale), shots: start.shots + 1)
    }

    // MARK: - Stored per lens key (CameraSettings.lensKey with the format actually recorded)

    private static let key = "camera.noiseScales"

    /** The scale a shot on [lensKey] develops with. */
    static func scale(lensKey: String, front: Bool, model: String, proRaw: Bool) -> Float {
        guard applies(model: model, proRaw: proRaw) else { return defaultScale(front: front) }
        return load()[lensKey]?.scale ?? defaultScale(front: front)
    }

    /** Learns from one shot; returns the new entry, or nil when the shot taught nothing. */
    @discardableResult
    static func learn(lensKey: String, front: Bool, model: String, proRaw: Bool, noise: NoiseLevel, iso: Float) -> Entry? {
        guard applies(model: model, proRaw: proRaw), let e = estimate(noise, iso: iso) else { return nil }
        var all = load()
        let entry = update(all[lensKey], estimate: e, defaultScale: defaultScale(front: front))
        all[lensKey] = entry
        save(all)
        return entry
    }

    /** Every lens's learned scale, for the device report. */
    static func load() -> [String: Entry] {
        let text = UserDefaults.standard.string(forKey: key) ?? ""
        var out: [String: Entry] = [:]
        for item in text.split(separator: ";") {
            let kv = item.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            let v = kv[1].split(separator: ":")
            guard v.count == 2, let s = Float(v[0]), let n = Int(v[1]), s.isFinite, s > 0 else { continue }
            out[String(kv[0])] = Entry(scale: s, shots: n)
        }
        return out
    }

    private static func save(_ all: [String: Entry]) {
        UserDefaults.standard.set(all.map { "\($0.key)=\($0.value.scale):\($0.value.shots)" }.sorted().joined(separator: ";"),
                                  forKey: key)
    }
}
