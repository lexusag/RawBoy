import Foundation

// Covers over the same thing made one, and moments with more covers than can be drawn. Pure.

extension VideoBodyPart {
    /** How much larger than its box a cover starts: that of a private part already has room for how a body turns. */
    var coverSize: Double { self == .face ? 1.4 : 1.2 }
}

/** A path to be covered, and what is on it. */
struct VideoCoverPath: Equatable, Sendable {
    var part: VideoBodyPart
    var track: VideoTrack
}

extension VideoCoverPath {
    /** How much of a path has to be hidden by another cover to need none of its own. */
    static let hidden = 0.9
    /** Seconds it has to be hidden for: a cover that goes for less would only flicker. */
    static let shortest = 0.5
    private static let moment = 0.002

    /**
     * [paths] with a single cover wherever two of the same part lie on one another: a tracker that went on by itself and came
     * back to where the part was found again, or somebody seen twice. A path only gives way to one that stays, is sure of
     * itself and hides nearly all of it, so whatever was covered still is. Those that aren't there at the same time become one, so
     * that there are as many as are needed at once. The ones that are covered longest come first.
     */
    static func tidied(_ paths: [VideoCoverPath]) -> [VideoCoverPath] {
        var kept: [VideoCoverPath] = []
        for var p in paths.sorted(by: { $0.shown > $1.shown }) {
            let longer = kept.filter { $0.part == p.part }
            if !longer.isEmpty { p.giveWay(to: longer) }
            kept.append(p)
        }
        return joined(kept)
    }

    /** Seconds with something to cover. */
    private var shown: Double { track.stretches.reduce(0) { $0 + $1[$1.endIndex - 1].t - $1[$1.startIndex].t } }

    private mutating func giveWay(to others: [VideoCoverPath]) {
        guard let first = track.points.first, let last = track.points.last else { return }
        func isHidden(_ p: VideoTrackPoint) -> Bool {
            others.contains { o in o.track.at(p.t).map { $0.sure >= min(p.sure, VideoTrack.unsure) && Self.hides($0, p, size: part.coverSize) } ?? false }
        }
        // The others may come and go between two points of this one.
        let turns = others.flatMap { $0.track.points.map(\.t) }.sorted()
        var next = 0
        var left: [ArraySlice<VideoTrackPoint>] = []
        for s in track.stretches {
            let under = s.map(isHidden)
            // Whether it is hidden from the point before to this one.
            var on = under
            for k in s.indices.dropFirst() where on[k - s.startIndex] {
                while next < turns.count, turns[next] <= s[k - 1].t { next += 1 }
                while next < turns.count, turns[next] < s[k].t {
                    if on[k - s.startIndex], let p = track.at(turns[next]), !isHidden(p) { on[k - s.startIndex] = false }
                    next += 1
                }
            }
            var from = s.startIndex, i = s.startIndex
            while i < s.endIndex {
                guard under[i - s.startIndex] else {
                    i += 1
                    continue
                }
                var a = i
                i += 1
                while i < s.endIndex, on[i - s.startIndex] { i += 1 }
                var b = i - 1
                if a == s.startIndex, b == s.endIndex - 1 {
                    from = s.endIndex
                    break
                }
                // One look longer on either side, so that nothing is open while the two part.
                if a > s.startIndex { a += 1 }
                if b < s.endIndex - 1 { b -= 1 }
                guard a <= b, s[b].t - s[a].t >= Self.shortest else { continue }
                if a > from { left.append(s[from..<a]) }
                from = b + 1
            }
            if from < s.endIndex { left.append(s[from..<s.endIndex]) }
        }
        track = VideoTrack(stretches: left, from: first, to: last)
    }

    /** Whether the cover of [a], [size] times its box, hides nearly all of what is in the box of [b]. */
    static func hides(_ a: VideoTrackPoint, _ b: VideoTrackPoint, size: Double) -> Bool {
        guard !a.isAbsent, !b.isAbsent else { return false }
        let rx = a.w * size / 2, ry = a.h * size / 2
        let inside = spots.filter { s in
            let x = (b.x + s.x * b.w / 2 - a.x) / rx, y = (b.y + s.y * b.h / 2 - a.y) / ry
            return x * x + y * y <= 1
        }
        return Double(inside.count) >= hidden * Double(spots.count)
    }

    /** Spots spread evenly over a round shape of radius 1. */
    private static let spots: [(x: Double, y: Double)] = (0..<60).map { i in
        let r = ((Double(i) + 0.5) / 60).squareRoot(), a = Double(i) * 2.399963
        return (r * cos(a), r * sin(a))
    }

