import Foundation
import RawBoyEngine

/** What was found in a clip to be covered, between two times of its file. */
struct VideoCoverFinds: Sendable {
    var found: [VideoFound]
    var from: Double
    var to: Double
}

/**
 * Auto Cover: while it is on, every clip is looked through for faces or private parts in the background and what is found is
 * covered, as soon as the clip is there. No video is exported before all of it has been looked through.
 */
extension VideoEditorModel {
    /** The look Auto Cover starts with: the one last chosen for it. */
    private static let kindKey = "desktop.video.autoCoverKind"
    private static let bareKey = "desktop.video.autoCoverBare"
    private static let detectionKey = "desktop.video.autoCoverDetection"

    /** Read-only remembered Auto Cover look kind (never writes preferences). */
    var rememberedAutoCoverKind: VideoCoverKind {
        store.string(forKey: Self.kindKey).flatMap(VideoCoverKind.init) ?? .leak
    }

    /** Read-only remembered Auto Cover detection level (never writes preferences; never returns 0). */
    var rememberedAutoCoverDetection: Int {
        (store.object(forKey: Self.detectionKey) as? Int)
            .flatMap { $0 > 0 ? VideoCoverDetection($0).level : nil } ?? VideoCoverDetection.standard
    }

    func setAutoCover(_ search: VideoBodySearch?) {
        guard search != project.autoCover?.search else { return }
        coverTrouble = [:]
        let kind = rememberedAutoCoverKind
        let bareOnly = store.bool(forKey: Self.bareKey)
        let remembered = rememberedAutoCoverDetection
        edit { $0.setAutoCover(search, look: .automatic(kind), bareOnly: bareOnly, detection: remembered) }
    }

    /** Covers private parts only where they are bare; the clips are looked through again for that. */
    func setBareOnly(_ on: Bool) {
        guard let auto = project.autoCover, auto.bareOnly != on else { return }
        store.set(on, forKey: Self.bareKey)
        coverTrouble = [:]
        edit { $0.autoCover?.bareOnly = on }
    }

    /** Sets how much Auto Cover detects and covers (0...100); changing to 0% clears untouched automatic covers while hand edits stay. */
    func setAutoCoverDetection(_ level: Int) {
        let clamped = VideoCoverDetection(level).level
        guard let auto = project.autoCover, auto.detection != clamped else { return }
        if !VideoCoverDetection(clamped).isOff { store.set(clamped, forKey: Self.detectionKey) }
        coverTrouble = [:]
        if let work = autoCoverWork {
            supersededCoverWorks.insert(ObjectIdentifier(work))
            work.cancel()
        }
        edit("auto-cover-detection") { $0.setAutoCoverDetection(clamped) }
    }

    /** Changes the look of what Auto Cover found, except where a cover was given a look of its own or made by Find. */
    func changeAutoLook(_ key: String? = nil, _ change: @escaping (inout VideoCover) -> Void) {
        edit(key.map { "auto-cover-\($0)" }) { p in
            guard var auto = p.autoCover else { return }
            let was = auto.look
            change(&auto.look)
            p.autoCover = auto
            let look = auto.look
            p.changeClips { c in
                for k in c.covers.indices where !c.covers[k].own && c.covers[k].found != nil && c.covers[k].looks(like: was) {
                    c.covers[k].takeLook(of: look)
                    c.covers[k].faceLight(at: c.covers[k].firstSeen)
                }
            }
        }
        if let kind = project.autoCover?.look.kind { store.set(kind.rawValue, forKey: Self.kindKey) }
    }

    /** The same kind of look for all of them, drawn anew. */
    func varyAutoLook() {
        changeAutoLook { l in
            l.leak = VideoCoverLeak(Censor.leak(VideoCover.gentleLeaks.randomElement()))
            l.flare = VideoCoverFlare(Censor.flare(VideoCover.gentleFlares.randomElement()))
        }
    }

    /** The clips that are waiting to be looked through, as far as their files can be opened. */
    private func waiting(_ p: VideoProject, _ m: VideoMaterial) -> [(clip: VideoClip, parts: Set<VideoBodyPart>)] {
        p.unsearched.filter { $0.clip.isPhoto ? m.stills[$0.clip.path] != nil : m.media[$0.clip.path] != nil }
    }

    /** How many clips of the version on screen Auto Cover still has to look through. */
    var clipsToCover: Int { waiting(shown, material).count }

