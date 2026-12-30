import Foundation

/**
 * Aligns the cuts of an existing timeline to the beats of a music track (pure Foundation, shared with Windows later).
 * Each cut between shown clips is moved to a nearby beat by trimming or extending the clip before it within its available
 * source material, never changing speed or clip order. Longer shots prefer 4/4 bar lines.
 */
enum VideoBeatAlign {
    /** One beat placed on the timeline, with whether it starts a 4/4 bar. */
    struct Beat: Equatable, Sendable {
        var time: Double
        var isBar: Bool
    }

    /** One cut that did not move during beat alignment, with why. */
    struct StayedCut: Equatable, Sendable {
        var cutIndex: Int
        var clipBefore: UUID
        var clipAfter: UUID
        var at: Double
        var reason: String
    }

    /** Outcome of aligning a project's cuts to one music track. */
    struct Result: Equatable, Sendable {
        /** The music track whose beats were used. */
        var song: UUID
        /** Cuts moved onto a beat. */
        var moved: Int
        /** Cuts already on a beat (left in place). */
        var alreadyAligned: Int
        /** Cuts that could not reach a nearby beat and stayed as they were. */
        var left: Int
        /** Largest cut move in seconds (0 when no cuts moved). */
        var largestMove: Double = 0
        /** Cuts that stayed unchanged, with whether each was already on a beat or could not reach one. */
        var stayed: [StayedCut] = []

        var totalCuts: Int { moved + alreadyAligned + left }

        /** A short status note describing what changed and how many cuts were left. */
        func summary(songName: String) -> String {
            guard totalCuts > 0 else { return "There are no cuts to align yet." }
            let leftNote = "\(left) \(left == 1 ? "cut" : "cuts") could not reach a beat and stayed as \(left == 1 ? "it was" : "they were")"
            if moved > 0 {
                let aligned = "Aligned \(moved) \(moved == 1 ? "cut" : "cuts") to the beat of \(songName)"
                return left == 0 ? "\(aligned)." : "\(aligned); \(leftNote)."
            }
            if left == 0 { return "Every cut is already on a beat of \(songName)." }
            if alreadyAligned > 0 { return "No more cuts could reach a beat of \(songName); \(leftNote)." }
            return "No cut could reach a beat of \(songName); \(leftNote)."
        }
    }

    /** A cut within this many seconds of a beat counts as already aligned and is left alone. */
    static let onBeatTolerance = 1e-3
    /** Shots at least this many beats long prefer a 4/4 bar line over a closer off-bar beat. */
    static let longShotBeats = 3.5
    /** Maximum distance, in beat periods, a cut moves to reach any beat. */
    static let nearbyBeats = 1.0
    /** Maximum distance, in beat periods, a long shot reaches for a bar line. */
    static let barPreferenceBeats = 0.75
    /** Shortest beat fraction a shot may be shrunk to (capped by half the shot's original length, never under minimumClip). */
    static let minimumShotBeats = 0.25
    /** Shortest playable audio span (matches VideoTimeline.build). */
    static let minimumAudioUsed = 0.05

    /**
     * Picks the music track to align to: [selected] when it names a non-voice track in [project], otherwise the non-voice
     * track covering the most timeline time (breaking ties by longer used source material, then track order).
     * Voice-overs are ignored. Returns nil when there is no music track.
     */
    static func chooseSong(
        in project: VideoProject,
        selected: UUID? = nil,
        fileDuration: (VideoAudio) -> Double
    ) -> VideoAudio? {
        let music = project.audio.filter { !$0.isVoice }
        guard !music.isEmpty else { return nil }
        if let selected, let chosen = music.first(where: { $0.id == selected }) {
            return chosen
        }
        let total = project.duration
        func metrics(_ a: VideoAudio) -> (coverage: Double, used: Double) {
            let used = a.used(of: fileDuration(a))
            guard used > minimumAudioUsed else { return (0, used) }
            let left = max(0, total - a.start)
            return (a.loop ? left : min(left, used), used)
        }
        var best = music[0]
        var bestM = metrics(best)
        for candidate in music.dropFirst() {
            let m = metrics(candidate)
            if m.coverage > bestM.coverage + 1e-6
                || (abs(m.coverage - bestM.coverage) <= 1e-6 && m.used > bestM.used + 1e-6)
            {
                best = candidate
                bestM = m
            }
        }
        return best
    }

    /** Seconds per beat from [grid], falling back to the median beat interval when [bpm] is not positive. */
    static func beatPeriod(of grid: BeatGrid) -> Double? {
        if grid.bpm > 0, grid.bpm.isFinite { return 60.0 / grid.bpm }
        guard grid.beats.count >= 2 else { return nil }
        let intervals = zip(grid.beats, grid.beats.dropFirst()).map { $1 - $0 }.filter { $0 > 1e-4 }.sorted()
        guard !intervals.isEmpty else { return nil }
        return intervals[intervals.count / 2]
    }

