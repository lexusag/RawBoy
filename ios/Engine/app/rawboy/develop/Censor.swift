import Foundation

/**
 * Censor (Pro): areas of the photo covered with an effect that hides what is under them (nudity for social media),
 * applied to the *source* image before anything else develops it (CensorPass), so no later stage (sharpening, clarity,
 * bloom...) can bring the original back. Port of web/src/engine/develop/Censor.ts: same looks, same edits JSON.
 *
 * A layer is one look over its own cover: ellipses and rounded rectangles, and brush strokes (painted or erased, in
 * order). Positions are fractions of the decoded image (display orientation, before crop and lens), so a layer stays on
 * the content through crop, rotation, flips and lens corrections.
 *
 * What hides is always the same: every look starts from the photo averaged over a good part of the cover's own size
 * (`coverRadius`), so no shape smaller than the cover is left in it. The look goes on top: paint, tiles, glass, a lens
 * blur's discs, or light (a generated film leak or lens flare, fitted over the cover by `fitLeak` / `fitFlare` and drawn
 * with the photo's other leaks and flares, whose places it shares).
 *
 * Layers belong to one photo's content: never carried over, never in presets; edits sidecars keep them. There the first
 * ellipse is still written as `ellipse`, the rest as `shapes`: RawBoy before shapes covers at least that one.
 */
public enum CensorEffect: String, CaseIterable, Sendable {
    case blur, leak, flare, paint, mosaic, smear, glass, halftone, hatching, brush, wash, bar, tape

    public var label: String {
        switch self {
        case .blur: "Lens blur"
        case .leak: "Light leak"
        case .flare: "Lens flare"
        case .paint: "Oil paint"
        case .mosaic: "Mosaic"
        case .smear: "Smear"
        case .glass: "Frosted glass"
        case .halftone: "Halftone"
        case .hatching: "Hatching"
        case .brush: "Ink brush"
        case .wash: "Soft colour"
        case .bar: "Comic stripes"
        case .tape: "Sticky tape"
        }
    }

    /** Shader id (censor.frag's uCensorKind.x). */
    var shaderId: Float {
        switch self {
        case .paint: 0
        case .mosaic: 1
        case .smear: 2
        case .glass: 3
        case .halftone: 4
        case .hatching: 5
        case .brush: 6
        case .blur: 7
        case .leak: 8
        case .flare: 9
        case .wash: 10
        case .bar: 11
        case .tape: 12
        }
    }

    /** The looks with one colour of their own for shapes and strokes alike (`CensorLayer.ink`) and a hard edge: Edge softness doesn't apply. */
    public var isInk: Bool { self == .bar || self == .tape }

    /** The effect's own default Effect size (fraction of the long side): oil strokes and mosaic read best finer. */
    public var defaultSize: Float {
        switch self {
        case .blur: 0.022
        case .leak, .flare, .smear, .glass, .wash, .bar: 0.025
        case .tape: 0.06
        case .paint: 0.011
        case .mosaic: 0.013
        case .halftone, .hatching, .brush: 0.02
        }
    }

    /** The effect's own default Edge softness: a blur and a wash fade out wide, patterns keep an edge. */
    public var defaultSoftness: Float {
        switch self {
        case .blur: 50
        case .leak, .flare: 30
        case .wash: 60
        default: 0
        }
    }

    public var defaultContrast: Float { self == .hatching ? 70 : 50 }
}

public enum MosaicShape: String, CaseIterable, Sendable {
    case square, hex, shards

    /** Shader id (censor.frag's uCensorKind.z). */
    var shaderId: Float { Float(MosaicShape.allCases.firstIndex(of: self)!) }
}

/** What Sticky tape is made of. */
public enum TapeKind: String, CaseIterable, Sendable {
    case masking, clear, duct

    /** Shader id (censor.frag's uCensorKind.z). */
    var shaderId: Float { Float(TapeKind.allCases.firstIndex(of: self)!) }

    /** The tape's own colour. */
    var ink: String {
        switch self {
        case .masking: "#e2cf9f"
        case .clear: "#f1ead0"
        case .duct: "#a9adb1"
        }
    }
}

/** Where stripes can be put at once: through the middle, along a side, or all round. */
public enum StripePlace: String, CaseIterable, Sendable { case across, down, top, bottom, left, right, frame }

/**
 * Strokes are vectors: points (flat x, y image fractions) through which a centripetal Catmull-Rom spline is drawn as
 * capsules (CensorRaster), with an optional radius per point (pen pressure).
 */
