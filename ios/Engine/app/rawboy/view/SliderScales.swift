import Foundation

// What sliders of several panels share: Pro's and Video mode's.

/** A 0..100 slider over a logarithmic range, so small sizes are easy to set. */
public struct LogSlider {
    let lo: Float
    let hi: Float

    public init(lo: Float, hi: Float) {
        self.lo = lo
        self.hi = hi
    }

    public func to(_ v: Float) -> Float { 100 * logf(v.clamped(lo, hi) / lo) / logf(hi / lo) }
    public func from(_ s: Float) -> Float { lo * powf(hi / lo, s / 100) }
}

/** The name of a hue in degrees, for the Colour sliders. */
public func hueWheelName(_ h: Float) -> String {
    let d = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    switch d {
    case ..<15: return "Red"
    case ..<45: return "Orange"
    case ..<70: return "Yellow"
    case ..<160: return "Green"
    case ..<200: return "Cyan"
    case ..<250: return "Blue"
    case ..<290: return "Violet"
    case ..<335: return "Magenta"
    default: return "Red"
    }
}
