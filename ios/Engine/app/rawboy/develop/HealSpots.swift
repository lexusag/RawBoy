import Foundation

/** How a healing/retouch stroke repairs pixels inside its mask (mirrors web's HealMode). */
public enum HealMode: String, Equatable, Sendable, CaseIterable {
    /** Seamless Poisson cloning in log-RGB: preserves donor texture and local shading while matching boundary tone. */
    case heal
    /** Direct feathered linear-RGB copy from source: edge-safe near eyelids, jawlines, collars, horizons. */
    case clone
    /** High-pass donor texture + harmonic smooth tone fill: best for isolated blemishes on uniform skin. */
    case spot
    /**
     * Flattens a raised bump's highlight and shadow (side light), keeping its colour and finest grain; no donor, since
     * bumps come in patches where the skin next to one is as bumpy. What the web's Find bumps adds.
     */
    case relief

    var nativeCode: Float {
        switch self {
        case .heal: return 0
        case .clone: return 1
        case .spot: return 2
        case .relief: return 3
        }
    }
}

/**
 * Healing / clone brush (Pro, Desktop): strokes painted over dust, blemishes, stray hairs and unwanted objects.
 * Port of web's HealSpots.ts; the edits JSON is identical. A click is a disk, a drag a continuous polyline capsule
 * solved as a single unified domain in full-resolution linear Rec.2020 pixels (engine/src/main/cpp/blemish.cpp).
 *
 * Spots belong to one photo's content: they reset for each new photo and presets don't keep them (edits sidecars do).
 */
public struct HealSpot: Equatable, Sendable, Identifiable {
    public var id: String
    public var x: Float
    public var y: Float
    public var radius: Float
    public var source: [Float]?
    public var feather: Float
    public var opacity: Float
    public var mode: HealMode
    public var path: [Float]

    public init(id: String = Masks.newId(), x: Float, y: Float, radius: Float, source: [Float]? = nil,
                feather: Float = HealSpots.defaultFeather, opacity: Float = HealSpots.defaultOpacity,
                mode: HealMode = HealSpots.defaultMode, path: [Float] = []) {
        self.id = id
        self.x = x
        self.y = y
        self.radius = radius
        self.source = source
        self.feather = feather
        self.opacity = opacity
        self.mode = mode
        self.path = path
    }
}

public enum HealSpots {
    /** Maximum retouch strokes per photo (incremental healing keeps large counts fast). */
    public static let maxSpots = 512
    /** Points per stroke (a longer drag stops adding). */
    public static let maxPoints = 1500
    /** The brush radius range, fractions of the image's long side (the engine floors a disk at 2 px). */
    public static let radiusMin: Float = 0.0004
    public static let radiusMax: Float = 0.05
    /** A new brush's radius, until the user picks another. */
    public static let defaultRadius: Float = 0.004
    public static let defaultFeather: Float = 75
    public static let defaultOpacity: Float = 100
    public static let defaultMode: HealMode = .heal

    /** Brush size slider 0..100 <-> radius, exponential so small spots are easy to set. */
    public static func sizeValue(_ r: Float) -> Float {
        100 * log(min(radiusMax, max(radiusMin, r)) / radiusMin) / log(radiusMax / radiusMin)
    }

    public static func sizeRadius(_ v: Float) -> Float { radiusMin * pow(radiusMax / radiusMin, v / 100) }

    // MARK: - Edits JSON (web's Edits.ts: `healSpots`, ids not stored)

    public static func toJson(_ spots: [HealSpot]) -> [[String: Any]] {
        spots.map { s in
            ["x": Masks.num(s.x), "y": Masks.num(s.y), "radius": Masks.num(s.radius),
             "source": s.source.map { $0.map { Masks.num($0) } as Any } ?? NSNull(),
             "feather": Masks.num(s.feather), "opacity": Masks.num(s.opacity), "mode": s.mode.rawValue,
             "path": s.path.map { Masks.num($0) }]
        }
    }

