import Foundation
import os
import simd

/**
 * RawBoy Camera's Color Editor: one colour picked in the photo, and how its hue, saturation and lightness change. It sits after
 * the film or LUT and before curves and levels (shaders/color_edit.glsl), on the picture's own values: Display P3 for a photo
 * with wide colour, sRGB for the others. `weight` and `applied` are the shader's maths on the CPU: keep them in step.
 */
public struct ColorEdit: Equatable, Sendable {
    /** The picked colour in OKLab: hue in degrees 0..<360, chroma and lightness. */
    public var hue: Float
    public var chroma: Float
    public var light: Float
    /** Degrees, [hueShiftLimits]. */
    public var hueShift: Float
    /** [amountLimits]. */
    public var saturation: Float
    public var lightness: Float
    /** [spreadLimits]: how wide a band of hues it takes, and how softly it ends. */
    public var range: Float
    public var feather: Float
    /** Off keeps the values and changes nothing. */
    public var on: Bool
    /** Where it was picked, in fractions of the decoded image as masks have them; nil when pasted or from a preset. */
    public var x: Float?
    public var y: Float?

    /** How many the photo can have, and each mask layer. */
    public static let maxCount = 8
    /** Below this chroma there is no hue to pick: white, grey, black. */
    public static let minChroma: Float = 0.02
    public static let hueShiftLimits: ClosedRange<Float> = -60...60
    public static let amountLimits: ClosedRange<Float> = -100...100
    public static let spreadLimits: ClosedRange<Float> = 0...100
    public static let defaultRange: Float = 40
    public static let defaultFeather: Float = 50

    public init(hue: Float, chroma: Float, light: Float, hueShift: Float = 0, saturation: Float = 0, lightness: Float = 0,
                range: Float = ColorEdit.defaultRange, feather: Float = ColorEdit.defaultFeather, on: Bool = true,
                x: Float? = nil, y: Float? = nil) {
        self.hue = hue
        self.chroma = chroma
        self.light = light
        self.hueShift = hueShift
        self.saturation = saturation
        self.lightness = lightness
        self.range = range
        self.feather = feather
        self.on = on
        self.x = x
        self.y = y
    }

    /** The colour of an encoded value (0..1; [p3]: Display P3, else sRGB), or nil where there is no colour to speak of. */
    public init?(picked rgb: SIMD3<Float>, p3: Bool, x: Float? = nil, y: Float? = nil) {
        let lab = ColorMath.lab(rgb, p3: p3)
        let chroma = hypot(lab.y, lab.z)
        guard chroma >= Self.minChroma else { return nil }
        var hue = atan2(lab.z, lab.y) * 180 / .pi
        if hue < 0 { hue += 360 }
        self.init(hue: hue < 360 ? hue : 0, chroma: chroma, light: lab.x, x: x, y: y)
    }

    /** False for a colour that was only picked, or is off: it is kept, and there is nothing to draw. */
    public var changesPicture: Bool { on && (hueShift != 0 || saturation != 0 || lightness != 0) }

    /** Without the place it was picked at, which is one photo's own: for a preset or the clipboard. */
    public var unplaced: ColorEdit {
        var out = self
        out.x = nil
        out.y = nil
        return out
    }

    /** What the shader and the CPU twin work with (uColorTable): angles in radians. */
    struct Constants {
        let hue: Float
        let width: Float
        let end: Float
        let chromaFrom: Float
        let chromaFull: Float
        let turn: Float
        let saturation: Float
        let lightness: Float
    }

    var constants: Constants {
        let radians: Float = .pi / 180
        let width = 4 + 0.5 * range
        let fall = 2 + 0.28 * feather
        let from = max(chroma * (0.6 - 0.005 * range), 0.008)
        let full = from + (0.9 * chroma - from) * (0.3 + 0.007 * feather)
        return Constants(hue: hue * radians, width: width * radians, end: (width + fall) * radians, chromaFrom: from,
                         chromaFull: max(full, from + 0.006), turn: on ? hueShift * radians : 0,
                         saturation: on ? saturation / 100 : 0, lightness: on ? lightness / 100 : 0)
    }

    /** How much (0..1) this colour takes a pixel of the given encoded value; `on` and the three changes don't matter. */
    public func weight(of rgb: SIMD3<Float>, p3: Bool) -> Float {
        Self.weight(constants, ColorMath.lab(rgb, p3: p3))
    }

