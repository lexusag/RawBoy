import Foundation

/**
 * Linear-light blend modes for DOUBLE exposure, shared between the final raw merge (`DoubleExposure.merge`) and the
 * live viewfinder preview (`ViewfinderRenderer.HeldFrame` / `heldBlendFragment`), so the preview matches the saved
 * result. Compiled into both `RawBoyEngine` (iOS) and `RawBoyEngineMac` (macOS tests).
 */
public enum HeldBlend: Int, CaseIterable, Equatable, Sendable {
    /** Mean of the two frames: `(a + b) / 2`. */
    case mix = 0
    /** Per-pixel maximum: `max(a, b)`. */
    case lighten = 1
    /** Soft linear-light brightening without clipping: `1 - (1 - a)(1 - b)`, i.e. `a + b - ab`, white at 1. */
    case screen = 2
    /** Per-pixel minimum: `min(a, b)`. */
    case darken = 3

    /**
     * Combines two linear-light samples `a` and `b` (normalized: 0 = sensor black, 1 = white).
     * `screen` caps both inputs at 1 (past white `1 - a` would turn negative and invert the other shot), but keeps
     * samples below black: `a + b - ab` is linear in each, so the noise around black still averages out. Clipping it
     * at 0 would lift and tint the deepest shadows, as clipped noise does elsewhere.
     */
    @inline(__always)
    public func apply(_ a: Float, _ b: Float) -> Float {
        switch self {
        case .mix:
            return (a + b) * 0.5
        case .lighten:
            return max(a, b)
        case .screen:
            let ca = min(a, 1)
            let cb = min(b, 1)
            return 1 - (1 - ca) * (1 - cb)
        case .darken:
            return min(a, b)
        }
    }

    /**
     * Blends two 16-bit single-plane CFA raw images `a` and `b` (`width * height` samples, already on the same grid
     * and black/white levels) in linear light using `apply(_:_:)`.
     */
    public func blendRaw(
        _ a: [UInt16],
        _ b: [UInt16],
        width: Int,
        height: Int,
        black: [Float],
        white: Float
    ) -> [UInt16] {
        let count = width * height
        guard width > 0, height > 0, a.count >= count, b.count >= count else { return [] }
        let b0 = black.count == 4 ? black[0] : (black.first ?? 0)
        let b1 = black.count == 4 ? black[1] : b0
        let b2 = black.count == 4 ? black[2] : b0
        let b3 = black.count == 4 ? black[3] : b0
        let blacks = (b0, b1, b2, b3)
        var out = [UInt16](repeating: 0, count: count)
        let bands = max(1, min(64, height / 16))
        a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    let ap = aBuf.baseAddress!
                    let bp = bBuf.baseAddress!
                    let op = outBuf.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        let y0 = band * height / bands
                        let y1 = (band + 1) * height / bands
                        for y in y0..<y1 {
                            let row = y * width
                            let rowBlackEven = (y & 1) == 0 ? blacks.0 : blacks.2
                            let rowBlackOdd = (y & 1) == 0 ? blacks.1 : blacks.3
                            for x in 0..<width {
                                let idx = row + x
                                let siteBlack = (x & 1) == 0 ? rowBlackEven : rowBlackOdd
                                let range = white - siteBlack
                                guard siteBlack.isFinite, range.isFinite, range > 0 else {
                                    op[idx] = ap[idx]
                                    continue
                                }
                                let na = (Float(ap[idx]) - siteBlack) / range
                                let nb = (Float(bp[idx]) - siteBlack) / range
                                let blended = siteBlack + apply(na, nb) * range
                                op[idx] = UInt16(min(65535, max(0, blended + 0.5)))
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}
