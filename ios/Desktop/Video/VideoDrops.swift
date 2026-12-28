import Foundation

/** Frames missing between the recorded ones at [from] and [to] (seconds of the file): [missing] of them. */
struct VideoHole: Codable, Equatable, Sendable {
    var from: Double
    var to: Double
    var missing: Int

    /** The time from one frame to the next once the missing ones are there. */
    var step: Double { (to - from) / Double(missing + 1) }
    /** Where the missing frames belong. */
    var moments: [Double] { missing > 0 ? (1...missing).map { from + step * Double($0) } : [] }
}

/** The frames a camera left out of a file, or filled up by showing the last one again. */
struct VideoDrops: Codable, Equatable, Sendable {
    /** Two frames that should be the same one differ by a rounding; two different ones are at least four times as far apart (240 fps). */
    static let same = 1e-3
    /** Seconds a hole may last: too much happens in a longer one for made-up frames to be believed. */
    static let longest = 0.3
    /** How much less than the frames around it a repeated one changes, and how much more the one after it. */
    static let still = 0.15, jump = 1.25
    /** The least change from frame to frame ([VideoFrameBlender.change]) at which a repeated one can be told from a quiet scene. */
    static let moving = 0.002
    /** A file with less than this many seconds to patch is patched once for all its clips. */
    static let little = 30.0

    /** Seconds from one frame to the next, as a rule. */
    var step: Double
    var holes: [VideoHole] = []
    /** Holes longer than [longest], which stay as they are. */
    var long: [VideoHole] = []

    /**
     * What is missing among frames at [times]. [changes] says how much each differs from the one before it; without it
     * repeated frames aren't found. A repeated frame stands for a missing one only when the picture jumps after it: where a
     * film of 24 frames was stored as 30, some repeat too, but nothing is missing.
     */
    init(times: [Double], changes: [Double] = []) {
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 1e-6 }.sorted()
        // The middle one, unless so many are missing that it is a hole itself: then the lower quarter still tells.
        let middle = steps.isEmpty ? 0 : steps[steps.count / 2], quarter = steps.isEmpty ? 0 : steps[steps.count / 4]
        step = middle < 1.5 * quarter ? middle : quarter
        guard step > 0 else { return }
        var kept = [Bool](repeating: true, count: times.count)
        if changes.count == times.count {
            var i = 1
            while i < times.count {
                let usual = Self.usual(changes, around: i)
                guard usual >= Self.moving, changes[i] < Self.still * usual else {
                    i += 1
                    continue
                }
                var next = i + 1
                while next < times.count, changes[next] < Self.still * usual { next += 1 }
                if next < times.count, changes[next] >= Self.jump * usual { for k in i..<next { kept[k] = false } }
                i = next + 1
            }
        }
        var last: Double?
        for (t, k) in zip(times, kept) where k {
            defer { last = t }
            guard let a = last else { continue }
            let missing = Int(((t - a) / step).rounded()) - 1
            guard missing > 0, t - a >= 1.5 * step else { continue }
            let hole = VideoHole(from: a, to: t, missing: missing)
            if t - a <= Self.longest { holes.append(hole) } else { long.append(hole) }
        }
    }

    /** The middle one of the changes near [i], leaving out its own. */
    private static func usual(_ changes: [Double], around i: Int) -> Double {
        let near = (max(1, i - 6)...min(changes.count - 1, i + 6)).filter { $0 != i }.map { changes[$0] }.sorted()
        return near.isEmpty ? 0 : near[near.count / 2]
    }

    /** The holes that show when [a]..[b] of the file plays. */
    func holes(from a: Double, to b: Double) -> [VideoHole] { Self.inside(holes, a, b) }
    func long(from a: Double, to b: Double) -> [VideoHole] { Self.inside(long, a, b) }

    static func inside(_ all: [VideoHole], _ a: Double, _ b: Double) -> [VideoHole] {
        all.filter { $0.to > a + same && $0.from + $0.step < b - same }
    }

    /**
     * What to patch for a clip that plays [a]..[b] of a file of [length] seconds: all of the file when that is little, so
     * that no trim needs another copy, else the clip's part with [handle] more at both ends. Nil when nothing is missing there.
     */
    func wanted(from a: Double, to b: Double, length: Double, handle: Double) -> (from: Double, to: Double, holes: [VideoHole])? {
        guard !holes(from: a, to: b).isEmpty else { return nil }
        let seconds = VideoPatchCopy(path: "", from: 0, to: length, holes: holes).stretches.reduce(0) { $0 + $1.to - $1.from }
        if seconds <= Self.little { return (0, max(length, b), holes) }
        let from = max(0, a - handle), to = max(b, min(length, b + handle))
        return (from, to, holes(from: from, to: to))
    }

    /** What the panel says about a clip that plays [a]..[b]: [patched] = the new frames are there, nil when none are asked for. */
    func says(from a: Double, to b: Double, patched: Bool?, drawn: Bool) -> String {
        let here = holes(from: a, to: b), n = here.reduce(0) { $0 + $1.missing }, over = long(from: a, to: b).count
        func count(_ n: Int, _ one: String, _ more: String) -> String { "\(n) \(n == 1 ? one : more)" }
        let tooLong = over == 0 ? "" : " \(count(over, "longer gap stays", "longer gaps stay")) as recorded."
        guard n > 0 else { 
            return (patched == nil ? "Going by the frames' times, none are missing here. Switched on, frames that only repeat are looked for too."
                : "No frames are missing here.") + tooLong
        }
        let what = "\(count(n, "frame is", "frames are")) missing at \(count(here.count, "place", "places"))"
        switch patched {
        case nil: return what + ": the camera left \(n == 1 ? "it" : "them") out, and movement jerks there." + tooLong
        case false?: return what + ". New ones are being made." + tooLong
        case true?: return what + (drawn ? "; new ones are drawn there." : "; the frames on both sides are mixed there.") + tooLong
        }
    }
}

