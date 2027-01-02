import Foundation

/*
 * Generate Music in Video mode: the rules that need neither a model nor the screen. The models are Stable Audio 3 Small
 * (Desktop/Music, MLX, the only code that needs it) and ACE-Step 1.5 (VideoAceStep.swift, programs of its own); the files
 * they read are VideoMusicModel's, fetched by VideoMusicDownload, and VideoMusicFinish turns what they make into a track.
 */

/** What to make: [prompt] as the model reads it, [seconds] of sound, [seed] for the noise it starts from. */
struct VideoMusicRequest: Equatable, Sendable {
    var prompt: String
    var seconds: Double
    var seed: UInt64
    /** The tempo field's, which [prompt] names too. */
    var bpm: Int? = nil
}

/** The models, the lighter first: it is the one offered. */
enum VideoMusicEngine: String, CaseIterable, Sendable {
    case stableAudio, aceStep

    var name: String { self == .stableAudio ? "Stable Audio 3" : "ACE-Step 1.5" }
}

/** What Generate is asked for: one model, or a take from each to compare. */
enum VideoMusicChoice: String, CaseIterable, Sendable {
    case stableAudio, aceStep, both

    var engines: [VideoMusicEngine] {
        switch self {
        case .stableAudio: return [.stableAudio]
        case .aceStep: return [.aceStep]
        case .both: return VideoMusicEngine.allCases
        }
    }
}

/** Stereo sound at [sampleRate], one array a channel, in -1…1 (the model may go a little over). */
struct VideoMusicAudio: Equatable, Sendable {
    var left: [Float]
    var right: [Float]
    var sampleRate = VideoMusicRules.sampleRate

    var count: Int { min(left.count, right.count) }
    var seconds: Double { Double(count) / Double(sampleRate) }
}

/** Makes the music. The app's model does it on this Mac; nothing typed leaves it. */
protocol VideoMusicMaking: AnyObject, Sendable {
    /** nil when this Mac can make music, else why not. */
    var unavailable: String? { get }
    /** Sound of at least [VideoMusicRequest.seconds], from the model files in [models]; [work] carries progress and Cancel. */
    func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio
}

struct VideoMusicFailure: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

enum VideoMusicRules {
    static let sampleRate = 44_100
    static let lengths: ClosedRange<Double> = 5...120
    static let tempos: ClosedRange<Int> = 40...220
    /** Made beyond the asked length and cut off again: the model lets its music die away at the very end. */
    static let spare = 2.0

    /** The descriptions a person can start from. */
    static let starts: [(name: String, text: String)] = [
        ("Calm piano", "calm warm ambient piano with soft pads, background music for a photography video"),
        ("Lofi", "lofi hip hop, dusty drums, mellow electric piano"),
        ("Upbeat electronic", "upbeat indie electronic, punchy drums, bright synths, travel video"),
        ("Cinematic strings", "slow cinematic strings and piano building to a gentle climax"),
    ]

    /** The length offered for a video of [video] seconds: its own, inside what the model is asked for. */
    static func length(forVideo video: Double) -> Double {
        video > 0 ? min(lengths.upperBound, max(lengths.lowerBound, video)) : 30
    }

    /** [description] as the model reads it: the tempo when one is given, and always an instrumental. */
    static func prompt(_ description: String, bpm: Int? = nil) -> String {
        var parts = [description.split(whereSeparator: \.isWhitespace).joined(separator: " ")]
        parts[0] = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: ",.; "))
        if let bpm { parts.append("\(min(tempos.upperBound, max(tempos.lowerBound, bpm))) BPM") }
        if parts[0].range(of: "instrumental", options: .caseInsensitive) == nil { parts.append("instrumental") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /**
     * Where a track of [track] seconds goes in a video of [video]: one made for the video's length (or as long as can be
     * made) starts at the beginning and repeats only if the video is longer; a shorter one follows the sound tracks' rule.
     */
    static func placement(track: Double, video: Double) -> (at: Double?, loop: Bool?) {
        guard video > 0, track >= length(forVideo: video) - 0.5 || track >= video - 0.5 else { return (nil, nil) }
        return (0, video > track + 0.5)
    }

    /** The tempo typed in the field: nil when it is empty or not a number. */
    static func tempo(_ text: String) -> Int? {
        Int(text.trimmingCharacters(in: .whitespaces)).map { min(tempos.upperBound, max(tempos.lowerBound, $0)) }
    }
}

