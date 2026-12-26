import Foundation

/** Where something lies in the frame: its centre and its width, in fractions of the frame. */
struct VideoPlace: Codable, Equatable, Sendable {
    var x: Double = 0.5
    var y: Double = 0.5
    var width: Double = 0.4
}

// MARK: The row above the clips

enum VideoBlend: String, Codable, CaseIterable, Sendable {
    case normal, screen

    var label: String { self == .normal ? "Normal" : "Screen (adds light)" }
}

/** A light drawn over the picture instead of a file. */
enum VideoLightKind: String, Codable, CaseIterable, Sendable {
    case leak, flare

    var label: String { self == .leak ? "Light leak" : "Lens flare" }
}

/** A second picture above the clips: a logo, a photo or a clip in a corner, or a light. */
struct VideoOverlay: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start: Double
    /** The file, its trims, grade and sound; for a light its path is empty and its length is [sourceOut]. */
    var clip: VideoClip
    var light: VideoLightKind?
    var place = VideoPlace(x: 0.5, y: 0.5, width: 0.35)
    var opacity: Double = 1
    var blend: VideoBlend = .normal
    /** The picture fades in and out over this long. */
    var fade: Double = 0.2
    var hidden = false
    var seed = 1

    var duration: Double { clip.duration }

    init(start: Double, clip: VideoClip) {
        self.start = start
        self.clip = clip
    }

    init(light: VideoLightKind, start: Double, seconds: Double, seed: Int) {
        self.start = start
        self.light = light
        self.seed = seed
        clip = VideoClip(photo: "", seconds: seconds)
        blend = .screen
        fade = seconds / 2
    }

    private enum CodingKeys: String, CodingKey { case id, start, clip, light, place, opacity, blend, fade, hidden, seed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        start = c.value(.start, 0)
        clip = try c.decode(VideoClip.self, forKey: .clip)
        light = c.value(.light, nil)
        place = c.value(.place, VideoPlace())
        opacity = c.value(.opacity, 1)
        blend = c.value(.blend, .normal)
        fade = c.value(.fade, 0.2)
        hidden = c.value(.hidden, false)
        seed = c.value(.seed, 1)
    }

    /** How opaque it is [t] seconds into the video. */
    func opacity(at t: Double) -> Double {
        guard t >= start - 1e-6, t <= start + duration + 1e-6 else { return 0 }
        let f = min(fade, duration / 2)
        guard f > 0 else { return opacity }
        let k = min(1, max(0, min((t - start) / f, (start + duration - t) / f)))
        return opacity * k * k * (3 - 2 * k)
    }
}

// MARK: Titles

/** RawBoy's title styles: type and place, no ornaments. */
enum VideoTitleStyle: String, Codable, CaseIterable, Sendable {
    case plain, headline, lowerThird, caption, typewriter, box

    var label: String {
        switch self {
        case .plain: "Plain"
        case .headline: "Headline"
        case .lowerThird: "Name and role"
        case .caption: "Small caption"
        case .typewriter: "Typewriter"
        case .box: "On a dark panel"
        }
    }

    /** The letters' height as a share of the frame's short side. */
    var size: Double {
        switch self {
        case .headline: 0.11
        case .lowerThird: 0.05
        case .caption: 0.035
        case .typewriter: 0.045
        case .plain, .box: 0.06
        }
    }
}

enum VideoTitleMove: String, Codable, CaseIterable, Sendable {
    case none, fade, rise, letters

    var label: String {
        switch self {
        case .none: "None"
        case .fade: "Fade"
        case .rise: "Rise"
        case .letters: "Letter by letter"
        }
    }
}

