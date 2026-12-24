import Foundation

// Auto montage (Video mode's New Montage…): a Swift port of the web Montage page's planner (`web/src/montage/beats.ts`,
// `plan.ts`, `motion.ts`, `timing.ts`; keep in step, the tests in `VideoEditorTests` are the web's). Pure Foundation, so
// it runs in the engine's macOS tests. The result is an ordinary timeline ([MontagePlanner.project]): every cut, move and
// transition can be edited afterwards like any other clip.

/** Beats of a music file: tempo, beat times (seconds, ascending) and which beat (0..3) is the first downbeat. */
struct BeatGrid: Equatable, Sendable {
    var bpm: Double
    var beats: [Double]
    var downbeat: Int
}

/**
 * Beat tracking on decoded PCM (web `beats.ts`): onset strength in two bands, tempo by a comb over the onset
 * autocorrelation with a prior around 120 BPM, beats by dynamic programming (Ellis 2007), 4/4 bars with the downbeat on
 * the loudest beat phase.
 */
enum MontageBeats {
    /** Samples per onset frame at 44.1/48 kHz: ~11 ms. */
    static let hop = 512

    /** Mono mix of [channels]. */
    static func mono(_ channels: [[Float]]) -> [Float] {
        guard let first = channels.first else { return [] }
        if channels.count == 1 { return first }
        var out = [Float](repeating: 0, count: first.count)
        let k = Float(channels.count)
        for c in channels { for i in 0..<min(c.count, out.count) { out[i] += c[i] / k } }
        return out
    }

    /** Onset strength per hop of [hop] samples. */
    static func onsetEnvelope(_ x: [Float]) -> [Float] {
        let frames = x.count / hop
        guard frames > 0 else { return [] }
        var full = [Float](repeating: 0, count: frames)
        var high = [Float](repeating: 0, count: frames)
        var prev: Float = 0
        for f in 0..<frames {
            var e: Double = 0, h: Double = 0
            for i in (f * hop)..<(f * hop + hop) {
                let v = x[i]
                let d = v - prev  // first difference: a gentle high-pass
                prev = v
                e += Double(v * v)
                h += Double(d * d)
            }
            full[f] = Float(e / Double(hop))
            high[f] = Float(h / Double(hop))
        }
        // Log energy above a floor at a fraction of the band's mean (a quiet band's every tick would rise like a kick).
        func logged(_ band: [Float]) -> [Float] {
            var mean: Double = 0
            for v in band { mean += Double(v) }
            let floor = 0.05 * mean / Double(max(1, band.count)) + 1e-9
            return band.map { Float(log(floor + Double($0))) }
        }
        let lf = logged(full), lh = logged(high)
        var env = [Float](repeating: 0, count: frames)
        // The high band counts half: hi-hats tick between the beats, kicks and snares sit on them.
        for f in 1..<max(1, frames) {
            env[f] = max(0, lf[f] - lf[f - 1]) + 0.5 * max(0, lh[f] - lh[f - 1])
        }
        // Remove a slow local mean so loud passages don't dominate, then normalise.
        let w = 16
        var out = [Float](repeating: 0, count: frames)
        var sum: Double = 0
        for f in 0..<frames {
            sum += Double(env[f])
            if f >= 2 * w + 1 { sum -= Double(env[f - 2 * w - 1]) }
            let c = f - w
            if c >= 0 { out[c] = Float(max(0, Double(env[c]) - sum / Double(min(f + 1, 2 * w + 1)))) }
        }
        var sd: Double = 0
        for v in out { sd += Double(v * v) }
        sd = (sd / Double(max(1, frames))).squareRoot()
        if sd == 0 || !sd.isFinite { sd = 1 }
        return out.map { Float(Double($0) / sd) }
    }