/** Levels and ends what the model made, and writes it down. */
enum VideoMusicFinish {
    /** -1 dBFS. */
    static let ceiling: Float = 0.891_250_9
    /** Below this (-60 dBFS) the end counts as silence. */
    static let silence: Float = 0.001
    static let fade = 1.5

    /**
     * Exactly [seconds] of [audio]: brought down as a whole when its peak is above -1 dBFS (never clipped), its silent end
     * trimmed, faded out so that it can't stop abruptly, and padded with silence if the music ended earlier.
     */
    static func track(_ audio: VideoMusicAudio, seconds: Double) -> VideoMusicAudio {
        let want = max(0, Int((seconds * Double(audio.sampleRate)).rounded()))
        var left = Array(audio.left.prefix(audio.count)), right = Array(audio.right.prefix(audio.count))
        for i in left.indices {
            if !left[i].isFinite { left[i] = 0 }
            if !right[i].isFinite { right[i] = 0 }
        }
        var last = left.count
        while last > 0, abs(left[last - 1]) < silence, abs(right[last - 1]) < silence { last -= 1 }
        let kept = min(last, want)
        var peak: Float = 0
        for i in 0..<kept { peak = max(peak, abs(left[i]), abs(right[i])) }
        let gain = peak > ceiling ? ceiling / peak : 1
        let ramp = min(kept, Int(fade * Double(audio.sampleRate)))
        var out = VideoMusicAudio(left: [Float](repeating: 0, count: want), right: [Float](repeating: 0, count: want), sampleRate: audio.sampleRate)
        for i in 0..<kept {
            let fromEnd = kept - 1 - i
            let g = fromEnd < ramp ? gain * Float(fromEnd) / Float(ramp) : gain
            out.left[i] = left[i] * g
            out.right[i] = right[i] * g
        }
        return out
    }

    /** The loudest sample of each of [count] equal stretches of [audio], against the loudest of all (all zero for silence). */
    static func peaks(_ audio: VideoMusicAudio, count: Int = 160) -> [Float] {
        let frames = audio.count
        guard frames > 0, count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        var top: Float = 0
        for k in 0..<count {
            let from = k * frames / count, to = min(frames, max(from + 1, (k + 1) * frames / count))
            for i in from..<to { out[k] = max(out[k], abs(audio.left[i]), abs(audio.right[i])) }
            top = max(top, out[k])
        }
        return top > 0 ? out.map { $0 / top } : out
    }

    /** [audio] as a 24-bit stereo WAV file. */
    static func wav(_ audio: VideoMusicAudio) -> Data {
        let frames = audio.count, bytes = frames * 6
        var data = Data(capacity: 44 + bytes)
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func number<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36 + bytes)); text("WAVE")
        text("fmt "); number(UInt32(16)); number(UInt16(1)); number(UInt16(2)); number(UInt32(audio.sampleRate))
        number(UInt32(audio.sampleRate * 6)); number(UInt16(6)); number(UInt16(24))
        text("data"); number(UInt32(bytes))
        var body = [UInt8](repeating: 0, count: bytes)
        var at = 0
        for i in 0..<frames {
            for s in [audio.left[i], audio.right[i]] {
                let v = Int32((max(-1, min(1, s)) * 8_388_607).rounded())
                body[at] = UInt8(truncatingIfNeeded: v)
                body[at + 1] = UInt8(truncatingIfNeeded: v >> 8)
                body[at + 2] = UInt8(truncatingIfNeeded: v >> 16)
                at += 3
            }
        }
        data.append(contentsOf: body)
        return data
    }

    /** The first "Music N.wav" in [folder] that doesn't exist yet. */
    static func free(in folder: URL) -> URL {
        var n = 1
        var url = folder.appendingPathComponent("Music 1.wav")
        while FileManager.default.fileExists(atPath: url.path) {
            n += 1
            url = folder.appendingPathComponent("Music \(n).wav")
        }
        return url
    }
}
