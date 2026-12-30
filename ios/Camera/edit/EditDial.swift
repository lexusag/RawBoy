import Foundation
import RawBoyEngine

/** The editor's tabs. */
enum EditTab: String, CaseIterable {
    case look, adjust, retouch, crop
}

/**
 * The editor's values and how their ruler turns. A value is shown as its distance from the photo as it was shot, so an
 * untouched photo reads 0 everywhere whatever the camera's develop had set; only a raw's temperature, in kelvin, and the values of
 * Detail, which have no less than none, are shown as they are. What is stored stays the absolute setting. Pure, so the rules are tested without a screen.
 */
enum EditDial: String, CaseIterable {
    case exposure, contrast, highlights, shadows, whites, blacks
    /** A raw's white in kelvin. */
    case temperature
    /** A JPEG's: warmer or colder than it is. Its own white is already part of the picture, so kelvin would promise too much. */
    case warmth
    case tint, saturation
    case sharpening, noise, colorNoise
    case grain
    /** The grain of a photo with a film stock, which has its own in place of the other: 100 is the stock as it is. */
    case filmGrain
    case bloom
    /** The glow of a film's base around strong light, with any film or none (DevelopParams.filmHalo). */
    case halation
    case localContrast

    /** What Auto and Copy take as the light. */
    static let light: [EditDial] = [.exposure, .contrast, .highlights, .shadows, .whites, .blacks]

    static let detail: [EditDial] = [.sharpening, .noise, .colorNoise]

    /** Adjust after its first six dials: behind More under the photo, further down the list beside it, where each part has its header. */
    static let more: [(title: String, dials: [EditDial])] = [("More light", [.whites, .blacks, .localContrast]), ("Color", [.tint]), ("Detail", detail)]
    static let rest = more.flatMap(\.dials)

    /** The effects of the Look tab. [shot]: the photo with its film, untouched. */
    static func effects(shot: DevelopParams?) -> [EditDial] { [grain(shot), .bloom, .halation] }

    /** The grain that shows on a photo with [shot]'s film. */
    static func grain(_ shot: DevelopParams?) -> EditDial { shot?.film != nil ? .filmGrain : .grain }

    /** An effect a finished JPEG has already. */
    func isBaked(_ effects: Set<BakedEffect>) -> Bool {
        switch self {
        case .grain, .filmGrain: effects.contains(.grain)
        case .bloom: effects.contains(.bloom)
        case .halation: effects.contains(.halation)
        default: false
        }
    }

    var isEffect: Bool { [.grain, .filmGrain, .bloom, .halation].contains(self) }

    /** The colour of [shot]. A black and white photo has no saturation to turn: it would only bring colour back. */
    static func color(raw: Bool, shot: DevelopParams?) -> [EditDial] {
        let mono = shot.map { $0.saturation <= -100 || ShaderParams.isMono($0) } ?? false
        return [raw ? .temperature : .warmth, .tint] + (mono ? [] : [.saturation])
    }

    /** The first row of the Adjust tab: what most photos need. */
    static func main(raw: Bool, shot: DevelopParams?) -> [EditDial] {
        [.exposure, .contrast, .highlights, .shadows] + color(raw: raw, shot: shot).filter { $0 != .tint }
    }

    /** What the white balance's dropper sets. */
    static func white(raw: Bool) -> [EditDial] { [raw ? .temperature : .warmth, .tint] }

    /** It is behind More. */
    var isRest: Bool { Self.rest.contains(self) }

    /** Shown and turned as it is stored, from 0 up, not as a distance. */
    private var plain: Bool { isEffect || Self.detail.contains(self) }

    /** The dial for this one on a photo of the other kind (a pair's RAW and JPEG, a session kept from another photo). */
    func on(raw: Bool, shot: DevelopParams?) -> EditDial {
        if self == .grain || self == .filmGrain { return shot == nil ? self : Self.grain(shot) }
        guard [.temperature, .warmth, .tint, .saturation].contains(self) else { return self }
        let have = Self.color(raw: raw, shot: shot)
        return have.contains(self) ? self : have[0]
    }