    /** Tempo in frames per beat (fractional) from [raw], by autocorrelation with a prior around 120 BPM. */
    static func tempoPeriod(_ raw: [Float], frameRate: Double) -> Double {
        let n = raw.count
        func at(_ a: [Float], _ i: Int) -> Double { i >= 0 && i < a.count ? Double(a[i]) : 0 }
        // Onsets are one-frame spikes and a beat is rarely a whole number of frames: smoothed first.
        let k: [Double] = [1, 2, 3, 2, 1]
        var env = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var s = 0.0
            for j in -2...2 { s += at(raw, i + j) * k[j + 2] }
            env[i] = Float(s / 9)
        }
        let minLag = Int((frameRate * 60 / 180).rounded(.down))
        let maxLag = Int((frameRate * 60 / 60).rounded(.up))
        var ac = [Float](repeating: 0, count: 4 * maxLag + 2)
        var lag = max(1, minLag - 1)
        while lag < ac.count && lag < env.count {
            var s = 0.0
            for i in lag..<env.count { s += Double(env[i]) * Double(env[i - lag]) }
            ac[lag] = Float(s / Double(max(1, env.count - lag)))
            lag += 1
        }
        // Lags in quarter frames: an integer lag's error grows with each multiple the comb looks at.
        func acAt(_ l: Double) -> Double {
            let i = Int(l.rounded(.down)), f = l - Double(i)
            return at(ac, i) * (1 - f) + at(ac, i + 1) * f
        }
        // A beat period also correlates at its multiples (and a wrong one, like 1.5 beats, only at some): a comb.
        func comb(_ lag: Double) -> Double {
            var c = 0.0
            for m in 1...4 { c += acAt(Double(m) * lag) / Double(m) }
            return c
        }
        // The finest strong period first, then the beat is it times a power of two (4/4), the one nearest 120 BPM.
        let fineMin = max(1, Int((frameRate * 60 / 320).rounded(.down)))
        var maxScore = 0.0
        var scores: [(Double, Double)] = []
        var l = Double(fineMin)
        while l <= Double(maxLag) {
            let c = comb(l)
            scores.append((l, c))
            maxScore = max(maxScore, c)
            l += 0.25
        }
        // Silence (or a clip too short to correlate): no tempo to find, so a plain 120 BPM.
        guard maxScore > 0 else { return 60 * frameRate / 120 }
        var fine = Double(maxLag)
        for i in scores.indices {
            let c = scores[i].1
            let before = i > 0 ? scores[i - 1].1 : 0
            let after = i + 1 < scores.count ? scores[i + 1].1 : 0
            if c >= before && c >= after && c >= 0.8 * maxScore {
                fine = scores[i].0
                break
            }
        }
        var best = fine, bestScore = -Double.infinity
        var m = fine
        while m <= Double(maxLag) * 1.01 {
            defer { m *= 2 }
            if m < Double(minLag) { continue }
            // Settle on the comb's peak near this multiple.
            var peak = m, pc = comb(m)
            var d = -1.0
            while d <= 1 {
                let c = comb(m + d)
                if c > pc { pc = c; peak = m + d }
                d += 0.25
            }
            let bpm = 60 * frameRate / peak
            let prior = exp(-0.5 * pow(log2(bpm / 120) / 0.7, 2))
            if pc * prior > bestScore { bestScore = pc * prior; best = peak }
        }
        return best
    }

    /** Beat frames by dynamic programming over [env] at [period] frames per beat. */
    static func trackBeats(_ env: [Float], period: Double, tightness: Double = 100) -> [Int] {
        let n = env.count
        guard n > 0 else { return [] }
        var score = [Float](repeating: 0, count: n)
        var back = [Int](repeating: -1, count: n)
        let lo = Int((period / 2).rounded()), hi = Int((period * 2).rounded())
        for t in 0..<n {
            var best = 0.0, from = -1
            var tau = t - hi
            while tau <= t - lo {
                if tau >= 0 {
                    let l = log(Double(t - tau) / period)
                    let s = Double(score[tau]) - tightness * l * l
                    if from < 0 || s > best { best = s; from = tau }
                }
                tau += 1
            }
            score[t] = Float(Double(env[t]) + (from >= 0 ? max(0, best) : 0))
            back[t] = from >= 0 && best > 0 ? from : -1
        }
        // Best end within the last period, then trace back.
        var end = n - 1
        for t in max(0, n - Int(period.rounded(.up)))..<n where score[t] > score[end] { end = t }
        var beats: [Int] = []
        var t = end
        while t >= 0 {
            beats.append(t)
            if back[t] < 0 { break }
            t = back[t]
        }
        return beats.reversed()
    }

    /** Fills gaps the tracker left (quiet intro or outro) with beats at [period], within [0, frames). */
    static func fillGrid(_ beats: [Double], period: Double, frames: Int) -> [Double] {
        let total = Double(frames)
        guard let first = beats.first else {
            var out: [Double] = []
            var t = 0.0
            while t < total { out.append(t); t += period }
            return out
        }
        var head: [Double] = []
        var t = first - period
        while t >= 0 { head.insert(t, at: 0); t -= period }
        var out = head
        for i in beats.indices {
            out.append(beats[i])
            let next = i + 1 < beats.count ? beats[i + 1] : total
            // A gap of 1.5 periods or more lost beats in a quiet stretch.
            var u = beats[i] + period
            while next - u > period * 0.5 && u < total { out.append(u); u += period }
        }
        return out
    }

    /** Which of the 4 beat phases starts the bar: the one with the most onset energy. */
    static func downbeatPhase(_ env: [Float], _ beatFrames: [Double]) -> Int {
        var sums = [0.0, 0.0, 0.0, 0.0]
        for (i, f) in beatFrames.enumerated() {
            let k = Int(f.rounded())
            var m = 0.0
            for d in -2...2 { let j = k + d; if j >= 0 && j < env.count { m = max(m, Double(env[j])) } }
            sums[i % 4] += m
        }
        var best = 0
        for p in 1..<4 where sums[p] > sums[best] { best = p }
        return best
    }

    /** Tracks the beats of [channels] (PCM at [sampleRate]). */
    static func detect(_ channels: [[Float]], sampleRate: Double) -> BeatGrid {
        let env = onsetEnvelope(mono(channels))
        let frameRate = sampleRate / Double(hop)
        let period = tempoPeriod(env, frameRate: frameRate)
        let frames = fillGrid(trackBeats(env, period: period).map(Double.init), period: period, frames: env.count)
        return BeatGrid(bpm: 60 * frameRate / period,
                        beats: frames.map { ($0 * Double(hop) + Double(hop) / 2) / sampleRate },
                        downbeat: downbeatPhase(env, frames))
    }

    /** A steady grid at [bpm] from [offset] seconds to [duration], for montages without music. */
    static func steady(bpm: Double, duration: Double, offset: Double = 0) -> BeatGrid {
        var beats: [Double] = []
        var t = offset
        while t < duration { beats.append(t); t += 60 / bpm }
        return BeatGrid(bpm: bpm, beats: beats, downbeat: 0)
    }
}

