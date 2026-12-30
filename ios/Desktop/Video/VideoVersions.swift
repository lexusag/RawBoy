import Foundation

/** One clip's framing in one version. */
struct VideoFraming: Codable, Equatable, Sendable {
    var crop = VideoCrop.full
    var fill: VideoFill = .crop
    var followOn = false
}

/**
 * The same edit in another shape: only what differs from the project is kept (framings, places, what is left out), so a
 * trim or a new look is made once for all versions.
 */
struct VideoVersion: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var width: Int
    var height: Int
    /** Framings set by hand in this version, by clip id. */
    var framings: [String: VideoFraming] = [:]
    /** Places of titles and pictures above, by their id. */
    var places: [String: VideoPlace] = [:]
    /** Ids of clips, titles and pictures left out of this version. */
    var hidden: Set<String> = []
    /** The captions' height, when moved here. */
    var captionY: Double?
    var coversShown = true

    init(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
    }

    private enum CodingKeys: String, CodingKey { case id, name, width, height, framings, places, hidden, captionY, coversShown }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        name = c.value(.name, "\(width) × \(height)")
        framings = c.value(.framings, [:])
        places = c.value(.places, [:])
        hidden = c.value(.hidden, [])
        captionY = c.value(.captionY, nil)
        coversShown = c.value(.coversShown, true)
    }

    /** What is set for clip [from] also holds for [to] (the second half of a cut, a duplicate). */
    mutating func copyClip(_ from: UUID, to: UUID) {
        framings[to.uuidString] = framings[from.uuidString]
        if hidden.contains(from.uuidString) { hidden.insert(to.uuidString) }
    }

    /** The shapes the editor offers. */
    static let offered: [(name: String, width: Int, height: Int)] = [
        ("Landscape 16:9", 1920, 1080), ("Vertical 9:16", 1080, 1920), ("Portrait 4:5", 1080, 1350), ("Square", 1080, 1080),
    ]
}

extension VideoProject {
    /** The project as [version] shows it (nil or unknown = the project itself). */
    func applied(_ version: UUID?) -> VideoProject {
        guard let v = versions.first(where: { $0.id == version }) else { return self }
        var p = self
        p.width = v.width
        p.height = v.height
        p.automaticSize = false
        p.coversShown = v.coversShown
        if let y = v.captionY { p.captions.y = y }
        for i in p.clips.indices {
            let id = p.clips[i].id.uuidString
            if let f = v.framings[id] {
                p.clips[i].crop = f.crop
                p.clips[i].fill = f.fill
                p.clips[i].followOn = f.followOn
            } else if p.clips[i].follow != nil {
                // Another shape crops more: until framed by hand, it keeps the subject in view.
                p.clips[i].followOn = true
            }
            if v.hidden.contains(id) { p.clips[i].hidden = true }
        }
        for i in p.titles.indices {
            let id = p.titles[i].id.uuidString
            if let place = v.places[id] { p.titles[i].place = place }
            if v.hidden.contains(id) { p.titles[i].hidden = true }
        }
        for i in p.overlays.indices {
            let id = p.overlays[i].id.uuidString
            if let place = v.places[id] { p.overlays[i].place = place }
            if v.hidden.contains(id) { p.overlays[i].hidden = true }
        }
        guard clips.contains(where: { !$0.hidden && v.hidden.contains($0.id.uuidString) }) else { return p }
        // Clips are left out here: what lies over them goes too, the rest closes up with the video.
        func gone(_ t: Double) -> Bool { locate(t).map { t < duration && v.hidden.contains(clips[$0.index].id.uuidString) } ?? false }
        for i in p.titles.indices where gone(titles[i].start) { p.titles[i].hidden = true }
        for i in p.overlays.indices where gone(overlays[i].start) { p.overlays[i].hidden = true }
        p.markers.removeAll { gone($0.time) }
        for i in p.markers.indices { p.markers[i].time = p.moved(p.markers[i].time, from: self) }
        p.carry(from: self)
        p.rangeIn = rangeIn.map { p.moved($0, from: self) }
        p.rangeOut = rangeOut.map { p.moved($0, from: self) }
        return p
    }

