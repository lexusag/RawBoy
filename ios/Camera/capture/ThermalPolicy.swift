import Foundation

/**
 * How hot the phone is, from nothing to "the camera is about to be switched off". The levels of
 * `AVCaptureDevice.SystemPressureState` (which also knows `shutdown`) and of `ProcessInfo.thermalState`, on one scale.
 */
enum ThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical, shutdown

    static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }

    /**
     * A camera pressure reading with its `SystemPressureState.Factors` raw bits: system temperature 1, peak power 2,
     * depth module temperature 4, camera temperature 8, battery stress 16 (iOS 27). `serious` without a temperature
     * isn't heat, so `fair`. `critical` is `fair` only from peak power alone: under battery stress iOS says the phone
     * switches off within 30 s unless the load drops, so the full protection stays.
     */
    func asHeat(factors: UInt) -> ThermalLevel {
        switch self {
        case .serious: factors & (1 | 4 | 8) == 0 ? .fair : self
        case .critical: factors == 2 ? .fair : self
        default: self
        }
    }
}

/** What the camera does at the current level. */
struct ThermalActions: Equatable {
    var level = ThermalLevel.nominal
    /** The camera reports serious pressure or more, whatever the cause (it may be peak power, which isn't heat). */
    var cameraStrain = false
    /**
     * Apple's advice for serious and critical: a lower frame rate. The video viewfinder is drawn at 24 fps (the photo
     * viewfinder and camera always are); the recording keeps its chosen rate.
     */
    var throttleFps24: Bool { level >= .serious || cameraStrain }
    /** The photo viewfinder leaves out grain, halation and bloom (the video's develop is what the file records: it stays). */
    var lightPreview: Bool { level >= .critical }
    /** The thermometer next to the shutter. */
    var indicator: Bool { level >= .serious }
    /** Shots wait on disk instead of being developed: the GPU gets to cool. */
    var pauseDevelop: Bool { level >= .critical }
    /** A recording may not start: the camera is about to be switched off. */
    var blocksRecording: Bool { level >= .shutdown }
}

enum ThermalEvent: Equatable {
    /** The level went up to this one. */
    case raised(ThermalLevel)
    /** The level came down to this one (after the cool-down). */
    case cooled(ThermalLevel)
    /** The running recording must be finished and saved now; `shutdown` is true when the camera is going off already. */
    case stopRecording(shutdown: Bool)
}

/**
 * The thermal rules, pure: the monitor feeds it the two raw readings and the time.
 *
 * - The effective level follows the hotter of the two readings up at once, and comes down only after the readings
 *   have stayed lower for `cooldown` seconds (so a phone hovering around a threshold doesn't flip the picture back and
 *   forth).
 * - `serious`: the indicator and 24 fps, the picture stays as it is (a warm phone is normal use). `critical`: a simpler,
 *   slower preview, shots stop being developed and a warning is shown. A recording is finished and saved when the level reaches `shutdown`, or has been `critical` for
 *   `criticalRecordingGrace` seconds while recording (the warning has been on screen by then); once per recording.
 */
struct ThermalPolicy {
    static let cooldown: TimeInterval = 10
    static let criticalRecordingGrace: TimeInterval = 20

    private(set) var level = ThermalLevel.nominal
    private var thermal = ThermalLevel.nominal
    private var pressure = ThermalLevel.nominal
    private var rawStrain = false
    private var cameraStrain = false
    private var strainLowerSince: TimeInterval?
    private var lowerSince: TimeInterval?
    private var criticalSince: TimeInterval?
    private var stopSent = false

    var actions: ThermalActions { ThermalActions(level: level, cameraStrain: cameraStrain) }

    /** The latest raw readings (the thermal state and the camera's system pressure). */
    mutating func set(thermal: ThermalLevel, pressure: ThermalLevel, cameraStrain: Bool = false) {
        rawStrain = cameraStrain
        self.thermal = thermal
        self.pressure = pressure
    }

    /** True while a reading is above nominal or the level hasn't settled: the monitor keeps ticking. */
    var needsTicks: Bool { level > .nominal || max(thermal, pressure) > .nominal || cameraStrain || rawStrain }

    /** Moves the level for the readings and the time; returns what changed. [recording]: a video is being recorded. */
    mutating func evaluate(now: TimeInterval, recording: Bool) -> [ThermalEvent] {
        var events: [ThermalEvent] = []
        // The strain lets go after the same cool-down as the level.
        if rawStrain {
            cameraStrain = true
            strainLowerSince = nil
        } else if cameraStrain {
            if let since = strainLowerSince {
                if now - since >= Self.cooldown { cameraStrain = false }
            } else {
                strainLowerSince = now
            }
        }
        let raw = max(thermal, pressure)
        if raw > level {
            level = raw
            lowerSince = nil
            events.append(.raised(raw))
        } else if raw < level {
            if let since = lowerSince {
                if now - since >= Self.cooldown {
                    level = raw
                    lowerSince = nil
                    events.append(.cooled(raw))
                }
            } else {
                lowerSince = now
            }
        } else {
            lowerSince = nil
        }

        // The grace runs while recording only: a recording started on a hot phone gets its own.
        if level >= .critical, recording {
            if criticalSince == nil { criticalSince = now }
        } else {
            criticalSince = nil
        }
        if !recording { stopSent = false }
        if recording, !stopSent {
            let hot = criticalSince.map { now - $0 >= Self.criticalRecordingGrace } ?? false
            if level >= .shutdown || hot {
                stopSent = true
                events.append(.stopRecording(shutdown: level >= .shutdown))
            }
        }
        return events
    }
}