public struct CensorStroke: Equatable, Identifiable, Sendable {
    public var id: String
    public var erase: Bool
    /** Fraction of the image's long side (at full pressure). */
    public var radius: Float
    /** 0..100: the soft part of the radius (100 = a hard edge, as the mask brush's hardness). */
    public var hardness: Float
    /** Flat x, y pairs, image fractions. */
    public var points: [Float]
    /** Optional radius factor per point (0..1, pen pressure), one per point; nil = 1 everywhere. */
    public var widths: [Float]?
    /** Display sRGB "#rrggbb" the effect moves towards, or nil: the area's own colours. */
    public var colour: String?
    /** 0..100: how far the effect moves towards `colour`. */
    public var colourMix: Float?

    public init(id: String = Masks.newId(), erase: Bool = false, radius: Float, hardness: Float, points: [Float],
                widths: [Float]? = nil, colour: String? = nil, colourMix: Float? = nil) {
        self.id = id
        self.erase = erase
        self.radius = radius
        self.hardness = hardness
        self.points = points
        self.widths = widths
        self.colour = colour
        self.colourMix = colourMix
    }
}

/** An ellipse or a rounded rectangle: the quickest cover. */
public struct CensorShape: Equatable, Identifiable, Sendable {
    /** An ellipse, a rounded rectangle or a stripe: a long rounded rectangle that can bend. */
    public enum Kind: String, CaseIterable, Sendable { case ellipse, rect, stripe }

    public var id: String
    public var kind: Kind
    public var cx: Float
    public var cy: Float
    /** Radii (a rectangle's half sides) as fractions of the image's long side (circles stay round). */
    public var rx: Float
    public var ry: Float
    /** Degrees, clockwise. */
    public var angle: Float
    /** A stripe's bend, -100...100 (an arc: at 100 a half circle, its length kept). */
    public var bend: Float

    public init(id: String = Masks.newId(), kind: Kind = .ellipse, cx: Float = 0.5, cy: Float = 0.5, rx: Float? = nil,
                ry: Float? = nil, angle: Float = 0, bend: Float = 0) {
        self.id = id
        self.kind = kind
        self.cx = cx
        self.cy = cy
        self.rx = rx ?? (kind == .stripe ? 0.25 : 0.05)
        self.ry = ry ?? (kind == .stripe ? 0.05 : 0.04)
        self.angle = angle
        self.bend = kind == .stripe ? bend : 0
    }

    /** The curvature of the arc it bends along (1 / its radius, in fractions of the long side); 0 for all but a bent stripe. */
    public var curve: Float { kind == .stripe ? bend / 100 * (.pi / 2 / max(rx, 1e-4)) : 0 }

    /** The bend of a stripe whose handle, halfway to its end, is pulled towards (u, v) in its own frame; nil too near its middle to tell. */
    func bend(towards u: Float, _ v: Float) -> Float? {
        if hypot(u, v) < 0.15 * rx { return nil }
        // Seen from the middle, a half circle's handle lies 22.5 degrees off its straight line.
        return ((800 / .pi * atan2(v, abs(u))).clamped(-100, 100) * 10).rounded() / 10
    }
}

public struct CensorLayer: Equatable, Identifiable, Sendable {
    public var id: String = Masks.newId()
    public var name: String
    public var enabled = true
    public var effect: CensorEffect
    /** Effect scale (cell, dab, tile, smear length), fraction of the image's long side. */
    public var size: Float
    /** 0..100: how much of the original is replaced (100 = nothing of it). */
    public var strength: Float = 100
    /** 0..100, Edge softness: how far its shapes fade out past their outline (what is inside stays covered). */
    public var softness: Float
    /** Pattern seed (New pattern rerolls it). */
    public var seed: Double
    public var mosaicShape: MosaicShape = .square
    /** 0..100, Mosaic: how strongly each piece is tinted like coloured glass (0 = the photo's own colours). */
    public var glassColour: Float = 0
    /** 0..100, Halftone and Hatching: how far the print or the lines go from the area's own colour. */
    public var contrast: Float
    /** 0..100, Hatching: how much of the area's colour the paper and lines keep (0 = ink on paper). */
    public var keepColour: Float = 60
    /** Sticky tape: what it is made of. */
    public var tapeKind: TapeKind = .masking
    /** Comic stripes and Sticky tape: their colour (display sRGB "#rrggbb"), or nil: the look's own (`inkColour`). */
    public var ink: String?
    /** 0..100, Comic stripes: the width of the line round them (100 = `Censor.outlineMax`). */
    public var outline: Float = 0
    /** Lens blur: the iris's blades (0 = round), 5..9. */
    public var blades = 0
    /** Light leak: the leak laid over the cover (its place comes from the cover, see `fitLeak`; angle adds to it), or nil. */
    public var light: FilmLeak?
    /** Lens flare: the flare laid over the cover (placed by `fitFlare`; angle is its own), or nil. */
    public var flare: LensFlare?
    /** Ellipses, rectangles and stripes; painted strokes add to them or erase from them. */
    public var shapes: [CensorShape] = []
    public var strokes: [CensorStroke] = []

