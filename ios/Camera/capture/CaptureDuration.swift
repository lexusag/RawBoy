import Foundation

/**
 * Capture time of a merged shot for the shutter's badge, in seconds (mirrors Android's `CaptureDuration`; the same
 * numbers are tested on both). Single frames show no badge.
 */
enum CaptureDuration {
    /**
     * Compact number without the unit (callers wrap it with `tr("%ss", …)`): two decimals under 0.095 s ("0.07", at
     * least "0.01"), tenths under 9.95 s ("0.5", "1", "1.3"), whole seconds from there ("12").
     */
    static func formatSeconds(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0.01" }
        if seconds < 0.095 {
            return "0.0\(min(max(Int((seconds * 100).rounded()), 1), 9))"
        }
        if seconds < 9.95 {
            let tenths = Int((seconds * 10).rounded())
            return tenths >= 10 && tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
        }
        return "\(Int(seconds.rounded()))"
    }
}
