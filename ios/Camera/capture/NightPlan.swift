import Foundation

/**
 * The Night capsule's choice (PHOTO mode, beside the film's name). Starts `.off` on every launch: Night never turns
 * itself on, the capsule only offers itself when the scene is dark (`LowLight`).
 *
 * `.auto` lets the holding decide (`StabilityState`); a number is the capture time the user is willing to wait,
 * spent as 8 frames of a number-of-seconds ÷ 8 each (`2 s` = 8 × 1/4 s ... `8 s` = 8 × 1 s).
 */
enum NightMode: String, CaseIterable, Sendable {
    case off
    case auto
    case s2
    case s4
    case s8

    /** The chips, left to right. */
    static let choices: [NightMode] = [.off, .auto, .s2, .s4, .s8]

    var isOn: Bool { self != .off }

    /** Capture time in seconds for the numbered choices, nil for `.off` and `.auto`. */
    var seconds: Double? {
        switch self {
        case .s2: 2
        case .s4: 4
        case .s8: 8
        case .off, .auto: nil
        }
    }

    /** Short label of a chip and of the capsule ("Off", "Auto", "2s"): digits and units are not translated. */
    var shortLabel: String {
        switch self {
        case .off: "Off"
        case .auto: "Auto"
        case .s2: "2s"
        case .s4: "4s"
        case .s8: "8s"
        }
    }
}

/** What the shutter hands the capture: the chosen mode and how the phone was held at that moment. */
struct NightRequest: Equatable, Sendable {
    let mode: NightMode
    let state: StabilityState
}

/**
 * One Night shot's frames, from the metered exposure and how the phone is held (pure Foundation, unit-tested).
 *
 * Night Sight / Night mode idea: the viewfinder's exposure is bound by its frame rate (1/30 s at most), so the light
 * comes from a high ISO. For a still the frames may be longer: the same light (time × ISO) is kept per frame, the ISO
 * comes down, each frame has less noise, and the merge of several does the rest. How long a frame may be depends on
 * the hold: a hand can't keep 1 s still, a tripod can.
 */
struct NightPlan: Equatable, Sendable {
    /** Frames in the burst (before any highlight-bracket tail frames). */
    let frames: Int
    /** Exposure of each frame, nanoseconds. */
    let frameDurationNs: Int64
    /** ISO of each frame: the metered light over `frameDurationNs`. */
    let iso: Float

    /**
     * Longest a frame may be for each hold (seconds), `.auto` only; a numbered choice spends its own time. Braced and
     * tripod are the `StabilityAdvisor`'s ceilings. Handheld is Night's own 1/15 s (the advisor's 1/30 s is for a single
     * shot): the merge aligns the frames, so a little blur per frame costs less than the ISO it saves.
     */
    static func frameCeilingSeconds(_ state: StabilityState) -> Double {
        switch state {
        case .handheld: 1.0 / 15.0
        case .braced, .tripod: StabilityAdvisor.advice(for: state).maxShutterSeconds
        }
    }

    /** Frames of an `.auto` shot for each hold, and of every numbered choice. */
    static let numberedFrames = 8

    /**
     * Frames of the shot: known without the camera's limits, for the progress ring started at the shutter. Never fewer
     * than the ordinary burst merge's (`baseFrames`, Settings): a Night shot that merged fewer frames than the plain
     * shot was noisier whenever its longer frames could not make up for it (a hand-held scene already at 1/15 s).
     */
    static func frameCount(mode: NightMode, state: StabilityState, baseFrames: Int = 0) -> Int {
        let own: Int
        switch mode {
        case .off: return 1
        case .auto: own = state == .handheld ? 6 : 8
        case .s2, .s4, .s8: own = numberedFrames
        }
        return max(own, baseFrames)
    }

    /**
     * The plan, or nil for `.off`. Never shorter than the metered frame and never brighter than it: the exposure grows
     * only as far as the ISO can come down (`limits.minIso`) and the lens allows (`limits.maxDurationNs`).
     */
    static func make(
        mode: NightMode,
        state: StabilityState,
        meteredDurationNs: Int64,
        meteredIso: Float,
        limits: BurstExposureLimits,
        baseFrames: Int = 0
    ) -> NightPlan? {
        guard mode.isOn, meteredDurationNs > 0, meteredIso.isFinite, meteredIso > 0,
              limits.minIso > 0 else { return nil }
        let frames = frameCount(mode: mode, state: state, baseFrames: baseFrames)
        let wantedSeconds: Double = mode.seconds.map { $0 / Double(frames) } ?? frameCeilingSeconds(state)
        let gain = Double(meteredDurationNs) * Double(meteredIso)
        // The ISO floor: past it the same light would need a longer frame than the light allows without brightening.
        let byIsoNs = Int64((gain / Double(limits.minIso)).rounded(.down))
        let wantedNs = Int64((wantedSeconds * 1e9).rounded())
        let capped = min(wantedNs, byIsoNs, limits.maxDurationNs)
        // Never shorter than the viewfinder's own frame (a bright scene keeps its plan).
        let duration = max(capped, meteredDurationNs)
        let iso = Float(min(max(gain / Double(duration), Double(limits.minIso)), Double(limits.maxIso)))
        return NightPlan(frames: frames, frameDurationNs: duration, iso: iso)
    }

    /**
     * Whether to tell a hand-held Night shot to prop the phone: so dark that the camera is at its highest ISO and a
     * frame can't be longer than a hand holds still (1/15 s or slower), where only a support gives sharp frames.
     */
    static func shouldSuggestProp(state: StabilityState, iso: Float, exposureSeconds: Float, isoCeiling: Float) -> Bool {
        guard state == .handheld, iso.isFinite, exposureSeconds.isFinite, isoCeiling > 0 else { return false }
        return iso >= 0.6 * isoCeiling && exposureSeconds >= 1.0 / 20.0
    }

    /** Seconds the frames take together (without the merge). */
    var captureSeconds: Double { Double(frames) * Double(frameDurationNs) / 1e9 }
}
