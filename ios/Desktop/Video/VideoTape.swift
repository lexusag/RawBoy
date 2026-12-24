import Foundation

/**
 * A clip's sound with its pitch going with its speed, as a tape's does. AVFoundation can play that too, but reading it for
 * an export never ends, so the sound is worked out here: [from]..[to] of the file at the clip's speeds, laid in as it is.
 */
struct VideoTape: Equatable, Sendable {
    static let rate = 48_000.0
    /** Trims within a grid of this many seconds need no new sound. */
    private static let grid = 5.0

    /** The clip with its used part widened to [from]..[to]. */
    private let clip: VideoClip
    var from: Double { clip.sourceIn }
    var to: Double { clip.sourceOut }
    var duration: Double { clip.duration }

    /** Nil when [clip]'s sound needs none; [length] is its file's. */
    init?(_ clip: VideoClip, length: Double) {
        guard !clip.keepPitch, !clip.isPhoto, clip.hold == nil, clip.segments.contains(where: { abs($0.speed - 1) > 1e-6 }) else { return nil }
        var c = clip
        c.sourceIn = max(0, (clip.sourceIn / Self.grid).rounded(.down) * Self.grid)
        c.sourceOut = max(clip.sourceOut, min(length, (clip.sourceOut / Self.grid).rounded(.up) * Self.grid))
        self.clip = c
    }

    /** Where source time [t] is in the sound. */
    func offset(ofSource t: Double) -> Double { clip.offset(ofSource: t) }
    /** The source time heard at [t]. */
    func sourceTime(at t: Double) -> Double { clip.sourceTime(at: t) }

    /** What the sound depends on apart from its file. */
    var recipe: String {
        var s = String(format: "%.2f-%.2f-%.4f", from, to, clip.speed)
        if let r = clip.ramp { s += String(format: "-%@-%.4f-%.4f-%.4f", r.shape.rawValue, r.factor, r.from, r.to) }
        return s
    }
}

/**
 * Plays stereo samples at a speed that may change: each output sample is read between the input's by a windowed sinc, a wider
 * one when the sound is hurried, so that nothing above half the rate folds back.
 */
struct VideoTapeResampler {
    /** Zero crossings of the sinc on each side, and table steps between two of them. */
    private static let crossings = 12, steps = 256
    private static let table: [Float] = (0...crossings * steps + 1).map { i in
        let u = Double(i) / Double(steps)
        guard u < Double(crossings) else { return 0 }
        let window = 0.5 + 0.5 * cos(.pi * u / Double(crossings))
        return Float(u == 0 ? 1 : sin(.pi * u) / (.pi * u) * window)
    }

    /** How many samples come out in all. */
    let count: Int
    /** The input sample each [spacing]th output sample is read at. */
    private let knots: [Double]
    private static let spacing = 64
    private var next = 0
    /** Input not needed any more is dropped; [first] is the index of the first one held. */
    private var held: [Float] = []
    private var first = 0

    /** [position] gives the input sample (it may lie between two) for an output one; it never falls. */
    init(count: Int, position: (Int) -> Double) {
        self.count = count
        knots = (0...count / Self.spacing + 1).map { position($0 * Self.spacing) }
    }

    /** Takes the next [samples] (left, right, …) and returns what can be worked out now; with [last] all the rest. */
    mutating func feed(_ samples: [Float], last: Bool = false) -> [Float] {
        held += samples
        let end = first + held.count / 2
        var out: [Float] = []
        var keep = first
        Self.table.withUnsafeBufferPointer { table in
            held.withUnsafeBufferPointer { x in
                while next < count {
                    let k = next / Self.spacing, a = knots[k], step = (knots[k + 1] - a) / Double(Self.spacing)
                    let p = a + step * Double(next % Self.spacing)
                    let cut = min(1, 1 / max(step, 1e-9)), reach = Double(Self.crossings) / cut
                    let lo = Int((p - reach).rounded(.up)), hi = Int((p + reach).rounded(.down))
                    if hi >= end, !last { break }
                    var l: Float = 0, r: Float = 0, sum: Float = 0
                    if lo <= hi {
                        for i in lo...hi {
                            let u = abs(p - Double(i)) * cut * Double(Self.steps), n = Int(u), f = Float(u - Double(n))
                            let w = table[n] + (table[n + 1] - table[n]) * f
                            sum += w
                            // Before the sound and after it there is silence.
                            guard i >= first, i < end else { continue }
                            l += w * x[(i - first) * 2]
                            r += w * x[(i - first) * 2 + 1]
                        }
                    }
                    out.append(sum > 0 ? l / sum : 0)
                    out.append(sum > 0 ? r / sum : 0)
                    keep = max(keep, lo)
                    next += 1
                }
            }
        }
        // The next sample may read a little further back where the sound gets faster.
        let drop = min(held.count / 2, max(0, keep - first - 8 * Self.crossings * 20))
        if drop > 8192 {
            held.removeFirst(drop * 2)
            first += drop
        }
        return out
    }
}
