import Foundation

/**
 * Lens flares (Pro): the light a lens scatters when a lamp or the sun shines into it, generated and laid over the
 * finished picture (shaders/lens_flare.glsl). Some of them are one of the Censor's looks (Censor.swift). Port of
 * web/src/engine/develop/LensFlares.ts: same random numbers, same edits JSON.
 *
 * A flare is placed by its light: x, y in fractions of the decoded image (so it follows crop, rotation and lens
 * corrections, and may lie outside the frame), angle (degrees, clockwise) where its ghosts, streak or rays go, size as a
 * fraction of the image's long side. Everything random in it (blades, ghosts, orbs) comes from seed, the same on every
 * platform. intensity 0..100 (60 = as designed), softness 0..100, hue 0..360 and tint 0..100: how far the flare's own
 * colours go to that hue. hide: what lies under its bright parts is replaced by a smooth average of the photo first
 * (CensorPass), so nothing shows through.
 *
 * Flares belong to one photo's content: not carried over and never in presets; edits sidecars keep them.
 */
public enum FlareType: String, CaseIterable, Sendable {
    // Order matches the LF_* constants in lens_flare.glsl.
    case star, ghosts, hoop, veil, streak, rainbow, aperture, orbs, ball, crescents, dots, rays

    public var label: String {
        switch self {
        case .star: "Sun star"
        case .ghosts: "Ghost chain"
        case .hoop: "Hoop"
        case .veil: "Veiling glare"
        case .streak: "Streak"
        case .rainbow: "Rainbow arc"
        case .aperture: "Aperture ghost"
        case .orbs: "Dirty lens"
        case .ball: "Sun ball"
        case .crescents: "Crescents"
        case .dots: "Sensor dots"
        case .rays: "Light rays"
        }
    }

    /** The look depends on the direction (the others are the same all round). */
    public var hasDirection: Bool { self != .veil && self != .ball && self != .orbs }

    var shaderId: Float { Float(FlareType.allCases.firstIndex(of: self)!) }
}

public struct LensFlare: Equatable, Identifiable, Sendable {
    public var id: String
    public var enabled: Bool
    public var type: FlareType
    public var x: Float
    public var y: Float
    public var angle: Float
    public var size: Float
    public var intensity: Float
    public var softness: Float
    public var hue: Float
    public var tint: Float
    /** 0..1; a Double, so that the web's seeds come back exactly. */
    public var seed: Double
    public var hide: Bool

    public init(id: String = Masks.newId(), enabled: Bool = true, type: FlareType, x: Float, y: Float, angle: Float = 0,
                size: Float = LensFlares.defaultSize, intensity: Float = LensFlares.defaultIntensity,
                softness: Float = LensFlares.defaultSoftness, hue: Float = LensFlares.defaultHue, tint: Float = 0,
                seed: Double = 0, hide: Bool = false) {
        self.id = id
        self.enabled = enabled
        self.type = type
        self.x = x
        self.y = y
        self.angle = angle
        self.size = size
        self.intensity = intensity
        self.softness = softness
        self.hue = hue
        self.tint = tint
        self.seed = seed
        self.hide = hide
    }

    public var isIdentity: Bool { !enabled || intensity <= 0 }
}

/** Flares packed for lens_flare.glsl. */
public struct FlareUniforms: Equatable, Sendable {
    public var count = 0
    public var at = [Float](repeating: 0, count: LensFlares.maxFlares * 4)
    public var form = [Float](repeating: 0, count: LensFlares.maxFlares * 4)
    public var tint = [Float](repeating: 0, count: LensFlares.maxFlares * 4)
    public var look = [Float](repeating: 0, count: LensFlares.maxFlares * 4)

    public static let none = FlareUniforms()
}

public enum LensFlares {
    /** Uniform arrays in the shader are this long. */
    public static let maxFlares = 4
    public static let sizeMin: Float = 0.05
    public static let sizeMax: Float = 3
    public static let defaultSize: Float = 0.67
    public static let defaultIntensity: Float = 60
    public static let defaultSoftness: Float = 25
    public static let defaultHue: Float = 30

    /** The direction from the light at image fractions (`x`, `y`) through the photo's middle, degrees: where a real lens throws its ghosts. */
    public static func angle(x: Double, y: Double, aspect: Double) -> Double {
        let dx = (0.5 - x) * aspect
        let dy = 0.5 - y
        return hypot(dx, dy) < 1e-3 ? 0 : atan2(dy, dx) * 180 / .pi
    }

    private static let typeWeights: [(FlareType, Double)] = [
        (.star, 12), (.ghosts, 16), (.hoop, 6), (.veil, 12), (.streak, 10), (.rainbow, 6),
        (.aperture, 8), (.orbs, 8), (.ball, 8), (.crescents, 5), (.dots, 3), (.rays, 6),
    ]

