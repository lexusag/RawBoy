import Foundation

/** Why a recording may not start, or has to end. */
enum RecordingLimit: Equatable, Sendable {
    case storage
    case battery
}

/** What the guard says after one reading during a recording. */
enum RecordingGuardEvent: Equatable, Sendable {
    case none
    /** Tell the user once: the recording will have to stop soon. */
    case warn(RecordingLimit)
    /** Finish and save the recording now; sent once per recording. */
    case stop(RecordingLimit)
}

/**
 * Free space and battery rules for a video recording, pure: the model feeds it readings every few seconds.
 * The same limits as Android's `ThermalLadder`: no recording below 500 MB free or at 5 % battery or less on battery
 * power; a warning at 1 GB free or 10 % battery; one stop per recording.
 *
 * - [battery] is 0...1, or a negative number when unknown (the Simulator, monitoring off): an unknown level never
 *   limits anything. A charging phone ignores the battery.
 * - A warning is sent once per limit. It is armed again only after the reading has recovered clearly past the warning
 *   level (`recovery` margin), so a reading hovering around the threshold doesn't repeat it.
 */
struct RecordingGuard {
    static let minFreeBytes: Int64 = 500 * 1024 * 1024
    static let warnFreeBytes: Int64 = 1024 * 1024 * 1024
    static let minBattery: Float = 0.05
    static let warnBattery: Float = 0.10
    /** How far past a warning level a reading must come back before the warning can show again. */
    static let freeRecovery: Int64 = 256 * 1024 * 1024
    static let batteryRecovery: Float = 0.03

    private var warned: Set<RecordingLimit> = []
    private var stopSent = false

    /** Why a recording may not start now (nil: it may). */
    static func refusal(freeBytes: Int64, battery: Float, charging: Bool) -> RecordingLimit? {
        if freeBytes < minFreeBytes { return .storage }
        if batteryEmpty(battery, charging: charging) { return .battery }
        return nil
    }

    /** One reading during the recording. */
    mutating func evaluate(freeBytes: Int64, battery: Float, charging: Bool) -> RecordingGuardEvent {
        if stopSent { return .none }
        if let limit = Self.refusal(freeBytes: freeBytes, battery: battery, charging: charging) {
            stopSent = true
            return .stop(limit)
        }
        let batteryKnown = battery >= 0 && !charging
        // Re-arm what has recovered.
        if freeBytes > Self.warnFreeBytes + Self.freeRecovery { warned.remove(.storage) }
        if !batteryKnown || battery > Self.warnBattery + Self.batteryRecovery { warned.remove(.battery) }
        if freeBytes < Self.warnFreeBytes, !warned.contains(.storage) {
            warned.insert(.storage)
            return .warn(.storage)
        }
        if batteryKnown, battery <= Self.warnBattery, !warned.contains(.battery) {
            warned.insert(.battery)
            return .warn(.battery)
        }
        return .none
    }

    private static func batteryEmpty(_ battery: Float, charging: Bool) -> Bool {
        battery >= 0 && !charging && battery <= minBattery
    }
}