    /** Sets [track] as clip [id]'s follow track and enables subject following in [version] (nil = main edit). */
    mutating func applyFollow(_ track: VideoTrack, to id: UUID, in version: UUID?) {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return }
        clips[i].follow = track
        setFraming(id, in: version) { f in
            f.followOn = true
            f.fill = .crop
        }
    }

    /** Changes clip [id]'s framing in [version], or in the project itself without one. */
    mutating func setFraming(_ id: UUID, in version: UUID?, _ change: (inout VideoFraming) -> Void) {
        guard let c = applied(version).clips.first(where: { $0.id == id }) else { return }
        var f = VideoFraming(crop: c.crop, fill: c.fill, followOn: c.followOn)
        change(&f)
        if let v = versions.firstIndex(where: { $0.id == version }) {
            versions[v].framings[id.uuidString] = f
        } else if let i = clips.firstIndex(where: { $0.id == id }) {
            clips[i].crop = f.crop
            clips[i].fill = f.fill
            clips[i].followOn = f.followOn
        }
    }

    /** Moves title or overlay [id] in [version], or in the project itself without one. */
    mutating func setPlace(_ id: UUID, in version: UUID?, _ place: VideoPlace) {
        if let v = versions.firstIndex(where: { $0.id == version }) {
            versions[v].places[id.uuidString] = place
        } else if let i = titles.firstIndex(where: { $0.id == id }) {
            titles[i].place = place
        } else if let i = overlays.firstIndex(where: { $0.id == id }) {
            overlays[i].place = place
        }
    }

    /** Leaves clip, title or overlay [id] out of [version] (or of the whole project), or puts it back. */
    mutating func setHidden(_ id: UUID, in version: UUID?, _ hidden: Bool) {
        if let v = versions.firstIndex(where: { $0.id == version }) {
            if hidden { versions[v].hidden.insert(id.uuidString) } else { versions[v].hidden.remove(id.uuidString) }
            // Putting back what the whole project leaves out has to put it back there.
            guard !hidden else { return }
        }
        if let i = clips.firstIndex(where: { $0.id == id }) { clips[i].hidden = hidden }
        if let i = titles.firstIndex(where: { $0.id == id }) { titles[i].hidden = hidden }
        if let i = overlays.firstIndex(where: { $0.id == id }) { overlays[i].hidden = hidden }
    }

    /** Whether the frame is as an upright app shows it, with its buttons over the lower part. */
    var isUpright: Bool { Double(height) > Double(width) * 1.4 }

    /**
     * The words that lie under what an app draws over [safe]'s edges at the top and bottom, in this frame: whether the captions
     * do, and which titles. A title's height is reckoned from its lines and its size.
     */
    func wordsCovered(by safe: VideoSafeArea) -> (captions: Bool, titles: [UUID]) {
        let short = Double(min(width, height)) / Double(max(1, height))
        func covered(_ y: Double, _ lines: Int, _ size: Double) -> Bool {
            let half = 0.6 * size * Double(max(1, lines)) * short
            // A hair over the line is nothing to speak of.
            return y + half > 1 - safe.bottom + 0.015 || y - half < safe.top - 0.015
        }
        let captioned = captions.burnIn && !transcripts.isEmpty
        return (captioned && covered(captions.y, 2, captions.style.size * captions.scale), titles.filter { t in
            !t.hidden && covered(t.place.y, t.text.split(separator: "\n", omittingEmptySubsequences: false).count, t.style.size * t.scale)
        }.map(\.id))
    }

    /** Moves the captions and titles of [version] that [safe] would cover just out of it, or title [only] alone. */
    mutating func freeWords(in version: UUID?, from safe: VideoSafeArea, only: UUID? = nil) {
        let p = applied(version), covered = p.wordsCovered(by: safe)
        let short = Double(min(p.width, p.height)) / Double(max(1, p.height))
        /** Half the height of so many lines of letters [size] of the short side high. */
        func half(_ lines: Int, _ size: Double) -> Double { 0.6 * size * Double(lines) * short }
        func free(_ y: Double, _ h: Double) -> Double { max(safe.top + h, min(1 - safe.bottom - h, y)) }
        let spoken = half(2, p.captions.style.size * p.captions.scale)
        var captionY = p.captions.y
        if covered.captions, only == nil {
            captionY = free(captionY, spoken)
            setCaptionY(captionY, in: version)
        }
        let captioned = p.captions.burnIn && !p.transcripts.isEmpty
        for t in p.titles where covered.titles.contains(t.id) && (only == nil || only == t.id) {
            let h = half(t.text.split(separator: "\n", omittingEmptySubsequences: false).count, t.style.size * t.scale)
            var place = t.place
            place.y = free(place.y, h)
            // Both would end at the same edge: the title goes above the captions.
            if captioned, abs(place.y - captionY) < h + spoken, captionY - spoken - h > safe.top { place.y = max(safe.top + h, captionY - spoken - h - 0.01) }
            setPlace(t.id, in: version, place)
        }
    }

    /** Puts title [id] of [version] above the captions when it would lie over them. */
    mutating func liftOverCaptions(_ id: UUID, in version: UUID?) {
        let p = applied(version)
        guard p.captions.burnIn, !p.transcripts.isEmpty, let t = p.titles.first(where: { $0.id == id }) else { return }
        let short = Double(min(p.width, p.height)) / Double(max(1, p.height))
        let lines = Double(t.text.split(separator: "\n", omittingEmptySubsequences: false).count)
        // Half the height of each.
        let h: Double = 0.6 * t.style.size * t.scale * lines * short
        let spoken: Double = 1.2 * p.captions.style.size * p.captions.scale * short
        var place = t.place
        guard abs(place.y - p.captions.y) < h + spoken, p.captions.y - spoken - 2 * h > 0 else { return }
        place.y = p.captions.y - spoken - h - 0.01
        setPlace(id, in: version, place)
    }

    /** Moves the captions to height [y] in [version], or in the project itself without one. */
    mutating func setCaptionY(_ y: Double, in version: UUID?) {
        if let v = versions.firstIndex(where: { $0.id == version }) { versions[v].captionY = y } else { captions.y = y }
    }

    /** Changes cover [id] of clip [clip]. */
    mutating func changeCover(_ clip: UUID, _ id: UUID, _ change: (inout VideoCover) -> Void) {
        changeClip(clip) { c in if let k = c.covers.firstIndex(where: { $0.id == id }) { change(&c.covers[k]) } }
    }

    /** The project without its music: only voice-overs stay under the clips' own sound. */
    var withoutMusic: VideoProject {
        var p = self
        p.audio.removeAll { !$0.isVoice }
        return p
    }
}