/** How quickly the montage cuts. */
enum MontagePace: String, Codable, CaseIterable, Sendable {
    case fast, medium, slow

    var label: String { rawValue.capitalized }
    /** How long a photo stays, roughly; clips get twice that (as long as they last). */
    var seconds: Double {
        switch self {
        case .fast: 1.2
        case .medium: 2.2
        case .slow: 3.6
        }
    }
}

/** Which transitions the planner uses. */
enum MontageStyle: String, Codable, CaseIterable, Sendable {
    case cuts, smooth, mixed

    var label: String {
        switch self {
        case .cuts: "Cuts on the beat"
        case .smooth: "Crossfades"
        case .mixed: "Mixed"
        }
    }
}

/** A photo or clip to lay out, upright size in pixels. */
struct MontageItem: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case photo, clip }
    enum Move: Equatable, Sendable { case moveIn, moveOut, still }

    var kind: Kind
    var width: Double
    var height: Double
    /** A clip's length in seconds. */
    var duration: Double?
    /** Beats this shot lasts (clips: at most); nil = the planner decides. */
    var beats: Int?
    /** The transition into this shot; nil = the style decides. */
    var transition: VideoTransitionKind?
    /** Photos: where the subject is (fractions) and whether the move goes towards it. */
    var focus: (x: Double, y: Double)?
    var move: Move?

    init(kind: Kind, width: Double, height: Double, duration: Double? = nil) {
        self.kind = kind
        self.width = width
        self.height = height
        self.duration = duration
    }

    static func == (a: MontageItem, b: MontageItem) -> Bool {
        a.kind == b.kind && a.width == b.width && a.height == b.height && a.duration == b.duration && a.beats == b.beats
            && a.transition == b.transition && a.focus?.x == b.focus?.x && a.focus?.y == b.focus?.y && a.move == b.move
    }
}

/** One shot of the plan: when it shows (overlapping its neighbours by their transitions) and how. */
struct MontageSegment: Equatable, Sendable {
    var item: Int
    var start: Double
    var end: Double
    var transition: VideoTransition
    /** Photos: the Ken Burns move. */
    var motion: VideoMotion?
    /** Clips: the second of the clip shown at [start]. */
    var clipFrom: Double?
}

struct MontagePlan: Equatable, Sendable {
    var segments: [MontageSegment]
    var duration: Double
    var fadeIn: Double
    var fadeOut: Double
    var width: Double
    var height: Double
}

enum MontagePlanner {
    /** A clip shows for at most this long. */
    static let maxClipSeconds = 8.0
    /** How far a move zooms: the tight end shows 1 / zoom of the loose end's width. */
    static let zoom = 1.15