    /**
     * A random flare of `type` (or a weighted random type) on a photo of `aspect` (width / height) from `seed` (0..1):
     * the light near a corner or an edge, its ghosts through the photo's middle.
     */
    public static func random(type: FlareType? = nil, aspect: Double, seed: Double) -> LensFlare {
        let r = FilmLeaks.Mulberry32(FilmLeaks.seedBits(seed))
        var t = type ?? .star
        var roll = r.next() * typeWeights.reduce(0) { $0 + $1.1 }
        if type == nil {
            for (k, w) in typeWeights {
                roll -= w
                if roll < 0 {
                    t = k
                    break
                }
            }
        }
        let across = r.next()
        let x = across < 0.5 ? 0.08 + 0.24 * r.next() : 0.68 + 0.24 * r.next()
        let y = 0.06 + 0.32 * r.next()
        let wobble = (r.next() - 0.5) * (t == .streak ? 0 : 16)
        let size = Double(defaultSize) * (0.85 + 0.5 * r.next())
        let softness = FilmLeaks.jsRound(10 + 40 * r.next())
        return LensFlare(type: t, x: Float(x), y: Float(y), angle: FilmLeaks.jsRound(angle(x: x, y: y, aspect: aspect) + wobble),
                         size: Float(size), softness: softness, seed: r.next())
    }

    /** The same flare drawn anew. */
    public static func newVariation(_ f: LensFlare, seed: Double = Double.random(in: 0..<1)) -> LensFlare {
        var g = f
        g.seed = seed
        return g
    }

    /** The colour of `hue` (degrees) as exposure ratios: saturated, never quite zero, so strong light still burns to white. */
    public static func tint(_ hue: Float) -> [Float] {
        let h = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 60
        func f(_ n: Float) -> Float {
            let k = (n + h).truncatingRemainder(dividingBy: 6)
            return 1 - 0.88 * max(0, min(k, 4 - k, 1))
        }
        return [f(5), f(3), f(1)]
    }

    /** Brightness slider -> light: as designed at 60, 2.8 times that at 100. */
    public static func gain(_ intensity: Float) -> Float {
        let v = min(100, max(0, intensity)) / defaultIntensity
        return v * v
    }

    /** The uniforms of lens_flare.glsl for `flares` on an image of `imageWidth` x `imageHeight` pixels. */
    public static func pack(_ flares: [LensFlare], imageWidth: Int, imageHeight: Int) -> FlareUniforms {
        let on = flares.filter { !$0.isIdentity }.prefix(maxFlares)
        if on.isEmpty { return .none }
        var u = FlareUniforms()
        u.count = on.count
        let (w, h) = (Float(imageWidth), Float(imageHeight))
        let long = max(w, h)
        for (i, f) in on.enumerated() {
            let o = i * 4..<i * 4 + 4
            let a = f.angle * .pi / 180
            u.at.replaceSubrange(o, with: [f.x * w, f.y * h, 1 / max(1, f.size * long), f.type.shaderId])
            u.form.replaceSubrange(o, with: [cos(a), sin(a), Float(f.seed), f.softness / 100])
            u.tint.replaceSubrange(o, with: tint(f.hue) + [f.tint / 100])
            u.look.replaceSubrange(o, with: [gain(f.intensity), 0, 0, 0])
        }
        return u
    }

    // MARK: - JSON

    private static func num(_ v: Any?, _ lo: Float, _ hi: Float) -> Float? {
        guard let n = (v as? NSNumber)?.floatValue, n.isFinite else { return nil }
        return min(hi, max(lo, n))
    }

    /** A flare from untrusted JSON with a fresh id, or nil when it isn't one. Ranges are clamped. */
    public static func parseFlare(_ raw: Any?) -> LensFlare? {
        guard let s = raw as? [String: Any], let type = (s["type"] as? String).flatMap(FlareType.init(rawValue:)),
              let x = num(s["x"], -2, 3), let y = num(s["y"], -2, 3) else { return nil }
        let seed = (s["seed"] as? NSNumber)?.doubleValue ?? 0
        return LensFlare(enabled: s["enabled"] as? Bool ?? true, type: type, x: x, y: y,
                         angle: num(s["angle"], -360, 360) ?? 0, size: num(s["size"], sizeMin, sizeMax) ?? defaultSize,
                         intensity: num(s["intensity"], 0, 100) ?? defaultIntensity,
                         softness: num(s["softness"], 0, 100) ?? defaultSoftness, hue: num(s["hue"], 0, 360) ?? defaultHue,
                         tint: num(s["tint"], 0, 100) ?? 0, seed: seed.isFinite ? min(1, max(0, seed)) : 0,
                         hide: s["hide"] as? Bool ?? false)
    }

    /** Flares from untrusted JSON: invalid ones are dropped, at most `maxFlares` kept. */
    public static func parse(_ raw: Any?) -> [LensFlare] {
        Array((raw as? [Any] ?? []).compactMap(parseFlare).prefix(maxFlares))
    }

    static func toJson(_ f: LensFlare) -> [String: Any] {
        ["enabled": f.enabled, "type": f.type.rawValue, "x": Masks.num(f.x), "y": Masks.num(f.y), "angle": Masks.num(f.angle),
         "size": Masks.num(f.size), "intensity": Masks.num(f.intensity), "softness": Masks.num(f.softness),
         "hue": Masks.num(f.hue), "tint": Masks.num(f.tint), "seed": f.seed, "hide": f.hide]
    }

    public static func toJson(_ flares: [LensFlare]) -> [[String: Any]] { flares.map { toJson($0) } }
}