struct VideoTitle: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var start: Double
    var duration: Double = 3
    var text: String
    var style: VideoTitleStyle = .plain
    /** A font family; nil = the style's own. */
    var font: String?
    /** Scales the style's size. */
    var scale: Double = 1
    var colour = "#FFFFFF"
    /** Its centre; a title's width comes from its text. */
    var place = VideoPlace(x: 0.5, y: 0.5)
    var move: VideoTitleMove = .fade
    var hidden = false

    init(start: Double, text: String, style: VideoTitleStyle = .plain) {
        self.start = start
        self.text = text
        self.style = style
        if style == .lowerThird { place = VideoPlace(x: 0.3, y: 0.8) }
        if style == .caption { place = VideoPlace(x: 0.5, y: 0.9) }
    }

    private enum CodingKeys: String, CodingKey { case id, start, duration, text, style, font, scale, colour, place, move, hidden }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        start = c.value(.start, 0)
        duration = c.value(.duration, 3)
        text = c.value(.text, "")
        style = c.value(.style, .plain)
        font = c.value(.font, nil)
        scale = c.value(.scale, 1)
        colour = c.value(.colour, "#FFFFFF")
        place = c.value(.place, VideoPlace())
        move = c.value(.move, .fade)
        hidden = c.value(.hidden, false)
    }

    /**
     * How the title looks [t] seconds into the video: opacity, how far below its place it is (in its own letter heights)
     * and how many of its characters show.
     */
    func pose(at t: Double) -> (opacity: Double, drop: Double, letters: Int)? {
        let into = t - start, left = start + duration - t
        guard into >= -1e-6, left > 1e-6 else { return nil }
        let quick = min(0.35, duration / 3)
        func ease(_ v: Double) -> Double {
            let x = min(1, max(0, v))
            return x * x * (3 - 2 * x)
        }
        let seen = min(ease(into / quick), ease(left / quick))
        switch move {
        case .none: return (1, 0, text.count)
        case .fade: return (seen, 0, text.count)
        case .rise: return (seen, 0.5 * (1 - ease(into / quick)), text.count)
        case .letters:
            // Done after 60 % of its time, at most 18 letters a second.
            let rate = max(18, Double(text.count) / max(0.1, duration * 0.6))
            return (ease(left / quick), 0, min(text.count, Int(into * rate) + 1))
        }
    }
}

// MARK: Captions

/** A spoken word and when, in its file's own seconds. */
struct VideoWord: Codable, Equatable, Sendable {
    var from: Double
    var to: Double
    var text: String
}

/** What is said in one file. [words] carry the punctuation; the person's corrections go into them. */
struct VideoTranscript: Codable, Equatable, Sendable {
    /** `uk`, `en`. */
    var language: String
    var words: [VideoWord]

    /**
     * Replaces the words spoken in [from]..[to] with [text], typed by hand. As many words as before keep their times;
     * otherwise the new ones share the span by their length.
     */
    mutating func correct(from: Double, to: Double, text: String) {
        let hit = words.indices.filter { words[$0].from < to - 1e-6 && words[$0].to > from + 1e-6 }
        let typed = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = hit.first, let last = hit.last else {
            guard !typed.isEmpty else { return }
            words.append(contentsOf: Self.share(typed, from: from, to: to))
            words.sort { $0.from < $1.from }
            return
        }
        if typed.count == hit.count {
            for (k, i) in hit.enumerated() { words[i].text = typed[k] }
        } else {
            words.replaceSubrange(first...last, with: Self.share(typed, from: words[first].from, to: words[last].to))
        }
    }

    private static func share(_ typed: [String], from: Double, to: Double) -> [VideoWord] {
        let total = Double(typed.reduce(0) { $0 + $1.count + 1 })
        var at = from
        return typed.map { w in
            let end = at + (to - from) * Double(w.count + 1) / max(1, total)
            defer { at = end }
            return VideoWord(from: at, to: end, text: w)
        }
    }
}

enum VideoCaptionStyle: String, Codable, CaseIterable, Sendable {
    case outline, film, panel, bold

    var label: String {
        switch self {
        case .outline: "White, thin outline"
        case .film: "Yellow, black outline"
        case .panel: "On a dark panel"
        case .bold: "Large and bold"
        }
    }

    /** The letters' height as a share of the frame's short side. */
    var size: Double { self == .bold ? 0.075 : 0.05 }
    /** Characters in a line: big letters get shorter lines. */
    func lineLength(portrait: Bool) -> Int {
        switch self {
        case .bold: portrait ? 16 : 26
        case .outline, .film, .panel: portrait ? 26 : 40
        }
    }
}

struct VideoCaptionSettings: Codable, Equatable, Sendable {
    /** Drawn into the picture. */
    var burnIn = false
    var style: VideoCaptionStyle = .outline
    /** The word being said in the accent colour (white in the yellow style). */
    var highlight = false
    /** The centre of the captions, from the top. */
    var y: Double = VideoCaptionSettings.wideY
    var scale: Double = 1

    static let wideY = 0.78
    /** In an upright frame the apps' own text and buttons lie over the lower third. */
    static let uprightY = 0.6

