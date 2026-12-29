import Foundation

/**
 * How DR (Highlight Protection) is carried in a Bayer burst merge.
 *
 * Before: every frame is underexposed by the DR level, so the merge's shadows are as noisy as a stop or two of
 * underexposure makes them (a merge of 8 only partly pays that back). Now, when the phone can afford it, the base
 * frames stay at normal brightness and two tail frames are taken `-DR` EV under: the merge uses them only where the
 * base frames clip (the highlight bracket's merge, `BurstMerger(extendHighlights:)`), so highlights keep the headroom
 * and the shadows keep the full exposure. The headroom ends up in the DNG's BaselineExposure as the bracket's does.
 *
 * Falls back to the old all-frames-under capture when the tail cannot be afforded. Pure, so the choice is tested.
 */
enum DrBurstPlan {
    /** Free app memory (MiB) below which the extra tail frames are not taken (the bracket adds ~290 MB native). */
    static let minAvailableMB: Double = 600
    /** Tail frames taken at -DR EV. */
    static let tailCount = 2

    struct Choice: Equatable {
        /** Offsets of the tail frames (EV, negative); empty = no tail. */
        var tailOffsets: [Float]
        /** DR left for the base frames (the old way): non-zero only when there is no tail. */
        var baseDrEv: Float
        /** The tail frames carry the DR (selects the bracket merge). */
        var tailCarriesDr: Bool { !tailOffsets.isEmpty }
    }

    /**
     * - Parameters:
     *   - drEv: DR level in force for this burst (0 = none).
     *   - userBracket: Settings' Highlight bracket is on (its own -2 EV tail wins, DR adds nothing).
     *   - night: a Night shot (long frames: no extra tail).
     *   - maxBracket: `maxBracketedCapturePhotoCount` of the lens.
     *   - baseFrames: normal frames asked for.
     *   - availableMB: `os_proc_available_memory` now.
     *   - hot: thermal state is serious or worse.
     */
    static func choose(drEv: Float, userBracket: Bool, night: Bool, maxBracket: Int, baseFrames: Int,
                       availableMB: Double, hot: Bool) -> Choice {
        guard drEv.isFinite, drEv > 0 else { return Choice(tailOffsets: [], baseDrEv: 0) }
        let level = min(drEv, 2)
        let underAll = Choice(tailOffsets: [], baseDrEv: level)
        if userBracket { return Choice(tailOffsets: [], baseDrEv: 0) }
        guard !night, !hot, maxBracket >= 3, baseFrames >= 2, availableMB >= minAvailableMB else { return underAll }
        return Choice(tailOffsets: Array(repeating: -level, count: tailCount), baseDrEv: 0)
    }

    /**
     * The level the DR tone curve gets for a burst: what the capture really protected, never more than asked.
     * The tail path reports it as what the tail frames reach above the base frames' clip (`BurstMerger.recoveredEv`; not the extra
     * BaselineExposure, which is less on a sensor that clips below WhiteLevel); the old path as the applied DR.
     */
    static func curveEv(tailCarriesDr: Bool, requested: Float, appliedDrEv: Float, recoveredEv: Float) -> Float {
        guard requested.isFinite, requested > 0 else { return 0 }
        let reached = tailCarriesDr ? recoveredEv : appliedDrEv
        guard reached.isFinite else { return 0 }
        return min(max(reached, 0), min(requested, 2))
    }
}