    var title: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .whites: "Whites"
        case .blacks: "Blacks"
        case .temperature, .warmth: "Warmth"
        case .tint: "Tint"
        case .saturation: "Saturation"
        case .sharpening: "Sharpening"
        case .noise: "Noise"
        case .colorNoise: "Color noise"
        case .grain, .filmGrain: "Grain"
        case .bloom: "Bloom"
        case .halation: "Halation"
        case .localContrast: "Local contrast"
        }
    }

    var path: WritableKeyPath<DevelopParams, Float> {
        switch self {
        case .exposure: \.exposure
        case .contrast: \.contrast
        case .highlights: \.highlights
        case .shadows: \.shadows
        case .whites: \.whites
        case .blacks: \.blacks
        case .temperature, .warmth: \.temperature
        case .tint: \.tint
        case .saturation: \.saturation
        case .sharpening: \.sharpening
        case .noise: \.denoise
        case .colorNoise: \.colorNoise
        case .grain: \.grain
        case .filmGrain: \.filmGrain
        case .bloom: \.bloom
        case .halation: \.filmHalo
        case .localContrast: \.localContrast
        }
    }

    /** The setting's own limits (Pro's sliders; the tint's are Lightroom's). Warmth's are of the value itself. */
    var limits: ClosedRange<Float> {
        switch self {
        case .exposure: -5...5
        case .temperature: 2000...12000
        case .tint: -150...150
        case .sharpening, .noise, .colorNoise, .grain, .bloom, .halation: 0...100
        case .filmGrain: 0...200
        default: -100...100
        }
    }

    /** What lies between two numbers on the ruler: 1 EV, or 20 units. Two small ticks stand between them. */
    var major: Float { self == .exposure ? 1 : 20 }

    /** The finest change the ruler makes. */
    var step: Float {
        switch self {
        case .exposure: 0.05
        case .temperature: 50
        default: 1
        }
    }

    /** How far an accessibility step goes. */
    var nudge: Float {
        switch self {
        case .exposure: 0.1
        case .temperature: 200
        default: 5
        }
    }

    /** Points between two numbers on the ruler. */
    static let majorSpacing: Float = 48
    static let ticksPerMajor = 3
    /** Mireds (1e6 / K, in which equal steps look equal) between two ticks' worth of points, and per unit of Warmth. */
    private static let miredPerMajor: Float = 20
    private static let miredPerWarmth: Float = 0.8

    // MARK: - Reading and setting

    private func read(_ p: DevelopParams) -> Float { self == .halation && p.extremeHalation ? 100 : p[keyPath: path] }

    /** The value of a photo nobody has touched. */
    func home(_ shot: DevelopParams) -> Float { self == .temperature || plain ? read(shot) : 0 }

    /** Whether the photo has its shot's value. */
    func isHome(_ p: DevelopParams, _ shot: DevelopParams) -> Bool {
        switch self {
        case .halation: p.extremeHalation == shot.extremeHalation && p.filmHalo == shot.filmHalo
        case .temperature, .warmth, .sharpening, .noise, .colorNoise, .grain, .filmGrain, .bloom: p[keyPath: path] == shot[keyPath: path]
        default: value(p, from: shot) == 0
        }
    }

    func value(_ p: DevelopParams, from shot: DevelopParams) -> Float {
        switch self {
        case .temperature, .sharpening, .noise, .colorNoise, .grain, .filmGrain, .bloom, .halation: read(p)
        case .warmth: snapped((1e6 / shot.temperature - 1e6 / p.temperature) / Self.miredPerWarmth)
        default: snapped(p[keyPath: path] - shot[keyPath: path])
        }
    }

    /** How far the value can go, both ways; always with [shot]'s own in it. */
    func range(from shot: DevelopParams) -> ClosedRange<Float> {
        switch self {
        case .temperature: return min(limits.lowerBound, shot.temperature)...max(limits.upperBound, shot.temperature)
        case .warmth, .sharpening, .noise, .colorNoise, .grain, .filmGrain, .bloom, .halation: return limits
        default:
            let at = min(max(shot[keyPath: path], limits.lowerBound), limits.upperBound)
            return (limits.lowerBound - at)...(limits.upperBound - at)
        }
    }

    /**
     * Sets the value. At [home] it puts back exactly what the shot had. [stepped] false keeps what lies between
     * two steps: the picture under a finger, which would stand still for a frame or two at a slow turn.
     */
    func set(_ value: Float, on p: inout DevelopParams, from shot: DevelopParams, stepped: Bool = true) {
        let r = range(from: shot)
        let within = min(max(value, r.lowerBound), r.upperBound)
        let v = stepped ? min(max(snapped(within), r.lowerBound), r.upperBound) : within
        // A photo shot with Extreme halation reads 100 here, and 100 is that again: Reset and the eye bring it back.
        if self == .halation, shot.extremeHalation, v >= r.upperBound {
            p.filmHalo = shot.filmHalo
            p.extremeHalation = true
            return
        }
        switch self {
        case .sharpening, .noise, .colorNoise:
            // Without a value of its own the colour noise follows the other: turning that one must not move it.
            if self == .noise { p.colorNoise = p.colorNoise }
            p[keyPath: path] = stepped && abs(within - shot[keyPath: path]) <= step / 2 ? shot[keyPath: path] : v
            if p.denoise == shot.denoise, p.colorNoise == shot.colorNoise { p.colorDenoise = shot.colorDenoise }
        case .halation:
            p.filmHalo = stepped && abs(within - read(shot)) <= step / 2 ? shot.filmHalo : v
            p.extremeHalation = false
        case .grain, .filmGrain, .bloom:
            p[keyPath: path] = stepped && abs(within - shot[keyPath: path]) <= step / 2 ? shot[keyPath: path] : v
        case .temperature:
            p.temperature = stepped && abs(within - shot.temperature) <= step / 2 ? shot.temperature : v
        case .warmth:
            p.temperature = v == 0 ? shot.temperature : 1e6 / (1e6 / shot.temperature - v * Self.miredPerWarmth)
        default:
            p[keyPath: path] = v == 0 ? shot[keyPath: path] : min(max(shot[keyPath: path] + v, limits.lowerBound), limits.upperBound)
        }
    }

    func snapped(_ v: Float) -> Float {
        let s = (v / step).rounded() * step
        return abs(s) < step / 2 ? 0 : (s * 100).rounded() / 100
    }

    // MARK: - From one photo or film to another

    /** Both grains are one to who turns them: the film's goes twice as far. */
    var shared: EditDial { self == .filmGrain ? .grain : self }
    private var span: Float { self == .filmGrain ? 2 : 1 }

    /** How far an effect was turned, the same number for either grain. */
    func turned(_ p: DevelopParams, from shot: DevelopParams) -> Float { isHome(p, shot) ? 0 : (value(p, from: shot) - carried(shot)) / span }

    /** The other way: turns an effect as far as [by] on [p]. */
    func turn(_ by: Float, on p: inout DevelopParams, from shot: DevelopParams) { set(by == 0 ? home(shot) : carried(shot) + by * span, on: &p, from: shot) }

    /** What a carried distance is counted from: Extreme halation reads 100, but the number turned to goes on from the film's own. */
    private func carried(_ shot: DevelopParams) -> Float { self == .halation && shot.extremeHalation ? shot.filmHalo : home(shot) }

    // MARK: - The ruler

    /** Where a value stands on the ruler, in points; kelvin evenly to the eye, not by number. */
    func place(_ v: Float) -> Float {
        self == .temperature ? -1e6 / v / Self.miredPerMajor * Self.majorSpacing : v / major * Self.majorSpacing
    }

    /** The value after the finger moved the ticks [travel] points to the left from [start]: they follow the finger. */
    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        var to = start + travel / Self.majorSpacing * major
        if self == .temperature {
            let mired = 1e6 / start - travel / Self.majorSpacing * Self.miredPerMajor
            to = mired <= 1e6 / range.upperBound ? range.upperBound : 1e6 / mired
        }
        return min(max(to, range.lowerBound), range.upperBound)
    }

    struct Tick: Equatable {
        /** Points from the pointer. */
        let x: Float
        /** The number under a major tick. */
        let label: String?
    }

    /** The kelvins with a number under them: round ones, far enough from each other to be read. */
    private static let kelvins: [Float] = [2000, 2100, 2200, 2300, 2400, 2600, 2800, 3000, 3200, 3500, 3800, 4200, 5000, 6000, 7000, 9000, 12000]

    /** The ticks within [reach] points of the pointer standing at [v]. */
    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [Tick] {
        let here = place(v)
        if self == .temperature {
            var out: [Tick] = []
            for (i, k) in Self.kelvins.enumerated() {
                let x = place(k) - here
                if abs(x) <= reach { out.append(Tick(x: x, label: "\(Int(k))K")) }
                guard i + 1 < Self.kelvins.count else { break }
                let gap = (place(Self.kelvins[i + 1]) - place(k)) / Float(Self.ticksPerMajor)
                for n in 1..<Self.ticksPerMajor where abs(x + gap * Float(n)) <= reach { out.append(Tick(x: x + gap * Float(n), label: nil)) }
            }
            return out
        }
        let per = major / Float(Self.ticksPerMajor)
        let spacing = Double(Self.majorSpacing) / Double(Self.ticksPerMajor)
        let ends = Int((range.lowerBound / per).rounded(.up))...Int((range.upperBound / per).rounded(.down))
        guard let seen = DialMath.visible(position: Double(v / per), spacing: spacing, reach: Double(reach), range: ends) else { return [] }
        return seen.map { i in
            Tick(x: Float(DialMath.offset(of: i, position: Double(v / per), spacing: spacing)),
                 label: i % Self.ticksPerMajor == 0 ? label(i / Self.ticksPerMajor) : nil)
        }
    }

    // MARK: - Text

    /**
     * "+0.7", "−40", "0", "5200K": a real minus sign, and no more decimals than the value has. [turning]: always two for the
     * exposure. Under a finger "+0.7" and "+0.75" take turns, and on the phone every change of the text's width held up the
     * photo's next frame by 5-8 ms: an exposure drag missed every third refresh, however little the GPU had to do.
     */
    func text(_ v: Float, turning: Bool = false) -> String {
        if self == .temperature { return "\(Int((v / 10).rounded()) * 10)K" }
        let v = snapped(v)
        if plain {
            let t = String(Int(v))
            return turning ? String(repeating: "\u{2007}", count: max(3 - t.count, 0)) + t : t
        }
        if v == 0 { return turning && self == .exposure ? "0.00" : "0" }
        let a = abs(v)
        var digits = self == .exposure ? String(format: "%.2f", a) : String(Int(a.rounded()))
        if self == .exposure, !turning, digits.hasSuffix("0") { digits.removeLast() }
        return (v < 0 ? "\u{2212}" : "+") + digits
    }

    /** The number under a major tick. */
    func label(_ index: Int) -> String { index == 0 ? "0" : (index < 0 ? "\u{2212}" : plain ? "" : "+") + String(abs(index) * Int(major)) }
}

extension DevelopParams {
    /** The colour noise's own value, or the other's while it follows that. */
    var colorNoise: Float {
        get { colorDenoise ?? denoise }
        set { colorDenoise = newValue }
    }
}
