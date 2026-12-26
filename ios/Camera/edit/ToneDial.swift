import Foundation
import RawBoyEngine

/** What is open of Levels and Curve; basic: neither. */
enum LightSection: String, CaseIterable {
    case basic, levels, curve

    var title: String {
        switch self {
        case .basic: "Basic"
        case .levels: "Levels"
        case .curve: "Curve"
        }
    }
}

/** What the editor's ruler needs to know of the value it turns. */
protocol RulerScale {
    func text(_ v: Float, turning: Bool) -> String
    /** The ticks within [reach] points of the pointer standing at [v]. */
    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick]
    /** The value after the finger moved the ticks [travel] points to the left from [start]. */
    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float
}

extension EditDial: RulerScale {}

/** A value of Levels or of a curve's point: 0..255 as in other editors, the middle of the levels as a gamma. Pure, as EditDial. */
enum ToneDial: String, CaseIterable, RulerScale {
    case black, mid, white, outBlack, outWhite
    case input, output

    static let levels: [ToneDial] = [.black, .mid, .white, .outBlack, .outWhite]
    static let curve: [ToneDial] = [.input, .output]

    var title: String {
        switch self {
        case .black: "Black"
        case .mid: "Mid"
        case .white: "White"
        case .outBlack: "Out black"
        case .outWhite: "Out white"
        case .input: "Input"
        case .output: "Output"
        }
    }

    /** The title in the language in force. */
    var label: String { self == .mid ? trMidLevel() : tr(title) }

    // MARK: - Levels

    private var path: WritableKeyPath<LevelsSetting, Float>? {
        switch self {
        case .black: \.black
        case .mid: \.mid
        case .white: \.white
        case .outBlack: \.outBlack
        case .outWhite: \.outWhite
        case .input, .output: nil
        }
    }

    func value(_ l: LevelsSetting) -> Float { path.map { l[keyPath: $0] } ?? 0 }
    var home: Float { value(.none) }

    func range(_ l: LevelsSetting) -> ClosedRange<Float> {
        switch self {
        case .black: 0...(l.white - LevelsSetting.minGap)
        case .white: (l.black + LevelsSetting.minGap)...255
        case .mid: LevelsSetting.midRange
        case .outBlack: 0...l.outWhite
        case .outWhite: l.outBlack...255
        case .input, .output: 0...255
        }
    }

    /** [stepped] false keeps what lies between two steps, for the picture under a finger (EditDial.set). */
    func set(_ v: Float, on l: inout LevelsSetting, stepped: Bool = true) {
        guard let path else { return }
        let r = range(l)
        l[keyPath: path] = min(max(stepped ? snapped(v) : v, r.lowerBound), r.upperBound)
    }

    // MARK: - A curve's point

    func value(_ p: CurvePoint, _ unit: CurveUnit = .byte) -> Float { unit.shown(self == .input ? p.x : p.y).rounded() }

    func range(_ points: [CurvePoint], _ i: Int, _ unit: CurveUnit = .byte) -> ClosedRange<Float> {
        guard self == .input else { return unit.shown(0)...unit.shown(1) }
        // Grey stays grey's: only what comes out for it can move.
        if unit == .signed, points[i].x == Tone.grey { return 0...0 }
        let lo = i > 0 ? points[i - 1].x + ToneCurves.minGap : 0
        let hi = i < points.count - 1 ? points[i + 1].x - ToneCurves.minGap : 1
        let low = unit.shown(lo).rounded(.up)
        return low...max(unit.shown(hi).rounded(.down), low)
    }

    func set(_ v: Float, on points: [CurvePoint], _ i: Int, stepped: Bool = true, _ unit: CurveUnit = .byte) -> [CurvePoint] {
        let to = unit.place(stepped ? snapped(v) : v)
        if self == .output { return ToneCurves.move(points, i, points[i].x, to) }
        return unit == .signed && points[i].x == Tone.grey ? points : ToneCurves.move(points, i, to, points[i].y)
    }

    // MARK: - The ruler

    func snapped(_ v: Float) -> Float { self == .mid ? (v * 100).rounded() / 100 : v.rounded() }
    var nudge: Float { self == .mid ? 0.05 : 5 }

    /** Points the middle's gamma takes to double: equal steps look about equal that way. */
    private static let octave: Float = 120
    private static let gammas: [Float] = [0.1, 0.15, 0.2, 0.3, 0.4, 0.5, 0.7, 1, 1.4, 2, 3, 4, 6, 9]

    func text(_ v: Float, turning: Bool) -> String { text(v, turning: turning, .byte) }
    func text(_ v: Float) -> String { text(v, turning: false) }

