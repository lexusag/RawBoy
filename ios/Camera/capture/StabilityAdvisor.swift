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