    public init(_ effect: CensorEffect = .blur) {
        name = effect.label
        self.effect = effect
        size = effect.defaultSize
        softness = effect.defaultSoftness
        seed = Censor.newSeed()
        contrast = effect.defaultContrast
        light = effect == .leak ? Censor.firstLeak() : nil
        flare = effect == .flare ? Censor.flare() : nil
    }

    /** Whether the layer covers anything at all. */
    public var hasCoverage: Bool { !shapes.isEmpty || strokes.contains { !$0.erase } }

    var hasStripe: Bool { shapes.contains { $0.kind == .stripe } }

    /** The colour the layer's stripes or tape have: the one picked, or the look's own. */
    public var inkColour: String { ink ?? (effect == .tape ? tapeKind.ink : "#ffffff") }

    /** Whether stripes, each one strip of tape, are all that the layer covers. */
    public var onlyStripes: Bool { !shapes.isEmpty && shapes.allSatisfy { $0.kind == .stripe } && strokes.allSatisfy(\.erase) }

    /** The Edge softness the layer starts with: its look's own, more once it has a stripe (but for the looks with a hard edge). */
    public var startSoftness: Float { effect.isInk ? 0 : max(effect.defaultSoftness, hasStripe ? Censor.stripeSoftness : 0) }

    /** The stripe that is all the layer covers, or nil. */
    public var loneStripe: CensorShape? {
        shapes.count == 1 && shapes[0].kind == .stripe && strokes.allSatisfy(\.erase) ? shapes[0] : nil
    }

    /** The layer switched to `effect`: the effect's own default size and slider defaults, the rest kept. */
    public func with(effect: CensorEffect) -> CensorLayer {
        if effect == self.effect { return self }
        var l = self
        if l.name == self.effect.label { l.name = effect.label }
        l.effect = effect
        l.size = effect.defaultSize
        l.softness = l.startSoftness
        if effect == .hatching || effect == .halftone { l.contrast = effect.defaultContrast }
        if effect == .leak && l.light == nil { l.light = Censor.firstLeak() }
        if effect == .flare && l.flare == nil { l.flare = Censor.flare() }
        return Censor.facingCover(l)
    }
}

/** What a layer covers, image pixels: centre, half sizes and the angle (radians) of a box round it. */
public struct CoverBox: Equatable, Sendable {
    public var cx: Float
    public var cy: Float
    public var hx: Float
    public var hy: Float
    public var angle: Float

    /** Half the box's extent along direction `a` (radians). */
    func extent(_ a: Float) -> Float { abs(cos(a - angle)) * hx + abs(sin(a - angle)) * hy }
}

public enum Censor {
    /** Layers per photo (one 2x2 atlas, like the mask brush). */
    public static let maxLayers = 4
    /** Shapes per layer (their packed arrays hold `maxLayers` times this). */
    public static let maxShapes = 8
    /** Strokes per layer and points per stroke (a longer drag stops adding). */
    public static let maxStrokes = 200
    public static let maxPoints = 4000
    /** Brush radius range, fractions of the long side. */
    public static let radiusMin: Float = 0.002
    public static let radiusMax: Float = 0.15
    /** Effect size range, fractions of the long side; the floor keeps every effect coarser than any contour under it. */
    public static let sizeMin: Float = 0.006
    public static let sizeMax: Float = 0.08
    /** Lens blur goes on below that, down to a disc of this size: a light blur, which no longer hides what is under it. */
    public static let blurMin: Float = 0.001
    static let defaultSize: Float = 0.025
    /** Comic stripes' outline at 100 (fraction of the long side). */
    static let outlineMax: Float = 0.02
    /** Half the width of the stripes put across the photo or along its sides, and the range of Stripe width (fractions of the long side). */
    public static let barWidth: Float = 0.05
    public static let barMin: Float = 0.003
    public static let barMax: Float = 0.3
    /** The least Edge softness a layer starts with once it has a stripe: pulled over the photo's side it fades out like a gradient. */
    static let stripeSoftness: Float = 80
    /** How far past its outline a shape fades out at Edge softness 100 (fraction of its radius). */
    public static let fadeMax: Float = 1.5
    public static let blades = [0, 5, 6, 7, 8, 9]
    /** Pen pressure scales the radius between this and 1 (size only: opacity stays full, so a cover stays solid). */
    public static let pressureMinRadius: Float = 0.3

    public static func newSeed() -> Double { Double(Int.random(in: 0..<100_000)) / 100 }

