import Foundation

/**
 * How loud a sound is to the ear: ITU-R BS.1770-4's integrated loudness (K-weighting, 400 ms blocks every 100 ms, the
 * absolute and the relative gate), the measure YouTube, Spotify and TV level by. Fed in pieces, stereo.
 */
struct VideoLoudness {
    /** What the finished video is brought to, LUFS. */
    static let target = -14.0
    /** The highest sample the limiter lets through, dBFS. */
    static let ceiling = -1.0

    /** One second-order filter step, for two channels. */
    private struct Biquad {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = (0.0, 0.0), z2 = (0.0, 0.0)

        mutating func run(_ l: Double, _ r: Double) -> (Double, Double) {
            let ol = b0 * l + z1.0, or = b0 * r + z1.1
            z1 = (b1 * l - a1 * ol + z2.0, b1 * r - a1 * or + z2.1)
            z2 = (b2 * l - a2 * ol, b2 * r - a2 * or)
            return (ol, or)
        }
    }

    private var shelf: Biquad
    private var highPass: Biquad
    private let quarter: Int
    private var sum = 0.0
    private var count = 0
    /** Mean squares of successive 100 ms. */
    private var tenths: [Double] = []
    private(set) var peak: Float = 0

    init(sampleRate: Double = 48_000) {
        // The standard gives its filters for 48 kHz; these are the analogue ones behind them, for any rate.
        do {
            let k = tan(.pi * 1681.974450955533 / sampleRate), q = 0.7071752369554196
            let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
            let a0 = 1 + k / q + k * k
            shelf = Biquad(b0: (vh + vb * k / q + k * k) / a0, b1: 2 * (k * k - vh) / a0, b2: (vh - vb * k / q + k * k) / a0,
                           a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
        do {
            let k = tan(.pi * 38.13547087602444 / sampleRate), q = 0.5003270373238773
            let a0 = 1 + k / q + k * k
            highPass = Biquad(b0: 1, b1: -2, b2: 1, a1: 2 * (k * k - 1) / a0, a2: (1 - k / q + k * k) / a0)
        }
        quarter = max(1, Int(sampleRate / 10))
    }

    /** Adds interleaved stereo samples. */
    mutating func add(_ samples: UnsafeBufferPointer<Float>) {
        var i = 0
        while i + 1 < samples.count {
            let l = samples[i], r = samples[i + 1]
            i += 2
            peak = max(peak, abs(l), abs(r))
            let a = shelf.run(Double(l), Double(r))
            let b = highPass.run(a.0, a.1)
            sum += b.0 * b.0 + b.1 * b.1
            count += 1
            if count == quarter {
                tenths.append(sum / Double(quarter))
                sum = 0
                count = 0
            }
        }
    }

    mutating func add(_ samples: [Float]) { samples.withUnsafeBufferPointer { add($0) } }

    /** LUFS, or nil for silence and for sounds under 400 ms. */
    var integrated: Double? {
        guard tenths.count >= 4 else { return nil }
        let blocks = (0...(tenths.count - 4)).map { tenths[$0..<($0 + 4)].reduce(0, +) / 4 }
        func loudness(_ p: Double) -> Double { -0.691 + 10 * log10(max(p, 1e-15)) }
        func mean(over gate: Double) -> Double? {
            let kept = blocks.filter { loudness($0) > gate }
            return kept.isEmpty ? nil : kept.reduce(0, +) / Double(kept.count)
        }
        guard let first = mean(over: -70), let p = mean(over: loudness(first) - 10) else { return nil }
        return loudness(p)
    }

    /** The gain (a factor) that brings the sound to [target]; a very quiet one isn't lifted by more than 20 dB. */
    var gain: Float {
        guard let l = integrated else { return 1 }
        return Float(pow(10, min(20, Self.target - l) / 20))
    }
}

/**
 * Applies a gain and holds the peaks under [ceiling]: it looks 5 ms ahead, so it is down by the time a peak arrives, and
 * comes back over about 100 ms. Interleaved stereo in, as many samples out, [delay] frames later; [flush] gives the rest.
 */
struct VideoLimiter {
    let delay: Int
    private let gain: Float
    private let ceiling: Float
    private let release: Float
    private var line: [Float]
    /** The reduction each waiting frame asks for. */
    private var wanted: [Float]
    private var at = 0
    private var level: Float = 1

    init(gain: Float, ceilingDb: Double = VideoLoudness.ceiling, sampleRate: Double = 48_000) {
        delay = max(1, Int(sampleRate * 0.005))
        self.gain = gain
        ceiling = Float(pow(10, ceilingDb / 20))
        release = Float(1 - exp(-1 / (0.1 * sampleRate)))
        line = [Float](repeating: 0, count: delay * 2)
        wanted = [Float](repeating: 1, count: delay)
    }

    mutating func process(_ samples: inout [Float]) {
        var lowest = wanted.min() ?? 1
        var i = 0
        while i + 1 < samples.count {
            let l = samples[i] * gain, r = samples[i + 1] * gain
            let peak = max(abs(l), abs(r))
            let need = peak > ceiling ? ceiling / peak : 1
            let left = wanted[at]
            wanted[at] = need
            if need <= lowest {
                lowest = need
            } else if left <= lowest {
                // The lowest one has just left the window.
                lowest = wanted.min() ?? 1
            }
            // Down in even steps that arrive within the look-ahead, up slowly.
            if lowest < level {
                level = max(lowest, level - max((level - lowest), (1 - lowest)) / Float(delay) * 4)
            } else {
                level += (lowest - level) * release
            }
            let ol = line[at * 2], or = line[at * 2 + 1]
            line[at * 2] = l
            line[at * 2 + 1] = r
            at = (at + 1) % delay
            // The clamp catches what the ramp hasn't reached; with the look-ahead it hardly ever acts.
            samples[i] = min(ceiling, max(-ceiling, ol * level))
            samples[i + 1] = min(ceiling, max(-ceiling, or * level))
            i += 2
        }
    }

    /** The last [delay] frames. */
    mutating func flush() -> [Float] {
        var rest = [Float](repeating: 0, count: delay * 2)
        process(&rest)
        return rest
    }
}
