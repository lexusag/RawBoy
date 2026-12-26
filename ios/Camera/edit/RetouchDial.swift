import Foundation
import RawBoyEngine

/** The parts of the Retouch tab. */
enum RetouchSection: String, CaseIterable {
    case skin, eyes, heal

    var title: String {
        switch self {
        case .skin: "Skin"
        case .eyes: "Eyes & teeth"
        case .heal: "Heal"
        }
    }

    var dials: [RetouchDial] {
        switch self {
        case .skin: [.amount, .blemishes, .skinEven, .redness, .underEyes, .lines, .shine]
        case .eyes: [.whites, .irisLight, .irisColor, .sharpness, .teeth]
        case .heal: [.size, .feather, .opacity]
        }
    }
}

/** The values of the Retouch tab, all 0...100: a face's, and those of a healed spot. Pure, as EditDial. */
enum RetouchDial: String, CaseIterable, RulerScale {
    case amount, blemishes, skinEven, redness, underEyes, lines, shine
    case whites, irisLight, irisColor, sharpness, teeth
    case size, feather, opacity

    /** nil: a spot's. */
    var face: FaceValue? { FaceValue(rawValue: rawValue) }

    var title: String {
        switch self {
        case .amount: "Amount"
        case .blemishes: "Blemishes"
        case .skinEven: "Skin even"
        case .redness: "Redness"
        case .underEyes: "Under-eyes"
        case .lines: "Lines"
        case .shine: "Shine"
        case .whites: "Eye whites"
        case .irisLight: "Iris light"
        case .irisColor: "Iris color"
        case .sharpness: "Sharpness"
        case .teeth: "Teeth"
        case .size: "Size"
        case .feather: "Feather"
        case .opacity: "Opacity"
        }
    }

    static let range: ClosedRange<Float> = 0...100
    static let nudge: Float = 5
    private static let major: Float = 20

    /** A new spot's, and where a double tap puts it back; a face starts without retouch. */
    var home: Float {
        switch self {
        case .size: 70
        case .feather: 50
        case .opacity: 100
        default: 0
        }
    }

    func snapped(_ v: Float) -> Float { min(max(v.rounded(), 0), 100) }

    /** What becomes lighter or stronger reads as added. */
    private var adds: Bool { [.whites, .irisLight, .irisColor, .teeth].contains(self) }

    func text(_ v: Float, turning: Bool) -> String { (adds && snapped(v) > 0 ? "+" : "") + String(Int(snapped(v))) }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * Self.major, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let small = EditDial.ticksPerMajor, per = Self.major / Float(small), spacing = EditDial.majorSpacing / Float(small)
        return (0...Int((range.upperBound / per + 0.01).rounded(.down))).compactMap { i in
            let x = (Float(i) - v / per) * spacing
            guard abs(x) <= reach else { return nil }
            return .init(x: x, label: i % small == 0 ? String(i / small * Int(Self.major)) : nil)
        }
    }

    // MARK: - A spot's

    func value(_ s: HealSpot) -> Float {
        switch self {
        case .size: snapped(HealSpots.sizeValue(s.radius))
        case .feather: s.feather
        default: s.opacity
        }
    }

    /** [sides]: the photo's width and height as fractions of its long side. */
    func set(_ v: Float, on s: inout HealSpot, sides: SIMD2<Float> = .one) {
        switch self {
        case .size:
            s.radius = HealSpots.sizeRadius(v)
            guard let from = s.source, from.count == 2 else { return }
            let away = hypot((from[0] - s.x) * sides.x, (from[1] - s.y) * sides.y), clear = 2.2 * s.radius
            // A source the growing spot would reach steps back, or the spot would be filled with itself.
            if away > 0, away < clear {
                let k = clear / away
                s.source = zip(from, [s.x, s.y]).map { f, c in
                    let far = c + (f - c) * k
                    // Out of the photo: the other side of the spot.
                    return min(max((0...1).contains(far) ? far : c - (f - c) * k, 0), 1)
                }
            }
        case .feather: s.feather = v
        case .opacity: s.opacity = v
        default: break
        }
    }
}

extension FaceRetouch {
    /** What AUTO gives: enough to see, not enough to notice. */
    static func natural(_ s: RetouchSection) -> [FaceValue: Float] {
        switch s {
        case .skin: [.amount: 50]
        case .eyes: [.whites: 30, .irisLight: 25, .irisColor: 15, .sharpness: 40, .teeth: 30]
        case .heal: [:]
        }
    }

    /** The number under a value's name: of [face], or of all [faces]; nil when they differ. */
    func shown(_ v: FaceValue, face: Int?, of faces: [Int]) -> Float? {
        if let face { return self[face][v] }
        let values = Set(faces.map { self[$0][v] })
        return values.count > 1 ? nil : values.first ?? all[v]
    }

    /**
     * The values Copy takes: the selected face's; without one those of all, and when faces differ, of the largest.
     * Nobody is recognised in another photo, so there is one set for whoever is in it.
     */
    func copied(from face: Int?) -> FaceValues {
        if let face { return self[face] }
        guard !own.isEmpty, let largest = roster.faces.max(by: { $0.place.box.width * $0.place.box.height < $1.place.box.width * $1.place.box.height })
        else { return all }
        return self[largest.id]
    }
}