    /** Spots from untrusted JSON: invalid ones are dropped, at most [maxSpots] kept, values brought into range. */
    public static func parse(_ v: Any?) -> [HealSpot] {
        guard let a = v as? [Any] else { return [] }
        var out: [HealSpot] = []
        for raw in a {
            guard let o = raw as? [String: Any] else { continue }
            func number(_ x: Any?) -> Float? {
                guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.floatValue.isFinite else { return nil }
                return n.floatValue
            }
            guard let x = number(o["x"]), let y = number(o["y"]), let r = number(o["radius"]) else { continue }
            var source: [Float]?
            if let s = o["source"] as? [Any], s.count >= 2, let sx = number(s[0]), let sy = number(s[1]) {
                source = [sx.clamped(0, 1), sy.clamped(0, 1)]
            }
            var path: [Float] = []
            if let p = o["path"] as? [Any] {
                path = p.prefix(maxPoints * 2).map { number($0)?.clamped(0, 1) ?? 0 }
                path = Array(path.prefix(p.count / 2 * 2))
            }
            let mode = (o["mode"] as? String).flatMap(HealMode.init(rawValue:)) ?? defaultMode
            out.append(HealSpot(x: x.clamped(0, 1), y: y.clamped(0, 1), radius: r.clamped(radiusMin, radiusMax),
                                source: source, feather: number(o["feather"])?.clamped(0, 100) ?? defaultFeather,
                                opacity: number(o["opacity"])?.clamped(0, 100) ?? defaultOpacity,
                                mode: mode, path: path))
            if out.count >= maxSpots { break }
        }
        return out
    }

    // MARK: - What the engine heals

    /**
     * Packs unified polyline strokes for rawboy::syncHealing / rawboy::unpackPolyStrokes:
     *   per stroke: [pointCount, radiusPx, hasSource(1/0), srcX, srcY, feather01, opacity01, modeCode, x0, y0, ...]
     */
    public static func packStrokes(_ spots: [HealSpot], width: Int, height: Int) -> [Float] {
        let w = Float(width), h = Float(height), long = max(w, h)
        var out: [Float] = []
        out.reserveCapacity(spots.reduce(0) { $0 + 10 + ($1.path.count / 2) * 2 })
        for s in spots {
            let extraPts = s.path.count / 2
            out.append(Float(1 + extraPts))
            out.append(max(2, s.radius * long))
            out.append(s.source != nil ? 1 : 0)
            out.append(s.source.map { $0[0] * w } ?? 0)
            out.append(s.source.map { $0[1] * h } ?? 0)
            out.append(s.feather.clamped(0, 100) / 100)
            out.append(s.opacity.clamped(0, 100) / 100)
            out.append(s.mode.nativeCode)
            out.append(s.x * w)
            out.append(s.y * h)
            var i = 0
            while i + 1 < extraPts * 2 {
                out.append(s.path[i] * w)
                out.append(s.path[i + 1] * h)
                i += 2
            }
        }
        return out
    }

    /** A key that changes whenever the healing the spots ask for does (ids don't count). */
    public static func key(_ spots: [HealSpot]) -> String {
        func f(_ v: Float, _ digits: Int) -> String { String(format: "%.\(digits)f", Double(v)) }
        return spots.map { s in
            let src = s.source.map { "\(f($0[0], 5)),\(f($0[1], 5))" } ?? "-"
            let path = s.path.isEmpty ? "" : ",\(s.path.count):\(s.path.map { f($0, 4) }.joined(separator: " "))"
            return "\(s.mode.rawValue.prefix(1)):\(f(s.x, 5)),\(f(s.y, 5)),\(f(s.radius, 5)),\(src),\(Int(s.feather.rounded())),\(Int(s.opacity.rounded()))" + path
        }.joined(separator: ";")
    }
}