    private static func weight(_ k: Constants, _ lab: SIMD3<Float>) -> Float {
        let m = ColorMath.smoothstep(k.chromaFrom, k.chromaFull, hypot(lab.y, lab.z)) * ColorMath.smoothstep(0.02, 0.15, lab.x)
        if m <= 0 { return 0 }
        let to = SIMD2(cos(k.hue), sin(k.hue))
        let off = abs(atan2(to.x * lab.z - to.y * lab.y, to.x * lab.y + to.y * lab.z))
        return m * (1 - ColorMath.smoothstep(k.width, k.end, off))
    }

    /** What the colours of one list make of an encoded value, as the shader does; a value none of them reaches comes back as it is. */
    public static func applied(_ edits: [ColorEdit], to rgb: SIMD3<Float>, p3: Bool) -> SIMD3<Float> {
        let lab = ColorMath.lab(rgb, p3: p3)
        var sum = SIMD3<Float>.zero // hue turn, saturation, lightness
        for e in edits.prefix(maxCount) where e.changesPicture {
            let k = e.constants, m = weight(k, lab)
            if m > 0 { sum += m * SIMD3(k.turn, k.saturation, k.lightness) }
        }
        if sum == .zero { return rgb }
        let (c, s) = (cos(sum.x), sin(sum.x))
        let ab = SIMD2(c * lab.y - s * lab.z, s * lab.y + c * lab.z) * max(1 + sum.y, 0)
        let l = powf(max(lab.x, 0), exp2(-sum.z))
        let moved = simd_length(ab - SIMD2(lab.y, lab.z)) + abs(l - lab.x)
        return ColorMath.color(l, ab, moved: moved, p3: p3)
    }

    /** The two halves of this colour's chip: the picked colour and what it becomes, as encoded values that can be shown. */
    public func chip(p3: Bool) -> (before: SIMD3<Float>, after: SIMD3<Float>) {
        let radians = hue * .pi / 180
        let before = ColorMath.color(light, SIMD2(cos(radians), sin(radians)) * chroma, moved: 0, p3: p3)
        return (before, Self.applied([self], to: before, p3: p3))
    }

    // MARK: - JSON

    public static func toJson(_ edits: [ColorEdit]) -> [[String: Any]] {
        edits.map { e in
            var o: [String: Any] = [
                "hue": Masks.num(e.hue), "chroma": Masks.num(e.chroma), "light": Masks.num(e.light), "hueShift": Masks.num(e.hueShift),
                "saturation": Masks.num(e.saturation), "lightness": Masks.num(e.lightness), "range": Masks.num(e.range),
                "feather": Masks.num(e.feather), "on": e.on,
            ]
            if let x = e.x { o["x"] = Masks.num(x) }
            if let y = e.y { o["y"] = Masks.num(y) }
            return o
        }
    }

    /** Colours from untrusted JSON: one without its picked colour is left out, the rest is clamped; [maxCount] at most. */
    public static func parse(_ v: Any?) -> [ColorEdit] {
        guard let a = v as? [Any] else { return [] }
        return Array(a.compactMap(parseOne).prefix(maxCount))
    }

    private static func parseOne(_ v: Any) -> ColorEdit? {
        guard let o = v as? [String: Any] else { return nil }
        func raw(_ k: String) -> Float? {
            guard let n = o[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.floatValue.isFinite else { return nil }
            return n.floatValue
        }
        func num(_ k: String, _ limits: ClosedRange<Float>, _ missing: Float) -> Float {
            raw(k).map { $0.clamped(limits.lowerBound, limits.upperBound) } ?? missing
        }
        guard var hue = raw("hue"), let chroma = raw("chroma"), let light = raw("light") else { return nil }
        hue = hue.truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        if hue >= 360 { hue = 0 }
        return ColorEdit(hue: hue, chroma: chroma.clamped(0, 0.5), light: light.clamped(0, 1),
                         hueShift: num("hueShift", hueShiftLimits, 0), saturation: num("saturation", amountLimits, 0),
                         lightness: num("lightness", amountLimits, 0), range: num("range", spreadLimits, defaultRange),
                         feather: num("feather", spreadLimits, defaultFeather), on: o["on"] as? Bool ?? true,
                         x: raw("x").map { $0.clamped(0, 1) }, y: raw("y").map { $0.clamped(0, 1) })
    }
}

/** toLab, fromLab and intoRange of shaders/tone.glsl and wide_color.glsl on the CPU. */
enum ColorMath {
    private static let toP3: [SIMD3<Float>] = [
        SIMD3(3.12776899, -2.25713580, 0.12936681), SIMD3(-1.09100905, 2.41333176, -0.32232271), SIMD3(-0.02601081, -0.50804133, 1.53405214),
    ]
    private static let toSrgb: [SIMD3<Float>] = [
        SIMD3(4.07674166, -3.30771159, 0.23096993), SIMD3(-1.26843800, 2.60975740, -0.34131940), SIMD3(-0.00419609, -0.70341861, 1.70761470),
    ]

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = ((x - a) / (b - a)).clamped(0, 1)
        return t * t * (3 - 2 * t)
    }

