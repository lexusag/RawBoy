import Foundation
import RawBoyEngine

/** What was found in a clip to be covered, between two times of its file. */
struct VideoCoverFinds: Sendable {
    var found: [(part: VideoBodyPart, track: VideoTrack)]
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

    func setAutoCover(_ search: VideoBodySearch?) {
        guard search != project.autoCover?.search else { return }
        coverTrouble = [:]
        let kind = store.string(forKey: Self.kindKey).flatMap(VideoCoverKind.init) ?? .leak
        edit { $0.setAutoCover(search, look: .automatic(kind)) }
    }

    /** Changes the look of what Auto Cover found, except where a cover was given a look of its own. */
    func changeAutoLook(_ key: String? = nil, _ change: @escaping (inout VideoCover) -> Void) {
        edit(key.map { "auto-cover-\($0)" }) { p in
            guard var auto = p.autoCover else { return }
            let was = auto.look
            change(&auto.look)
            p.autoCover = auto
            let look = auto.look
            p.changeClips { c in
                for k in c.covers.indices where c.covers[k].found != nil && c.covers[k].looks(like: was) {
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
        guard !coveringByItself, !waiting(shown, material).isEmpty else { return }
        coveringByItself = true
        Task {
            defer { coveringByItself = false }
            while let next = waiting(shown, material).first(where: { coverTrouble[$0.clip.path] == nil }) {
                do {
                    let finds = try await finds(next.parts, in: next.clip)
                    if project.autoCover != nil { take(finds, for: next.clip, next.parts) }
                    // What came of it has to be in the project, or this would go on for ever.
                    if let now = project.clip(next.clip.id), now == next.clip { return }
                } catch is CancellationError {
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

    /** [parts] in all of [clip], from an earlier search if there was one, else looked for now. */
    private func finds(_ parts: Set<VideoBodyPart>, in clip: VideoClip, work: VideoWork = VideoWork()) async throws -> VideoCoverFinds {
        let key = "\(clip.path)|\(clip.turns)|\(clip.flip)|\(clip.sourceIn)|\(clip.sourceOut)|\(clip.hold != nil)|\(parts.map(\.rawValue).sorted())"
        // The export and the preview may want the same clip.
        while coverSearches.contains(key) {
            try work.check()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if let known = coverFinds[key] { return known }
        coverSearches.insert(key)
        defer { coverSearches.remove(key) }
        let finds: VideoCoverFinds
        if let coverFinder { finds = try await coverFinder(clip, parts) } else { finds = try await find(parts, in: clip, work: work) }
        coverFinds[key] = finds
        return finds
    }

    /** Covers what was found in [clip], unless it has become another picture meanwhile. It belongs to the clip, not to an undo step. */
    private func take(_ finds: VideoCoverFinds, for clip: VideoClip, _ parts: Set<VideoBodyPart>) {
        guard let look = project.autoCover?.look else { return }
        var left = 0
        learn { p in
            p.changeClip(clip.id) { c in
                guard c.path == clip.path, c.turns == clip.turns, c.flip == clip.flip else { return }
                left = c.cover(covers(finds, in: clip) { look }, parts: parts, from: finds.from, to: finds.to)
            }
        }
        if left > 0 { tooMany(left, clip) }
    }

    /** [p] with everything covered that Auto Cover has to: for an export, which mustn't be written without. */
    func withCovers(_ p: VideoProject, _ m: VideoMaterial, work: VideoWork) async throws -> VideoProject {
        guard let look = p.autoCover?.look else { return p }
        var p = p
        for next in waiting(p, m) {
            let found: VideoCoverFinds
            do {
                found = try await finds(next.parts, in: next.clip, work: work)
            } catch let e where !(e is CancellationError) {
                throw VideoFinder.Trouble(message: "Auto Cover couldn't look through \(next.clip.name), so nothing was written. \(e.localizedDescription)")
            }
            let made = covers(found, in: next.clip) { look }
            var left = 0
            p.changeClip(next.clip.id) { left = $0.cover(made, parts: next.parts, from: found.from, to: found.to) }
            if left > 0 { tooMany(left, next.clip) }
        }
        return p
    }

    /** Waits until nothing in the picture is left to be covered; false when that can't be. */
    func untilCovered() async -> Bool {
        while !waiting(shown, material).isEmpty {
            guard waiting(shown, material).contains(where: { coverTrouble[$0.clip.path] == nil }) else { return false }
            coverByItself()
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return true
    }
}
