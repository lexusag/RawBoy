import Foundation
import RawBoyEngine

/**
 * The tone curve that goes with DR. Lifting a raw that was underexposed by `drEv` back to normal brightness would
 * give flat, noisy shadows and highlights that sit right at the top of the display range. The curve gives a part of
 * that headroom back as a softer top and keeps the deep shadows from being lifted with the rest, so the extra range
 * reads as range, not as a grey haze. It grows with the applied level: DR +2 gets twice what +1 gets.
 *
 * RawBoy's own numbers (no other camera's curve was fitted); tuned by eye on the Shadows/Highlights sliders'
 * scale (user units, -100...100). Pure: the same params and level always give the same result.
 */
enum DrCurve {
    /** Highlights pulled down per EV of DR applied. */
    static let highlightsPerEv: Float = 10
    /** Shadows kept down per EV of DR applied (a negative Shadows value darkens them). */
    static let shadowsPerEv: Float = 5
    /** Contrast added per EV of DR applied, against the flat look of a lifted raw. */
    static let contrastPerEv: Float = 2

    /** `params` with the DR curve for `drEv` (0 = unchanged; only the applied level counts, never the requested one). */
    static func apply(_ params: DevelopParams, drEv: Float) -> DevelopParams {
        guard drEv.isFinite, drEv > 0 else { return params }
        let ev = min(drEv, 2)
        var p = params
        p.highlights = max(p.highlights - highlightsPerEv * ev, -100)
        p.shadows = max(p.shadows - shadowsPerEv * ev, -100)
        p.contrast = min(p.contrast + contrastPerEv * ev, 100)
        return p
    }
}
