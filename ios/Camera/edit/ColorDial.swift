import Foundation
import RawBoyEngine

/** A value of one colour of the Color Editor on the editor's ruler. Pure, as EditDial. */
enum ColorDial: String, CaseIterable, RulerScale {
    case hue, saturation, lightness, range, feather

    var title: String {
        switch self {
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .lightness: "Lightness"
        case .range: "Range"
        case .feather: "Feather"
        }
    }

    /** What changes the colour; Range and Feather say how far it reaches. */
    var isChange: Bool { self != .range && self != .feather }

    var limits: ClosedRange<Float> {
        switch self {
        case .hue: ColorEdit.hueShiftLimits
        case .saturation, .lightness: ColorEdit.amountLimits
        case .range, .feather: ColorEdit.spreadLimits
        }
    }

    var home: Float {
        switch self {
        case .hue, .saturation, .lightness: 0
        case .range: ColorEdit.defaultRange
        case .feather: ColorEdit.defaultFeather
        }
    }

    private var path: WritableKeyPath<ColorEdit, Float> {
        switch self {
        case .hue: \.hueShift
        case .saturation: \.saturation
        case .lightness: \.lightness
        case .range: \.range
        case .feather: \.feather
        }
    }

    func value(_ c: ColorEdit) -> Float { c[keyPath: path] }

    /** [stepped] false keeps what lies between two steps, for the picture under a finger (EditDial.set). */
    func set(_ v: Float, on c: inout ColorEdit, stepped: Bool = true) {
        let within = min(max(v, limits.lowerBound), limits.upperBound)
        c[keyPath: path] = stepped ? within.rounded() : within
    }

    // MARK: - The ruler

    var nudge: Float { 5 }

    /** How much the value changes from one number of the ruler to the next. */
    private var major: Float { self == .saturation || self == .lightness ? 20 : 10 }

    func text(_ v: Float, turning: Bool) -> String {
        let n = Int(v.rounded()), unit = self == .hue && n != 0 ? "\u{00B0}" : ""
        guard isChange, n != 0 else { return "\(n)" }
        return (n < 0 ? "\u{2212}" : "+") + "\(abs(n))" + unit
    }

    /** The number under a major tick: without the degree sign. */
    private func label(_ n: Int) -> String {
        guard isChange, n != 0 else { return "\(n)" }
        return (n < 0 ? "\u{2212}" : "+") + "\(abs(n))"
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let per = major / Float(EditDial.ticksPerMajor)
        let spacing = Double(EditDial.majorSpacing) / Double(EditDial.ticksPerMajor)
        let ends = Int((range.lowerBound / per).rounded(.up))...Int((range.upperBound / per).rounded(.down))
        guard let seen = DialMath.visible(position: Double(v / per), spacing: spacing, reach: Double(reach), range: ends) else { return [] }
        return seen.map { i in
            EditDial.Tick(x: Float(DialMath.offset(of: i, position: Double(v / per), spacing: spacing)),
                          label: i % EditDial.ticksPerMajor == 0 ? label(i / EditDial.ticksPerMajor * Int(major)) : nil)
        }
    }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * major, range.lowerBound), range.upperBound)
    }
}

/** The rules of the Color Editor (design page 47) that need no screen: what a finger takes, the lists, the names. */
enum ColorPick {
    /** Half the side of the square that is averaged, as a part of the photo's short side: the loupe's (LoupeSpot.half). */
    static let share: Float = 0.006

    /** The same square in a picture [width] x [height] of the whole cut photo. */
    static func radius(_ width: Int, _ height: Int) -> Int { max(Int((share * Float(min(width, height))).rounded()), 1) }

    /** The colour under a place of the picture (fractions). */
    static func sample(_ picture: TonePicture, at: SIMD2<Float>) -> SIMD3<Float> {
        picture.color(x: at.x, y: at.y, radius: radius(picture.width, picture.height))
    }

    /** The colour picked at a place of the picture, to be kept at [place] of the decoded image; nil on white, grey and black. */
    static func take(_ picture: TonePicture, at: SIMD2<Float>, place: SIMD2<Float>) -> ColorEdit? {
        ColorEdit(picked: sample(picture, at: at), p3: picture.isP3, x: place.x, y: place.y)
    }

    /** [old] taken again elsewhere: its values stay. */
    static func again(_ old: ColorEdit, as new: ColorEdit) -> ColorEdit {
        var out = old
        out.hue = new.hue
        out.chroma = new.chroma
        out.light = new.light
        out.x = new.x
        out.y = new.y
        return out
    }