    /** OKLab (lightness, a, b) of an encoded colour. */
    static func lab(_ rgb: SIMD3<Float>, p3: Bool) -> SIMD3<Float> {
        let v = simd_clamp(rgb, .zero, .one)
        let c = SIMD3(ToneHistogram.decode(v.x), ToneHistogram.decode(v.y), ToneHistogram.decode(v.z))
        let m = p3 ? ToneHistogram.lmsP3 : ToneHistogram.lmsSrgb
        let x = cbrtf(max((m[0] * c).sum(), 0)), y = cbrtf(max((m[1] * c).sum(), 0)), z = cbrtf(max((m[2] * c).sum(), 0))
        let l = 0.2104542553 * x + 0.7936177850 * y - 0.0040720403 * z
        let a = 1.9779984951 * x - 2.4285922050 * y + 0.4505937099 * z
        let b = 0.0259040371 * x + 0.7827717662 * y - 0.8086758033 * z
        return SIMD3(l, a, b)
    }

    private static func linear(_ l: Float, _ k: SIMD3<Float>, p3: Bool) -> SIMD3<Float> {
        let q = SIMD3(repeating: l) + k, cubed = q * q * q
        let m = p3 ? toP3 : toSrgb
        return SIMD3((m[0] * cubed).sum(), (m[1] * cubed).sum(), (m[2] * cubed).sum())
    }

    private static func intoRange(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let m = (c.sum() * (1.0 / 3.0)).clamped(0, 1)
        let lo = c.min(), hi = c.max()
        var k: Float = 1
        if lo < 0 { k = min(k, m / max(m - lo, 1e-6)) }
        if hi > 1 { k = min(k, (1 - m) / max(hi - m, 1e-6)) }
        return simd_clamp(SIMD3(repeating: m) + (c - SIMD3(repeating: m)) * k, .zero, .one)
    }

    /** `fromLab`: the encoded colour of [l], a and b, with what the picture can't hold taken back towards grey. */
    static func color(_ l: Float, _ ab: SIMD2<Float>, moved: Float, p3: Bool) -> SIMD3<Float> {
        let k0: Float = 0.3963377774 * ab.x + 0.2158037573 * ab.y
        let k1: Float = -0.1055613458 * ab.x - 0.0638541728 * ab.y
        let k2: Float = -0.0894841775 * ab.x - 1.2914855480 * ab.y
        var k = SIMD3(k0, k1, k2)
        let knee: Float = 0.8
        let far = linear(l, k / knee, p3: p3)
        if far.min() < 0 || far.max() > 1 {
            var lo: Float = 0, hi: Float = 1 / knee
            for _ in 0..<10 {
                let t = 0.5 * (lo + hi)
                let v = linear(l, t * k, p3: p3)
                if v.min() < -1e-5 || v.max() > 1.00001 { hi = t } else { lo = t }
            }
            lo = max(lo, 1e-4)
            let over = max(1 / lo, knee)
            let soft = lo * (knee + (1 - knee) * (1 - expf((knee - over) / (1 - knee))))
            let by = (moved / 0.02).clamped(0, 1)
            k *= 1 + (min(soft, 1) - 1) * by
        }
        let out = intoRange(linear(l, k, p3: p3))
        return SIMD3(ToneHistogram.encode(out.x), ToneHistogram.encode(out.y), ToneHistogram.encode(out.z))
    }
}

