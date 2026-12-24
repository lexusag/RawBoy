import Foundation

/** Phase of an active multi-frame capture (Bayer burst merge or long exposure stack). */
enum StackPhase: Equatable, Sendable {
    /** Capturing frames; tapping shutter again requests a clean early stop keeping frames captured so far. */
    case capturing
    /** Early stop requested; waiting for the current bracket chunk to finish before merging. */
    case stopping
    /** Frame capture finished; merging frames and writing the DNG on a background thread. */
    case merging
}

/**
 * Pure-Swift progress state for multi-frame captures (T3.4).
 * Drives the radial shutter progress ring, compact frame/time counter, and early-stop state machine.
 */
struct StackProgress: Equatable, Sendable {
    var captured: Int
    var total: Int
    var elapsedSeconds: Double
    var phase: StackPhase
    /** Exposure time of all the frames, known at the shutter for a burst merge; nil for a long exposure. */
    var plannedSeconds: Double?

    init(captured: Int = 0, total: Int, elapsedSeconds: Double = 0, phase: StackPhase = .capturing,
         plannedSeconds: Double? = nil) {
        let safeTotal = max(1, total)
        self.total = safeTotal
        self.captured = min(max(0, captured), safeTotal)
        self.elapsedSeconds = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
        self.phase = phase
        self.plannedSeconds = plannedSeconds
    }

    static func start(total: Int, plannedSeconds: Double? = nil) -> StackProgress {
        StackProgress(captured: 0, total: total, elapsedSeconds: 0, phase: .capturing, plannedSeconds: plannedSeconds)
    }

    /** Exposure time still to come, by the frames left (at least one, so the badge never says zero while capturing). */
    var remainingSeconds: Double? {
        plannedSeconds.map { $0 * Double(max(total - captured, 1)) / Double(total) }
    }

    /** Normalized progress in `0...1` for the radial shutter ring. */
    var fraction: Double {
        if phase == .merging { return 1.0 }
        return min(max(Double(captured) / Double(max(1, total)), 0), 1)
    }

    /** True while tapping the shutter again can stop the capture early and keep frames captured so far. */
    var canStopEarly: Bool { phase == .capturing }

    /** A second shutter tap sooner than this after the first stops nothing: a double tap by accident is not a stop. */
    static let tapStopGuardSeconds = 1.0

    /**
     * True when a shutter tap may stop the capture: capturing, a frame already in, and the capture a moment old. The
     * thermal stop doesn't ask (`canStopEarly`).
     */
    func canStopByTap(sinceStart seconds: Double) -> Bool {
        canStopEarly && captured >= 1 && seconds >= Self.tapStopGuardSeconds
    }

    /**
     * Compact frame counter, with the elapsed time from the first second (e.g. `"3/8"` or `"30/90 · 2s"`). A burst with
     * known seconds counts them down on the shutter's badge, so here it is the frames alone.
     */
    var counterText: String {
        let frames = "\(captured)/\(total)"
        if plannedSeconds == nil, elapsedSeconds >= 1.0 {
            return "\(frames) · \(tr("%ss", Int(elapsedSeconds.rounded(.down))))"
        }
        return frames
    }

    mutating func advance(captured: Int, total: Int? = nil, elapsedSeconds: Double) {
        if let total { self.total = max(1, total) }
        self.captured = min(max(0, captured), self.total)
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }

    mutating func tick(elapsedSeconds: Double) {
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }

    mutating func requestStop() {
        if phase == .capturing {
            phase = .stopping
        }
    }

    mutating func beginMerging(elapsedSeconds: Double) {
        phase = .merging
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }
}

/**
 * The rhythm of the stacking icon: a sheet lands, a gap, the next, a gap, the third, a longer pause, and again from
 * an empty box. A function of time alone, so that it never stutters. All its timings are here.
 */
enum LayersBeat {
    /** One sheet: how far below the middle of the icon it is, in points, and how much of it shows. */
    struct Sheet: Equatable, Sendable {
        var offset: Double
        var opacity: Double
    }

    /** From one sheet setting off to the next. */
    static let beat = 0.4
    /** A sheet's flight within its beat; the rest of the beat it lies where it landed. */
    static let flight = 0.2
    /** The whole pile stays this long after the third beat; its end is the fade to the next round. */
    static let pause = 0.8
    static let fade = 0.15
    static let cycle = 3 * beat + pause
    /** From wherever the sheets are to the whole symbol, when the stacking ends. */
    static let settle = 0.2
    /** How far apart the sheets lie, as in the symbol, and from how high above its place each one falls. */
    static let spread = 4.55, drop = 6.0

    /** The symbol: top, middle, bottom. */
    static let landed = [Sheet(offset: -spread, opacity: 1), Sheet(offset: 0, opacity: 1),
                         Sheet(offset: spread, opacity: 1)]

    /**
     * Top, middle and bottom `time` seconds after the stacking began, which shows as the symbol fading out before the
     * first sheet; `endedAfter` is when, on the same clock, the stacking ended.
     */
    static func sheets(after time: Double, endedAfter: Double? = nil) -> [Sheet] {
        if let endedAfter {
            guard time - endedAfter < settle - 1e-9 else { return landed }
            let p = min(max((time - endedAfter) / settle, 0), 1)
            return zip(sheets(after: endedAfter), landed).map { from, to in
                // A sheet not yet there appears in its place rather than falling after the work is over.
                let start = from.opacity > 0 ? from.offset : to.offset
                return Sheet(offset: start + (to.offset - start) * p,
                             opacity: from.opacity + (to.opacity - from.opacity) * p)
            }
        }
        let t = (max(time, 0) + cycle - fade).truncatingRemainder(dividingBy: cycle)
        // (The first instant is the whole symbol, however the remainder rounds.)
        if t >= cycle - fade - 1e-9 {
            let left = min((cycle - t) / fade, 1)
            return landed.map { Sheet(offset: $0.offset, opacity: left) }
        }
        return landed.enumerated().map { index, place in
            // The bottom sheet first.
            let p = min(max((t - Double(2 - index) * beat) / flight, 0), 1)
            // Gathers speed and stops short: a tap, not a float.
            let fallen = p * p
            return Sheet(offset: place.offset - drop * (1 - fallen), opacity: min(2 * p, 1))
        }
    }
}
