import Foundation

/** Video's shutter as an angle: 360° is one frame, 180° half of it, whatever the frame rate. */
enum ShutterAngle {
    private static let common: [Double] = [11.25, 22.5, 45, 90, 144, 180, 270, 360]

    static func ns(_ angle: Double, fps: Int) -> Int64 { Int64(angle / 360 / Double(max(fps, 1)) * 1e9) }

    static func angle(ns: Int64, fps: Int) -> Double { Double(ns) * 1e-9 * Double(max(fps, 1)) * 360 }

    /**
     * The dial's angles, ascending: the common ones and every one that doesn't flicker under `mainsHz` lamps (a whole
     * number of half periods, as 172.8° at 24 fps under 50 Hz).
     */
    static func stops(fps: Int, mainsHz: Int) -> [Double] {
        let safe = (1...8).map { 360 * Double(fps) * Double($0) / Double(2 * mainsHz) }.filter { $0 <= 360.01 }
        var out: [Double] = []
        // The flicker-free one stands in for a common angle next to it.
        for a in safe + common where !out.contains(where: { abs($0 - a) < 1 }) { out.append(min(a, 360)) }
        return out.sorted()
    }

    static func label(_ angle: Double) -> String {
        let tenths = (angle * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))°" : "\(tenths)°"
    }

    /** The mains frequency where the phone is set to be: 60 Hz in the Americas and a few Asian regions, else 50. */
    static func mainsHz(region: String?) -> Int {
        let sixty: Set<String> = ["US", "CA", "MX", "BR", "CO", "PE", "VE", "EC", "GT", "CR", "PA", "DO", "CU", "PR",
                                  "HN", "NI", "SV", "KR", "TW", "PH", "SA"]
        return sixty.contains(region ?? "") ? 60 : 50
    }
}

/** Video's auto ISO with the shutter held: iOS has no such mode, so the ISO follows the metering offset. */
enum AutoIso {
    /** The ISO to set for `offset` EV (the frame over the metered target), or nil to leave it. */
    static func next(iso: Float, offset: Float, range: ClosedRange<Float>) -> Float? {
        guard iso > 0, offset.isFinite, abs(offset) > 0.2 else { return nil }
        // Part of the way each step, so it doesn't overshoot while the camera catches up.
        let wanted = min(max(iso * pow(2, -offset * 0.6), range.lowerBound), range.upperBound)
        return abs(wanted - iso) < 0.5 ? nil : wanted
    }
}