    /**
     * Maps [grid] onto the timeline for [audio], accounting for its start on the timeline, source trim ([sourceIn] and
     * [length] clamped to [fileDuration]), and looping up to [horizon]. [VideoAudio] always plays at 1x speed.
     */
    static func timelineBeats(
        for audio: VideoAudio,
        grid: BeatGrid,
        fileDuration: Double,
        until horizon: Double
    ) -> [Beat] {
        guard !audio.isVoice, !grid.beats.isEmpty else { return [] }
        let used = audio.used(of: fileDuration)
        guard used > minimumAudioUsed, horizon > audio.start else { return [] }
        let startIn = audio.sourceIn
        let endIn = startIn + used
        var base: [(offset: Double, isBar: Bool)] = []
        for (i, t) in grid.beats.enumerated() {
            if t < startIn - 1e-6 || t >= endIn - 1e-6 { continue }
            let isBar = (((i - grid.downbeat) % 4) + 4) % 4 == 0
            base.append((max(0, t - startIn), isBar))
        }
        guard !base.isEmpty else { return [] }
        base.sort { $0.offset < $1.offset }

        var out: [Beat] = []
        var passStart = audio.start
        repeat {
            for b in base {
                let t = passStart + b.offset
                if t > horizon + 1e-6 { break }
                if t < -1e-6 { continue }
                let clamped = max(0, t)
                if let last = out.last, abs(clamped - last.time) <= 1e-4 {
                    if b.isBar { out[out.count - 1].isBar = true }
                } else {
                    out.append(Beat(time: clamped, isBar: b.isBar))
                }
            }
            passStart += used
        } while audio.loop && passStart <= horizon + 1e-6
        return out
    }

    /**
     * Maps [grid] onto the timeline across every non-voice piece in [pieces] (for instance a song split into several
     * items), merged and sorted with near-duplicate beats collapsed.
     */
    static func timelineBeats(
        for pieces: [VideoAudio],
        grid: BeatGrid,
        fileDuration: Double,
        until horizon: Double
    ) -> [Beat] {
        var all = pieces.flatMap { timelineBeats(for: $0, grid: grid, fileDuration: fileDuration, until: horizon) }
        all.sort { $0.time < $1.time }
        var out: [Beat] = []
        for b in all {
            if let last = out.last, abs(b.time - last.time) <= 1e-4 {
                if b.isBar { out[out.count - 1].isBar = true }
            } else {
                out.append(b)
            }
        }
        return out
    }

