import Foundation

/**
 * Classified holding stability from a sliding window of gyroscope rotation rate and user acceleration.
 * Used to advise per-frame shutter ceiling and burst/stack frame counts without overriding manual controls.
 */
enum StabilityState: String, Equatable, Sendable, CaseIterable {
    case handheld
    case braced
    case tripod

    var labelKey: String {
        switch self {
        case .handheld: "Handheld"
        case .braced: "Braced"
        case .tripod: "Tripod"
        }
    }

    var systemImage: String {
        switch self {
        case .handheld: "hand.raised"
        case .braced: "hand.point.up.left"
        case .tripod: "camera.metering.center.weighted"
        }
    }
}

/** Advisory shutter ceiling and frame count for a given stability state (never overrides manual settings). */
struct StabilityAdvice: Equatable, Sendable {
    let state: StabilityState
    /** Recommended maximum per-frame shutter duration in seconds. */
    let maxShutterSeconds: Double
    /** Compact shutter ceiling label (e.g. `"1/30s"`, `"1/8s"`, `"1s"`). */
    let maxShutterLabel: String
    /** Suggested burst frame count for Bayer merge. */
    let suggestedFrames: Int
}

/**
 * Pure-Swift sliding-window motion stability classifier (T3.3).
 *
 * Classifies a 1.5 s window of gyroscope rotation rate (rad/s) and user acceleration (G) with hysteresis into
 * `.handheld`, `.braced`, or `.tripod`. Fast spikes immediately drop back to `.handheld` so picking the phone
 * off a surface responds without waiting for the window to drain.
 */
struct StabilityAdvisor: Sendable {
    struct Sample: Sendable {
        let time: Double
        let gyroMag: Double
        let accelMag: Double
    }

    /** Sliding window duration in seconds (1–2 s). */
    let windowSeconds: Double
    /** Minimum span of samples required before promoting out of `.handheld`. */
    let minWindowSeconds: Double
    /** Minimum sample count required before promoting out of `.handheld`. */
    let minSamples: Int

    // Hysteresis thresholds: tighter to enter a steadier state, looser to remain in it.
    static let tripodEnterGyro: Double = 0.015      // rad/s RMS
    static let tripodEnterAccel: Double = 0.008     // G RMS
    static let tripodExitGyro: Double = 0.030       // rad/s RMS
    static let tripodExitAccel: Double = 0.016      // G RMS

    static let bracedEnterGyro: Double = 0.065      // rad/s RMS
    static let bracedEnterAccel: Double = 0.025     // G RMS
    static let bracedExitGyro: Double = 0.110       // rad/s RMS
    static let bracedExitAccel: Double = 0.045      // G RMS

    // Instantaneous spike that immediately drops stability back to `.handheld`.
    static let spikeGyro: Double = 0.35             // rad/s
    static let spikeAccel: Double = 0.15            // G

    private(set) var state: StabilityState = .handheld
    private var samples: [Sample] = []

    init(windowSeconds: Double = 1.5, minWindowSeconds: Double = 0.8, minSamples: Int = 5) {
        self.windowSeconds = max(0.5, windowSeconds)
        self.minWindowSeconds = min(max(0.1, minWindowSeconds), self.windowSeconds)
        self.minSamples = max(2, minSamples)
    }

    var advice: StabilityAdvice { Self.advice(for: state) }