    /** Film leaks and flares that make a cover: broad and bright in their middle. */
    public static let leakTypes: [FilmLeakType] = [.blob, .streak, .flare, .fog, .edge]
    public static let flareTypes: [FlareType] = [.ball, .veil, .aperture, .rays, .star, .orbs]

    private static func pick<T>(_ from: [T], _ seed: Double) -> T {
        from[min(from.count - 1, Int((seed * 7919).truncatingRemainder(dividingBy: 1) * Double(from.count)))]
    }

    private static func randomAngle(_ seed: Double) -> Float {
        FilmLeaks.jsRound((seed * 104_729).truncatingRemainder(dividingBy: 1) * 360 - 180)
    }

    /** A random leak for a cover: `type`, or any that covers well; strong, and with no grade of the whole photo. */
    public static func leak(_ type: FilmLeakType? = nil, seed: Double = Double.random(in: 0..<1)) -> FilmLeak {
        let t = type ?? pick(leakTypes, seed)
        var l = FilmLeaks.random(type: t, aspect: 1.5, seed: seed, grade: false)
        (l.cx, l.cy, l.w, l.h) = (0.5, 0.5, 0.3, 0.3)
        l.turn = 0
        l.amount = 50
        l.intensity = max(80, l.intensity)
        l.angle = randomAngle(seed)
        guard t == .streak else { return l }
        // A streak is a clean beam shot in from the photo's side, up to 25 degrees off level.
        let at = (seed * 104_729).truncatingRemainder(dividingBy: 1)
        let off = FilmLeaks.jsRound((at * 100).truncatingRemainder(dividingBy: 50) - 25)
        l.texture = 15
        l.intensity = 100
        l.angle = at < 0.5 ? off : off > 0 ? off - 180 : off + 180
        return l
    }

    /** What a Light leak starts with: the beam people put over a photo by hand, in warm light. */
    public static func firstLeak() -> FilmLeak {
        var l = leak(.streak)
        l.palette = .warm
        return l
    }

    /** A random flare for a cover: `type`, or any that covers well. */
    public static func flare(_ type: FlareType? = nil, seed: Double = Double.random(in: 0..<1)) -> LensFlare {
        var f = LensFlares.random(type: type ?? pick(flareTypes, seed), aspect: 1.5, seed: seed)
        (f.x, f.y, f.size) = (0.5, 0.5, 1)
        f.angle = randomAngle(seed)
        return f
    }

    /** Layers the GPU pass draws: enabled, covering something, with some strength. */
    public static func active(_ layers: [CensorLayer]) -> [CensorLayer] {
        Array(layers.filter { $0.enabled && $0.strength > 0 && $0.hasCoverage }.prefix(maxLayers))
    }

    /**
     * Stripes `half` wide to each side of their middle line, from end to end of the cropped and turned photo of `lens`. Those
     * along a side have their middle line on it, so that half of them shows and a change of width never opens a gap there;
     * those through the middle are as long as the diagonal, to be turned.
     */
    public static func placedStripes(_ place: StripePlace, _ lens: LensTransform, half: Float = barWidth) -> [CensorShape] {
        let (w, h) = (Double(lens.outputWidth), Double(lens.outputHeight))
        let ends: (Double, Double, Double, Double)
        switch place {
        case .frame: return [StripePlace.top, .bottom, .left, .right].flatMap { placedStripes($0, lens, half: half) }
        case .across: ends = (0, h / 2, w, h / 2)
        case .down: ends = (w / 2, 0, w / 2, h)
        case .top: ends = (0, 0, w, 0)
        case .bottom: ends = (0, h, w, h)
        case .left: ends = (0, 0, 0, h)
        case .right: ends = (w, 0, w, h)
        }
        let (a, b) = (lens.source(ends.0, ends.1), lens.source(ends.2, ends.3))
        let (dx, dy) = (b[0] - a[0], b[1] - a[1])
        // What the photo measures along the stripe, as far as the stripe has to reach.
        var length = hypot(dx, dy)
        if place == .across { length *= hypot(w, h) / w }
        if place == .down { length *= hypot(w, h) / h }
        let (width, height) = (Double(lens.width), Double(lens.height))
        let angle = (atan2(dy, dx) * 180 / .pi * 100).rounded() / 100
        return [CensorShape(kind: .stripe, cx: Float((a[0] + b[0]) / 2 / width), cy: Float((a[1] + b[1]) / 2 / height),
                            rx: Float(min(1, 0.51 * length / max(width, height))), ry: half, angle: Float(angle))]
    }

    // MARK: - The cover