    /**
     * Moves each cut between shown clips in [project] to a beat near the cut's original time (across all pieces of
     * [song]'s file), in timeline order.
     *
     * The moment of a transition is its midpoint (`starts[curr] + overlap(curr) / 2`), matching where the transition sits
     * on screen and how [MontagePlanner] places cuts. Each cut is adjusted by trimming or extending the clip before it
     * within its allowed source material (for clips with covers, never past the span their covers were tracked or searched
     * over; photos and freeze frames resize freely), keeping clip order, clip speeds, a sensible minimum shot length, and
     * existing transition overlaps intact. Titles, overlays, markers and voice-overs follow via
     * [VideoProject.carry(from:keepingAudio:)], while all music (non-voice) tracks stay pinned so split songs never shift.
     */
    @discardableResult
    static func align(
        _ project: inout VideoProject,
        song: VideoAudio,
        grid: BeatGrid,
        fileDuration: Double
    ) -> Result {
        let shownIndices = project.clips.indices.filter { !project.clips[$0].hidden }
        guard shownIndices.count >= 2 else {
            return Result(song: song.id, moved: 0, alreadyAligned: 0, left: 0)
        }
        let totalCuts = shownIndices.count - 1
        func allStayed(_ reason: String) -> [StayedCut] {
            let s = project.starts
            return (0..<totalCuts).map { k in
                let prevIdx = shownIndices[k], currIdx = shownIndices[k + 1]
                return StayedCut(
                    cutIndex: k,
                    clipBefore: project.clips[prevIdx].id,
                    clipAfter: project.clips[currIdx].id,
                    at: s[currIdx] + project.overlap(currIdx) / 2,
                    reason: reason
                )
            }
        }
        guard let period = beatPeriod(of: grid) else {
            return Result(song: song.id, moved: 0, alreadyAligned: 0, left: totalCuts, largestMove: 0, stayed: allStayed("cannot_reach_beat"))
        }
        let horizon = project.duration + Double(shownIndices.count + 2) * period
        let pieces = project.audio.filter { !$0.isVoice && $0.path == song.path }
        let beats = timelineBeats(for: pieces.isEmpty ? [song] : pieces, grid: grid, fileDuration: fileDuration, until: horizon)
        guard !beats.isEmpty else {
            return Result(song: song.id, moved: 0, alreadyAligned: 0, left: totalCuts, largestMove: 0, stayed: allStayed("cannot_reach_beat"))
        }

        let before = project
        let origStarts = before.starts
        let origCuts = (0..<totalCuts).map { k -> Double in
            let currIdx = shownIndices[k + 1]
            return origStarts[currIdx] + before.overlap(currIdx) / 2
        }
        let minClip = project.minimumClip
        let maxShift = nearbyBeats * period
        let barReach = barPreferenceBeats * period
        let longShot = longShotBeats * period

        var moved = 0
        var alreadyAligned = 0
        var left = 0
        var largestMove = 0.0
        var stayed: [StayedCut] = []
        var prevPrevEnd = 0.0

        for k in 0..<totalCuts {
            let prevIdx = shownIndices[k]
            let currIdx = shownIndices[k + 1]
            let prev = project.clips[prevIdx]
            let curr = project.clips[currIdx]
            let origCutTime = origCuts[k]
            let origShotLength = origCutTime - (k == 0 ? 0 : origCuts[k - 1])
            let origDuration = before.clips[prevIdx].duration

            let prevStart: Double
            let prevCapFromEarlier: Double
            let prevOverlapLockedBySelf: Bool
            if k == 0 {
                prevStart = 0
                prevCapFromEarlier = 0
                prevOverlapLockedBySelf = false
            } else {
                let prevPrev = project.clips[shownIndices[k - 1]]
                let prevTrans = transitionDuration(of: prev)
                prevCapFromEarlier = min(prevTrans, 0.5 * prevPrev.duration)
                let prevOverlap = min(prevCapFromEarlier, 0.5 * prev.duration)
                prevStart = max(0, prevPrevEnd - prevOverlap)
                // If prev's own length caps its incoming overlap, changing prev's length would shift the previous cut.
                prevOverlapLockedBySelf = prevTrans > 0 && prev.duration < 2 * prevCapFromEarlier - 1e-9
            }

            let currTrans = transitionDuration(of: curr)
            let currCapFromNext = min(currTrans, 0.5 * curr.duration)
            let currOverlap = min(currCapFromNext, 0.5 * prev.duration)
            let cutTime = prevStart + prev.duration - currOverlap / 2

            if abs(cutTime - origCutTime) <= onBeatTolerance,
               beats.contains(where: { abs($0.time - cutTime) <= onBeatTolerance }) {
                alreadyAligned += 1
                stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "already_on_beat"))
                prevPrevEnd = prevStart + prev.duration
                continue
            }