/**
 * A file with new frames for the [holes] in [from]..[to] of a clip's file. It holds only short stretches round them, at
 * their own times (less [start]), and the recorded frames at both ends of each, so that it doesn't matter to a rounding
 * where the timeline changes from one file to the other. All else plays from the recording.
 */
struct VideoPatchCopy: Codable, Equatable, Sendable {
    /** Holes nearer to each other than this many seconds share a stretch: changing files costs the player more than a few frames. */
    static let near = 0.5

    var path: String
    var from: Double
    var to: Double
    var holes: [VideoHole]

    struct Stretch: Equatable, Sendable {
        /** The recorded frames it begins and ends with. */
        var from: Double
        var to: Double
        /** Where the timeline changes to it and back: while both files show the same frame. */
        var enter: Double
        var leave: Double
    }

    var stretches: [Stretch] {
        var out: [Stretch] = []
        for h in holes {
            if let last = out.last, h.from - last.to < Self.near {
                out[out.count - 1].to = h.to
                out[out.count - 1].leave = h.to + h.step / 4
            } else {
                out.append(Stretch(from: h.from, to: h.to, enter: h.from + h.step / 2, leave: h.to + h.step / 4))
            }
        }
        return out
    }

    /** The file's time that is 0 in the copy. */
    var start: Double { holes.first?.from ?? 0 }

    /** Whether it has a frame for each of [wanted], which a clip playing [a]..[b] lacks. */
    func serves(_ a: Double, _ b: Double, _ wanted: [VideoHole]) -> Bool {
        from <= a + 1e-3 && b <= to + 1e-3 && wanted.allSatisfy(holes.contains)
    }

    /** [a]..[b] of the file in the pieces the timeline puts together, each from the recording or from the copy. */
    func pieces(from a: Double, to b: Double) -> [(from: Double, to: Double, patched: Bool)] {
        var out: [(from: Double, to: Double, patched: Bool)] = []
        var at = a
        // What is shorter than this goes to the next piece.
        let least = 1e-3
        for s in stretches where s.leave > a + least && s.enter < b - least {
            if s.enter - at >= least {
                out.append((at, s.enter, false))
                at = s.enter
            }
            let end = b - s.leave < least ? b : s.leave
            out.append((at, end, true))
            at = end
        }
        if b > at { out.append((at, b, false)) }
        return out
    }
}

extension VideoStabiliser {
    /** The same with the frames that fill [holes]: each is steadied by its place between the recorded ones round it. */
    func filled(_ holes: [VideoHole]) -> VideoStabiliser {
        guard !holes.isEmpty, x.count == times.count, y.count == times.count, turn.count == times.count else { return self }
        var out = self
        out.times = []
        out.x = []
        out.y = []
        out.turn = []
        var next = holes[...]
        for i in times.indices {
            let t = times[i]
            while let h = next.first, h.to < t - VideoDrops.same { next.removeFirst() }
            // A repeated frame isn't shown any more.
            if let h = next.first, t > h.from + VideoDrops.same, t < h.to - VideoDrops.same { continue }
            if let h = next.first, abs(h.to - t) < VideoDrops.same, let a = out.times.last, abs(a - h.from) < VideoDrops.same,
               let ax = out.x.last, let ay = out.y.last, let turned = out.turn.last {
                for m in h.moments {
                    let k = (m - h.from) / (h.to - h.from)
                    out.times.append(m)
                    out.x.append(ax + (x[i] - ax) * k)
                    out.y.append(ay + (y[i] - ay) * k)
                    out.turn.append(turned + (turn[i] - turned) * k)
                }
            }
            out.times.append(t)
            out.x.append(x[i])
            out.y.append(y[i])
            out.turn.append(turn[i])
        }
        return out
    }
}