    func text(_ v: Float, turning: Bool, _ unit: CurveUnit) -> String {
        if self == .mid { return String(format: "%.2f", v) }
        let t = unit.text(Int(v.rounded()))
        // As wide with one digit as with three: see EditDial.text.
        return turning ? String(repeating: "\u{2007}", count: max(3 - t.count, 0)) + t : t
    }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float { dragged(from: start, travel: travel, in: range, .byte) }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>, _ unit: CurveUnit) -> Float {
        let to = self == .mid ? start * exp2f(travel / Self.octave) : start + travel / EditDial.majorSpacing * unit.major
        return min(max(to, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] { ticks(at: v, reach: reach, in: range, .byte) }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>, _ unit: CurveUnit) -> [EditDial.Tick] {
        let small = Float(EditDial.ticksPerMajor)
        var out: [EditDial.Tick] = []
        func add(_ x: Float, _ label: String?) { if abs(x) <= reach { out.append(.init(x: x, label: label)) } }
        if self == .mid {
            func place(_ g: Float) -> Float { log2f(g / v) * Self.octave }
            for (i, g) in Self.gammas.enumerated() {
                add(place(g), g < 1 || g != g.rounded() ? String(format: "%g", g) : String(Int(g)))
                guard i + 1 < Self.gammas.count else { break }
                let gap = (place(Self.gammas[i + 1]) - place(g)) / small
                for n in 1..<EditDial.ticksPerMajor { add(place(g) + gap * Float(n), nil) }
            }
            return out
        }
        let per = unit.major / small, spacing = EditDial.majorSpacing / small
        let first = Int((range.lowerBound / per).rounded(.up)), last = Int((range.upperBound / per).rounded(.down))
        let ends = first...max(first, last)
        for i in ends {
            add((Float(i) - v / per) * spacing, i % EditDial.ticksPerMajor == 0 ? unit.text(i / EditDial.ticksPerMajor * Int(unit.major)) : nil)
        }
        return out
    }
}

/** The numbers a curve's 0..1 is shown as: 0..255, OKLab's lightness as 0..100, its a and b as -100..100 with grey at 0. */
enum CurveUnit {
    case byte, percent, signed

    init(_ c: ToneChannel, lab: Bool) { self = !lab ? .byte : c.isColor ? .signed : .percent }

    func shown(_ x: Float) -> Float {
        switch self {
        case .byte: x * 255
        case .percent: x * 100
        case .signed: (x - Tone.grey) * 200
        }
    }

    func place(_ v: Float) -> Float {
        switch self {
        case .byte: v / 255
        case .percent: v / 100
        case .signed: v / 200 + Tone.grey
        }
    }

    /** Between two numbers of the ruler. */
    var major: Float { self == .byte ? 10 : 5 }

    func text(_ v: Int) -> String { self == .signed && v != 0 ? (v < 0 ? "\u{2212}" : "+") + String(abs(v)) : String(v) }
}

/** The ruler of a value of the curve in its numbers. */
struct CurveScale: RulerScale {
    let dial: ToneDial
    let unit: CurveUnit

    func text(_ v: Float, turning: Bool) -> String { dial.text(v, turning: turning, unit) }
    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] { dial.ticks(at: v, reach: reach, in: range, unit) }
    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float { dial.dragged(from: start, travel: travel, in: range, unit) }
}

/**
 * What the graph shows of a curve. Everyday colours crowd around grey, so that of a and b starts out enlarged around it. Fractions of
 * the graph on one side, of the curve on the other.
 */
struct CurveWindow: Equatable {
    static let whole = CurveWindow(zoom: 1), near = CurveWindow(zoom: 2.5)
    let zoom: Float

    func seen(_ v: Float) -> Float { zoom == 1 ? v : (v - Tone.grey) * zoom + Tone.grey }
    func at(_ s: Float) -> Float { zoom == 1 ? s : (s - Tone.grey) / zoom + Tone.grey }
    func shows(_ v: Float) -> Bool { (-0.001...1.001).contains(seen(v)) }
    /** The nearest value in sight. */
    func kept(_ v: Float) -> Float { min(max(v, at(0)), at(1)) }

    /** The bins of a histogram in sight, whose middle one is grey's. */
    func bins(_ all: [Int]) -> [Int] {
        guard zoom != 1 else { return all }
        let middle = all.count / 2, reach = Int(Float(middle) / zoom)
        return Array(all[middle - reach...middle + reach])
    }
}

/** Where things stand on the graph over the photo, and what a finger there means. Fractions of the graph, y upwards. Pure. */
enum ToneTouch {
    /** How near a finger has to come, in points. */
    static let reach: Float = 28

    enum Grab: Equatable {
        case point(Int)
        /** On the curve between points: a new one belongs there. */
        case line
    }

    static func curve(_ points: [CurvePoint], x: Float, y: Float, width: Float, height: Float) -> Grab? {
        if let i = ToneCurves.nearest(points, x, y, radius: reach / width, aspect: height / width) { return .point(i) }
        guard x > points[0].x, x < points[points.count - 1].x else { return nil }
        // Near the line, not only straight above or below it: a steep curve passes close by at the side.
        let near = stride(from: -reach, through: reach, by: 4).contains { d in
            let at = x + d / width
            guard at >= 0, at <= 1 else { return false }
            return hypot(d, (ToneCurves.evaluate(points, at) - y) * height) <= reach
        }
        return near ? .line : nil
    }

    /** The handle of Levels at a touch: the outputs stand above the histogram, the inputs under it, and between them is the photo's. */
    static func levels(_ l: LevelsSetting, x: Float, y: Float, width: Float) -> ToneDial? {
        guard y > 0.7 || y < 0.36 else { return nil }
        let all: [(ToneDial, Float)] = y > 0.7 ? [(.outBlack, l.outBlack), (.outWhite, l.outWhite)]
            : [(.black, l.black), (.mid, l.middle), (.white, l.white)]
        let near = all.map { ($0.0, abs($0.1 / 255 - x) * width) }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 <= reach * 1.4 ? $0.0 : nil }
    }
}