// MARK: Destinations

/** The parts of a vertical video an app draws over, in fractions of the frame: keep faces and words out of them. */
struct VideoSafeArea: Equatable, Sendable {
    var top: Double
    var bottom: Double
    var left: Double
    var right: Double

    /** What none of the upright apps draws over. */
    static let upright: VideoSafeArea = {
        let all = VideoDestination.all.compactMap(\.safe)
        return VideoSafeArea(top: all.map(\.top).max() ?? 0, bottom: all.map(\.bottom).max() ?? 0,
                             left: all.map(\.left).max() ?? 0, right: all.map(\.right).max() ?? 0)
    }()
}

/**
 * Where a video goes and what that place takes. Plain data with the date it was looked up: the places change their rules,
 * and then only this table changes.
 */
struct VideoDestination: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    /** Goes into the file's name. */
    var suffix: String
    /** Whether a frame of width / height [aspect] belongs there. */
    var shapes: ClosedRange<Double>
    /** The shape it is made for, offered when a project has none that fits. */
    var bestWidth: Int
    var bestHeight: Int
    /** The long side is scaled down to this. */
    var maxLongSide: Int
    var maxSeconds: Double?
    var maxBytes: Double?
    var maxFps: Double
    var codec: VideoCodecChoice = .h264
    /** At most 320: Apple's AAC encoder takes no more for stereo (YouTube suggests 384). */
    var audioKbps: Double
    var safe: VideoSafeArea?
    /** Mbit/s at 1080p up to 30 frames a second, and above that. */
    var mbps: (slow: Double, fast: Double)
    var mbps4K: (slow: Double, fast: Double)
    var notes: [String]

    static func == (a: VideoDestination, b: VideoDestination) -> Bool { a.id == b.id }

    /** When the numbers below were checked. */
    static let checked = "December 2026"

    static let all: [VideoDestination] = [
        VideoDestination(
            id: "youtube", name: "YouTube", suffix: "YouTube", shapes: 1.2...3, bestWidth: 1920, bestHeight: 1080, maxLongSide: 3840,
            maxSeconds: 12 * 3600, maxBytes: 256e9, maxFps: 60, audioKbps: 320, mbps: (8, 12), mbps4K: (45, 68),
            notes: ["Named markers become chapters when there are three or more, each at least 10 s, the first at 0:00."]),
        VideoDestination(
            id: "shorts", name: "YouTube Shorts", suffix: "Shorts", shapes: 0.4...1.01, bestWidth: 1080, bestHeight: 1920,
            maxLongSide: 1920, maxSeconds: 180, maxBytes: nil, maxFps: 60, audioKbps: 320,
            safe: VideoSafeArea(top: 0.12, bottom: 0.2, left: 0.04, right: 0.16), mbps: (8, 12), mbps4K: (45, 68),
            notes: ["Over one minute with music that someone claims, YouTube blocks the Short everywhere."]),
        VideoDestination(
            id: "reels", name: "Instagram Reels", suffix: "Reels", shapes: 0.4...1.01, bestWidth: 1080, bestHeight: 1920,
            maxLongSide: 1920, maxSeconds: 180, maxBytes: 4e9, maxFps: 60, audioKbps: 256,
            safe: VideoSafeArea(top: 0.14, bottom: 0.35, left: 0.06, right: 0.06), mbps: (12, 16), mbps4K: (12, 16),
            notes: ["The profile shows the cover cut to 3:4: keep its subject in the middle."]),
        VideoDestination(
            id: "tiktok", name: "TikTok", suffix: "TikTok", shapes: 0.4...1.01, bestWidth: 1080, bestHeight: 1920, maxLongSide: 1920,
            maxSeconds: 180, maxBytes: 4e9, maxFps: 60, audioKbps: 256,
            safe: VideoSafeArea(top: 0.1, bottom: 0.25, left: 0.05, right: 0.16), mbps: (12, 16), mbps4K: (12, 16),
            notes: ["Some accounts may post up to 10 minutes; every account may post 3."]),
        VideoDestination(
            id: "patreon", name: "Patreon", suffix: "Patreon", shapes: 0.3...3, bestWidth: 1920, bestHeight: 1080, maxLongSide: 1920,
            maxSeconds: nil, maxBytes: nil, maxFps: 60, audioKbps: 256, mbps: (7, 7), mbps4K: (7, 7),
            notes: ["Patreon's own player takes no nudity: link a file kept elsewhere for that."]),
    ]

    /** The output size for a version of [width] × [height]: scaled down to what the place shows, never up, even numbers. */
    func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let k = min(1, Double(maxLongSide) / Double(max(width, height, 1)))
        return (max(2, Int((Double(width) * k / 2).rounded()) * 2), max(2, Int((Double(height) * k / 2).rounded()) * 2))
    }

    func accepts(width: Int, height: Int) -> Bool { height > 0 && shapes.contains(Double(width) / Double(height)) }

    /** The video bitrate for an output of [width] × [height]: the table's numbers, by the number of pixels. */
    func bitrate(width: Int, height: Int, fps: Double) -> Double {
        let hd = Double(1920 * 1080), pixels = Double(width * height)
        let fast = fps > 31
        let a = fast ? mbps.fast : mbps.slow, b = fast ? mbps4K.fast : mbps4K.slow
        if pixels <= hd { return max(2, a * pow(pixels / hd, 0.75)) }
        return min(b, a * pow(pixels / hd, log(b / a) / log(4)))
    }

    func settings(width: Int, height: Int, fps: Double) -> VideoExportSettings {
        VideoExportSettings(codec: codec, rateMode: .bitrate, bitrateMbps: (bitrate(width: width, height: height, fps: fps) * 10).rounded() / 10,
                            audioKbps: audioKbps, multiPass: true)
    }

    /** What stands in the way of [project] (a version, applied) there; empty = nothing. */
    func problems(_ project: VideoProject) -> [String] {
        var out: [String] = []
        let r = project.exportRange
        let seconds = r.end - r.start
        if !accepts(width: project.width, height: project.height) {
            out.append("\(name) wants \(bestWidth > bestHeight ? "a wide" : "an upright") picture; this one is \(project.width) × \(project.height).")
        }
        if let m = maxSeconds, seconds > m + 0.05 {
            out.append("Longer than \(name) takes: \(Self.length(seconds)) of \(Self.length(m)).")
        }
        if project.fps > maxFps + 0.5 { out.append("\(name) shows at most \(Int(maxFps)) frames a second.") }
        if let max = maxBytes {
            let s = size(project.width, project.height)
            let bytes = VideoExportMath.estimatedBytes(videoBitsPerSecond: bitrate(width: s.width, height: s.height, fps: project.fps) * 1e6,
                                                       audioBitsPerSecond: audioKbps * 1000, duration: seconds)
            if bytes > max { out.append(String(format: "The file would be about %.0f GB; %@ takes %.0f GB.", bytes / 1e9, name, max / 1e9)) }
        }
        return out
    }

    /** What of [project]'s words this app would draw over, as a sentence; nil when they are free. */
    func coveredWords(_ project: VideoProject) -> String? {
        guard let safe, project.isUpright else { return nil }
        let c = project.wordsCovered(by: safe)
        let titles = c.titles.count == 1 ? "a title" : "\(c.titles.count) titles"
        let what = [c.captions ? "the captions" : nil, c.titles.isEmpty ? nil : titles].compactMap { $0 }.joined(separator: " and ")
        guard !what.isEmpty else { return nil }
        return "\(name) draws its buttons and text over \(what)."
    }

    static func length(_ s: Double) -> String {
        let n = Int(s.rounded())
        return n >= 3600 ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)
    }

    /** `Name - Reels.mp4`: letters a file name can't have are left out. */
    func fileName(_ project: String) -> String {
        let clean = project.map { "/:\\".contains($0) ? "-" : String($0) }.joined()
        return "\(clean) - \(suffix).\(codec.fileExtension)"
    }
}