    init() {}

    private enum CodingKeys: String, CodingKey { case burnIn, style, highlight, y, scale }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        burnIn = c.value(.burnIn, false)
        style = c.value(.style, .outline)
        highlight = c.value(.highlight, false)
        y = c.value(.y, Self.wideY)
        scale = c.value(.scale, 1)
    }
}

/** One caption on the timeline: its lines, and where in which file it was said (to write a correction back). */
struct VideoCaption: Equatable, Identifiable, Sendable {
    var id: Int
    var from: Double
    var to: Double
    var lines: [String]
    /** Each word's timeline span and which line it is on, in order. */
    var words: [(from: Double, to: Double, text: String, line: Int)]
    var path: String
    var sourceFrom: Double
    var sourceTo: Double

    var text: String { lines.joined(separator: "\n") }

    static func == (a: VideoCaption, b: VideoCaption) -> Bool {
        a.from == b.from && a.to == b.to && a.lines == b.lines && a.path == b.path && a.sourceFrom == b.sourceFrom
    }

    /** The word being said at [t] (the last one said, in a pause). */
    func word(at t: Double) -> Int? { words.lastIndex { $0.from <= t + 1e-6 } }
}

enum VideoCaptions {
    /**
     * The captions of a project as cut: every shown clip's words mapped onto the timeline, gathered into captions of at
     * most two lines, broken at pauses, sentence ends and cuts. Voice-over tracks speak too.
     */
    static func of(_ project: VideoProject, lineLength: Int? = nil) -> [VideoCaption] {
        struct Said {
            var from: Double, to: Double, text: String, path: String, sourceFrom: Double, sourceTo: Double, piece: Int
        }
        var said: [Said] = []
        let starts = project.starts
        for (i, c) in project.clips.enumerated() where !c.hidden && c.hold == nil && c.volume > 0 {
            guard let t = project.transcripts[c.path] else { continue }
            for w in t.words where w.to > c.sourceIn + 0.02 && (w.from + w.to) / 2 < c.sourceOut && (w.from + w.to) / 2 >= c.sourceIn {
                said.append(Said(from: starts[i] + c.offset(ofSource: w.from), to: starts[i] + c.offset(ofSource: w.to),
                                 text: w.text.trimmingCharacters(in: .whitespacesAndNewlines), path: c.path, sourceFrom: w.from,
                                 sourceTo: w.to, piece: i))
            }
        }
        for (i, a) in project.audio.enumerated() where a.isVoice {
            guard let t = project.transcripts[a.path] else { continue }
            let end = a.length.map { a.sourceIn + $0 } ?? .infinity
            for w in t.words where w.from >= a.sourceIn - 0.02 && w.from < end {
                said.append(Said(from: a.start + w.from - a.sourceIn, to: a.start + min(w.to, end) - a.sourceIn,
                                 text: w.text.trimmingCharacters(in: .whitespacesAndNewlines), path: a.path, sourceFrom: w.from,
                                 sourceTo: w.to, piece: -1 - i))
            }
        }
        said.removeAll { $0.text.isEmpty }
        said.sort { $0.from < $1.from }
        let line = lineLength ?? project.captions.style.lineLength(portrait: project.height > project.width)
        var out: [VideoCaption] = []
        var group: [Said] = []
        func flush() {
            guard let first = group.first, let last = group.last else { return }
            let lines = wrap(group.map(\.text), to: line)
            var words: [(from: Double, to: Double, text: String, line: Int)] = []
            var k = 0
            for (n, count) in lines.enumerated() {
                for _ in 0..<count where k < group.count {
                    words.append((group[k].from, group[k].to, group[k].text, n))
                    k += 1
                }
            }
            var texts: [String] = []
            for n in lines.indices { texts.append(words.filter { $0.line == n }.map(\.text).joined(separator: " ")) }
            out.append(VideoCaption(id: out.count, from: first.from, to: max(last.to, first.from + 0.3), lines: texts, words: words,
                                    path: first.path, sourceFrom: first.sourceFrom, sourceTo: last.sourceTo))
            group = []
        }
        for w in said {
            if let last = group.last, let first = group.first {
                let length = group.reduce(0) { $0 + $1.text.count + 1 } + w.text.count
                let ended = last.text.last.map { ".!?…".contains($0) } ?? false
                let soft = last.text.last.map { ",;:".contains($0) } ?? false
                if w.piece != last.piece || w.from - last.to > 0.7 || length > line * 2 || w.to - first.from > 6
                    || ended && length > line / 2 || soft && length > line * 3 / 2 {
                    flush()
                }
            }
            group.append(w)
        }
        flush()
        // Held a moment longer, so short ones can be read, but never into the next.
        for i in out.indices {
            let limit = i + 1 < out.count ? out[i + 1].from : project.duration
            out[i].to = max(out[i].from + 0.1, min(max(out[i].to + 0.25, out[i].from + 1), max(limit, out[i].from + 0.1)))
        }
        return out
    }