    /** Paths of the same part that are never there together put into one. */
    private static func joined(_ paths: [VideoCoverPath]) -> [VideoCoverPath] {
        var lanes: [(path: VideoCoverPath, spans: [ClosedRange<Double>])] = []
        for p in paths.sorted(by: { ($0.track.present.first?.lowerBound ?? 0) < ($1.track.present.first?.lowerBound ?? 0) }) {
            let spans = p.track.present
            guard !spans.isEmpty else { continue }
            let k = lanes.firstIndex { l in
                // Room for the moment in which one goes and the other comes.
                l.path.part == p.part && !l.spans.contains { a in spans.contains { b in a.lowerBound <= b.upperBound + 3 * moment && b.lowerBound <= a.upperBound + 3 * moment } }
            }
            guard let k else {
                lanes.append((p, spans))
                continue
            }
            let mine = lanes[k].path.track
            var ends: [VideoTrackPoint] = [mine.points[0], mine.points[mine.points.count - 1], p.track.points[0], p.track.points[p.track.points.count - 1]]
            ends.sort { $0.t < $1.t }
            var all: [ArraySlice<VideoTrackPoint>] = mine.stretches + p.track.stretches
            all.sort { $0[$0.startIndex].t < $1[$1.startIndex].t }
            lanes[k].path.track = VideoTrack(stretches: all, from: ends[0], to: ends[3])
            lanes[k].spans += spans
        }
        return lanes.map(\.path).sorted { $0.shown > $1.shown }
    }
}

extension VideoTrack {
    /** Its points without the times when nothing is there: a list for each time that something is. */
    var stretches: [ArraySlice<VideoTrackPoint>] { points.split(whereSeparator: \.isAbsent) }

    /** When something is there. What is there at either end of the path is there before and after it too. */
    var present: [ClosedRange<Double>] {
        stretches.map { s in
            (s.startIndex == 0 ? -.infinity : s[s.startIndex].t)...(s.endIndex == points.count ? .infinity : s[s.endIndex - 1].t)
        }
    }

    /** A path that is there in [stretches] only, known from the point [from] to the point [to]. */
    fileprivate init(stretches: [ArraySlice<VideoTrackPoint>], from: VideoTrackPoint, to: VideoTrackPoint) {
        let moment = 0.002
        var out: [VideoTrackPoint] = []
        for s in stretches {
            let a = s[s.startIndex], b = s[s.endIndex - 1]
            if a.t > from.t {
                if out.isEmpty { out.append(.absent(a, at: from.t)) }
                if a.t - moment > out[out.count - 1].t { out.append(.absent(a, at: a.t - moment)) }
            }
            out += s
            if b.t < to.t { out.append(.absent(b, at: b.t + moment)) }
        }
        if let last = out.last, last.isAbsent, last.t < to.t { out.append(.absent(last, at: to.t)) }
        self.init(points: out.isEmpty ? [.absent(from, at: from.t)] : out)
    }
}

// MARK: Too many at once

extension VideoClip {
    /** The first source time between [from] and [to] with more covers on the picture than are drawn; nil when there is none. */
    func crowded(from: Double, to: Double) -> Double? {
        guard covers.count > VideoCover.most else { return nil }
        var steps: [(t: Double, by: Int)] = []
        for c in covers {
            for s in c.track.present where s.lowerBound <= to && s.upperBound >= from {
                steps.append((max(from, s.lowerBound), 1))
                steps.append((min(to, s.upperBound), -1))
            }
        }
        var n = 0
        // One that comes as another goes is there with it.
        for s in steps.sorted(by: { $0.t != $1.t ? $0.t < $1.t : $0.by > $1.by }) {
            n += s.by
            if n > VideoCover.most { return s.t }
        }
        return nil
    }
}

extension VideoProject {
    /** Where, between [from] and [to] on the timeline, a clip first has more covers at once than are drawn: something would be left open. */
    func crowdedCovers(from: Double = 0, to: Double = .infinity) -> [(clip: VideoClip, at: Double)] {
        guard coversShown else { return [] }
        let starts = starts
        let all = clips.indices.map { (clip: clips[$0], start: starts[$0]) } + overlays.filter { !$0.hidden && $0.light == nil }.map { (clip: $0.clip, start: $0.start) }
        return all.compactMap { c, start in
            guard !c.hidden, c.covers.count > VideoCover.most, start < to, start + c.duration > from else { return nil }
            let a = c.sourceTime(at: max(0, from - start)), b = c.sourceTime(at: min(c.duration, to - start))
            return c.crowded(from: min(a, b), to: max(a, b)).map { (c, start + c.offset(ofSource: $0)) }
        }.sorted { $0.at < $1.at }
    }
}