    /** The values as after the pick; a colour that is off stays off. */
    static func reset(_ c: ColorEdit) -> ColorEdit {
        var out = c
        for d in ColorDial.allCases { d.set(d.home, on: &out) }
        return out
    }

    /** The colour in hand of [count]: undo may have taken the chosen one away. */
    static func selection(_ chosen: Int, count: Int) -> Int? { count > 0 ? min(max(chosen, 0), count - 1) : nil }

    /** The colours of the photo, or of the mask layer [layer]. */
    static func list(_ p: DevelopParams, layer: String?) -> [ColorEdit] {
        guard let layer else { return p.colorEdits }
        return p.masks.first { $0.id == layer }?.adjust.colorEdits ?? []
    }

    static func changing(_ p: DevelopParams, layer: String?, _ change: (inout [ColorEdit]) -> Void) -> DevelopParams {
        var out = p
        guard let layer else {
            change(&out.colorEdits)
            return out
        }
        if let i = out.masks.firstIndex(where: { $0.id == layer }) { change(&out.masks[i].adjust.colorEdits) }
        return out
    }

    /**
     * Whether all that the colour doesn't reach is grey: never while Hue, Saturation or Lightness is under a finger ([turning]),
     * while the photo is compared or a colour is being picked.
     */
    static func showsRange(comparing: Bool, picking: Bool, turning: ColorDial?, eye: Bool, flashing: Bool) -> Bool {
        if comparing || picking || turning?.isChange == true { return false }
        return eye || turning != nil || flashing
    }

    /** A black and white picture has no colours to pick. */
    static func isColorless(_ p: DevelopParams) -> Bool { p.saturation <= -100 || ShaderParams.isMono(p) }

    /** A place of the cut picture (fractions) as fractions of the decoded image, as edits keep places. */
    static func place(of cut: SIMD2<Float>, _ lens: LensTransform) -> SIMD2<Float> {
        let s = lens.source(Double(cut.x) * Double(lens.outputWidth), Double(cut.y) * Double(lens.outputHeight))
        return SIMD2(min(max(Float(s[0] / Double(lens.width)), 0), 1), min(max(Float(s[1] / Double(lens.height)), 0), 1))
    }

    /** The other way round; nil where the frame has cut the place off. */
    static func onPicture(of place: SIMD2<Float>, _ lens: LensTransform) -> SIMD2<Float>? {
        let o = lens.output(Double(place.x) * Double(lens.width), Double(place.y) * Double(lens.height))
        let at = SIMD2(Float(o[0] / Double(lens.outputWidth)), Float(o[1] / Double(lens.outputHeight)))
        return (0...1).contains(at.x) && (0...1).contains(at.y) ? at : nil
    }

    /** The name of a colour in words (an English key). */
    static func name(_ c: ColorEdit) -> String {
        switch c.hue {
        case ..<15: c.light > 0.6 ? "Pink" : "Red"
        case ..<38: c.light > 0.75 ? "Pink" : "Red"
        case ..<85: c.light < 0.58 ? "Brown" : "Orange"
        case ..<115: c.light < 0.55 ? "Brown" : "Yellow"
        case ..<170: "Green"
        case ..<220: "Teal"
        case ..<285: "Blue"
        case ..<320: c.light > 0.68 ? "Lilac" : "Violet"
        case ..<345: c.light > 0.6 ? "Pink" : "Violet"
        default: c.light > 0.6 ? "Pink" : "Red"
        }
    }

    /** A colour of the picture offered to VoiceOver, and where it is (fractions of the picture). */
    struct Offer: Equatable, Sendable {
        let at: SIMD2<Float>
        let color: ColorEdit
    }

    /** The picture's main colours, one of each name, the most colour first: the dropper for those who can't point. */
    static func offers(_ picture: TonePicture, most: Int = 4) -> [Offer] {
        let cells = 12
        var found: [String: (weight: Float, best: Offer)] = [:]
        for j in 0..<cells {
            for i in 0..<cells {
                let at = SIMD2((Float(i) + 0.5) / Float(cells), (Float(j) + 0.5) / Float(cells))
                guard let c = ColorEdit(picked: sample(picture, at: at), p3: picture.isP3) else { continue }
                let name = name(c)
                var entry: (weight: Float, best: Offer) = found[name] ?? (0, Offer(at: at, color: c))
                entry.weight += c.chroma
                if c.chroma > entry.best.color.chroma { entry.best = Offer(at: at, color: c) }
                found[name] = entry
            }
        }
        let sorted = found.sorted { (a, b) -> Bool in
            if a.value.weight == b.value.weight { return a.key < b.key }
            return a.value.weight > b.value.weight
        }
        return sorted.prefix(most).map { $0.value.best }
    }
}
