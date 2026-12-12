import Foundation

/** How far a camera nobody is using has wound down, to save power. */
enum IdleStage: Int, Comparable {
    case awake, slow, dimmed, asleep

    static func < (a: IdleStage, b: IdleStage) -> Bool { a.rawValue < b.rawValue }

    /** The viewfinder's and the camera's frame rate (the camera keeps its own with ISO and shutter by hand); nil = as usual, or stopped (asleep). */
    var fps: Int? {
        switch self {
        case .slow: 15
        case .dimmed: 10
        case .awake, .asleep: nil
        }
    }

    /** The black over the screen, 0…1. */
    var dim: Double {
        switch self {
        case .dimmed: 0.6
        case .asleep: 0.75
        case .awake, .slow: 0
        }
    }
}

struct IdleInputs: Equatable {
    /** Something is going on (recording, saving, opening, a finger down, a sheet…): the clock starts over. */
    var busy = false
    /** The Tripod switch: no stages at all. */
    var tripod = false
    var charging = false
    /** The "No power saving on the charger" setting. */
    var noSavingOnCharger = true
    var thermal = ThermalLevel.nominal
    var lowPower = false
    /** VoiceOver or Switch Control: no dimming, no sleep. */
    var assistive = false
}

/**
 * The idle rules, pure: fed with the time, what is going on and what the person did.
 *
 * - 30 s without a touch, a key or a move: a slower viewfinder; 60 s: dimmed; 90 s: asleep. Half that on a phone that is
 *   getting warm (`fair` or worse) or in Low Power Mode.
 * - A stage once reached holds until [activity] or something busy: cooling down doesn't wake the camera.
 * - On the charger (with the setting on) there are no stages, unless the phone gets warm while nobody is using it: then
 *   the caller shows the heat warning and the stages count from that moment, one after another. The warning is asked
 *   for once while it stays warm on the charger: a touch starts the wait over without a new one.
 */
struct IdlePolicy {
    static let steps: [TimeInterval] = [30, 60, 90]
    static let hurriedSteps: [TimeInterval] = [15, 30, 45]
    /** Gravity turning this far since it last did is the phone being moved. */
    static let moveDegrees = 3.0

    private(set) var stage = IdleStage.awake
    private var since: TimeInterval
    /** The charger's exemption was lifted by heat: stays so until [activity]. */
    private var heating = false
    /** The heat warning was asked for in this warm spell on the charger: [activity] keeps it. */
    private var warnedHeat = false

    init(now: TimeInterval) { since = now }

    /** A touch, a key, a move, the charger plugged in or out, a new QR code, back in the app. */
    mutating func activity(now: TimeInterval) {
        since = now
        heating = false
        stage = .awake
    }

    /** The stage for [now]. `warnHeat`: the heat has just overruled the charger, for the first time this warm spell. */
    mutating func evaluate(now: TimeInterval, _ inputs: IdleInputs) -> (stage: IdleStage, warnHeat: Bool) {
        let warm = inputs.thermal >= .fair
        if !warm || !inputs.charging || !inputs.noSavingOnCharger { warnedHeat = false }
        if inputs.busy || inputs.tripod {
            activity(now: now)
            return (stage, false)
        }
        let steps = warm || inputs.lowPower ? Self.hurriedSteps : Self.steps
        if !inputs.charging || !inputs.noSavingOnCharger {
            heating = false
        } else if !heating {
            stage = .awake
            guard warm, now - since >= steps[0] else { return (stage, false) }
            heating = true
            since = now
            let warn = !warnedHeat
            warnedHeat = true
            return (stage, warn)
        }
        let passed = steps.filter { now - since >= $0 }.count
        var next = max(stage, IdleStage(rawValue: passed) ?? .asleep)
        if inputs.assistive { next = min(next, .slow) }
        stage = next
        return (stage, false)
    }

    /**
     * Whether the phone must not lock by itself. Recording and saving always; else only with the camera in front and its
     * viewfinder on screen (`viewfinder`), for the charger with its setting, or for Keep screen on.
     */
    static func keepsScreenOn(recording: Bool, saving: Bool, active: Bool, viewfinder: Bool, charging: Bool,
                              noSavingOnCharger: Bool, keepScreenOn: Bool) -> Bool {
        if recording || saving { return true }
        guard active, viewfinder else { return false }
        return (charging && noSavingOnCharger) || keepScreenOn
    }

    /** True when two gravity readings are [moveDegrees] or more apart. */
    static func moved(from a: (x: Double, y: Double, z: Double), to b: (x: Double, y: Double, z: Double)) -> Bool {
        let lengths = ((a.x * a.x + a.y * a.y + a.z * a.z) * (b.x * b.x + b.y * b.y + b.z * b.z)).squareRoot()
        guard lengths > 0 else { return false }
        let cosine = min(max((a.x * b.x + a.y * b.y + a.z * b.z) / lengths, -1), 1)
        return acos(cosine) * 180 / .pi >= moveDegrees
    }
}