    static func advice(for state: StabilityState) -> StabilityAdvice {
        switch state {
        case .handheld:
            return StabilityAdvice(state: .handheld, maxShutterSeconds: 1.0 / 30.0, maxShutterLabel: "1/30s", suggestedFrames: 4)
        case .braced:
            return StabilityAdvice(state: .braced, maxShutterSeconds: 1.0 / 8.0, maxShutterLabel: "1/8s", suggestedFrames: 8)
        case .tripod:
            return StabilityAdvice(state: .tripod, maxShutterSeconds: 1.0, maxShutterLabel: "1s", suggestedFrames: 8)
        }
    }

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        state = .handheld
    }

    /**
     * Appends one motion sample (`rx, ry, rz` in rad/s, `ax, ay, az` in G, `time` in seconds)
     * and returns the updated `StabilityState`.
     */
    @discardableResult
    mutating func update(
        time: Double,
        rx: Double, ry: Double, rz: Double,
        ax: Double, ay: Double, az: Double
    ) -> StabilityState {
        guard time.isFinite else { return state }
        if let last = samples.last, time < last.time {
            // Non-monotonic clock reset: start a fresh window.
            samples.removeAll(keepingCapacity: true)
            state = .handheld
        }
        let g = (rx.isFinite && ry.isFinite && rz.isFinite) ? sqrt(rx * rx + ry * ry + rz * rz) : 0
        let a = (ax.isFinite && ay.isFinite && az.isFinite) ? sqrt(ax * ax + ay * ay + az * az) : 0
        samples.append(Sample(time: time, gyroMag: g, accelMag: a))

        let cutoff = time - windowSeconds
        if let firstKeep = samples.firstIndex(where: { $0.time >= cutoff }), firstKeep > 0 {
            samples.removeFirst(firstKeep)
        }

        // Fast spike drop: picking up the phone off a table drops immediately to handheld.
        if g > Self.spikeGyro || a > Self.spikeAccel {
            state = .handheld
            return state
        }

        guard samples.count >= minSamples,
              let first = samples.first,
              (time - first.time) >= minWindowSeconds else {
            // Not enough history yet to promote; keep current state (initially `.handheld`).
            return state
        }

        var gSq = 0.0
        var aSq = 0.0
        for s in samples {
            gSq += s.gyroMag * s.gyroMag
            aSq += s.accelMag * s.accelMag
        }
        let n = Double(samples.count)
        let gyroRms = sqrt(gSq / n)
        let accelRms = sqrt(aSq / n)

        switch state {
        case .tripod:
            if gyroRms <= Self.tripodExitGyro && accelRms <= Self.tripodExitAccel {
                state = .tripod
            } else if gyroRms <= Self.bracedExitGyro && accelRms <= Self.bracedExitAccel {
                state = .braced
            } else {
                state = .handheld
            }
        case .braced:
            if gyroRms <= Self.tripodEnterGyro && accelRms <= Self.tripodEnterAccel {
                state = .tripod
            } else if gyroRms <= Self.bracedExitGyro && accelRms <= Self.bracedExitAccel {
                state = .braced
            } else {
                state = .handheld
            }
        case .handheld:
            if gyroRms <= Self.tripodEnterGyro && accelRms <= Self.tripodEnterAccel {
                state = .tripod
            } else if gyroRms <= Self.bracedEnterGyro && accelRms <= Self.bracedEnterAccel {
                state = .braced
            } else {
                state = .handheld
            }
        }
        return state
    }
}

/**
 * Whether the phone is really shaking: well past the sway of a normal hold, and long enough that one jolt (a tap, the
 * shutter press) doesn't count. `StabilityAdvisor`'s `.handheld` is ordinary holding, so it can't say this.
 */
struct ShakeDetector: Sendable {
    /** RMS over the window: rotation about its own mean (rad/s), so a steady pan isn't shake; user acceleration (G). */
    static let gyroThreshold = 0.15
    static let accelThreshold = 0.06
    /** Short, so a jolt leaves the window well before `sustainSeconds`. */
    static let windowSeconds = 0.5
    static let sustainSeconds = 1.0
    /** While the shaking goes on it is reported again this often: what held the hint back may be over. */
    static let repeatSeconds = 1.0
    private static let minSamples = 3

