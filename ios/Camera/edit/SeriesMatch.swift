import Foundation
import RawBoyEngine

/**
 * Evens out a series when edits are pasted over it. The camera meters every frame anew, so the same +0.7 EV leaves one frame
 * lighter than the next: each photo gets the exposure and white balance it takes to look like the photo the edits came from.
 *
 * - Exposure: how far the brightness of the two photos, as shot, lies apart. The two histograms are slid over each other to where
 *   they cover each other best, so that a bright thing coming into the frame doesn't pull on it like a mean would.
 * - White balance: between two answers, the copied photo's white as it is (one light, the camera's guess wandered) and that white
 *   moved by as much as the camera's guess moved (the light changed). The colours of the pictures say where between.
 *
 * Photos of different scenes, a day and a night, stay as pasted. Pure, so the rules are tested without a screen.
 */
enum SeriesMatch {
    /** What a photo looks like as shot. */
    struct Scene: Equatable {
        /** Share of the photo by brightness as it was shot, binsPerEv to an EV. */
        fileprivate var levels: [Float]
        /** log2(R / B) of the photo's middle tones, white balanced as the camera did. */
        fileprivate var warmth: Float
        fileprivate var iso: Float
        /** The camera's guess of the light, and the white the photo was shot with (a look or Warmth may move it). */
        fileprivate var light: (mired: Float, tint: Float)
        fileprivate var shot: (mired: Float, tint: Float)
        fileprivate var raw: Bool

        static func == (a: Scene, b: Scene) -> Bool {
            a.levels == b.levels && a.warmth == b.warmth && a.iso == b.iso && a.light == b.light && a.shot == b.shot && a.raw == b.raw
        }
    }

    /** The scene of the photo edits were copied from, with the white it was given. */
    struct Source: Equatable {
        let scene: Scene
        fileprivate let white: (mired: Float, tint: Float)

        init(scene: Scene, edited p: DevelopParams) {
            self.scene = scene
            white = (1e6 / p.temperature, p.tint)
        }

        static func == (a: Source, b: Source) -> Bool { a.scene == b.scene && a.white == b.white }
    }

    /** What a photo gets on top of the pasted values. */
    struct Change: Equatable {
        var ev: Float = 0
        /** The white balance the photo gets; nil: as pasted. */
        var white: White?

        struct White: Equatable {
            let temperature: Float
            let tint: Float
        }

        static let none = Change()

        func applied(_ p: DevelopParams, exposure: Bool = true, white useWhite: Bool = true) -> DevelopParams {
            var out = p
            if exposure, ev != 0 { out.exposure += ev }
            if useWhite, let white {
                out.temperature = white.temperature
                out.tint = white.tint
            }
            return out
        }
    }

    private static let binsPerEv = 8
    private static let minLog: Float = -14, maxLog: Float = 6
    /** The most a photo is made lighter or darker: further apart it isn't the metering any more. */
    static let maxEv: Float = 1.5
    /** Less of the two histograms on each other than this, at their best, are two scenes. */
    private static let sameScene: Float = 0.6
    /** Nor are they one with the light this far apart: 90 mired is day and a lamp, 16 times the ISO day and night. */
    private static let maxMired: Float = 90, maxIso: Float = 16
    /** log2(R / B) per mired, from Planck's law at the middles of red and blue. */
    private static let warmthPerMired: Float = 0.0111

    /** From the photo's whole-image copy [base]; [asShot] is the file's own white, [shot] how it was developed. */
    static func scene(_ base: PreviewImage, asShot: DevelopParams, shot: DevelopParams, iso: Float, raw: Bool) -> Scene {
        let bins = Int(maxLog - minLog) * binsPerEv
        var levels = [Float](repeating: 0, count: bins)
        var tones: [(l: Float, warmth: Float)] = []
        // Every second pixel both ways is plenty.
        base.pixels.withUnsafeBufferPointer { px in
            for y in stride(from: 0, to: base.height, by: 2) {
                for x in stride(from: 0, to: base.width, by: 2) {
                    let i = (y * base.width + x) * 3
                    let r = Float(Float16(bitPattern: px[i])), g = Float(Float16(bitPattern: px[i + 1])), b = Float(Float16(bitPattern: px[i + 2]))
                    let l = 0.2627 * r + 0.678 * g + 0.0593 * b
                    guard l.isFinite, l > 0 else { continue }
                    let ev = log2f(l) + shot.exposure
                    levels[min(max(Int((ev - minLog) * Float(binsPerEv)), 0), bins - 1)] += 1
                    // Blown light was made neutral by the decoder: it says nothing of the light's colour.
                    if r > 0, b > 0, max(r, g, b) < 0.8 * shot.clipLevelOrOne { tones.append((l, log2f(r / b))) }
                }
            }
        }
        let count = max(levels.reduce(0, +), 1)
        tones.sort { $0.l < $1.l }
        let middle = tones[(tones.count / 4)..<max(tones.count * 9 / 10, tones.count / 4)].map(\.warmth).sorted()
        return Scene(levels: blurred(levels.map { $0 / count }), warmth: middle.isEmpty ? 0 : middle[middle.count / 2], iso: iso,
                     light: (1e6 / asShot.temperature, asShot.tint), shot: (1e6 / shot.temperature, shot.tint), raw: raw)
    }

    /** Neighbouring tones count as nearly the same: a series is never pixel for pixel. */
    private static func blurred(_ h: [Float]) -> [Float] {
        let k: [Float] = [1, 4, 6, 4, 1].map { $0 / 16 }
        var out = [Float](repeating: 0, count: h.count)
        for i in h.indices {
            for d in -2...2 where h.indices.contains(i + d) { out[i] += h[i + d] * k[d + 2] }
        }
        return out
    }