    /** The box round everything `l` covers on an image of `width` x `height` pixels (a lone shape's own, turned box), or nil. */
    public static func coverBox(_ l: CensorLayer, _ width: Float, _ height: Float) -> CoverBox? {
        let long = max(width, height)
        let painted = l.strokes.filter { !$0.erase }
        if l.shapes.count == 1, painted.isEmpty {
            let s = l.shapes[0]
            let a = s.angle * .pi / 180
            if s.curve == 0 { return CoverBox(cx: s.cx * width, cy: s.cy * height, hx: s.rx * long, hy: s.ry * long, angle: a) }
            // A bent stripe hangs to one side of its middle.
            let p = s.outline()
            let v = p.map { Float($0.y) }
            let (lo, hi) = (v.min() ?? 0, v.max() ?? 0)
            let off = (lo + hi) / 2 * long
            let hx = Float(p.map(\.x).max() ?? 0) * long
            return CoverBox(cx: s.cx * width - sin(a) * off, cy: s.cy * height + cos(a) * off, hx: hx, hy: (hi - lo) / 2 * long, angle: a)
        }
        var (x0, y0, x1, y1) = (Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)
        func add(_ x: Float, _ y: Float, _ ex: Float, _ ey: Float) {
            x0 = min(x0, x - ex)
            y0 = min(y0, y - ey)
            x1 = max(x1, x + ex)
            y1 = max(y1, y + ey)
        }
        for s in l.shapes {
            let a = s.angle * .pi / 180
            if s.curve != 0 {
                for p in s.outline() {
                    let (u, v) = (Float(p.x), Float(p.y))
                    add(s.cx * width + (cos(a) * u - sin(a) * v) * long, s.cy * height + (sin(a) * u + cos(a) * v) * long, 0, 0)
                }
                continue
            }
            let (c, n) = (abs(cos(a)), abs(sin(a)))
            let round = s.kind == .ellipse
            let ex = round ? hypot(s.rx * c, s.ry * n) : s.rx * c + s.ry * n
            let ey = round ? hypot(s.rx * n, s.ry * c) : s.rx * n + s.ry * c
            add(s.cx * width, s.cy * height, ex * long, ey * long)
        }
        for s in painted {
            let r = s.radius * long
            for i in stride(from: 0, to: s.points.count - 1, by: 2) { add(s.points[i] * width, s.points[i + 1] * height, r, r) }
        }
        guard x1 > x0, y1 > y0 else { return nil }
        return CoverBox(cx: (x0 + x1) / 2, cy: (y0 + y1) / 2, hx: (x1 - x0) / 2, hy: (y1 - y0) / 2, angle: 0)
    }

    /**
     * The short radius of what `l` covers (fraction of the long side): its largest shape's short side or brush radius.
     * The looks average the photo over this much, so nothing smaller than the cover shows through it.
     */
    public static func coverRadius(_ l: CensorLayer) -> Float {
        var r: Float = 0
        for s in l.shapes { r = max(r, min(s.rx, s.ry)) }
        for s in l.strokes where !s.erase { r = max(r, s.radius) }
        return r
    }

    /**
     * A lens blur's disc for a layer covering `cover` pixels: Size goes from about the cover's radius to 2.6 times it, so
     * a small cover is always blurred enough. Over a large one it stops at what a lens does to a photo (2.8% to 8% of the
     * long side, 4.7% by default; blurs made by hand for posting measured 2% to 3.5%, but at 2% a small detail still showed).
     * Below `sizeMin` it is a light blur, down to `blurMin` of the long side whatever the cover.
     */
    public static func blurRadius(_ size: Float, cover: Float, long: Float) -> Float {
        let s = size.clamped(sizeMin, sizeMax)
        let t = log(s / sizeMin) / log(sizeMax / sizeMin)
        let hiding: Float = max(2, s * long, min(cover * (0.9 + 1.7 * t), long * 0.028 * pow(0.08 / 0.028, t)))
        if size >= sizeMin { return hiding }
        let least: Float = max(1, blurMin * long)
        return least * pow(hiding / least, log(max(size, blurMin) / blurMin) / log(sizeMin / blurMin))
    }

    /** Where film_leak.glsl's free streak starts in its box (behind the middle, in half lengths), and how much of its length still covers. */
    private static let streakLead: Float = 0.6
    private static let streakSolid: Float = 0.62

    /** How far the photo's edge lies behind (x, y), against direction `a` (radians); 0 outside the photo. */
    private static func distanceToEdge(_ x: Float, _ y: Float, _ a: Float, _ width: Float, _ height: Float) -> Float {
        func along(_ v: Float, _ size: Float, _ d: Float) -> Float { abs(d) < 1e-6 ? .infinity : (d > 0 ? v : size - v) / abs(d) }
        return max(0, min(along(x, width, cos(a)), along(y, height, sin(a))))
    }