    private var samples: [(time: Double, rx: Double, ry: Double, rz: Double, accelSq: Double)] = []
    private var aboveSince: Double?
    private var reportedAt: Double?

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        aboveSince = nil
        reportedAt = nil
    }

    /** Appends one motion sample (rad/s, G, seconds); true when a sustained shake is to be reported now. */
    mutating func update(time: Double, rx: Double, ry: Double, rz: Double, ax: Double, ay: Double, az: Double) -> Bool {
        guard [time, rx, ry, rz, ax, ay, az].allSatisfy(\.isFinite) else { return false }
        // The stream stopped or its clock restarted: what came before says nothing about now.
        if let last = samples.last?.time, time < last || time - last > Self.windowSeconds { reset() }
        samples.append((time, rx, ry, rz, ax * ax + ay * ay + az * az))
        samples.removeAll { $0.time < time - Self.windowSeconds }
        guard samples.count >= Self.minSamples else { return false }

        let n = Double(samples.count)
        let mx = samples.reduce(0) { $0 + $1.rx } / n
        let my = samples.reduce(0) { $0 + $1.ry } / n
        let mz = samples.reduce(0) { $0 + $1.rz } / n
        let gyroSq = samples.reduce(0.0) {
            let dx = $1.rx - mx, dy = $1.ry - my, dz = $1.rz - mz
            return $0 + dx * dx + dy * dy + dz * dz
        } / n
        let accelSq = samples.reduce(0) { $0 + $1.accelSq } / n

        guard sqrt(gyroSq) > Self.gyroThreshold || sqrt(accelSq) > Self.accelThreshold else {
            aboveSince = nil
            reportedAt = nil
            return false
        }
        let since = aboveSince ?? time
        aboveSince = since
        guard time - since >= Self.sustainSeconds else { return false }
        if let reportedAt, time - reportedAt < Self.repeatSeconds { return false }
        reportedAt = time
        return true
    }
}

/**
 * When the "Hold still" notice may show for a shake, kept rare on purpose: a minute apart, a few times a launch, never
 * again once tapped away, and only when a burst is coming and nothing else is being said.
 */
struct HoldStillHint: Sendable {
    static let showSeconds = 2.5
    static let cooldownSeconds = 60.0
    static let maxShows = 3

    /** The screen's state when the shake is reported. */
    struct Conditions: Sendable {
        var burstComing: Bool
        var capturing: Bool
        var stabilityAvailable: Bool
        var manualPanelOpen: Bool
        /** Settings over the camera, or the screen winding down. */
        var screenAway: Bool
        /** Any notice is up: the hint neither covers one nor waits behind it. */
        var noticeUp: Bool

        var allow: Bool {
            burstComing && !capturing && stabilityAvailable && !manualPanelOpen && !screenAway && !noticeUp
        }
    }

    private(set) var shows = 0
    private(set) var dismissed = false
    private var lastShown: Double?

    /** True when the notice is to be posted now; that counts as one of the launch's shows. */
    mutating func offer(at now: Double, _ conditions: Conditions) -> Bool {
        guard conditions.allow, !dismissed, shows < Self.maxShows else { return false }
        if let lastShown, now - lastShown < Self.cooldownSeconds { return false }
        lastShown = now
        shows += 1
        return true
    }

    /** Tapped away: not again this launch. */
    mutating func dismiss() { dismissed = true }
}

/**
 * When Long Exposure says the phone is hand held: only once it has settled that way in the mode, rarely (a minute
 * apart, a few times a launch), and never again once tapped away.
 */
struct HandheldHint: Sendable {
    /** How long in the mode (or back in the hand) before it says so: the advisor starts as hand held. */
    static let settleSeconds = 2.0
    static let showSeconds = 4.0
    static let cooldownSeconds = 60.0
    static let maxShows = 3

    /** The screen's state after that time. */
    struct Conditions: Sendable {
        var longExposure: Bool
        var state: StabilityState
        var stabilityAvailable: Bool
        var capturing: Bool
        var manualPanelOpen: Bool
        /** Settings or a result over the camera, or the screen winding down. */
        var screenAway: Bool
        var noticeUp: Bool

        var allow: Bool {
            longExposure && state == .handheld && stabilityAvailable && !capturing && !manualPanelOpen && !screenAway
                && !noticeUp
        }
    }

    private(set) var shows = 0
    private(set) var dismissed = false
    private var lastShown: Double?

    /** True when the notice is to be posted now; that counts as one of the launch's shows. */
    mutating func offer(at now: Double, _ conditions: Conditions) -> Bool {
        guard conditions.allow, !dismissed, shows < Self.maxShows else { return false }
        if let lastShown, now - lastShown < Self.cooldownSeconds { return false }
        lastShown = now
        shows += 1
        return true
    }

    /** Tapped away: not again this launch. */
    mutating func dismiss() { dismissed = true }
}