    /**
     * What a photo pasted to [pasted] needs to look like the source; nil when it is another scene. [exposure] and [white]: only
     * what was copied is ever touched, and never the white balance of a JPEG.
     */
    static func change(_ scene: Scene, to source: Source, pasted: DevelopParams, exposure: Bool, white: Bool) -> Change? {
        let from = source.scene
        let apart = scene.light.mired - from.light.mired
        if scene.raw, from.raw, abs(apart) > maxMired { return nil }
        if scene.iso > 0, from.iso > 0, max(scene.iso / from.iso, from.iso / scene.iso) > maxIso { return nil }
        guard let ev = shift(scene.levels, onto: from.levels) else { return nil }
        var out = Change()
        if exposure {
            let limits = EditDial.exposure.limits
            // In the ruler's steps, and to where the ruler goes.
            let to = min(max(pasted.exposure + EditDial.exposure.snapped(ev), limits.lowerBound), limits.upperBound)
            out.ev = to - pasted.exposure
        }
        guard white, scene.raw, from.raw else { return out }
        // How much of what the camera's guess moved was the light: all of it if the pictures' colours agree already.
        let follow = abs(apart) < 1 ? 0 : min(max(1 + (scene.warmth - from.warmth) / (warmthPerMired * apart), 0), 1)
        let limits = EditDial.temperature.limits
        let to = min(max(EditDial.temperature.snapped(1e6 / max(source.white.mired + follow * apart, 1)), limits.lowerBound), limits.upperBound)
        guard abs(to - pasted.temperature) >= EditDial.temperature.step else { return out }
        let tints = EditDial.tint.limits
        let tint = (source.white.tint + follow * (scene.light.tint - from.light.tint)).rounded()
        out.white = Change.White(temperature: to, tint: min(max(tint, tints.lowerBound), tints.upperBound))
        return out
    }

    /** How many EV [a] has to move to lie best on [b]; nil when even then they have too little in common. */
    private static func shift(_ a: [Float], onto b: [Float]) -> Float? {
        let reach = Int(maxEv * Float(binsPerEv))
        var overlaps: [Int: Float] = [:]
        for s in (-reach - 1)...(reach + 1) {
            overlaps[s] = a.indices.reduce(Float(0)) { b.indices.contains($1 + s) ? $0 + min(a[$1], b[$1 + s]) : $0 }
        }
        // Between two as good, the one that changes less.
        func score(_ s: Int) -> Float { (overlaps[s] ?? 0) - 0.02 * abs(Float(s)) / Float(binsPerEv) }
        guard let best = (-reach...reach).max(by: { score($0) < score($1) }), overlaps[best]! >= sameScene else { return nil }
        // Between the bins, by the parabola through the best one and its neighbours.
        let l = score(best - 1), m = score(best), r = score(best + 1), bend = l - 2 * m + r
        let part = bend < 0 ? min(max(0.5 * (l - r) / bend, -0.5), 0.5) : 0
        return min(max((Float(best) + part) / Float(binsPerEv), -maxEv), maxEv)
    }
}

private extension DevelopParams {
    /** Where the raw's sensor clips (0: not known). */
    var clipLevelOrOne: Float { clipLevel > 0 ? clipLevel : 1 }
}

/** Whether a paste evens out the series; the choice stays for the next time. */
struct MatchChoice: Equatable {
    var exposure = true
    var white = true

    var on: Bool { exposure || white }

    private static let exposureKey = "editor.matchExposureOff", whiteKey = "editor.matchWhiteOff"

    static func load(_ defaults: UserDefaults = .standard) -> MatchChoice {
        MatchChoice(exposure: !defaults.bool(forKey: exposureKey), white: !defaults.bool(forKey: whiteKey))
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(!exposure, forKey: Self.exposureKey)
        defaults.set(!white, forKey: Self.whiteKey)
    }
}

/** A photo as a paste left it: the pasted values, and what evens it out, for as long as it isn't edited further. */
struct MatchedPhoto: Equatable {
    /** The photo the edits came from. */
    let source: EditKey
    /** The gallery item, and its RAW or its photo. */
    let item: String
    let raw: Bool
    /** As pasted, without the match. */
    let pasted: DevelopParams
    /** nil: another scene. */
    let change: SeriesMatch.Change?
    /** When the edits were saved (PhotoEditStore.revision). */
    var revision: Date?

    func params(_ choice: MatchChoice) -> DevelopParams { change?.applied(pasted, exposure: choice.exposure, white: choice.white) ?? pasted }

    /** [p] is what the paste gave, with the match, a part of it or none: nobody has edited the photo since. */
    func fits(_ p: DevelopParams) -> Bool {
        [true, false].contains { e in [true, false].contains { w in p == params(MatchChoice(exposure: e, white: w)) } }
    }

    /** Kelvin more or less than pasted, as the ruler counts them; nil: a JPEG's white isn't touched. */
    var kelvin: Float? { raw ? change?.white.map { $0.temperature - pasted.temperature } ?? 0 : nil }
    var ev: Float { change?.ev ?? 0 }
    /** There is something to switch on and off. */
    var changes: Bool { ev != 0 || change?.white != nil }

    var evText: String { ev == 0 ? "0 EV" : EditDial.exposure.text(ev) + " EV" }

    static func kelvinText(_ k: Float) -> String {
        let k = Int((k / 10).rounded()) * 10
        return k == 0 ? "0 K" : (k < 0 ? "\u{2212}" : "+") + "\(abs(k)) K"
    }
}
