import Foundation
import RawBoyEngine

/** The values of the Crop tab: the angle in degrees, and two tilts of the camera (DevelopParams.perspective…). Pure, as EditDial. */
enum CropDial: String, CaseIterable, RulerScale {
    case straighten, vertical, horizontal

    var title: String {
        switch self {
        case .straighten: "Straighten"
        case .vertical: "Vertical"
        case .horizontal: "Horizontal"
        }
    }

    var path: WritableKeyPath<DevelopParams, Float> {
        switch self {
        case .straighten: \.straighten
        case .vertical: \.perspectiveVertical
        case .horizontal: \.perspectiveHorizontal
        }
    }

    var range: ClosedRange<Float> { self == .straighten ? -45...45 : -100...100 }
    private var step: Float { self == .straighten ? 0.1 : 1 }
    var nudge: Float { self == .straighten ? 0.5 : 5 }
    private var major: Float { self == .straighten ? 5 : 20 }

    func snapped(_ v: Float) -> Float {
        let s = (v / step).rounded() * step
        return abs(s) < step / 2 ? 0 : (s * 10).rounded() / 10
    }

    func set(_ v: Float, on p: inout DevelopParams, stepped: Bool = true) {
        p[keyPath: path] = min(max(stepped ? snapped(v) : v, range.lowerBound), range.upperBound)
    }

    func text(_ v: Float, turning: Bool) -> String {
        guard self == .straighten else { return EditDial.contrast.text(v, turning: turning) }
        let v = snapped(v)
        return (v < 0 ? "\u{2212}" : v > 0 ? "+" : "") + String(format: "%.1f°", abs(v))
    }

    func dragged(from start: Float, travel: Float, in range: ClosedRange<Float>) -> Float {
        min(max(start + travel / EditDial.majorSpacing * major, range.lowerBound), range.upperBound)
    }

    func ticks(at v: Float, reach: Float, in range: ClosedRange<Float>) -> [EditDial.Tick] {
        let small = EditDial.ticksPerMajor, per = major / Float(small), spacing = EditDial.majorSpacing / Float(small)
        let most = Int((range.upperBound / per + 0.01).rounded(.down))
        return (-most...most).compactMap { i in
            let x = (Float(i) - v / per) * spacing
            guard abs(x) <= reach else { return nil }
            let n = i / small * Int(major)
            return .init(x: x, label: i % small == 0 ? (n < 0 ? "\u{2212}" : n > 0 ? "+" : "") + String(abs(n)) : nil)
        }
    }

    /** The size of a [width] x [height] photo turned and cut as [p] says; nil: as it is. */
    static func size(_ width: Int, _ height: Int, _ p: DevelopParams?) -> (width: Int, height: Int) {
        guard let p, width > 0, height > 0 else { return (width, height) }
        let lens = LensTransform(info: .none(width: width, height: height), params: DevelopParams().withGeometry(of: p))
        return (lens.outputWidth, lens.outputHeight)
    }

    /**
     * Whether a frame still has the shape it was held to, standing or lying, after the photo was changed by other means than the
     * frame itself (undo, paste, revert); nil: it has another one, and nothing holds it.
     */
    static func standing(_ crop: CropRect, _ aspect: CropAspect, frameWidth: Int, frameHeight: Int) -> Bool? {
        guard crop.height > 0, frameHeight > 0 else { return nil }
        let now = Double(crop.width) * Double(frameWidth) / (Double(crop.height) * Double(frameHeight))
        return [now < 1, now >= 1].first { portrait in
            guard let want = aspect.ratio(frameWidth: frameWidth, frameHeight: frameHeight, portrait: portrait) else { return false }
            return abs(now / want - 1) < 0.01
        }
    }
}