    /** How many of [words] go on each of one or two lines of about [length] characters, the lines as even as they can be. */
    static func wrap(_ words: [String], to length: Int) -> [Int] {
        let total = words.reduce(0) { $0 + $1.count + 1 } - 1
        guard total > length, words.count > 1 else { return [words.count] }
        var best = (difference: Int.max, at: 1), first = -1
        for k in 0..<(words.count - 1) {
            first += words[k].count + 1
            // The upper line may be the shorter one: it covers less of the picture.
            let d = abs(first - (total - first - 1)) + (first > total - first ? 1 : 0)
            if d < best.difference { best = (d, k + 1) }
        }
        return [best.at, words.count - best.at]
    }

    /** `00:01:02,345` (SRT) or `00:01:02.345` (VTT). */
    static func stamp(_ t: Double, vtt: Bool) -> String {
        let ms = Int((max(0, t) * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, vtt ? "." : ",", ms % 1000)
    }

    /** The captions inside [range] as a subtitle file whose time 0 is the range's start. */
    static func file(_ captions: [VideoCaption], vtt: Bool, range: (start: Double, end: Double)? = nil) -> String {
        let r = range ?? (0, .infinity)
        var out = vtt ? "WEBVTT\n\n" : ""
        var n = 0
        for c in captions where c.to > r.start && c.from < r.end {
            n += 1
            if !vtt { out += "\(n)\n" }
            let text = vtt ? c.text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") : c.text
            out += "\(stamp(max(c.from, r.start) - r.start, vtt: vtt)) --> \(stamp(min(c.to, r.end) - r.start, vtt: vtt))\n\(text)\n\n"
        }
        return out
    }
}

// MARK: Where someone speaks

extension VideoProject {
    /**
     * Where the music goes down: the speech found in each clip's sound, mapped onto the timeline, and in voice-overs. A
     * file nobody has listened to yet counts as speech throughout. Joined where the pauses are short, so the music
     * doesn't pump between sentences.
     */
    var talking: [(Double, Double)] {
        var spans: [(Double, Double)] = []
        let starts = starts
        for (i, c) in clips.enumerated() where !c.hidden && !c.isPhoto && c.hold == nil && c.volume > 0 {
            guard let found = speech[c.path] else {
                spans.append((starts[i], starts[i] + c.duration))
                continue
            }
            for s in found where s.count == 2 && s[1] > c.sourceIn && s[0] < c.sourceOut {
                spans.append((starts[i] + c.offset(ofSource: s[0]), starts[i] + c.offset(ofSource: s[1])))
            }
        }
        for a in audio where a.isVoice {
            for s in speech[a.path] ?? [[a.sourceIn, a.sourceIn + (a.length ?? 3600)]] where s.count == 2 {
                let from = max(s[0], a.sourceIn), to = min(s[1], a.sourceIn + (a.length ?? .infinity))
                if to > from { spans.append((a.start + from - a.sourceIn, a.start + to - a.sourceIn)) }
            }
        }
        var out: [(Double, Double)] = []
        for s in spans.sorted(by: { $0.0 < $1.0 }) {
            if let l = out.last, s.0 - l.1 < 0.8 { out[out.count - 1].1 = max(l.1, s.1) } else { out.append(s) }
        }
        return out
    }

    /** Speech spans from a detector's sure-ness every [step] seconds: joined over short gaps, single blips dropped. */
    static func speechSpans(_ sure: [(time: Double, value: Double)], window: Double) -> [[Double]] {
        var out: [[Double]] = []
        for s in sure where s.value > 0.5 {
            let a = s.time, b = s.time + window
            if let l = out.last, a - l[1] < 0.4 { out[out.count - 1][1] = b } else { out.append([a, b]) }
        }
        return out.filter { $0[1] - $0[0] > window * 1.2 }
    }
}