    /** Beats per photo: the power of two nearest the pace's length at this tempo. */
    static func beatsPerShot(bpm: Double, pace: MontagePace) -> Int {
        let want = pace.seconds / (60 / bpm)
        var best = 1
        for n in [1, 2, 4, 8] where abs(log2(Double(n) / want)) < abs(log2(Double(best) / want)) { best = n }
        return best
    }

    /** Small seeded generator (mulberry32), so a montage comes out the same each time for the same seed. */
    static func rng(_ seed: UInt32) -> () -> Double {
        var a = seed
        return {
            a = a &+ 0x6d2b_79f5
            var t = a
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4_294_967_296
        }
    }

    /** The beat at index [i], continuing the grid at its tempo past its end. */
    static func beatAt(_ grid: BeatGrid, _ i: Int) -> Double {
        let b = grid.beats
        if i < b.count { return b[i] }
        return (b.last ?? 0) + Double(i - b.count + 1) * (60 / grid.bpm)
    }

    /**
     * Plans the montage of [items], in the order given, on [grid]: the first cut on the first beat after the first
     * shot's length, every later cut on a beat, shots of 4 beats or more starting on a bar line.
     */
    static func plan(_ items: [MontageItem], grid: BeatGrid, pace: MontagePace, style: MontageStyle, width: Double,
                     height: Double, seed: UInt32 = 1, minFirst: Double = 0) -> MontagePlan {
        let random = rng(seed)
        let beat = 60 / grid.bpm
        let perPhoto = beatsPerShot(bpm: grid.bpm, pace: pace)
        let fadeIn = min(1, beat * 2)
        let fadeOut = min(2, beat * 4)
        var segments: [MontageSegment] = []
        var cutLengths: [Double] = []
        var startBeat = 0
        var time = 0.0
        func bar(_ e: Int) -> Int { (((e - grid.downbeat) % 4) + 4) % 4 }
        func endOf(_ i: Int, _ n: Int, _ alignBars: Bool) -> Int {
            if i == 0 {
                var e = 0
                while beatAt(grid, e) < max(Double(n) * beat * 0.75, minFirst) { e += 1 }
                if alignBars && n >= 4 { while bar(e) != 0 { e += 1 } }
                return e
            }
            var e = startBeat + n
            if alignBars && n >= 4 {
                let off = bar(e)
                if off != 0 { e += 4 - off }
            }
            return e
        }
        for i in items.indices {
            let it = items[i]
            var n = it.beats ?? perPhoto
            var endBeat: Int
            if it.kind == .clip {
                // A clip must last its whole visible span, transitions either side and the closing fade included.
                let dur = min(maxClipSeconds, it.duration ?? maxClipSeconds)
                let room = (dur - (i == items.count - 1 ? fadeOut : 0)) / (style == .cuts ? 1 : 1.5)
                n = it.beats ?? perPhoto * 2
                func fits(_ e: Int) -> Bool { beatAt(grid, e) - time <= room + 1e-9 }
                endBeat = endOf(i, n, true)
                while !fits(endBeat) && n > 1 {
                    endBeat = endOf(i, n, false)  // bar lines are a nicety: drop them before the length
                    if fits(endBeat) { break }
                    n = (n + 1) / 2
                    endBeat = endOf(i, n, true)
                }
            } else {
                endBeat = endOf(i, n, true)
            }
            let cutIn = time
            let cutOut = beatAt(grid, endBeat)
            cutLengths.append(cutOut - cutIn)
            var transition = VideoTransition(kind: .cut, duration: 0)
            if i > 0 {
                transition = it.transition.map { transitionOf($0, beats: n, beat: beat) }
                    ?? chooseTransition(style, i, n, beat, random)
                // At most half the shorter of the two shots, so no more than two shots ever show at once.
                transition.duration = min(transition.duration, 0.5 * min(cutLengths[i - 1], cutLengths[i]))
            }
            let start = max(0, cutIn - transition.duration / 2)
            if i > 0 { segments[i - 1].end = max(segments[i - 1].end, cutIn + transition.duration / 2) }
            segments.append(MontageSegment(item: i, start: start, end: cutOut, transition: transition))
            time = cutOut
            startBeat = endBeat
        }
        if !segments.isEmpty { segments[segments.count - 1].end += fadeOut }
        for k in segments.indices {
            let it = items[segments[k].item]
            if it.kind == .photo {
                if it.focus != nil || it.move != nil {
                    let f = it.focus ?? (x: 0.5, y: 0.4)
                    segments[k].motion = kenBurnsOn(it.width, it.height, width, height, focus: f, move: it.move ?? .moveIn)
                } else {
                    segments[k].motion = kenBurns(it.width, it.height, width, height, random)
                }
            } else {
                let len = segments[k].end - segments[k].start
                let dur = it.duration ?? len
                // Phone clips often begin and end with the hand moving: take the middle.
                segments[k].clipFrom = max(0, (dur - len) / 2)
            }
        }
        return MontagePlan(segments: segments, duration: segments.last?.end ?? 0, fadeIn: fadeIn, fadeOut: fadeOut,
                           width: width, height: height)
    }