    /** `l` with its streak, if that is its light, coming in from the nearer side of the photo: for a layer that has just got its cover. */
    public static func facingCover(_ l: CensorLayer) -> CensorLayer {
        guard l.effect == .leak, let light = l.light, light.type == .streak, let b = coverBox(l, 1, 1) else { return l }
        let a = light.angle * .pi / 180
        if (b.cx - 0.5) * cos(a) + (b.cy - 0.5) * sin(a) <= 0 { return l }
        var turned = l
        turned.light?.angle = light.angle > 0 ? light.angle - 180 : light.angle + 180
        return turned
    }

    /**
     * `next`, which is `l` with a shape or a stroke more: its first cover turns its light the right way (facingCover), its
     * first stripe gives it a stripe's softness, unless that was set by hand.
     */
    public static func withCover(_ l: CensorLayer, _ next: CensorLayer) -> CensorLayer {
        var n = l.hasCoverage ? next : facingCover(next)
        if next.hasStripe, !l.hasStripe, l.softness == l.startSoftness { n.softness = n.startSoftness }
        return n
    }

    /**
     * A streak of light over a lone stripe is the stripe itself: a band as long and as bent, burnt white along its middle and
     * falling through orange to red where its soft edge ends (film_leak.glsl's FL_BAND).
     */
    private static func bandLeak(_ light: FilmLeak, _ s: CensorShape, _ softness: Float, _ width: Float, _ height: Float) -> FilmLeak {
        let long = max(width, height)
        let fade = max(0.15, fadeMax * softness / 100) * min(s.rx, s.ry)
        let (hw, hh) = (s.rx + fade, s.ry + fade)
        var band = light
        band.enabled = true
        band.band = true
        (band.turn, band.mirror, band.angle) = (0, false, s.angle)
        (band.cx, band.cy) = (s.cx, s.cy)
        (band.w, band.h) = (2 * hw * long / width, 2 * hh * long / height)
        band.amount = 100 * s.curve * hw
        band.variant = 100 * s.ry / hh
        return band
    }

    /** `l`'s light leak with its box laid over the cover, so that the leak's brightest part lies on it; nil without either. */
    public static func fitLeak(_ l: CensorLayer, _ width: Float, _ height: Float) -> FilmLeak? {
        guard l.effect == .leak, var light = l.light, let b = coverBox(l, width, height) else { return nil }
        if light.type == .streak, let stripe = l.loneStripe { return bandLeak(light, stripe, l.softness, width, height) }
        let long = max(width, height)
        let a = light.angle * .pi / 180
        let (ax, ay) = (b.extent(a), b.extent(a + .pi / 2))
        let r = max(ax, ay)
        // Half sizes, and where the cover's middle lies in the box (-1..1 along it).
        var (hw, hh, at) = (2 * ax, 2.2 * ay, Float(0))
        switch light.type {
        case .streak:
            // A beam from the photo's edge behind the cover, over the cover, to a point as far past it again as
            // film_leak.glsl's shape says: the box starts streakLead of its half length behind the edge.
            let back = max(ax, distanceToEdge(b.cx, b.cy, a, width, height))
            hw = max(0.35 * long, (back + ax) / streakSolid) / (1 + streakLead)
            (hh, at) = (1.9 * ay, back / hw - streakLead)
        case .flare: (hw, hh, at) = (3.2 * r, 3.2 * r, -0.75)
        case .fog: (hw, hh) = (2 * ax, 2 * ay)
        case .edge: (hw, hh, at) = (2.6 * ax, 2.2 * ay, -0.45)
        default: break
        }
        light.enabled = true
        light.turn = 0
        light.cx = (b.cx - cos(a) * at * hw) / width
        light.cy = (b.cy - sin(a) * at * hw) / height
        // The box's w and h are fractions of the image's own width and height.
        light.w = 2 * hw / width
        light.h = 2 * hh / height
        return light
    }

    /** `l`'s flare with its light, or for an aperture ghost the ghost, laid over the cover; nil without either. */
    public static func fitFlare(_ l: CensorLayer, _ width: Float, _ height: Float) -> LensFlare? {
        guard l.effect == .flare, var f = l.flare, let b = coverBox(l, width, height) else { return nil }
        let long = max(width, height)
        // How far out (in flare sizes) each type is still bright.
        let reach: Float = switch f.type {
        case .ball: 0.13
        case .rays: 0.16
        case .star: 0.12
        case .orbs: 0.3
        default: 0.2
        }
        // Over a long stripe the flare lies on its middle: one as bright from end to end would wash out the whole photo.
        let r = l.loneStripe == nil ? max(b.hx, b.hy) : min(max(b.hx, b.hy), 2.5 * min(b.hx, b.hy))
        let size = min(3 * long, r / reach)
        let off = f.type == .aperture ? 0.54 * size : 0
        let a = f.angle * .pi / 180
        f.enabled = true
        f.x = (b.cx - cos(a) * off) / width
        f.y = (b.cy - sin(a) * off) / height
        f.size = size / long
        return f
    }

