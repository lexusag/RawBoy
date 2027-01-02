import AppKit
import AVFoundation
import RawBoyEngine

/**
 * Writes down what is said in a file, word by word. The app's speech model does it on this Mac; the sound never leaves it.
 * [language] is a two-letter code, nil to let the model decide. [status] is told what is going on when it takes long.
 */
protocol VideoCaptioning: AnyObject, Sendable {
    func transcribe(_ url: URL, language: String?, work: VideoWork, status: @escaping @Sendable (String) -> Void) async throws -> VideoTranscript
}

/** A copy with frames in between that is being made. */
struct VideoBetweenJob {
    let copy: VideoSmoothCopy
    let work: VideoWork
}

// Finding things in the clips and making things from them: following, covering, steadying, captions, voices.
extension VideoEditorModel {
    /**
     * Runs a long job beside the editing, with its progress and Cancel in the corner; nil when it stopped or failed.
     * One job works at a time: this one waits until those asked for before it are done.
     */
    func perform<T: Sendable>(_ name: String, work: VideoWork = VideoWork(), _ body: @escaping @Sendable (VideoWork) async throws -> T) async -> T? {
        do {
            return try await inQueue(name, work: work) {
                try await Task.detached(priority: .userInitiated) { try await body(work) }.value
            }
        } catch is CancellationError {
            return nil
        } catch {
            message = "\(name): \(error.localizedDescription)"
            return nil
        }
    }