    /** A fade's length for a shot of [beats] beats: up to 2 beats, at most 1.2 s. */
    private static func fadeLength(_ beats: Int, _ beat: Double) -> Double { min(beat * min(2, Double(beats) / 2), 1.2) }

    private static func transitionOf(_ kind: VideoTransitionKind, beats: Int, beat: Double) -> VideoTransition {
        switch kind {
        case .cut: VideoTransition(kind: .cut, duration: 0)
        case .push: VideoTransition(kind: .push, duration: min(beat, 0.6))
        default: VideoTransition(kind: kind, duration: fadeLength(beats, beat))
        }
    }

    private static func chooseTransition(_ style: MontageStyle, _ i: Int, _ beats: Int, _ beat: Double,
                                         _ random: () -> Double) -> VideoTransition {
        let fade = fadeLength(beats, beat)
        switch style {
        case .cuts: return VideoTransition(kind: .cut, duration: 0)
        case .smooth: return VideoTransition(kind: .fade, duration: fade)
        case .mixed:
            // Mostly cuts on the beat, a fade every fourth shot, now and then a push or a dip through black.
            if i % 4 != 0 { return VideoTransition(kind: .cut, duration: 0) }
            let r = random()
            if r < 0.5 { return VideoTransition(kind: .fade, duration: fade) }
            if r < 0.8 { return VideoTransition(kind: .push, duration: min(beat, 0.6)) }
            return VideoTransition(kind: .dip, duration: fade)
        }
    }

    /** The segments showing at [t] (at most two during a transition), oldest first. */
    static func activeAt(_ plan: MontagePlan, _ t: Double) -> [MontageSegment] {
        plan.segments.filter { t >= $0.start && t < $0.end }
    }

    // MARK: Ken Burns (web motion.ts)

    /** The largest rect of the output's aspect inside a [pw] x [ph] photo, centred, as fractions of the photo. */
    static func coverRect(_ pw: Double, _ ph: Double, _ ow: Double, _ oh: Double) -> VideoRect {
        let photo = pw / ph, out = ow / oh
        if photo > out {
            let w = out / photo
            return VideoRect(x: (1 - w) / 2, y: 0, w: w, h: 1)
        }
        let h = photo / out
        return VideoRect(x: 0, y: (1 - h) / 2, w: 1, h: h)
    }

