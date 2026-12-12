import Foundation
import RawBoyEngine

/**
 * White balance set by hand on the WB scale: a colour temperature in RawBoy's own kelvin (`WhiteBalance`, the same as
 * the readout and Pro's slider), with the tint the automatic white balance had when the hand took over. The camera locks
 * the gains for it (CameraController), so the viewfinder frames and the DNG carry them and the develop stays at the
 * as-shot white.
 */
struct ManualWhite: Equatable {
    /** The WB scale's range and step (K). */
    static let minKelvin = 2000.0
    static let maxKelvin = 10_000.0
    static let step = 100.0

    let kelvin: Double
    let tint: Double

    init(kelvin: Double, tint: Double) {
        self.kelvin = Self.snap(kelvin)
        self.tint = tint
    }

    /** `kelvin` on the scale's steps within its range. */
    static func snap(_ kelvin: Double) -> Double {
        (kelvin.clampedToScale / step).rounded() * step
    }

    /** The white the gains are asked for (CIE xy). */
    var xy: [Double] { WhiteBalance.xyFromTempTint(kelvin, tint) }

    /**
     * `white` (CIE xy) as AVFoundation takes it: each within 0...1, or it raises and the app dies. Nil for a white that
     * isn't two finite numbers.
     */
    static func chromaticity(_ white: [Double]) -> (x: Float, y: Float)? {
        guard white.count >= 2, white[0].isFinite, white[1].isFinite else { return nil }
        return (Float(min(max(white[0], 0), 1)), Float(min(max(white[1], 0), 1)))
    }

    /** A white whose gains exceed the camera's largest: `lockable` can only give the nearest it has. */
    static func isOutOfRange(red: Float, green: Float, blue: Float, maxGain: Float) -> Bool {
        let low = min(red, green, blue)
        guard low > 0, low.isFinite, maxGain >= 1 else { return false }
        return max(red, green, blue) / low > maxGain * 1.001
    }

    /**
     * The device's gains for a white, made safe to lock: the smallest at 1 and none above `maxGain`
     * (AVFoundation raises, and the app dies, on gains outside 1...maxWhiteBalanceGain).
     */
    static func lockable(red: Float, green: Float, blue: Float, maxGain: Float) -> (red: Float, green: Float, blue: Float) {
        let low = min(red, green, blue)
        let scale: Float = low > 0 && low.isFinite ? 1 / low : 1
        func safe(_ gain: Float) -> Float {
            let g = gain * scale
            return g.isFinite ? min(max(g, 1), max(maxGain, 1)) : 1
        }
        return (safe(red), safe(green), safe(blue))
    }
}

private extension Double {
    var clampedToScale: Double {
        isFinite ? min(max(self, ManualWhite.minKelvin), ManualWhite.maxKelvin) : 5000
    }
}
