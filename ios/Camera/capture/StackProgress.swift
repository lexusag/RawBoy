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
 * The motion of the stacking icon, a bar of five even beats: the bottom sheet snaps up onto the middle one (tick), the
 * top sheet snaps down onto both (tick), the pile rests for a whole beat more (the pause), it springs open. Drawn after the animator's rules: each move
 * has a wind-up the other way, gathers speed, lands on the beat, squashes and rings out; the sheet that is hit gives
 * way. A function of time alone, so that it never stutters. All its numbers are here.
 */
enum LayersBeat {
    /** One sheet: how far below the middle of the icon it is, in points, and how it is stretched. */
    struct Sheet: Equatable, Sendable {
        var offset: Double
        var width: Double = 1
        var height: Double = 1
    }

    /** One beat; contacts fall on the first and the second, the opening on the fourth. */
    static let beat = 0.4
    static let openAt = 4 * beat
    static let cycle = 5 * beat
    /** Back to the symbol when the stacking ends. */
    static let settle = 0.3
    /** A sheet's distance from the middle: as the symbol has it, open (wider, so that the move reads), and stuck. */
    static let symbolGap = 4.55, openGap = 6.0, stuckGap = 2.1
    /** The move to a contact: the wind-up the other way, then the flight that gathers speed. */
    static let windUp = 0.12, flight = 0.13, windUpReach = 1.4
    /** How far a hit pushes the pile, and how much the sheets that meet squash (wider) and flatten. */
    static let push = 1.7, squash = 0.18, flatten = 0.3

    /** The symbol: top, middle, bottom. */
    static let symbol = [Sheet(offset: -symbolGap), Sheet(offset: 0), Sheet(offset: symbolGap)]

    /** Top, middle and bottom `time` seconds after the stacking began; `endedAfter` is when it ended. */
    static func sheets(after time: Double, endedAfter: Double? = nil) -> [Sheet] {
        if let endedAfter {
            let end = restAt(endedAfter)
            guard time >= end else { return sheets(after: time) }
            guard time - end < settle - 1e-9 else { return symbol }
            let left = 1 - spring(time - end)
            // The ring is faded out to the end, so that the last frame is the symbol exactly.
            let tail = 1 - (time - end) / settle
            return zip(sheets(after: end), symbol).map { from, to in
                Sheet(offset: to.offset + (from.offset - to.offset) * left * tail,
                      width: 1 + (from.width - 1) * tail * left, height: 1 + (from.height - 1) * tail * left)
            }
        }
        let t = max(time, 0).truncatingRemainder(dividingBy: cycle)
        // How far the pile is open: it springs open on the fourth beat and stays so into the next round; the very first
        // round springs open from the symbol.
        let open: Double
        if time < cycle, t < beat - windUp - flight {
            open = symbolGap + (openGap - symbolGap) * spring(t)
        } else if t >= openAt {
            open = stuckGap + (openGap - stuckGap) * spring(t - openAt)
        } else if t < beat {
            // Still ringing from the opening of the round before.
            open = stuckGap + (openGap - stuckGap) * spring(t + cycle - openAt)
        } else {
            open = openGap
        }
        var bottom = Sheet(offset: open), middle = Sheet(offset: 0), top = Sheet(offset: -open)
        // Each half of the pile: open until it is its turn, stuck from its beat to the opening.
        if t < openAt {
            bottom = snap(t, to: beat, from: open, side: 1)
            top = snap(t, to: 2 * beat, from: open, side: -1)
            // A breath in before the pile bursts open.
            let breath = 0.5 * sin(.pi * min(max((t - (openAt - 0.1)) / 0.2, 0), 0.5))
            bottom.offset -= breath
            top.offset += breath
        }
        // The hits: the pile gives way in the direction of the blow and springs back; who meets squashes.
        if t >= beat, t < openAt {
            let first = t - beat
            middle.offset -= push * ring(first)
            bottom.offset -= push * ring(first)
            squeeze(&middle, first)
            squeeze(&bottom, first)
        }
        if t >= 2 * beat, t < openAt {
            let second = t - 2 * beat
            top.offset += push * ring(second)
            middle.offset += push * ring(second)
            bottom.offset += push * ring(second)
            squeeze(&top, second)
            squeeze(&middle, second)
        }
        return [top, middle, bottom]
    }

    /**
     * When the icon may go back to the symbol after the stacking ended at `ended`: a pile half made is finished
     * first, both ticks (a wind-up that has only just begun springs back instead), so that the move never breaks off in the middle.
     */
    static func restAt(_ ended: Double) -> Double {
        let phase = max(ended, 0).truncatingRemainder(dividingBy: cycle), piled = 2 * beat + 0.15
        return phase > beat - flight && phase < piled ? ended - phase + piled : ended
    }

    /** The bottom (`side` 1) or top (-1) sheet on its way from open to stuck, meeting the pile at `contact`. */
    private static func snap(_ t: Double, to contact: Double, from open: Double, side: Double) -> Sheet {
        let start = contact - flight - windUp
        if t < start { return Sheet(offset: side * open) }
        if t < contact - flight {
            // Winds up away from where it is going, slow at both ends, flattening as it gathers itself.
            let p = (t - start) / windUp, eased = p * p * (3 - 2 * p)
            return Sheet(offset: side * (open + windUpReach * eased), width: 1 + 0.06 * eased, height: 1 - 0.1 * eased)
        }
        if t < contact {
            // Pulled in like a magnet: faster all the way, stretched along its path.
            let p = (t - contact + flight) / flight, fallen = p * p * p
            let from = open + windUpReach
            return Sheet(offset: side * (from + (stuckGap - from) * fallen), width: 1 - 0.1 * p, height: 1 + 0.25 * p)
        }
        return Sheet(offset: side * stuckGap)
    }

    private static func squeeze(_ sheet: inout Sheet, _ since: Double) {
        let k = exp(-since / 0.07) * cos(2 * .pi * since / 0.22)
        sheet.width *= 1 + squash * k
        sheet.height *= 1 - flatten * k
    }

    /** 0 to 1 as a spring goes: past it, back, and still. */
    private static func spring(_ t: Double) -> Double { 1 - exp(-t / 0.09) * cos(2 * .pi * t / 0.26) }
    /** A knock: out from rest and ringing back to it. */
    private static func ring(_ t: Double) -> Double { exp(-t / 0.08) * sin(2 * .pi * t / 0.22) }
}
