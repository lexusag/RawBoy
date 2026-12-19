import Foundation

/**
 * DR Auto: picks the Highlight Protection level (Off, +1 or +2 EV) from the live viewfinder scene, so the raw is
 * underexposed only when bright areas are about to clip. Pure Foundation, no camera types: the view model feeds it
 * one `Scene` per analysed frame (~300 ms) and reads `level` at the shutter.
 *
 * Why only when needed: DR spends shadow quality (a stop more noise per EV) for highlight headroom. A flat or dim
 * scene gains nothing from it.
 *
 * The viewfinder is not underexposed by DR (only the shot is), so the frame read here is always at AE's metering and
 * the pick cannot feed back into its own input.
 *
 * Thresholds are a first guess made on paper from the viewfinder's measured curve (`kCameraCurve`); they are not yet
 * tuned on the phone. The view model logs each change (tag `RawBoyDrAuto`) so they can be.
 */
struct DrAuto: Equatable, Sendable {
    /** What the scene needs of the live frame. */
    struct Scene: Equatable, Sendable {
        /** Share of the frame's pixels near the viewfinder's white (see `nearWhiteLog2`), 0...1. */
        var brightShare: Float
        /** p99 - p1 of the frame in EV. */
        var rangeEv: Float
        /** Dim scene (`LowLight`): underexposing would cost more noise than it saves highlights. */
        var lowLight: Bool
        /** Share of pixels more than `dimEv` under the near-white threshold: how dark the rest of the frame is. */
        var dimShare: Float = 0
    }

    /** Level in force now: 0 (Off), 1 or 2 EV. */
    private(set) var level = 0
    private var pending = 0
    private var streak = 0

    /** Share of near-white pixels that asks for +1 / +2 (index = level). */
    static let enterShare: [Float] = [0, 0.015, 0.06]
    /** Scene range (EV) that goes with it: a bright patch in a flat scene needs no protection. */
    static let enterRange: [Float] = [0, 5.5, 7.0]
    /** A level stays while the share is still this fraction of its entry value (and the range within 0.5 EV). */
    static let keepFraction: Float = 0.6
    static let keepRangeSlack: Float = 0.5
    /**
     * A small, very bright spot in a dark scene (a lamp or chandelier in a dark room) is too small for `enterShare`
     * and does not move p99, yet it clips and a stop of headroom keeps its detail. It asks for +1 only: at least
     * `spotShare` of the frame near white (an absolute area: ~26 px of the 512 px copy; a chandelier in a dark room measured 0.00015) while `spotDim` of it is more than `dimEv` EV below that. Allowed in low
     * light too (the spot is what the stop is for); held with the same slack as the other levels.
     */
    static let spotShare: Float = 0.0001
    static let spotDim: Float = 0.75
    static let dimEv: Float = 3
    static let spotDimSlack: Float = 0.1
    /** A held spot level survives down to this fraction of `spotShare` (its pixel count flickers). */
    static let spotKeep: Float = 0.4
    /** In dim light a bright area this big asks for +1 too, whatever the rest of the frame is. */
    static let dimAreaShare: Float = 0.005

    /** Updates a different level must be asked for in a row before one step is taken (~1.2 s at 300 ms). */
    static let dwell = 4
    /** Updates the scene must stop asking for a level before it steps down (~3 s at 300 ms). */
    static let downDwell = 10

    /**
     * log2 of the luminance (in the viewfinder copy's units, before the lens's calibration scale) that counts as near
     * white: the frame at ~0.85 of its clip. `kCameraCurve` maps frame 1.0 to 2^0.556 and 0.85 to about 2^0.23.
     */
    static let nearWhiteLog2: Float = 0.23

    /** The histogram threshold (log2) for `Scene.brightShare` on a frame at lens calibration `scale` and AE compensation `captureEv`. */
    static func brightThresholdLog2(scale: Float, captureEv: Float) -> Float {
        nearWhiteLog2 + log2(max(scale, 1e-4)) + captureEv
    }

    /** Level the scene asks for when the current level is `current` (hysteresis keeps what is held while it still fits). */
    static func target(current: Int, scene: Scene) -> Int {
        let held = current >= 1
        let spot = scene.brightShare >= (held ? spotShare * spotKeep : spotShare)
            && scene.dimShare >= (held ? spotDim - spotDimSlack : spotDim)
        // Dim light: +1 for a spot, or for a clearly bright area (a lit shade, a window), never more.
        let area = scene.brightShare >= (held ? dimAreaShare * keepFraction : dimAreaShare)
        guard !scene.lowLight else { return spot || area ? 1 : 0 }
        for candidate in stride(from: 2, to: 0, by: -1) {
            let held = current >= candidate
            let share = held ? enterShare[candidate] * keepFraction : enterShare[candidate]
            let range = held ? enterRange[candidate] - keepRangeSlack : enterRange[candidate]
            if scene.brightShare >= share && scene.rangeEv >= range { return candidate }
        }
        return spot ? 1 : 0
    }

    /**
     * One analysed frame. Moves a single level at a time: up after `dwell` frames asking for it, down only after the
     * slower `downDwell` (a lamp's pixel count and the low-light flag both flicker around their thresholds; a level
     * that came and went every second was worse than either steady choice). A dim scene with nothing to protect
     * still goes straight to Off after `dwell` frames (more noise is the worse mistake), but not on a single frame.
     * Any frame that asks for the level held restarts the countdown.
     */
    mutating func update(_ scene: Scene) {
        let wanted = Self.target(current: level, scene: scene)
        if wanted == level {
            pending = level
            streak = 0
            return
        }
        if wanted == pending { streak += 1 } else { pending = wanted; streak = 1 }
        let dimOff = scene.lowLight && wanted == 0
        guard streak >= (wanted > level || dimOff ? Self.dwell : Self.downDwell) else { return }
        if dimOff {
            level = 0
        } else {
            level += wanted > level ? 1 : -1
        }
        streak = 0
        pending = level
    }

    /** Back to Off (a lens switch, DR no longer Auto, video): the next frames decide again. */
    mutating func reset() {
        level = 0
        pending = 0
        streak = 0
    }
}