    /** Looks through the clips that haven't been yet, one after another in the background. */
    func coverByItself() {
        if let auto = project.autoCover, VideoCoverDetection(auto.detection).isOff { return }
        guard !coveringByItself, !waiting(shown, material).isEmpty else { return }
        coveringByItself = true
        Task {
            defer { coveringByItself = false }
            var taken = Set<String>()
            while let next = waiting(shown, material).first(where: { coverTrouble[$0.clip.path] == nil }) {
                let bareOnly = project.autoCover?.bareOnly ?? false
                let detection = project.autoCover?.detection ?? VideoCoverDetection.standard
                let work = VideoWork()
                let workId = ObjectIdentifier(work)
                autoCoverWork = work
                defer {
                    if autoCoverWork === work { autoCoverWork = nil }
                    supersededCoverWorks.remove(workId)
                }
                do {
                    let finds = try await finds(next.parts, in: next.clip, bareOnly: bareOnly, detection: detection, work: work)
                    // Switched off or to something else meanwhile: once more, for what is wanted now.
                    guard let auto = project.autoCover, auto.bareOnly == bareOnly, auto.detection == detection, auto.search.parts.isSuperset(of: next.parts) else { continue }
                    take(finds, for: next.clip, next.parts, bareOnly: bareOnly, detection: detection)
                    // What is known already comes back at once: the same thing over and over mustn't keep the app from doing anything else.
                    if !taken.insert("\(next.clip.id)|\(Self.key(next.parts, next.clip, bareOnly, detection))").inserted { try await Task.sleep(nanoseconds: 100_000_000) }
                    // What came of it has to be in the project, or this would go on for ever.
                    if let now = project.clip(next.clip.id), now == next.clip { return }
                } catch is CancellationError {
                    if supersededCoverWorks.remove(workId) != nil { continue }
                    // Cancelled: switched off, rather than started once more. What is covered stays covered.
                    if project.autoCover != nil {
                        edit { $0.autoCover = nil }
                        message = "Auto Cover is off now, and \(next.clip.name) hasn't been looked through. What was covered so far stays covered."
                    }
                    return
                } catch {
                    coverTrouble[next.clip.path] = error.localizedDescription
                    message = "Auto Cover can't look through \(next.clip.name): \(error.localizedDescription) The video can't be exported until that clip "
                        + "is left out or Auto Cover is off."
                }
            }
        }
    }

    /** What a search depends on. */
    private static func key(_ parts: Set<VideoBodyPart>, _ clip: VideoClip, _ bareOnly: Bool, _ detection: Int) -> String {
        "\(bareOnly)|\(detection)|\(clip.path)|\(clip.turns)|\(clip.flip)|\(clip.sourceIn)|\(clip.sourceOut)|\(clip.hold != nil)|\(parts.map(\.rawValue).sorted())"
    }

    /** [parts] in all of [clip], from an earlier search if there was one, else looked for now. */
    private func finds(_ parts: Set<VideoBodyPart>, in clip: VideoClip, bareOnly: Bool, detection: Int, work: VideoWork = VideoWork()) async throws -> VideoCoverFinds {
        let level = VideoCoverDetection(detection)
        if level.isOff { return VideoCoverFinds(found: [], from: clip.sourceIn, to: clip.hold != nil ? clip.sourceIn : clip.sourceOut) }
        let key = Self.key(parts, clip, bareOnly, level.level)
        // The export and the preview may want the same clip.
        while coverSearches.contains(key) {
            try work.check()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let known = coverFinds[key] { return known }
        coverSearches.insert(key)
        defer { coverSearches.remove(key) }
        let finds = try await find(parts, in: clip, fabric: bareOnly, detection: level, work: work)
        coverFinds[key] = finds
        return finds
    }

    /** Covers what was found in [clip], unless it has become another picture meanwhile. It belongs to the clip, not to an undo step. */
    private func take(_ finds: VideoCoverFinds, for clip: VideoClip, _ parts: Set<VideoBodyPart>, bareOnly: Bool, detection: Int) {
        guard let look = project.autoCover?.look else { return }
        let level = VideoCoverDetection(detection)
        learn { p in
            p.changeClip(clip.id) { c in
                guard c.hasPicture(of: clip) else { return }
                c.cover(covers(finds, in: clip, bareOnly: bareOnly, detection: level) { look },
                        parts: parts, from: finds.from, to: finds.to, bareOnly: bareOnly, detection: level.level, autoLook: look)
            }
        }
    }

    /** [p] with everything covered that Auto Cover has to: for an export, which mustn't be written without. */
    func withCovers(_ p: VideoProject, _ m: VideoMaterial, work: VideoWork) async throws -> VideoProject {
        guard let auto = p.autoCover else { return p }
        var p = p
        let level = VideoCoverDetection(auto.detection)
        if level.isOff { return p }
        for next in waiting(p, m) {
            let found: VideoCoverFinds
            do {
                found = try await finds(next.parts, in: next.clip, bareOnly: auto.bareOnly, detection: level.level, work: work)
            } catch let e where !(e is CancellationError) {
                throw VideoFinder.Trouble(message: "Auto Cover couldn't look through \(next.clip.name), so nothing was written. \(e.localizedDescription)")
            }
            let made = covers(found, in: next.clip, bareOnly: auto.bareOnly, detection: level) { auto.look }
            p.changeClip(next.clip.id) { $0.cover(made, parts: next.parts, from: found.from, to: found.to, bareOnly: auto.bareOnly, detection: level.level, autoLook: auto.look) }
        }
        if let left = waiting(p, m).first {
            throw VideoFinder.Trouble(message: "Auto Cover couldn't cover all of \(left.clip.name), so nothing was written.")
        }
        return p
    }

    /** Waits until nothing in the picture is left to be covered; throws when that can't be, or when it was switched off meanwhile. */
    func untilCovered() async throws {
        if let auto = shown.autoCover, VideoCoverDetection(auto.detection).isOff { return }
        guard !waiting(shown, material).isEmpty, let asked = shown.autoCover else { return }
        while !waiting(shown, material).isEmpty {
            guard waiting(shown, material).contains(where: { coverTrouble[$0.clip.path] == nil }) else {
                throw VideoFinder.Trouble(message: "Auto Cover couldn't look through every clip.")
            }
            coverByItself()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        // Nothing waits any more when it is off, but nothing is covered either: that isn't what was asked for.
        guard shown.coversShown, let now = shown.autoCover, !VideoCoverDetection(now.detection).isOff,
              now.search.parts.isSuperset(of: asked.search.parts) else {
            throw VideoFinder.Trouble(message: "Auto Cover was switched off or changed before every clip was looked through.")
        }
    }
}