    /** Light leaks and flares the censor layers draw: they take places from the Light tool's (maxLeaks, maxFlares). */
    public static func leakCount(_ layers: [CensorLayer]) -> Int { layers.count { $0.effect == .leak } }
    public static func flareCount(_ layers: [CensorLayer]) -> Int { layers.count { $0.effect == .flare } }

    /** The fitted leaks of the layers that show, brightness following each layer's Strength. */
    public static func leaks(_ layers: [CensorLayer], _ width: Float, _ height: Float) -> [FilmLeak] {
        active(layers).compactMap { l in
            guard var f = fitLeak(l, width, height), !FilmLeaks.isIdentity(f) else { return nil }
            f.intensity *= l.strength / 100
            return f
        }
    }

    /** The fitted flares of the layers that show, brightness following each layer's Strength. */
    public static func flares(_ layers: [CensorLayer], _ width: Float, _ height: Float) -> [LensFlare] {
        active(layers).compactMap { l in
            guard var f = fitFlare(l, width, height), !f.isIdentity else { return nil }
            f.intensity *= l.strength / 100
            return f
        }
    }

    // MARK: - Colours

    /** "#rrggbb" -> display sRGB 0..1, or nil. */
    public static func parseColour(_ hex: String?) -> [Float]? {
        guard let hex, hex.utf8.count == 7, hex.hasPrefix("#"), hex.dropFirst().allSatisfy(\.isHexDigit),
              let v = Int(hex.dropFirst(), radix: 16) else { return nil }
        return [16, 8, 0].map { Float((v >> $0) & 255) / 255 }
    }

    public static func colourHex(_ rgb: [Float]) -> String {
        "#" + rgb.prefix(3).map { String(format: "%02x", Int((min(1, max(0, $0)) * 255).rounded())) }.joined()
    }

    // MARK: - Edits JSON (web's Censor.ts, ids not stored)

    /** Old effect ids (first web version) and what they open as. */
    private static let retired: [String: CensorEffect] = ["ink": .glass, "heal": .paint]

