import Foundation
import RawBoyEngine

/**
 * A film or look picked in the editor in place of the one the photo was shot with. Kept in the photo's edits as text
 * (DevelopParams.lookPick, "film:portra400@80"): the ids of film stocks and LUT looks overlap, and at strength 0 the develop's own
 * fields no longer say which it was. Pure, so the rules are tested without a screen.
 */
struct LookPick: Equatable, Hashable {
    enum Kind: String { case film, lut, mono }

    var kind: Kind
    /** Look.id. */
    var id: String
    /** 0...100. */
    var strength: Float = LookApplier.defaultStrength

    init(kind: Kind, id: String, strength: Float = LookApplier.defaultStrength) {
        self.kind = kind
        self.id = id
        self.strength = strength
    }

    /** nil when [text] isn't one. */
    init?(_ text: String?) {
        guard let text, let colon = text.firstIndex(of: ":"), let at = text.lastIndex(of: "@"), colon < at,
              let kind = Kind(rawValue: String(text[..<colon])), let strength = Float(text[text.index(after: at)...]), strength.isFinite else { return nil }
        let id = String(text[text.index(after: colon)..<at])
        guard !id.isEmpty else { return nil }
        self.init(kind: kind, id: id, strength: min(max(strength, 0), 100))
    }

    var text: String { "\(kind.rawValue):\(id)@\(strength)" }

    func same(look o: LookPick?) -> Bool { kind == o?.kind && id == o?.id }

    /** The look a photo was shot with. */
    init(_ shot: CaptureRecipe.Pick) {
        self.init(kind: shot.mono ? .mono : shot.film ? .film : .lut, id: shot.lookId, strength: shot.strength)
    }

    /** [shot]'s settings with this look: its exposure, warmth and grain stay, a colour filter only from one black and white look to another. */
    func applied(to shot: CaptureRecipe.Pick) -> CaptureRecipe.Pick {
        var p = shot
        p.lookId = id
        p.strength = strength
        p.mono = kind == .mono
        p.film = kind == .film || (kind == .mono && shot.mono && shot.film)
        if !(shot.mono && kind == .mono) { p.filter = BwFilter.off.key }
        return p
    }
}

/**
 * What a change of film does to the numbers. The develop a photo was saved with can't be worked out again to the last digit (a merged
 * burst, noise measured on the full photo), so a new film is the difference between two develops laid over the saved one: the saved
 * photo with its own film gives the saved photo.
 */
enum LookBase {
    /** Values a look adds to, with their limits. */
    private static let added: [(WritableKeyPath<DevelopParams, Float>, ClosedRange<Float>)] = [
        (\.exposure, -5...5), (\.contrast, -100...100), (\.lumaContrast, -100...100), (\.highlights, -100...100), (\.shadows, -100...100), (\.whites, -100...100),
        (\.blacks, -100...100), (\.saturation, -100...100), (\.tint, -150...150), (\.grain, 0...100), (\.bloom, 0...100),
        (\.highpassContrast, -100...100), (\.vignetteAmount, -100...100), (\.skinRetouch, 0...100), (\.denoise, 0...100),
        (\.sharpening, 0...100), (\.localContrast, -100...100),
        (\.filmGrain, 0...200),
    ]

    /** What a look sets outright. */
    private static func takeOver(_ from: DevelopParams, _ p: inout DevelopParams) {
        p.lut = from.lut
        p.lutAmount = from.lutAmount
        p.film = from.film
        p.filmAmount = from.filmAmount
        p.halation = from.halation
        p.monoFx = from.monoFx
        p.bwFilter = from.bwFilter
    }

    /** A look on a JPEG that has some effects already: without those, since they can't be taken off there either. */
    static func without(_ baked: Set<BakedEffect>, _ p: DevelopParams) -> DevelopParams {
        var out = p
        if baked.contains(.grain) {
            out.grain = 0
            out.filmGrain = 0
        }
        if baked.contains(.bloom) { out.bloom = 0 }
        if baked.contains(.halation) {
            out.halation = 0
            out.extremeHalation = false
        }
        return out
    }

    /** No colour left for the Saturation dial to turn. */
    static func isGrey(_ p: DevelopParams) -> Bool { p.saturation <= -100 || ShaderParams.isMono(p) }

