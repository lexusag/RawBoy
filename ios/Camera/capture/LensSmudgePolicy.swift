import Foundation

/** One result of the camera's lens smudge detection (`AVCaptureCameraLensSmudgeDetectionStatus`), reduced to what matters. */
enum LensSmudgeReading: Equatable, Sendable {
    case clean
    case smudged
    /** Detection is off, or has not settled yet (the first run after a start): says nothing. */
    case unknown
}

/** What the screen does after a reading. */
enum LensSmudgeAction: Equatable, Sendable {
    case none
    /** Post the "wipe the lens" warning. */
    case show
    /** Take the warning away. */
    case hide
}

/**
 * When the "the lens looks smudged" warning shows and goes, pure: the model feeds it each reading (one every ~15 s)
 * with the time.
 *
 * - It shows only after `readingsToShow` smudged readings in a row, so one bad run (a hand over the lens, a glare)
 *   doesn't. `unknown` changes nothing.
 * - It goes at the first clean reading, when the lens changes, or when detection is off or blocked (heat, video). A
 *   warning still up after `maxShownSeconds` goes by itself too: it is a hint, not a nag.
 * - After it was shown, the same lens gets no new one for `cooldown` seconds from when it went away, unless the lens
 *   read clean `readingsToClear` times in a row in between (it was wiped, then got dirty again).
 */
struct LensSmudgePolicy {
    static let readingsToShow = 2
    static let readingsToClear = 2
    static let maxShownSeconds: TimeInterval = 60
    static let cooldown: TimeInterval = 5 * 60

    private var smudgedRun = 0
    private var cleanRun = 0
    /** The lens whose warning is up, and since when. */
    private var shown: (lens: String, since: TimeInterval)?
    /** When each lens's last warning was shown or went away; a lens that read clean is forgotten. */
    private var lastWarned: [String: TimeInterval] = [:]

    var isShown: Bool { shown != nil }

    /**
     * One reading of [lens]. [enabled]: the setting is on and nothing blocks the check (heat, video); otherwise the
     * warning goes and the readings count from scratch.
     */
    mutating func update(_ reading: LensSmudgeReading, lens: String, now: TimeInterval, enabled: Bool) -> LensSmudgeAction {
        guard enabled else { return reset(now: now) }
        // Any reading ends a warning that has been up long enough, even an unknown one.
        if let shown, now - shown.since >= Self.maxShownSeconds { return hide(now: now) }
        switch reading {
        case .unknown:
            return .none
        case .clean:
            smudgedRun = 0
            cleanRun += 1
            let action = hide(now: now)
            // Wiped for good: the next smudge may warn at once, even though this warning only just went.
            if cleanRun >= Self.readingsToClear { lastWarned[lens] = nil }
            return action
        case .smudged:
            cleanRun = 0
            smudgedRun += 1
            if shown != nil { return .none }
            guard smudgedRun >= Self.readingsToShow else { return .none }
            if let last = lastWarned[lens], now - last < Self.cooldown { return .none }
            shown = (lens, now)
            lastWarned[lens] = now
            return .show
        }
    }

    /** The lens in use changed (or the camera restarted): its warning goes, the readings start again. */
    mutating func reset(now: TimeInterval) -> LensSmudgeAction {
        smudgedRun = 0
        cleanRun = 0
        return hide(now: now)
    }

    private mutating func hide(now: TimeInterval) -> LensSmudgeAction {
        guard let shown else { return .none }
        self.shown = nil
        lastWarned[shown.lens] = now
        return .hide
    }
}