/** The colours of a draw as the shader reads them (uColorTable, uColorEdit). */
final class ColorTable: Sendable {
    /** Texels of a row: the count, then two a colour. */
    static let width = 1 + 2 * ColorEdit.maxCount
    /** The photo's row, then every mask layer's. Always all of them: nothing gates a fetch of a row without colours. */
    static let rows = 1 + Masks.maxLayers

    /** RGBA, [width] x [rows]. */
    let data: [Float]
    /** uColorEdit. */
    let flags: SIMD4<Float>

    private struct Key: Equatable {
        /** The photo's list, then each packed layer's. */
        let lists: [[ColorEdit]]
        let row: Int
        let index: Int
    }

    private static let kept = OSAllocatedUnfairLock<[(key: Key, table: ColorTable)]>(initialState: [])

    /**
     * The table of [lists] (the photo's colours, then each packed layer's), kept from the last draws so that its texture is made once.
     * [view]: the row and the place in its list of the colour whose range is shown. nil when there is nothing to draw and no view.
     */
    static func of(_ lists: [[ColorEdit]], view: (row: Int, index: Int)? = nil) -> ColorTable? {
        let shown = view.flatMap { v in v.row < lists.count && v.index >= 0 && v.index < min(lists[v.row].count, ColorEdit.maxCount) ? v : nil }
        let draws = lists.contains { list in list.prefix(ColorEdit.maxCount).contains { $0.changesPicture } }
        if !draws && shown == nil { return nil }
        let key = Key(lists: lists, row: shown?.row ?? -1, index: shown?.index ?? -1)
        if let t = kept.withLock({ k in k.first { $0.key == key }?.table }) { return t }
        let made = ColorTable(key)
        kept.withLock { k in
            k.insert((key, made), at: 0)
            if k.count > 4 { k.removeLast() }
        }
        return made
    }

    private init(_ key: Key) {
        var out = [Float](repeating: 0, count: Self.width * Self.rows * 4)
        var photo: Float = 0, layers: Float = 0, place: Float = 0
        for (row, list) in key.lists.prefix(Self.rows).enumerated() {
            let listed = Array(list.prefix(ColorEdit.maxCount).enumerated())
            var held = listed.filter { $0.element.changesPicture }
            let count = held.count
            // The viewed colour may change nothing: after the counted ones, where only the view reads it.
            if row == key.row {
                if let at = held.firstIndex(where: { $0.offset == key.index }) {
                    place = Float(at)
                } else {
                    place = Float(held.count)
                    held.append(listed[key.index])
                }
            }
            let start = row * Self.width * 4
            out[start] = Float(count)
            for (slot, entry) in held.enumerated() {
                let k = entry.element.constants
                let values: [Float] = [k.hue, k.width, k.end, k.chromaFrom, k.chromaFull, k.turn, k.saturation, k.lightness]
                let at = start + (1 + 2 * slot) * 4
                for (i, v) in values.enumerated() { out[at + i] = v }
            }
            if count > 0 {
                if row == 0 { photo = 1 } else { layers = 1 }
            }
        }
        data = out
        flags = SIMD4(photo, layers, Float(key.row + 1), place)
    }
}

extension DevelopParams {
    /**
     * These parameters with all that comes after the colour step taken off: their render is exactly what the step gets, for
     * picking a colour. [layer]: for a mask layer's colours, which work on the photo's and on the earlier layers' (nil, or an
     * id there is no layer of: the photo's own). `monoFx` stays: it greys a picture that has no colours to pick anyway, and
     * without it the colour space would change too.
     */
    public func beforeColors(layer: String? = nil) -> DevelopParams {
        var p = self
        let from = layer.flatMap { id in masks.firstIndex { $0.id == id } }
        if from == nil { p.colorEdits = [] }
        for i in p.masks.indices {
            if i >= (from ?? 0) { p.masks[i].adjust.colorEdits = [] }
            p.masks[i].adjust.tone = .none
        }
        p.curves = .none
        p.tone = .none
        p.finish = .none
        p.leaks = []
        p.filmLeaks = []
        p.flares = []
        p.fx = []
        p.imprint = nil
        return p
    }
}