    /** [shot] with another look: [old] and [new] are the camera's develop of the photo with its own look and with the other. */
    static func with(_ shot: DevelopParams, old: DevelopParams, new: DevelopParams, pick: LookPick, hasSkin: Bool) -> DevelopParams {
        var p = shot
        for (path, limits) in added where old[keyPath: path] != new[keyPath: path] {
            p[keyPath: path] = min(max(shot[keyPath: path] + (new[keyPath: path] - old[keyPath: path]), limits.lowerBound), limits.upperBound)
        }
        // The stock's own grain is no sum: it is there or it isn't.
        p.filmGrain = new.filmGrain
        // Grey before the stock is all or nothing too.
        if new.saturation <= -100 { p.saturation = -100 }
        // Smoothing needs the mask of the skin, which only a photo shot with it has.
        if !hasSkin { p.skinRetouch = shot.skinRetouch }
        if old.temperature != new.temperature { p.temperature = shot.temperature * new.temperature / old.temperature }
        let was = old.colorDenoise ?? old.denoise, now = new.colorDenoise ?? new.denoise
        if was != now || p.denoise != shot.denoise {
            p.colorDenoise = min(max((shot.colorDenoise ?? shot.denoise) + (now - was), 0), 100)
        }
        takeOver(new, &p)
        p.lookPick = pick.text
        return p
    }

    /**
     * An edited photo taken from one look to another: what was turned by hand stays turned as far, what wasn't is the new look's own.
     * A white balance set by hand stays the white it is. [saturation]: how far it was turned before a black and white look hid it.
     */
    static func carry(_ p: DevelopParams, from old: DevelopParams, to new: DevelopParams, saturation: Float = 0) -> DevelopParams {
        var out = p
        for (path, limits) in added {
            let by = p[keyPath: path] - old[keyPath: path]
            out[keyPath: path] = by == 0 ? new[keyPath: path] : min(max(new[keyPath: path] + by, limits.lowerBound), limits.upperBound)
        }
        // A film stock has a grain of its own: what was turned on one is turned on the other.
        let grain = EditDial.grain(old), other = EditDial.grain(new)
        if grain != other {
            out[keyPath: grain.path] = new[keyPath: grain.path]
            other.turn(grain.turned(p, from: old), on: &out, from: new)
        }
        if isGrey(new) {
            out.saturation = new.saturation
        } else if isGrey(old) {
            out.saturation = min(max(new.saturation + saturation, -100), 100)
        }
        if p.temperature == old.temperature { out.temperature = new.temperature }
        if p.colorDenoise == old.colorDenoise {
            out.colorDenoise = new.colorDenoise
        } else {
            let by = (p.colorDenoise ?? p.denoise) - (old.colorDenoise ?? old.denoise)
            out.colorDenoise = min(max((new.colorDenoise ?? new.denoise) + by, 0), 100)
        }
        takeOver(new, &out)
        out.lookPick = new.lookPick
        return out
    }
}

/** One photo with each look, before anything was turned by hand. */
protocol PhotoLooks {
    /** With the look [text] (DevelopParams.lookPick) says; nil: as it was shot. */
    func base(_ text: String?) -> DevelopParams
    /** [pick] as this photo keeps it: nil for the look it was shot with. */
    func text(_ pick: LookPick?) -> String?
}

/** A photo that has only its own look. */
struct OneLook: PhotoLooks {
    let shot: DevelopParams
    func base(_ text: String?) -> DevelopParams { shot }
    func text(_ pick: LookPick?) -> String? { nil }
}

extension DevelopParams {
    /** The same develop turned, tilted and cut as [o]. */
    func withGeometry(of o: DevelopParams) -> DevelopParams {
        var p = self
        p.rotation = o.rotation
        p.flipHorizontal = o.flipHorizontal
        p.flipVertical = o.flipVertical
        p.straighten = o.straighten
        p.perspectiveVertical = o.perspectiveVertical
        p.perspectiveHorizontal = o.perspectiveHorizontal
        p.scale = o.scale
        return p.withCrop(o.crop)
    }

    func sameGeometry(as o: DevelopParams) -> Bool { withGeometry(of: o) == self }
}

/** The strength of the film: 0...100. */
struct StrengthScale: RulerScale {
    private static let major: Float = 20
    static let range: ClosedRange<Float> = 0...100

    static func snapped(_ v: Float) -> Float { min(max(v.rounded(), 0), 100) }

    func text(_ v: Float, turning: Bool) -> String {
        let t = String(Int(v.rounded()))
        return turning ? String(repeating: "\u{2007}", count: max(3 - t.count, 0)) + t : t
    }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * Self.major, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let per = Self.major / Float(EditDial.ticksPerMajor), spacing = EditDial.majorSpacing / Float(EditDial.ticksPerMajor)
        return (Int((range.lowerBound / per).rounded(.up))...Int((range.upperBound / per + 0.01).rounded(.down))).compactMap { i in
            let x = (Float(i) - v / per) * spacing
            guard abs(x) <= reach else { return nil }
            return .init(x: x, label: i % EditDial.ticksPerMajor == 0 ? String(i / EditDial.ticksPerMajor * Int(Self.major)) : nil)
        }
    }
}