    /** `perform` for a caller that handles its own failures: throws them, and CancellationError when [work] is cancelled while waiting. */
    func inQueue<T: Sendable>(_ name: String, work: VideoWork, _ body: @Sendable () async throws -> T) async throws -> T {
        let line = VideoTaskLine(name: name, work: work, waiting: !jobLine.isEmpty)
        works.append(line)
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, let i = self.works.firstIndex(where: { $0.id == line.id }) else { return }
                if abs(self.works[i].progress - work.progress) > 0.004 { self.works[i].progress = work.progress }
            }
        }
        defer {
            ticker.cancel()
            works.removeAll { $0.id == line.id }
        }
        guard await takeTurn(line.id, work) else { throw CancellationError() }
        defer { endTurn(line.id) }
        if let i = works.firstIndex(where: { $0.id == line.id }), works[i].waiting { works[i].waiting = false }
        return try await body()
    }

    /**
     * Lines [ticket] up behind the jobs asked for earlier and returns when it is the first; false when [work] or the task
     * was cancelled, or [stopped] said so, before that. After true, `endTurn` has to follow.
     * A job must not ask for a second turn while it has one: it would wait for itself.
     */
    func takeTurn(_ ticket: UUID, _ work: VideoWork, stopped: @Sendable () -> Bool = { false }) async -> Bool {
        jobLine.append(ticket)
        while true {
            if work.isCancelled || Task.isCancelled || stopped() {
                endTurn(ticket)
                return false
            }
            if jobLine.first == ticket { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func endTurn(_ ticket: UUID) { jobLine.removeAll { $0 == ticket } }

    /** Files whose import converts them first (RAW takes, formats AVFoundation can't open): as heavy as any other job. */
    nonisolated static func needsConversion(_ urls: [URL]) -> Bool {
        urls.contains { $0.pathExtension.lowercased() == "rbraw" || VideoConverter.isForeign($0) }
    }

    /**
     * Runs [body] once the frame jobs asked for before it are done: side by side they only take each other's time and memory.
     * nil when [work] was cancelled while waiting.
     */
    func inTurn<T>(_ work: VideoWork, _ body: @MainActor () async throws -> T) async rethrows -> T? {
        frameQueue.append(work)
        defer { if let i = frameQueue.firstIndex(where: { $0 === work }) { frameQueue.remove(at: i) } }
        while frameQueue.first !== work, !work.isCancelled, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
        return work.isCancelled || Task.isCancelled ? nil : try await body()
    }

    // MARK: Following and covering

    /** Starts choosing what to follow or cover: people and faces in the frame are outlined, a box can be drawn. */
    func startPicking(_ what: VideoPick) {
        guard let clip = selectedClip, !clip.isPhoto || what != .follow else { return }
        player.pause()
        if clipAtPlayhead?.id != clip.id, let i = selectedIndex { seek(to: shown.starts[i] + clip.duration / 2) }
        found = []
        pickPicture = nil
        picking = what
        let start = selectedIndex.map { shown.starts[$0] } ?? 0
        let t = clip.sourceTime(at: currentTime - start)
        Task {
            guard let frame = await ownFrame(clip, at: t, longSide: 1280) else { return }
            let picture = await graded(frame, clip, clip.grade, height: 720)
            if picking == what, selected == clip.id { pickPicture = picture }
        }
        Task {
            let boxes = await subjects(of: clip, parts: what != .follow)
            guard picking == what, selected == clip.id else { return }
            found = boxes
        }
    }

    /** People and faces in [clip]'s frame under the playhead, in its upright picture, and private parts when [parts]. */
    private func subjects(of clip: VideoClip, parts: Bool) async -> [VideoFinder.Found] {
        guard let i = shown.clips.firstIndex(where: { $0.id == clip.id }) else { return [] }
        let t = clip.sourceTime(at: currentTime - shown.starts[i])
        let intimate = parts ? ((try? await inFrame(clip, at: t, VideoBodySearch.intimate.parts)) ?? []).map { VideoFinder.Found(subject: .init($0.part), rect: $0.rect) } : []
        guard let m = material.media[clip.path] else {
            return intimate + (parts ? ((try? await inFrame(clip, at: t, [.face])) ?? []).map { VideoFinder.Found(subject: .face, rect: $0.rect) } : [])
        }
        let people = await Task.detached(priority: .userInitiated) { () -> [VideoFinder.Found] in
            guard let frame = VideoFrames.one(m, at: t, longSide: 1280, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else { return [] }
            return VideoFinder.subjects(in: frame, turns: m.turns + clip.turns, flip: clip.flip)
        }.value
        // The smaller ones last, so that they lie on top and can be clicked.
        return (people + intimate).sorted { $0.rect.w * $0.rect.h > $1.rect.w * $1.rect.h }
    }

    /** The [parts] in one frame or photo of [clip]. */
    private func inFrame(_ clip: VideoClip, at t: Double, _ parts: Set<VideoBodyPart>, fabric: Bool = false,
                         detection: VideoCoverDetection = VideoCoverDetection()) async throws -> [VideoSighting] {
        guard !detection.isOff else { return [] }
        let m = material.media[clip.path]
        return try await Task.detached(priority: .userInitiated) { () -> [VideoSighting] in
            if clip.isPhoto {
                guard let image = VideoStill.image(URL(fileURLWithPath: clip.path), maxSide: 1280) else {
                    throw VideoFinder.Trouble(message: "The photo can't be opened.")
                }
                return try VideoFinder.sightings(in: image, turns: clip.turns, flip: clip.flip, parts, fabric: fabric, detection: detection)
            }
            guard let m, let frame = VideoFrames.one(m, at: t, longSide: 1280, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) else {
                throw VideoFinder.Trouble(message: "The frame can't be read.")
            }
            return try VideoFinder.sightings(in: frame, turns: m.turns + clip.turns, flip: clip.flip, parts, fabric: fabric, detection: detection)
        }.value
    }

    /** Follows whoever is largest in the frame, or what draws the eye when nobody is there. */
    func followSubject(_ id: UUID) {
        guard let i = shown.clips.firstIndex(where: { $0.id == id }) else { return }
        let clip = shown.clips[i]
        let at = currentTime >= shown.starts[i] && currentTime < shown.starts[i] + clip.duration ? currentTime - shown.starts[i] : clip.duration / 2
        let t = clip.sourceTime(at: at)
        followSubject(id, at: t, in: versionID)
    }

    /** Follows the subject in clip [id] starting at source time [sourceTime], applied to [version] (nil = main edit). */
    func followSubject(_ id: UUID, at sourceTime: Double, in version: UUID?) {
        guard let clip = project.clips.first(where: { $0.id == id }), !clip.isPhoto, clip.hold == nil,
              let media = material.media[clip.path] else { return }
        let follower = subjectFollower
        Task {
            let outcome: (subject: VideoFinder.Subject, track: VideoTrack)?? = await perform("Following in \(clip.name)") { work in
                try follower(media, clip, sourceTime, work)
            }
            guard let unwrapped = outcome else { return }
            guard let result = unwrapped else {
                message = "Nothing to follow was found in this frame. Choose it on the picture instead."
                return
            }
            guard stillShows(clip) else { return }
            edit { $0.applyFollow(result.track, to: id, in: version) }
        }
    }

    /** Runs subject detection and tracking off `@MainActor` without touching UI state (`works`, `message`, playhead, selection). */
    func findSubjectFollow(
        for clip: VideoClip,
        media: VideoMedia,
        at sourceTime: Double,
        work: VideoWork
    ) async throws -> (subject: VideoFinder.Subject, track: VideoTrack)? {
        let follower = subjectFollower
        return try await Task.detached(priority: .userInitiated) {
            try follower(media, clip, sourceTime, work)
        }.value
    }

    /** What was picked on the picture: [rect] in the clip's upright picture. */
    func picked(_ rect: VideoRect, _ subject: VideoFinder.Subject) {
        guard let what = picking, let clip = selectedClip, let i = selectedIndex else { return }
        picking = nil
        found = []
        let t = clip.sourceTime(at: currentTime - shown.starts[i])
        switch what {
        case .follow: follow(clip.id, rect, subject, at: t)
        case .cover(let kind): cover(clip.id, kind, rect, subject, at: t)
        }
    }

    private func track(_ clip: VideoClip, _ rect: VideoRect, _ subject: VideoFinder.Subject, at t: Double, name: String) async -> VideoTrack? {
        guard !clip.isPhoto, clip.hold == nil, let m = material.media[clip.path] else {
            // Nothing moves in a photo or a held frame.
            return VideoTrack(points: [VideoTrackPoint(t: t, x: rect.midX, y: rect.midY, w: rect.w, h: rect.h)])
        }
        // A little past both ends, for trims that open them again.
        let from = max(0, clip.sourceIn - 1), to = min(m.duration, clip.sourceOut + 1)
        return await perform(name) { work in
            try VideoFinder.track(m, turns: clip.turns, flip: clip.flip, from: from, to: to, start: t, box: rect, subject: subject, work: work)
        }
    }

    private func follow(_ id: UUID, _ rect: VideoRect, _ subject: VideoFinder.Subject, at t: Double) {
        guard let clip = shown.clips.first(where: { $0.id == id }) else { return }
        let version = versionID
        Task {
            guard let track = await track(clip, rect, subject, at: t, name: "Following in \(clip.name)"), stillShows(clip) else { return }
            edit { $0.applyFollow(track, to: id, in: version) }
        }
    }

    /**
     * Whether [clip], as it was when a search in it began, still shows the same picture. Places found in it mean nothing once
     * it was turned, mirrored or replaced; the person is told then.
     */
    private func stillShows(_ clip: VideoClip) -> Bool {
        guard let now = project.clip(clip.id) else { return false }
        if now.hasPicture(of: clip) { return true }
        message = "\(clip.name) was turned, mirrored or replaced meanwhile, so what was found in it isn't used. Try again."
        return false
    }

    private func cover(_ id: UUID, _ kind: VideoCoverKind, _ rect: VideoRect, _ subject: VideoFinder.Subject, at t: Double) {
        guard let clip = shown.clips.first(where: { $0.id == id }) else { return }
        coverKind = kind
        Task {
            var track: VideoTrack?
            // Where a private part is has to be found from the body in every frame: there is little on skin for a tracker to hold.
            if let part = subject.part, part != .face, !clip.isPhoto, clip.hold == nil {
                guard let found = try? await find([part], in: clip).found else { return }
                track = found.map(\.track).first { $0.at(t).map { !$0.isAbsent && $0.box.touches(rect) } ?? false }
            }
            if track == nil { track = await self.track(clip, rect, subject, at: t, name: "Covering in \(clip.name)") }
            guard let track, stillShows(clip) else { return }
            var c = VideoCover.new(kind, track, at: t)
            // Its box holds the whole part already.
            if subject.part != nil, subject != .face { c.size = VideoBodyPart.chest.coverSize }
            edit { p in
                p.changeClip(id) { $0.covers.append(c) }
                showCovers(&p)
            }
        }
    }

    /** Every face or part of [parts] in all of [clip], a little past both ends for trims that open them again. */
    func find(_ parts: Set<VideoBodyPart>, in clip: VideoClip, fabric: Bool = false,
              detection: VideoCoverDetection = VideoCoverDetection(), work: VideoWork = VideoWork(),
              showInWorks: Bool = true) async throws -> VideoCoverFinds {
        if detection.isOff {
            return VideoCoverFinds(found: [], from: clip.sourceIn, to: clip.hold != nil ? clip.sourceIn : clip.sourceOut)
        }
        if let coverFinderWithDetection { return try await coverFinderWithDetection(clip, parts, detection) }
        if let coverFinder { return try await coverFinder(clip, parts) }
        guard !clip.isPhoto, clip.hold == nil, let m = material.media[clip.path] else {
            let t = clip.sourceIn
            return VideoCoverFinds(found: try await inFrame(clip, at: t, parts, fabric: fabric, detection: detection).map { s in
                VideoFound(part: s.part, track: VideoTrack(points: [VideoTrackPoint(t: t, x: s.rect.midX, y: s.rect.midY, w: s.rect.w, h: s.rect.h)]),
                           fabric: s.fabric.map { [VideoFabric(t: t, share: $0)] } ?? [])
            }, from: t, to: t)
        }
        let from = max(0, clip.sourceIn - 1), to = min(m.duration, clip.sourceOut + 1)
        let found: Result<[VideoFound], VideoFinder.Trouble>?
        if showInWorks {
            // Its trouble is the caller's to tell.
            found = await perform("Looking through \(clip.name)", work: work) { work -> Result<[VideoFound], VideoFinder.Trouble> in
                do {
                    return .success(try VideoFinder.find(parts, in: m, turns: clip.turns, flip: clip.flip, from: from, to: to, fabric: fabric,
                                                         detection: detection, work: work))
                } catch let e where !(e is CancellationError) {
                    return .failure(VideoFinder.Trouble(message: e.localizedDescription))
                }
            }
        } else {
            found = await Task.detached(priority: .userInitiated) { () -> Result<[VideoFound], VideoFinder.Trouble>? in
                do {
                    return .success(try VideoFinder.find(parts, in: m, turns: clip.turns, flip: clip.flip, from: from, to: to, fabric: fabric,
                                                         detection: detection, work: work))
                } catch is CancellationError {
                    return nil
                } catch {
                    return .failure(VideoFinder.Trouble(message: error.localizedDescription))
                }
            }.value
        }
        guard let found else { throw CancellationError() }
        // To the end of the file is to the end of the clip, however either was rounded.
        return VideoCoverFinds(found: try found.get(), from: from, to: to < m.duration ? to : max(to, clip.sourceOut, clip.sourceDuration))
    }

    /** Covers with [look] for what was found in [clip]; with [bareOnly] none where a private part is dressed. */
    func covers(_ finds: VideoCoverFinds, in clip: VideoClip, bareOnly: Bool = false,
                detection: VideoCoverDetection = VideoCoverDetection(), _ look: () -> VideoCover) -> [VideoCover] {
        guard !detection.isOff else { return [] }
        let paths = finds.found.compactMap { f in (bareOnly ? f.bare(detection: detection) : f.track).map { VideoCoverPath(part: f.part, track: $0) } }
        return VideoCoverPath.tidied(paths).map { f in
            var c = VideoCover(kind: .blur, track: f.track)
            c.takeLook(of: look())
            // Its light comes from the side it is on when it is first seen.
            c.faceLight(at: c.firstSeen)
            c.found = f.part
            c.size = f.part.coverSize
            return c
        }
    }

    /** What to do where [p] has more covers at once than are drawn, between [from] and [to] on its timeline; nil when all are. */
    func crowdedNote(_ p: VideoProject, from: Double = 0, to: Double = .infinity) -> String? {
        p.crowdedCovers(from: from, to: to).first.map { c in
            "\(c.clip.name) has more than \(VideoCover.most) covers at once at \(VideoEditBar.clock(c.at)), and only \(VideoCover.most) can be drawn. "
                + "Remove some that hide nothing, or cover several things with one."
        }
    }

    /** Looks through the whole clip and covers what is found, with the look last used. */
    func coverFound(_ search: VideoBodySearch, in id: UUID) {
        guard let clip = shown.clip(id) else { return }
        player.pause()
        Task {
            let finds: VideoCoverFinds
            do {
                finds = try await find(search.parts, in: clip)
            } catch {
                if !(error is CancellationError) { message = "Cannot look through \(clip.name): \(error.localizedDescription)" }
                return
            }
            guard stillShows(clip) else { return }
            if finds.found.isEmpty { message = "\(search.nothing) in \(clip.name). Use Cover Something… to cover by hand." }
            let kind = coverKind
            let covers = covers(finds, in: clip) { .automatic(kind) }.map { cover -> VideoCover in
                var cover = cover
                cover.own = true
                return cover
            }
            edit { p in
                p.changeClip(id) { $0.cover(covers, parts: search.parts, from: finds.from, to: finds.to, automatic: false) }
                if !covers.isEmpty { showCovers(&p) }
            }
        }
    }

    private func showCovers(_ p: inout VideoProject) {
        p.coversShown = true
        if let v = p.versions.firstIndex(where: { $0.id == versionID }) { p.versions[v].coversShown = true }
    }

    /** Gives all of a clip's covers the look of cover [cover]. */
    func useLookForAll(_ clip: UUID, _ cover: UUID) {
        edit { p in
            p.changeClip(clip) { c in
                guard let from = c.covers.first(where: { $0.id == cover }) else { return }
                for k in c.covers.indices where c.covers[k].id != cover {
                    c.covers[k].takeLook(of: from)
                    c.covers[k].faceLight(at: c.covers[k].firstSeen)
                }
            }
        }
    }

    func removeCover(_ clip: UUID, _ cover: UUID) { edit { $0.changeClip(clip) { $0.covers.removeAll { $0.id == cover } } } }

    func removeCovers(_ clip: UUID) { edit { $0.changeClip(clip) { $0.covers = [] } } }

    func editCover(_ clip: UUID, _ cover: UUID, _ key: String? = nil, _ change: @escaping (inout VideoCover) -> Void) {
        edit(key.map { "\($0)-\(cover)" }) { $0.changeCover(clip, cover, change) }
    }

    // MARK: Steadying

    func setStabilise(_ on: Bool) { editSelected { $0.stabilise = on } }

    /** Finds out in the background what [p] needs to know about its files: movement, speech, beats, frames in between. */
    func lookInto(_ p: VideoProject) {
        findDrops()
        makeBetween()
        makePatches()
        makeTapes(p)
        coverByItself()
        findFaces(p)
        for path in Set(p.clips.filter { $0.stabilise && !$0.isPhoto }.map(\.path)) where material.steady[path] == nil {
            guard let m = material.media[path], lookingInto.insert("steady|\(path)").inserted else { continue }
            Task {
                let s = await perform("Steadying \(m.url.lastPathComponent)") { try VideoShake.analyse(m, work: $0) }
                lookingInto.remove("steady|\(path)")
                guard let s else {
                    // Cancelled: switched off again, rather than started once more.
                    edit { q in for i in q.clips.indices where q.clips[i].path == path { q.clips[i].stabilise = false } }
                    return
                }
                material.steady[path] = s
                scheduleRebuild()
            }
        }
        if p.audio.contains(where: { $0.duck < 1 }) {
            let speaking = p.clips.filter { !$0.isPhoto && $0.volume > 0 && $0.hold == nil }.map(\.path) + p.audio.filter(\.isVoice).map(\.path)
            for path in Set(speaking) where p.speech[path] == nil { findSpeech(path) }
        }
        for path in Set(p.audio.filter { !$0.isVoice }.map(\.path)) where beats[path] == nil { findBeats(path) }
    }

    private func findSpeech(_ path: String) {
        guard let m = material.media[path], m.audio != nil, lookingInto.insert("speech|\(path)").inserted else { return }
        Task {
            let spans = await perform("Listening for speech in \(m.url.lastPathComponent)") { try await VideoSound.speech(m.url, duration: m.duration, work: $0) }
            // Stopped: the music dips for the whole clip, as it did.
            guard let spans else { return }
            lookingInto.remove("speech|\(path)")
            // What was heard belongs to the file, not to an undo step.
            project.speech[path] = spans
            scheduleRebuild()
        }
    }

    func findBeatsIfNeeded(for path: String) {
        guard beats[path] == nil else { return }
        findBeats(path)
    }

    private func findBeats(_ path: String) {
        guard lookingInto.insert("beats|\(path)").inserted else { return }
        let url = URL(fileURLWithPath: path)
        Task {
            let found = await Task.detached(priority: .utility) { () -> BeatGrid? in
                guard let samples = try? await VideoTimeline.monoSamples(url), samples.count > 44_100 else { return nil }
                return MontageBeats.detect([samples], sampleRate: 44_100)
            }.value
            beatGrids[path] = found
            beats[path] = found?.beats ?? []
            objectWillChange.send()
        }
    }

    // MARK: Sound

    /** Cleans the selected clip's voice (or stops using the clean one). */
    func setVoice(_ on: Bool) {
        guard let clip = selectedClip, let m = material.media[clip.path], m.audio != nil else { return }
        guard on else { return editSelected { $0.voice = nil } }
        let url = VideoCache.derived(from: m.url, "voice", extension: "m4a")
        Task {
            if !VideoCache.isFresh(url, from: m.url) {
                let done: Bool? = await perform("Cleaning the voice in \(clip.name)") { work in
                    try await VideoSound.isolateVoice(m.url, duration: m.duration, to: url, work: work)
                    return true
                }
                guard done == true else { return }
                material.media[url.path] = nil
            }
            edit { p in
                guard let i = p.clips.firstIndex(where: { $0.id == clip.id }) else { return }
                p.clips[i].voice = VideoVoice(path: url.path)
            }
        }
    }

    /** Where sound made here is kept: beside the project, else beside the first clip. */
    var recordingFolder: URL {
        projectURL?.deletingLastPathComponent() ?? project.clips.first.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() }
            ?? FileManager.default.temporaryDirectory
    }

    /** Starts or ends recording a voice-over from the playhead on; the video plays meanwhile. */
    func toggleVoiceOver() {
        if let from = recordingFrom {
            player.pause()
            recordingFrom = nil
            if let url = recorder.stop() { addAudio(url, at: editTime(from), voice: true) }
            return
        }
        guard shown.duration > 0 else { return }
        let folder = recordingFolder
        var n = 1
        var url = folder.appendingPathComponent("Voice-over 1.m4a")
        while FileManager.default.fileExists(atPath: url.path) {
            n += 1
            url = folder.appendingPathComponent("Voice-over \(n).m4a")
        }
        Task {
            do {
                if currentTime >= shown.duration - 0.2 { seek(to: 0) }
                let from = currentTime
                try await recorder.start(to: url)
                recordingFrom = from
                player.play()
            } catch {
                message = error.localizedDescription
            }
        }
    }

    // MARK: Speed

    /** Whether the frames the selected clip's speed shows aren't just the recorded ones. */
    func speedGains(_ clip: VideoClip, from between: VideoBetween) -> Bool {
        clip.gains(from: between, sourceFps: sourceFps(clip), fps: project.fps)
    }

    func setLength(_ seconds: Double) { editSelected { $0.fit(seconds) } }

    /** The copy [clip] should take its frames from at [fps], and the moments in it; nil when the recorded frames do. */
    private func wantedCopy(_ clip: VideoClip, fps: Double, _ m: VideoMaterial) -> (copy: VideoSmoothCopy, media: VideoMedia, times: [Double])? {
        guard !clip.isPhoto, clip.hold == nil, let media = m.media[clip.path], takesFramesFromCopy(clip, fps: fps, media),
              !clip.patches || drops[clip.path] != nil else { return nil }
        let from = max(0, clip.sourceIn - VideoRetime.handle)
        let to = min(media.duration > 0 ? media.duration : clip.sourceOut, clip.sourceOut + VideoRetime.handle)
        let recipe = clip.betweenRecipe(fps: fps)
        let mark = VideoCache.mark(recipe)
        let url = VideoCache.derived(from: media.url, String(format: "%@ %.2f-%.2f %@", clip.between.rawValue, from, to, mark), extension: "mov")
        return (VideoSmoothCopy(path: url.path, from: from, to: to, recipe: recipe), media, clip.shownMoments(from: from, to: to, fps: fps))
    }

    /** Whether the frames [clip] shows at [fps] are made for its speed. */
    private func takesFramesFromCopy(_ clip: VideoClip, fps: Double, _ media: VideoMedia) -> Bool {
        clip.gains(from: clip.between, sourceFps: media.fps, fps: fps) && (clip.between != .drawn || VideoRetime.canDraw)
    }

    /** Whether [clip] has the copy its speed needs at [fps]. */
    private func hasCopy(_ clip: VideoClip, fps: Double) -> Bool {
        guard let s = clip.smooth, s.recipe == clip.betweenRecipe(fps: fps), s.covers(clip.sourceIn, clip.sourceOut) else { return false }
        return FileManager.default.fileExists(atPath: s.path)
    }

    /**
     * Makes the frames the clips' speeds lack in the background, once a change has settled, and stops making those a later
     * change overtook. The copy belongs to the clip, not to an undo step.
     */
    func makeBetween() {
        let fps = project.fps
        let all = project.clips.filter { !$0.hidden } + project.overlays.filter { !$0.hidden && $0.light == nil }.map(\.clip)
        let wanting = all.filter { clip in
            guard clip.between != .recorded, !hasCopy(clip, fps: fps),
                  let media = material.media[clip.path] else { return false }
            return takesFramesFromCopy(clip, fps: fps, media)
        }
        for (id, job) in betweenJobs where !wanting.contains(where: {
            $0.id == id && $0.betweenRecipe(fps: fps) == job.copy.recipe && job.copy.covers($0.sourceIn, $0.sourceOut)
        }) {
            job.work.cancel()
            betweenJobs[id] = nil
        }
        // Switched off, or made after all: the next time is told of again.
        noRoomBetween = noRoomBetween.filter { id, _ in wanting.contains { $0.id == id } }
        for clip in wanting where betweenJobs[clip.id] == nil {
            guard let w = wantedCopy(clip, fps: fps, material) else { continue }
            let url = URL(fileURLWithPath: w.copy.path)
            if VideoCache.isFresh(url, from: w.media.url) {
                take(w.copy, for: clip.id)
                continue
            }
            let work = VideoWork()
            betweenJobs[clip.id] = VideoBetweenJob(copy: w.copy, work: work)
            Task {
                // A slider may still be moving.
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard betweenJobs[clip.id]?.work === work else { return }
                let made: Bool
                do {
                    made = try await writeCopy(clip, w.copy, w.media, w.times, work)
                } catch {
                    // No room: the clip keeps what was asked for, and it is tried again after a later change.
                    if betweenJobs[clip.id]?.work === work {
                        betweenJobs[clip.id] = nil
                        if noRoomBetween.updateValue(w.copy.path, forKey: clip.id) != w.copy.path { message = error.localizedDescription }
                    }
                    return
                }
                // Overtaken by another change, or the clip is gone.
                guard betweenJobs[clip.id]?.work === work else { return }
                betweenJobs[clip.id] = nil
                if made {
                    take(w.copy, for: clip.id)
                } else {
                    // Cancelled or impossible: the recorded frames, rather than starting once more.
                    edit { p in p.changeClip(clip.id) { $0.between = .recorded } }
                }
            }
        }
    }

    /** Works out the sound of clips whose pitch goes with their speed; it takes a moment, and is heard once it is there. */
    private func makeTapes(_ p: VideoProject) {
        for w in VideoTape.wanted(p, material) {
            let file = w.tape.file(for: w.source)
            guard material.media[file.path] == nil, lookingInto.insert(file.path).inserted else { continue }
            Task {
                // A slider may still be moving.
                try? await Task.sleep(nanoseconds: 300_000_000)
                defer { lookingInto.remove(file.path) }
                guard VideoTape.wanted(shown, material).contains(where: { $0.tape.file(for: $0.source) == file }) else { return }
                let made = await Task.detached(priority: .userInitiated) { () -> VideoMedia? in
                    try? await w.tape.make(from: w.source)
                    return try? await VideoMedia.load(file)
                }.value
                // Without it the sound keeps its pitch.
                guard let made else { return }
                material.media[file.path] = made
                rebuildAnew()
            }
        }
    }

    private func writeCopy(_ clip: VideoClip, _ copy: VideoSmoothCopy, _ media: VideoMedia, _ times: [Double], _ work: VideoWork) async throws -> Bool {
        let url = URL(fileURLWithPath: copy.path), between = clip.between, holes = clip.patches ? drops[clip.path]?.holes ?? [] : []
        let done = try await inTurn(work) { () -> Bool in
            // Another clip with the same part may have had it made while this one waited.
            if VideoCache.isFresh(url, from: media.url) { return true }
            let size = VideoRetime.bytes(width: media.width, height: media.height, frames: Double(times.count))
            try VideoRetime.checkRoom(size, free: freeSpace(url.deletingLastPathComponent()), for: clip.name)
            let made: Bool? = await perform(between == .drawn ? "Drawing frames for \(clip.name)" : "Blending \(clip.name)", work: work) { work in
                try await VideoRetime.make(media, between, times: times, from: copy.from, to: copy.to, holes: holes, to: url, work: work)
                return true
            }
            guard made == true else { return false }
            material.media[copy.path] = nil
            betweenMade.insert(copy.path)
            return true
        }
        return done == true
    }

    private func take(_ copy: VideoSmoothCopy, for id: UUID) {
        var found = false
        project.changeClip(id) {
            $0.smooth = copy
            found = true
        }
        guard found else { return }
        rebuildAnew()
        dropOldCopies()
    }

    /** Deletes the copies made since the app started that no clip uses any more; undoing makes one again. */
    private func dropOldCopies() {
        Task {
            // The player lets go of the old one first.
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !jobs.contains(where: \.isActive), !isDragging else { return }
            let used = Set((project.clips + project.overlays.map(\.clip)).flatMap { [$0.smooth?.path, $0.patched?.path] }.compactMap { $0 }
                + betweenJobs.values.map(\.copy.path) + patchJobs.keys)
            for path in betweenMade.subtracting(used) {
                try? FileManager.default.removeItem(atPath: path)
                material.media[path] = nil
                betweenMade.remove(path)
            }
        }
    }

    /** [p] with every copy its clips' speeds need, made now where they aren't there yet, and opened: for an export. */
    func withCopies(_ p: VideoProject, _ m: VideoMaterial, work: VideoWork) async throws -> (VideoProject, VideoMaterial) {
        var p = p, m = m
        let allClips = p.clips.filter { !$0.hidden } + p.overlays.filter { !$0.hidden && $0.light == nil }.map(\.clip)
        for clip in allClips where clip.patches && !clip.isPhoto && clip.hold == nil && drops[clip.path] == nil {
            guard let media = m.media[clip.path] else { continue }
            guard let found = await lookForDrops(media, work: work) else { throw CancellationError() }
            drops[clip.path] = found
        }
        for clip in p.retouched {
            guard let media = m.media[clip.path] else { continue }
            let key = "faces|\(clip.path)"
            while lookingInto.contains(key) {
                try work.check()
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let span = clip.faceSpan(length: media.duration)
            func all(_ f: VideoFaces?) -> Bool { f?.missing(from: span.from, to: span.to).isEmpty == true }
            if all(m.faces[clip.path]) { continue }
            if all(material.faces[clip.path]) {
                m.faces[clip.path] = material.faces[clip.path]
                continue
            }
            guard let found = await lookForFaces(media, span, known: m.faces[clip.path], work: work) else { throw CancellationError() }
            m.faces[clip.path] = found
        }
        let fps = p.fps
        func ensureSmooth(_ clip: inout VideoClip, material m: inout VideoMaterial) async throws {
            guard clip.between != .recorded, let media = m.media[clip.path],
                  clip.gains(from: clip.between, sourceFps: media.fps, fps: fps) else { return }
            if !hasCopy(clip, fps: fps) {
                guard let w = wantedCopy(clip, fps: fps, m) else { return }
                while betweenJobs.values.contains(where: { $0.copy.path == w.copy.path }) {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                if !VideoCache.isFresh(URL(fileURLWithPath: w.copy.path), from: w.media.url) {
                    guard try await writeCopy(clip, w.copy, w.media, w.times, work) else { throw CancellationError() }
                }
                clip.smooth = w.copy
            }
            if let path = clip.smooth?.path, m.media[path] == nil { m.media[path] = try await VideoMedia.load(URL(fileURLWithPath: path)) }
        }
        for i in p.clips.indices where !p.clips[i].hidden { try await ensureSmooth(&p.clips[i], material: &m) }
        for i in p.overlays.indices where !p.overlays[i].hidden && p.overlays[i].light == nil { try await ensureSmooth(&p.overlays[i].clip, material: &m) }
        for i in p.clips.indices where !p.clips[i].hidden && p.clips[i].patches {
            guard let w = wantedPatch(p.clips[i], fps: p.fps, m) else { continue }
            if !hasPatchFile(p.clips[i]) {
                while patchJobs[w.copy.path] != nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                if !VideoCache.isFresh(URL(fileURLWithPath: w.copy.path), from: w.media.url) {
                    guard try await writePatch(w.copy, w.media, work) else { throw CancellationError() }
                }
                p.clips[i].patched = w.copy
            }
            if let path = p.clips[i].patched?.path, m.media[path] == nil { m.media[path] = try await VideoMedia.load(URL(fileURLWithPath: path)) }
        }
        for w in VideoTape.wanted(p, m) {
            let file = w.tape.file(for: w.source)
            guard m.media[file.path] == nil else { continue }
            try work.check()
            try await w.tape.make(from: w.source)
            m.media[file.path] = try await VideoMedia.load(file)
        }
        return (p, m)
    }

    // MARK: Denoise

    /** Gives every clip the same denoise. */
    func denoiseAll(_ denoise: VideoClipDenoise) {
        edit { p in
            for i in p.clips.indices where !p.clips[i].isPhoto { p.clips[i].denoise = denoise }
            for i in p.overlays.indices where !p.overlays[i].clip.isPhoto && p.overlays[i].light == nil { p.overlays[i].clip.denoise = denoise }
        }
    }

    // MARK: Skin retouch

    /** Gives every clip the same retouch. */
    func retouchAll(_ amount: Double) {
        edit { p in for i in p.clips.indices where !p.clips[i].isPhoto { p.clips[i].retouch = amount } }
    }

    /** Whether there is a face in [clip]; nil until it was looked through. */
    func hasFaces(_ clip: VideoClip) -> Bool? {
        let span = clip.faceSpan(length: material.media[clip.path]?.duration ?? 0)
        guard let f = material.faces[clip.path], f.missing(from: span.from, to: span.to).isEmpty else { return nil }
        return f.any(from: clip.sourceIn, to: clip.hold == nil ? clip.sourceOut : clip.sourceIn)
    }

    private func lookForFaces(_ m: VideoMedia, _ span: (from: Double, to: Double), known: VideoFaces?, work: VideoWork = VideoWork()) async -> VideoFaces? {
        let finder = faceFinder
        return await perform("Looking for faces in \(m.url.lastPathComponent)", work: work) { try finder(m, span.from, span.to, known, $0) }
    }

    /** Looks for the faces in the clips that are to be retouched, one job for a file at a time. */
    private func findFaces(_ p: VideoProject) {
        for clip in p.retouched {
            let path = clip.path
            guard let m = material.media[path] else { continue }
            let span = clip.faceSpan(length: m.duration)
            guard material.faces[path]?.missing(from: span.from, to: span.to).isEmpty != true, lookingInto.insert("faces|\(path)").inserted else { continue }
            Task {
                let found = await lookForFaces(m, span, known: material.faces[path])
                lookingInto.remove("faces|\(path)")
                guard let found else {
                    // Cancelled: switched off again, rather than started once more.
                    edit { q in
                        for i in q.clips.indices where q.clips[i].path == path { q.clips[i].retouch = 0 }
                        for i in q.overlays.indices where q.overlays[i].clip.path == path { q.overlays[i].clip.retouch = 0 }
                    }
                    return
                }
                material.faces[path] = found
                scheduleRebuild()
            }
        }
    }

    // MARK: Dropped frames

    /** Switches patching on for every clip. */
    func patchAll() {
        edit { p in for i in p.clips.indices where !p.clips[i].isPhoto { p.clips[i].patches = true } }
    }

    /** What is known to be missing in [clip]'s file: all of it once it was looked through, else what its frames' times tell. */
    func knownDrops(in clip: VideoClip) -> VideoDrops? { drops[clip.path] ?? gaps[clip.path] }

    /** Moves the playhead to the next (or last) place in [clip] where frames are missing, round and round. */
    func goToDrop(in clip: VideoClip, forward: Bool) {
        guard let i = shown.clips.firstIndex(where: { $0.id == clip.id }), let all = knownDrops(in: clip) else { return }
        // A step into the hole: the first frame that is missing.
        let places = all.holes(from: clip.sourceIn, to: clip.sourceOut).map { shown.starts[i] + clip.offset(ofSource: $0.from + $0.step) }
        let near = 0.5 / VideoRate.exact(shown.fps), t = currentTime
        guard let to = forward ? places.first(where: { $0 > t + near }) ?? places.first : places.last(where: { $0 < t - near }) ?? places.last else { return }
        player.pause()
        seek(to: to)
    }

    private func lookForDrops(_ m: VideoMedia, work: VideoWork = VideoWork()) async -> VideoDrops? {
        await perform("Looking for dropped frames in \(m.url.lastPathComponent)", work: work) { try VideoDropFinder.analyse(m, work: $0) }
    }

    /** Reads every clip's frame times, and looks through those whose dropped frames are to be patched. */
    private func findDrops() {
        for clip in project.clips where !clip.isPhoto && !clip.hidden {
            let path = clip.path
            guard let m = material.media[path] else { continue }
            if gaps[path] == nil, lookingInto.insert("gaps|\(path)").inserted {
                Task {
                    let found = await Task.detached(priority: .utility) { VideoDropFinder.gaps(m) }.value
                    if let found { gaps[path] = found }
                }
            }
            guard clip.patches, clip.hold == nil, drops[path] == nil, lookingInto.insert("drops|\(path)").inserted else { continue }
            Task {
                let found = await lookForDrops(m)
                lookingInto.remove("drops|\(path)")
                guard let found else {
                    // Cancelled: switched off again, rather than started once more.
                    leaveDrops(in: path)
                    return
                }
                drops[path] = found
                scheduleRebuild()
            }
        }
    }

    private func leaveDrops(in path: String) {
        edit { p in for i in p.clips.indices where p.clips[i].path == path { p.clips[i].patches = false } }
    }

    /** The file with new frames that [clip] should have; nil when nothing is missing or its speed has a copy with all frames. */
    private func wantedPatch(_ clip: VideoClip, fps: Double, _ m: VideoMaterial) -> (copy: VideoPatchCopy, media: VideoMedia)? {
        guard clip.patches, !clip.isPhoto, clip.hold == nil, let media = m.media[clip.path], !takesFramesFromCopy(clip, fps: fps, media),
              let w = drops[clip.path]?.wanted(from: clip.sourceIn, to: clip.sourceOut, length: media.duration, handle: VideoRetime.handle)
        else { return nil }
        let recipe = w.holes.map { String(format: "%.4f %.4f %d", $0.from, $0.to, $0.missing) }.joined(separator: " ")
        let url = VideoCache.derived(from: media.url, String(format: "patched %.2f-%.2f %@", w.from, w.to, VideoCache.mark(recipe)), extension: "mov")
        return (VideoPatchCopy(path: url.path, from: w.from, to: w.to, holes: w.holes), media)
    }

    /** Whether [clip] has a file with a frame for each one it lacks, or lacks none. */
    func hasPatch(_ clip: VideoClip) -> Bool {
        guard let needed = drops[clip.path]?.holes(from: clip.sourceIn, to: clip.sourceOut) else { return false }
        return needed.isEmpty || clip.patched?.serves(clip.sourceIn, clip.sourceOut, needed) == true
    }

    /** Whether that file is still where it was. */
    private func hasPatchFile(_ clip: VideoClip) -> Bool { hasPatch(clip) && clip.patched.map { FileManager.default.fileExists(atPath: $0.path) } ?? true }

    /** Makes the frames missing in the clips in the background, one file for all clips that can share it. */
    private func makePatches() {
        let fps = project.fps
        let wanted = project.clips.filter { !$0.hidden && $0.patches && !hasPatchFile($0) }.compactMap { wantedPatch($0, fps: fps, material) }
        for (path, work) in patchJobs where !wanted.contains(where: { $0.copy.path == path }) {
            work.cancel()
            patchJobs[path] = nil
        }
        noRoomPatches.formIntersection(wanted.map(\.copy.path))
        for w in wanted where patchJobs[w.copy.path] == nil {
            if VideoCache.isFresh(URL(fileURLWithPath: w.copy.path), from: w.media.url) {
                take(w.copy)
                continue
            }
            let work = VideoWork()
            patchJobs[w.copy.path] = work
            Task {
                // An edge may still be moving.
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard patchJobs[w.copy.path] === work else { return }
                let made: Bool
                do {
                    made = try await writePatch(w.copy, w.media, work)
                } catch {
                    if patchJobs[w.copy.path] === work {
                        patchJobs[w.copy.path] = nil
                        if noRoomPatches.insert(w.copy.path).inserted { message = error.localizedDescription }
                    }
                    return
                }
                guard patchJobs[w.copy.path] === work else { return }
                patchJobs[w.copy.path] = nil
                if made { take(w.copy) } else { leaveDrops(in: w.media.url.path) }
            }
        }
    }

    private func writePatch(_ copy: VideoPatchCopy, _ media: VideoMedia, _ work: VideoWork) async throws -> Bool {
        let url = URL(fileURLWithPath: copy.path)
        let done = try await inTurn(work) { () -> Bool in
            if VideoCache.isFresh(url, from: media.url) { return true }
            let seconds = copy.stretches.reduce(0) { $0 + $1.to - $1.from }
            let size = VideoRetime.bytes(width: media.width, height: media.height, frames: seconds * (media.fps > 0 ? media.fps : 30))
            try VideoRetime.checkRoom(size, free: freeSpace(url.deletingLastPathComponent()), for: media.url.lastPathComponent)
            let made: Bool? = await perform("Patching dropped frames in \(media.url.lastPathComponent)", work: work) { work in
                try await VideoRetime.patch(media, copy, to: url, work: work)
                return true
            }
            guard made == true else { return false }
            material.media[copy.path] = nil
            betweenMade.insert(copy.path)
            return true
        }
        return done == true
    }

    /** Gives [copy] to every clip it was made for; it belongs to them, not to an undo step. */
    private func take(_ copy: VideoPatchCopy) {
        let fps = project.fps
        var taken = false
        for i in project.clips.indices {
            guard let w = wantedPatch(project.clips[i], fps: fps, material), w.copy.path == copy.path else { continue }
            project.clips[i].patched = copy
            taken = true
        }
        guard taken else { return }
        rebuildAnew()
        dropOldCopies()
    }

    // MARK: Captions

    /** The files somebody may speak in: the clips with their sound on, and the voice-overs. */
    var spokenFiles: [String] {
        var seen = Set<String>()
        let clips = shown.playing.clips.filter { !$0.isPhoto && $0.volume > 0 && $0.hold == nil && material.media[$0.path]?.audio != nil }.map(\.path)
        return (clips + shown.audio.filter(\.isVoice).map(\.path)).filter { seen.insert($0).inserted }
    }

    /** Writes captions for every file that has none yet, or for all [again]. */
    func makeCaptions(language: String?, again: Bool = false) {
        guard let captioner else { return }
        let files = spokenFiles.filter { again || project.transcripts[$0] == nil }
        guard !files.isEmpty else {
            message = spokenFiles.isEmpty ? "No clip has sound to write captions from." : "Every clip has its captions already."
            return
        }
        Task {
            for path in files {
                let url = URL(fileURLWithPath: path)
                let said = await perform("Writing captions for \(url.lastPathComponent)") { [weak self] work in
                    try await captioner.transcribe(url, language: language, work: work) { status in
                        Task { @MainActor in self?.renameWork(work, status) }
                    }
                }
                guard let said else { return }
                keep([path: said], burnIn: true)
            }
        }
    }

    /** Puts what was said, by file, into the project as one undo step. [burnIn] also switches the captions on. */
    func keep(_ transcripts: [String: VideoTranscript], burnIn: Bool, label: String? = nil, byAssistant: Bool = false) {
        edit(label: label, byAssistant: byAssistant) { p in
            // The first ones, in a video that is upright itself.
            if p.transcripts.isEmpty, p.isUpright, p.captions.y == VideoCaptionSettings.wideY { p.captions.y = VideoCaptionSettings.uprightY }
            p.transcripts.merge(transcripts) { _, new in new }
            if burnIn { p.captions.burnIn = true }
        }
    }

    func renameWork(_ work: VideoWork, _ name: String) {
        guard let i = works.firstIndex(where: { $0.work === work }) else { return }
        works[i].name = name
    }

    /** The text of one caption as the person typed it. */
    func correct(_ c: VideoCaption, _ text: String) {
        edit("caption-\(c.path)-\(c.sourceFrom)") { p in
            p.transcripts[c.path]?.correct(from: c.sourceFrom, to: c.sourceTo, text: text)
        }
    }

    // MARK: The preview

    /** The before-and-after line in the middle, or off. */
    func toggleDivider() { aids.divider = aids.divider > 0 ? 0 : 0.5 }

    func toggleFullScreen() {
        guard fullScreen.isShown || shown.duration > 0 else { return }
        fullScreen.toggle(player)
    }

    // MARK: Colour

    /** Brings the selected clip's exposure and white balance to those of [id]'s clip, each at the middle of its used part. */
    func matchColour(to id: UUID) {
        guard let clip = selectedClip, let other = shown.clips.first(where: { $0.id == id }) else { return }
        let a = resolvedSource(clip), b = resolvedSource(other)
        Task {
            async let one = ownFrame(clip, at: (clip.sourceIn + clip.sourceOut) / 2, longSide: 480)
            async let two = ownFrame(other, at: (other.sourceIn + other.sourceOut) / 2, longSide: 480)
            guard let f = await one, let g = await two, let mine = VideoColour.stats(f, source: a), let theirs = VideoColour.stats(g, source: b) else {
                message = "These frames are too dark or too bright to compare."
                return
            }
            // The other clip is matched as it is graded, not as it was recorded.
            let o = other.grade, t = VideoColourStats.temperatureStops, n = VideoColourStats.tintStops
            let target = VideoColourStats(red: theirs.red + o.exposureEv + t.red * o.temperature + n.red * o.tint,
                                          green: theirs.green + o.exposureEv + t.green * o.temperature + n.green * o.tint,
                                          blue: theirs.blue + o.exposureEv + t.blue * o.temperature + n.blue * o.tint)
            let m = mine.matching(target)
            edit { p in p.changeClip(clip.id) { c in
                c.grade.exposureEv = min(3, max(-3, m.ev))
                c.grade.temperature = m.temperature
                c.grade.tint = m.tint
            } }
        }
    }

    /** [clip]'s own frame at source time [t] in half floats, as the grade gets it. */
    func ownFrame(_ clip: VideoClip, at t: Double, longSide: Int) async -> CVPixelBuffer? {
        if clip.isPhoto {
            let path = clip.path
            return await Task.detached(priority: .userInitiated) {
                guard let r = VideoGradeRenderer.shared, let texture = r.photo(path, maxSide: longSide) else { return nil }
                return r.still([VideoLayerDraw(source: .photo(texture))], width: texture.width, height: texture.height, deep: true)
            }.value
        }
        guard let m = material.media[clip.path] else { return nil }
        return await Task.detached(priority: .userInitiated) { VideoFrames.one(m, at: t, longSide: longSide) }.value
    }

    /** [frame] (a clip's own) with [grade] on it, for the choice of looks. */
    func graded(_ frame: CVPixelBuffer, _ clip: VideoClip, _ grade: VideoGrade, height: Int = 90) async -> CGImage? {
        let source = resolvedSource(clip)
        let turns = clip.isPhoto ? clip.turns : (material.media[clip.path]?.turns ?? 0) + clip.turns
        return await Task.detached(priority: .userInitiated) {
            guard let r = VideoGradeRenderer.shared else { return nil }
            var w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
            if turns % 2 != 0 { swap(&w, &h) }
            let resolved = ResolvedVideoGrade(grade, source: source)
            r.preload(resolved)
            let draw = VideoLayerDraw(source: .frame(frame), grade: resolved, turns: turns, flip: clip.flip)
            guard let b = r.still([draw], width: max(16, height * w / max(1, h)), height: height) else { return nil }
            return Self.image(b)
        }.value
    }

    /** A drawn 8-bit frame as a picture. */
    nonisolated static func image(_ b: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(b), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: base, width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b), bitsPerComponent: 8,
                                bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        return c.makeImage()
    }
}