/** The text and pictures that go with a video. */
enum VideoExtras {
    /**
     * YouTube chapters from the named markers inside [range]: `0:00 Intro` lines, or why there are none. The first
     * chapter has to start at 0:00, so an unnamed start becomes "Start".
     */
    static func chapters(_ markers: [VideoMarker], range: (start: Double, end: Double)) -> (text: String?, problem: String?) {
        let named = markers.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty && $0.time >= range.start - 0.01 && $0.time < range.end }
            .sorted { $0.time < $1.time }
        guard !named.isEmpty else { return (nil, "No marker has a name yet.") }
        var list = named.map { (max(0, $0.time - range.start), $0.name.trimmingCharacters(in: .whitespaces)) }
        if list[0].0 >= 10 { list.insert((0, "Start"), at: 0) } else { list[0].0 = 0 }
        guard list.count >= 3 else { return (nil, "YouTube wants at least three chapters; there are \(list.count).") }
        let ends = list.dropFirst().map(\.0) + [range.end - range.start]
        for (c, end) in zip(list, ends) where end.rounded(.down) - c.0.rounded(.down) < 10 {
            return (nil, "“\(c.1)” is shorter than the 10 seconds YouTube wants.")
        }
        let long = range.end - range.start >= 3600
        let text = list.map { t, name in
            let n = Int(t)
            return (long ? String(format: "%d:%02d:%02d", n / 3600, n / 60 % 60, n % 60) : String(format: "%d:%02d", n / 60, n % 60)) + " " + name
        }.joined(separator: "\n")
        return (text, nil)
    }

    /** A Patreon preview clip: [seconds] (10 to 120) from the In mark or the start. */
    static func preview(_ project: VideoProject, seconds: Double) -> (start: Double, end: Double) {
        let r = project.exportRange
        return (r.start, min(r.end, r.start + min(120, max(10, seconds))))
    }
}
