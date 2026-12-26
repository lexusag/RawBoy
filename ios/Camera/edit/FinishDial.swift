import Foundation
import RawBoyEngine

/** The values of Tone, the last of the effects (Finish), and how the ruler turns them. All start at 0. Pure, as EditDial. */
enum FinishDial: String, CaseIterable, RulerScale {
    case exposure, contrast, warmth, saturation

    var title: String {
        switch self {
        case .exposure: "Exposure"
        case .contrast: "Contrast"
        case .warmth: "Warmth"
        case .saturation: "Saturation"
        }
    }

    private var path: WritableKeyPath<Finish, Float> {
        switch self {
        case .exposure: \.exposure
        case .contrast: \.contrast
        case .warmth: \.warmth
        case .saturation: \.saturation
        }
    }

    var range: ClosedRange<Float> { self == .exposure ? Finish.exposureRange : -100...100 }
    private var step: Float { self == .exposure ? 0.05 : 1 }
    var nudge: Float { self == .exposure ? 0.1 : 5 }
    /** Half a stop between two numbers: the step is a light one. */
    private var major: Float { self == .exposure ? 0.5 : 20 }

    func value(_ f: Finish) -> Float { f[keyPath: path] }

    /** [stepped] false keeps what lies between two steps, for the picture under a finger (EditDial.set). Turning a value switches the step on. */
    func set(_ v: Float, on f: inout Finish, stepped: Bool = true) {
        f[keyPath: path] = min(max(stepped ? snapped(v) : v, range.lowerBound), range.upperBound)
        f.on = true
    }

    func snapped(_ v: Float) -> Float {
        let s = (v / step).rounded() * step
        return abs(s) < step / 2 ? 0 : (s * 100).rounded() / 100
    }

    func text(_ v: Float, turning: Bool) -> String { (self == .exposure ? EditDial.exposure : .contrast).text(v, turning: turning) }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * major, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let small = EditDial.ticksPerMajor, per = major / Float(small), spacing = EditDial.majorSpacing / Float(small)
        let most = Int((range.upperBound / per + 0.01).rounded(.down))
        return (-most...most).compactMap { i in
            let x = (Float(i) - v / per) * spacing
            guard abs(x) <= reach else { return nil }
            return .init(x: x, label: i % small == 0 ? text(Float(i / small) * major, turning: false) : nil)
        }
    }
}