    private static func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, v)) }

    /** [r] scaled by 1/[zoom] about the point (cx, cy) of the photo, kept inside it. */
    private static func zoomed(_ r: VideoRect, _ zoom: Double, _ cx: Double, _ cy: Double) -> VideoRect {
        let w = r.w / zoom, h = r.h / zoom
        return VideoRect(x: clamp(cx - w / 2, 0, 1 - w), y: clamp(cy - h / 2, 0, 1 - h), w: w, h: h)
    }

    /**
     * A move for a photo: a photo much taller or wider than the frame pans along its long side; others zoom in or out
     * around a point near the thirds.
     */
    static func kenBurns(_ pw: Double, _ ph: Double, _ ow: Double, _ oh: Double, _ random: () -> Double) -> VideoMotion {
        let cover = coverRect(pw, ph, ow, oh)
        let spare = max(1 - cover.w, 1 - cover.h)
        if spare > 0.25 {
            let r = zoomed(cover, 1.05, 0.5, 0.5)
            var a = r, b = r
            if 1 - cover.w > 1 - cover.h {
                a.x = 0.15 * (1 - r.w)
                b.x = 0.85 * (1 - r.w)
            } else {
                a.y = 0.1 * (1 - r.h)
                b.y = 0.75 * (1 - r.h)  // portraits: faces are near the top, end above the middle
            }
            return random() < 0.5 ? VideoMotion(from: a, to: b) : VideoMotion(from: b, to: a)
        }
        let thirds = [1.0 / 3, 0.5, 2.0 / 3]
        let cx = thirds[min(2, Int(random() * 3))]
        let cy = thirds[min(1, Int(random() * 2))]  // upper third or middle
        let tight = zoomed(cover, zoom, cx, cy)
        return random() < 0.6 ? VideoMotion(from: cover, to: tight) : VideoMotion(from: tight, to: cover)
    }

    /** A move towards ([moveIn]) or away from ([moveOut]) the subject at [focus], or a slight hold on it ([still]). */
    static func kenBurnsOn(_ pw: Double, _ ph: Double, _ ow: Double, _ oh: Double, focus: (x: Double, y: Double),
                           move: MontageItem.Move) -> VideoMotion {
        let cover = coverRect(pw, ph, ow, oh)
        let fx = clamp(focus.x, 0, 1), fy = clamp(focus.y, 0, 1)
        let spare = max(1 - cover.w, 1 - cover.h)
        if spare > 0.25 {
            let r = zoomed(cover, 1.05, 0.5, 0.5)
            let on = zoomed(cover, 1.05, fx, fy)
            var away = r
            if 1 - cover.w > 1 - cover.h {
                away.x = on.x + r.w / 2 > 0.5 ? 0.1 * (1 - r.w) : 0.9 * (1 - r.w)
            } else {
                away.y = on.y + r.h / 2 > 0.5 ? 0.1 * (1 - r.h) : 0.9 * (1 - r.h)
            }
            switch move {
            case .still: return VideoMotion(from: on, to: zoomed(cover, 1.08, fx, fy))
            case .moveIn: return VideoMotion(from: away, to: on)
            case .moveOut: return VideoMotion(from: on, to: away)
            }
        }
        switch move {
        case .still: return VideoMotion(from: zoomed(cover, 1.03, fx, fy), to: zoomed(cover, 1.06, fx, fy))
        case .moveIn: return VideoMotion(from: cover, to: zoomed(cover, zoom, fx, fy))
        case .moveOut: return VideoMotion(from: zoomed(cover, zoom, fx, fy), to: cover)
        }
    }

    // MARK: Timing (web timing.ts)

    /** Music level at [t] of a montage [total] seconds long: full, then a squared fade over the last [fade] seconds. */
    static func musicGain(_ t: Double, total: Double, fade: Double = 2.5) -> Double {
        let left = total - t
        if left >= fade { return 1 }
        let p = max(0, left / fade)
        return p * p
    }

    /** Long side to load a photo at so its tightest move rect still has a photo pixel per frame pixel (max 4096). */
    static func photoLoadSide(_ s: MontageSegment, plan: MontagePlan) -> Int {
        guard let m = s.motion else { return Int(max(plan.width, plan.height)) }
        let w = min(m.from.w, m.to.w), h = min(m.from.h, m.to.h)
        return min(4096, Int((max(plan.width / w, plan.height / h)).rounded(.up)))
    }

    // MARK: Into a timeline

    /**
     * The plan as an editable project: one clip per segment (photos with their move, clips from their middle), the
     * transitions, fades from and to black, and the music looped under it all, fading out. [paths] are the items' files;
     * [clipSound] keeps the clips' own sound (off by default, as the web montage: the music carries it).
     */
    static func project(_ plan: MontagePlan, items: [MontageItem], paths: [String], music: String?, fps: Double,
                        clipSound: Bool = false) -> VideoProject {
        var p = VideoProject()
        p.automaticSize = false
        p.width = Int(plan.width)
        p.height = Int(plan.height)
        p.fps = fps
        for (k, s) in plan.segments.enumerated() {
            let it = items[s.item]
            let len = s.end - s.start
            var clip: VideoClip
            if it.kind == .photo {
                clip = VideoClip(photo: paths[s.item], seconds: len)
                clip.motion = s.motion
            } else {
                let dur = it.duration ?? len
                clip = VideoClip(path: paths[s.item], sourceDuration: dur)
                clip.sourceIn = min(s.clipFrom ?? 0, max(0, dur - len))
                clip.sourceOut = min(dur, clip.sourceIn + len)
                clip.volume = clipSound ? 1 : 0
            }
            if k > 0, s.transition.kind != .cut, s.transition.duration > 0 { clip.transition = s.transition }
            p.clips.append(clip)
        }
        p.fadeIn = plan.fadeIn
        p.fadeOut = plan.fadeOut
        if let music {
            var a = VideoAudio(path: music)
            a.fadeOut = min(2.5, plan.duration)
            a.loop = true
            p.audio = [a]
        }
        return p
    }
}