            if prevOverlapLockedBySelf {
                if beats.contains(where: { abs($0.time - cutTime) <= onBeatTolerance }) {
                    alreadyAligned += 1
                    stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "already_on_beat"))
                } else {
                    left += 1
                    stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "cannot_reach_beat"))
                }
                prevPrevEnd = prevStart + prev.duration
                continue
            }

            let minShot = min(minimumShotBeats * period, 0.5 * origDuration)
            let minDur = max(minClip, 2 * prevCapFromEarlier, minShot)
            let maxDur = maximumDuration(of: prev)
            let preferBar = origShotLength >= longShot - 1e-9

            let candidates: [(beat: Beat, duration: Double, distance: Double)] = beats.compactMap { beat in
                let dist = abs(beat.time - origCutTime)
                guard dist <= maxShift + 1e-9 else { return nil }
                guard let req = requiredDuration(forCutAt: beat.time, prevStart: prevStart, nextCap: currCapFromNext) else { return nil }
                guard req >= minDur - 1e-9, req <= maxDur + 1e-9 else { return nil }
                return (beat, min(maxDur, max(minDur, req)), dist)
            }

            guard !candidates.isEmpty else {
                if beats.contains(where: { abs($0.time - cutTime) <= onBeatTolerance }) {
                    alreadyAligned += 1
                    stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "already_on_beat"))
                } else {
                    left += 1
                    stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "cannot_reach_beat"))
                }
                prevPrevEnd = prevStart + prev.duration
                continue
            }

            let barCandidates = preferBar ? candidates.filter { $0.beat.isBar && $0.distance <= barReach + 1e-9 } : []
            let pool = barCandidates.isEmpty ? candidates : barCandidates
            let chosen = pool.min { a, b in
                if abs(a.distance - b.distance) > 1e-6 { return a.distance < b.distance }
                if a.beat.isBar != b.beat.isBar { return a.beat.isBar }
                return a.beat.time < b.beat.time
            }!

            if abs(chosen.beat.time - cutTime) <= onBeatTolerance {
                alreadyAligned += 1
                stayed.append(StayedCut(cutIndex: k, clipBefore: prev.id, clipAfter: curr.id, at: cutTime, reason: "already_on_beat"))
                prevPrevEnd = prevStart + prev.duration
                continue
            }

            setDuration(&project.clips[prevIdx], to: chosen.duration)
            moved += 1
            largestMove = max(largestMove, abs(chosen.beat.time - cutTime))
            prevPrevEnd = prevStart + project.clips[prevIdx].duration
        }

        if moved > 0 {
            let musicIDs = Set(project.audio.filter { !$0.isVoice }.map(\.id))
            project.carry(from: before, keepingAudio: musicIDs)
        }
        return Result(song: song.id, moved: moved, alreadyAligned: alreadyAligned, left: left, largestMove: largestMove, stayed: stayed)
    }

    // MARK: Helpers

    private static func transitionDuration(of clip: VideoClip) -> Double {
        guard let t = clip.transition, t.kind != .cut else { return 0 }
        return max(0, t.duration)
    }

    /**
     * The duration of the clip before a cut needed for the cut's midpoint (`prevStart + D - min(nextCap, D/2) / 2`)
     * to sit at [cutTime], or nil when [cutTime] is not after [prevStart].
     */
    private static func requiredDuration(forCutAt cutTime: Double, prevStart: Double, nextCap: Double) -> Double? {
        let u = cutTime - prevStart
        guard u > 0 else { return nil }
        if u >= 1.5 * nextCap {
            return u + 0.5 * nextCap
        }
        return u / 0.75
    }

    /**
     * Allowed `[minIn, maxOut]` source span when extending [clip]. For a video clip with covers, never extends past
     * the span each cover was tracked or searched over (while still allowing trims within the clip's current span).
     */
    private static func sourceBounds(of clip: VideoClip) -> (minIn: Double, maxOut: Double) {
        let limit = clip.sourceDuration > 0 ? clip.sourceDuration : max(clip.sourceOut, clip.sourceIn)
        guard let span = clip.coveredSourceSpan() else { return (0, limit) }
        return (min(clip.sourceIn, span.from), max(clip.sourceOut, span.to))
    }

    /** Maximum timeline duration [clip] can reach without changing speed or going past its allowed source bounds. */
    private static func maximumDuration(of clip: VideoClip) -> Double {
        if clip.hold != nil || clip.isPhoto { return .infinity }
        let bounds = sourceBounds(of: clip)
        guard bounds.maxOut > bounds.minIn else { return 0 }
        return duration(of: clip, from: bounds.minIn, to: bounds.maxOut)
    }

    private static func duration(of clip: VideoClip, from a: Double, to b: Double) -> Double {
        var c = clip
        c.sourceIn = a
        c.sourceOut = b
        return c.duration
    }

    /**
     * Adjusts [clip]'s length to [target] seconds without changing its speed or ramp: photos and freeze frames resize
     * freely; video clips trim or extend [sourceOut] first and pull [sourceIn] earlier only when [sourceOut] reaches
     * the upper bound of [sourceBounds].
     */
    private static func setDuration(_ clip: inout VideoClip, to target: Double) {
        if clip.hold != nil {
            clip.hold = target
            return
        }
        if clip.isPhoto {
            clip.sourceOut = clip.sourceIn + target * max(0.05, clip.speed)
            return
        }
        let bounds = sourceBounds(of: clip)
        let loLimit = bounds.minIn
        let hiLimit = bounds.maxOut
        if clip.ramp == nil {
            let speed = max(0.05, clip.speed)
            let needed = target * speed
            if clip.sourceIn + needed <= hiLimit + 1e-12 {
                clip.sourceOut = min(hiLimit, clip.sourceIn + needed)
            } else {
                clip.sourceOut = hiLimit
                clip.sourceIn = max(loLimit, hiLimit - needed)
            }
            return
        }
        let tailMax = duration(of: clip, from: clip.sourceIn, to: hiLimit)
        if target <= tailMax + 1e-9 {
            var lo = clip.sourceIn
            var hi = hiLimit
            for _ in 0..<52 {
                let mid = 0.5 * (lo + hi)
                if duration(of: clip, from: clip.sourceIn, to: mid) < target { lo = mid } else { hi = mid }
            }
            clip.sourceOut = 0.5 * (lo + hi)
        } else {
            clip.sourceOut = hiLimit
            var lo = loLimit
            var hi = clip.sourceIn
            for _ in 0..<52 {
                let mid = 0.5 * (lo + hi)
                if duration(of: clip, from: mid, to: hiLimit) > target { lo = mid } else { hi = mid }
            }
            clip.sourceIn = 0.5 * (lo + hi)
        }
    }
}