    private static func number(_ v: Any?) -> Float? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.floatValue.isFinite else { return nil }
        return n.floatValue
    }

    private static func num(_ v: Any?, _ lo: Float, _ hi: Float) -> Float? { number(v).map { min(hi, max(lo, $0)) } }

    private static func parseShape(_ raw: Any?, kind: CensorShape.Kind? = nil) -> CensorShape? {
        guard let e = raw as? [String: Any], let cx = num(e["cx"], -0.5, 1.5), let cy = num(e["cy"], -0.5, 1.5),
              let rx = num(e["rx"], 0.001, 1), let ry = num(e["ry"], 0.001, 1) else { return nil }
        let kind = kind ?? (e["kind"] as? String).flatMap(CensorShape.Kind.init(rawValue:)) ?? .ellipse
        return CensorShape(kind: kind, cx: cx, cy: cy, rx: rx, ry: ry, angle: number(e["angle"]) ?? 0, bend: num(e["bend"], -100, 100) ?? 0)
    }

    private static func parseStroke(_ raw: Any?) -> CensorStroke? {
        guard let s = raw as? [String: Any], let values = s["points"] as? [Any], values.count >= 2 else { return nil }
        let n = min(values.count / 2, maxPoints)
        let points = values.prefix(n * 2).map { num($0, -0.5, 1.5) ?? 0 }
        let widths = (s["widths"] as? [Any]).flatMap { w in w.count == n ? w.map { num($0, 0, 1) ?? 1 } : nil }
        let colour = (s["colour"] as? String).flatMap { parseColour($0) != nil ? $0.lowercased() : nil }
        return CensorStroke(erase: s["erase"] as? Bool ?? false, radius: num(s["radius"], radiusMin, radiusMax) ?? 0.02,
                            hardness: num(s["hardness"], 0, 100) ?? 50, points: points, widths: widths, colour: colour,
                            colourMix: colour == nil ? nil : num(s["colourMix"], 0, 100) ?? 100)
    }

    /** `raw` (edits JSON, anything) as layers: unknown fields dropped, values clamped, fresh ids. */
    public static func parse(_ raw: Any?) -> [CensorLayer] {
        var out: [CensorLayer] = []
        for item in raw as? [Any] ?? [] {
            guard let o = item as? [String: Any] else { continue }
            let id = o["effect"] as? String ?? ""
            let effect = CensorEffect(rawValue: id) ?? retired[id] ?? .paint
            var l = CensorLayer(effect)
            l.name = o["name"] as? String ?? effect.label
            l.enabled = o["enabled"] as? Bool ?? true
            l.size = num(o["size"], effect == .blur ? blurMin : sizeMin, sizeMax) ?? defaultSize
            l.strength = num(o["strength"], 0, 100) ?? 100
            l.softness = num(o["softness"], 0, 100) ?? 0
            l.seed = number(o["seed"]) == nil ? 0 : (o["seed"] as? NSNumber)?.doubleValue ?? 0
            l.mosaicShape = (o["mosaicShape"] as? String).flatMap(MosaicShape.init(rawValue:)) ?? .square
            l.glassColour = num(o["glassColour"], 0, 100) ?? 0
            l.contrast = num(o["contrast"], 0, 100) ?? effect.defaultContrast
            l.keepColour = num(o["keepColour"], 0, 100) ?? 60
            l.tapeKind = (o["tapeKind"] as? String).flatMap(TapeKind.init(rawValue:)) ?? .masking
            l.ink = (o["ink"] as? String).flatMap { parseColour($0) != nil ? $0.lowercased() : nil }
            l.outline = num(o["outline"], 0, 100) ?? 0
            l.blades = number(o["blades"]).flatMap { v in blades.first { Float($0) == v } } ?? 0
            l.light = FilmLeaks.parseLeak(o["light"]) ?? (effect == .leak ? leak(seed: 0.5) : nil)
            l.flare = LensFlares.parseFlare(o["flare"]) ?? (effect == .flare ? flare(seed: 0.5) : nil)
            let shapes = [parseShape(o["ellipse"], kind: .ellipse)] + (o["shapes"] as? [Any] ?? []).map { parseShape($0) }
            l.shapes = Array(shapes.compactMap { $0 }.prefix(maxShapes))
            l.strokes = Array((o["strokes"] as? [Any] ?? []).lazy.compactMap(parseStroke).prefix(maxStrokes))
            out.append(l)
            if out.count >= maxLayers { break }
        }
        return out
    }

    private static func toJson(_ s: CensorShape) -> [String: Any] {
        var o: [String: Any] = ["cx": Masks.num(s.cx), "cy": Masks.num(s.cy), "rx": Masks.num(s.rx), "ry": Masks.num(s.ry)]
        o["angle"] = Masks.num(s.angle)
        if s.kind == .stripe { o["bend"] = Masks.num(s.bend) }
        return o
    }

    private static func toJson(_ s: CensorStroke) -> [String: Any] {
        func rounded(_ v: Float, _ k: Double) -> Double { (Double(v) * k).rounded() / k }
        var o: [String: Any] = ["erase": s.erase, "radius": Masks.num(s.radius), "hardness": Masks.num(s.hardness),
                                "points": s.points.map { rounded($0, 1e5) }]
        if let w = s.widths { o["widths"] = w.map { rounded($0, 1e3) } }
        if let c = s.colour { o["colour"] = c }
        if let m = s.colourMix { o["colourMix"] = Masks.num(m) }
        return o
    }

    public static func toJson(_ layers: [CensorLayer]) -> [[String: Any]] {
        layers.map { l in
            let first = l.shapes.firstIndex { $0.kind == .ellipse }
            var o: [String: Any] = [
                "name": l.name, "enabled": l.enabled, "effect": l.effect.rawValue, "size": Masks.num(l.size),
                "strength": Masks.num(l.strength), "softness": Masks.num(l.softness), "seed": l.seed, "mosaicShape": l.mosaicShape.rawValue,
                "glassColour": Masks.num(l.glassColour), "contrast": Masks.num(l.contrast), "keepColour": Masks.num(l.keepColour),
                "ellipse": first.map { toJson(l.shapes[$0]) as Any } ?? NSNull(), "strokes": l.strokes.map { toJson($0) },
            ]
            let rest = l.shapes.indices.filter { $0 != first }.map { i in
                toJson(l.shapes[i]).merging(["kind": l.shapes[i].kind.rawValue]) { a, _ in a }
            }
            if !rest.isEmpty { o["shapes"] = rest }
            // Only what a look uses: a lens blur's blades, the light of the light looks, the stripes' and the tape's own.
            if l.blades != 0 { o["blades"] = l.blades }
            if l.effect == .tape { o["tapeKind"] = l.tapeKind.rawValue }
            if let ink = l.ink { o["ink"] = ink }
            if l.outline != 0 { o["outline"] = Masks.num(l.outline) }
            if l.effect == .leak, let light = l.light { o["light"] = FilmLeaks.toJson([light])[0] }
            if l.effect == .flare, let flare = l.flare { o["flare"] = LensFlares.toJson(flare) }
            return o
        }
    }
}
