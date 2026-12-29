import AppKit
import AVFoundation
import RawBoyEngine
import UniformTypeIdentifiers

/** Which of a copied clip's settings go to another clip (⌥⌘V). */
struct VideoPasteParts: Equatable {
    var look = true
    var framing = false
    var speed = false
    var sound = false
}

// The timeline's operations. Times are the version's on screen; clips are changed in the whole edit, so a trim shows in
// every version, while framing, places and what is left out belong to the version.
extension VideoEditorModel {
    // MARK: Cutting

    /** Cuts what is under the playhead in two: the selected sound, else the clip. */
    func splitAtPlayhead() {
        let t = currentTime
        if let a = selectedSound, !a.loop, t > a.start + 0.05, t < a.start + soundLength(a) - 0.05 {
            edit { p in
                guard let i = p.audio.firstIndex(where: { $0.id == a.id }) else { return }
                var second = p.audio[i]
                second.id = UUID()
                second.start = t
                second.sourceIn = a.sourceIn + t - a.start
                second.length = a.length.map { $0 - (t - a.start) }
                second.fadeIn = 0
                p.audio[i].length = t - a.start
                p.audio[i].fadeOut = 0
                p.audio.insert(second, at: i + 1)
            }
            return
        }
        guard let (i, _) = shown.locate(t) else { return }
        let within = t - shown.starts[i]
        edit { _ = $0.split(i, within: within) }
    }

    /** Moves the start of the clip under the playhead to the playhead. */
    func trimStartAtPlayhead() {
        guard let (i, s) = shown.locate(currentTime) else { return }
        let start = shown.starts[i]
        let into = currentTime - start
        edit { p in
            if let hold = p.clips[i].hold { p.clips[i].hold = max(p.minimumClip, hold - into) } else { p.trimStart(i, to: s) }
        }
        seek(to: start)
    }

    /** Moves the end of the clip under the playhead to the playhead. */
    func trimEndAtPlayhead() {
        guard let (i, s) = shown.locate(currentTime) else { return }
        let into = currentTime - shown.starts[i]
        edit { p in
            if p.clips[i].hold != nil { p.clips[i].hold = max(p.minimumClip, into) } else { p.trimEnd(i, to: s) }
        }
    }

    func deleteSelected() {
        let ids = selection
        guard !ids.isEmpty else { return }
        let removed = shown.clips.firstIndex { !$0.hidden && ids.contains($0.id) }
        let next = removed.flatMap { i in shown.clips.dropFirst(i + 1).first { !$0.hidden && !ids.contains($0.id) }?.id }
        edit { p in
            p.clips.removeAll { ids.contains($0.id) }
            p.titles.removeAll { ids.contains($0.id) }
            p.overlays.removeAll { ids.contains($0.id) }
            p.audio.removeAll { ids.contains($0.id) }
        }
        selected = nil
        if removed != nil {
            let at = next.flatMap { id in shown.clips.firstIndex { $0.id == id } }.map { shown.starts[$0] } ?? shown.duration
            seek(to: at)
        } else if currentTime > shown.duration {
            seek(to: shown.duration)
        }
    }

    /** The selected clips one place on ([by] 1) or back (-1), together. */
    func moveSelected(_ by: Int) {
        let ids = selection
        let places = shown.clips.indices.filter { ids.contains(shown.clips[$0].id) }
        guard let first = places.first, let last = places.last else { return }
        edit { VideoDrag.reorder(&$0, moving: ids, toGap: by < 0 ? max(0, first + by) : last + 1 + by) }
    }

    /** A copy of the selected item right after it (a sound or something above: at the playhead). */
    func duplicateSelected() {
        let id = UUID()
        let t = editTime(currentTime)
        if let i = selectedIndex {
            edit { p in
                var c = p.clips[i]
                let was = c.id
                c.id = id
                p.clips.insert(c, at: i + 1)
                for v in p.versions.indices { p.versions[v].copyClip(was, to: id) }
            }
        } else if let title = selectedTitle {
            edit { p in
                var c = title
                c.id = id
                c.start = t
                p.titles.append(c)
            }
        } else if let o = selectedOverlay {
            edit { p in
                var c = o
                c.id = id
                // Its clip is another one too: covers are put on clips by their id.
                c.clip.id = UUID()
                c.start = t
                p.overlays.append(c)
            }
        } else if let a = selectedSound {
            edit { p in
                var c = a
                c.id = id
                c.start = t
                c.loop = false
                p.audio.append(c)
            }
        } else {
            return
        }
        selected = id
    }

    /** Leaves what is selected out (of the version on screen, else of the edit) without deleting it, or takes it back in. */
    func toggleHidden(_ id: UUID? = nil) {
        let ids = id.map { [$0] } ?? Array(selection)
        guard let id = id ?? selected else { return }
        let hidden = shown.clips.first { $0.id == id }?.hidden ?? shown.titles.first { $0.id == id }?.hidden
            ?? shown.overlays.first { $0.id == id }?.hidden
        guard let hidden else { return }
        edit { p in
            for one in ids { p.setHidden(one, in: versionID, !hidden) }
        }
        seek(to: min(currentTime, shown.duration))
    }

    /** Holds the frame under the playhead for two seconds, the clip going on after it. */
    func freezeFrame() {
        guard let (i, s) = shown.locate(currentTime), !shown.clips[i].isPhoto, shown.clips[i].hold == nil else { return }
        let within = currentTime - shown.starts[i]
        var made: UUID?
        edit { p in
            var hold = p.clips[i]
            let was = hold.id
            hold.id = UUID()
            hold.sourceIn = s
            hold.hold = 2
            hold.conformed = false
            hold.transition = nil
            hold.fadeIn = 0
            hold.fadeOut = 0
            made = hold.id
            let cut = p.split(i, within: within)
            p.clips.insert(hold, at: within < p.minimumClip && !cut ? i : i + 1)
            for v in p.versions.indices { p.versions[v].copyClip(was, to: hold.id) }
        }
        selected = made
    }

    /** Shows another part of the file for the same length (⌥-drag): the source moves by [seconds]. */
    static func slip(_ c: inout VideoClip, by seconds: Double) {
        guard !c.isPhoto else { return }
        let end = c.sourceDuration > 0 ? c.sourceDuration : c.sourceOut
        let d = min(max(seconds, -c.sourceIn), end - c.sourceOut)
        c.sourceIn += d
        c.sourceOut += d
        if c.ramp != nil {
            c.ramp?.from += d
            c.ramp?.to += d
        }
    }

    // MARK: Adding and replacing

    /** Clips chosen in a panel, put in at the playhead: between two clips, or by cutting the one it is in. */
    func insertPanel() {
        guard let urls = Self.choose("Choose what goes in at the playhead") else { return }
        insert(urls, at: currentTime)
    }

    func insert(_ urls: [URL], at t: Double) {
        guard let (i, _) = shown.locate(t), t < shown.duration - 0.02 else { return addFiles(urls) }
        let within = t - shown.starts[i], length = shown.clips[i].duration
        if within < 0.05 { return addFiles(urls, at: i) }
        if within > length - 0.05 { return addFiles(urls, at: i + 1) }
        edit { _ = $0.split(i, within: within) }
        addFiles(urls, at: i + 1)
    }

    func replacePanel() {
        guard let clip = selectedClip, let url = Self.choose("Choose the file that takes this clip's place", many: false)?.first else { return }
        replace(clip.id, with: url)
    }

    /** Puts [url] in a clip's place: its look, framing, transition and, as far as the file goes, its length stay. */
    func replace(_ id: UUID, with url: URL) {
        Task {
            guard let fresh = await clip(from: url) else { return }
            edit { p in
                guard let i = p.clips.firstIndex(where: { $0.id == id }) else { return }
                var c = p.clips[i]
                let length = c.sourceOut - c.sourceIn
                let shownFor = c.duration
                c.path = fresh.path
                c.kind = fresh.kind
                c.sourceDuration = fresh.sourceDuration
                c.sourceIn = 0
                c.sourceOut = fresh.isPhoto ? shownFor : min(length, fresh.sourceOut)
                c.grade.source = fresh.grade.source
                if fresh.isPhoto { c.speed = 1 } else { c.motion = nil }
                // What was found in the old picture means nothing in this one.
                c.ramp = nil
                c.hold = nil
                c.conformed = false
                c.follow = nil
                c.followOn = false
                c.covers = []
                c.searched = nil
                c.voice = nil
                c.smooth = nil
                c.patched = nil
                p.clips[i] = c
            }
            selected = id
        }
    }

    static func choose(_ message: String, many: Bool = true) -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = many
        panel.canChooseDirectories = false
        var types: [UTType] = [.movie, .image]
        if let raw = UTType(filenameExtension: "rbraw") { types.append(raw) }
        for ext in VideoConverter.foreign { if let t = UTType(filenameExtension: ext) { types.append(t) } }
        panel.allowedContentTypes = types
        panel.message = message
        return panel.runModal() == .OK ? panel.urls : nil
    }

    // MARK: Rows above

    /** Files shown over the video from [t] on (a logo, a second clip). */
    func addAbove(_ urls: [URL], at t: Double) {
        Task {
            var at = editTime(t)
            for url in urls {
                guard let c = await clip(from: url) else { continue }
                var o = VideoOverlay(start: at, clip: c)
                o.clip.volume = 0
                if c.isPhoto { o.clip.sourceOut = max(3, min(10, shown.duration - t)) }
                edit { $0.overlays.append(o) }
                selected = o.id
                at += o.duration
            }
        }
    }

    func addAbovePanel() {
        guard let urls = Self.choose("Choose a logo, photo or clip to lay over the video") else { return }
        addAbove(urls, at: currentTime)
    }

    func addTitle(_ style: VideoTitleStyle) {
        var t = VideoTitle(start: editTime(currentTime), text: style == .lowerThird ? "Name\nRole" : "Title", style: style)
        if style == .typewriter { t.move = .letters }
        edit { p in
            p.titles.append(t)
            // Under an app's buttons nobody would read it.
            for v in [nil] + p.versions.map(\.id) where p.applied(v).isUpright { p.freeWords(in: v, from: .upright, only: t.id) }
            for v in [nil] + p.versions.map(\.id) { p.liftOverCaptions(t.id, in: v) }
        }
        selected = t.id
        // Where the title is fully there, so it can be typed over.
        if currentTime < t.start + 0.5 { seek(to: min(currentTime + 0.5, shown.duration)) }
        typingTitle = t.id
    }

    /** A light leak or a lens flare over the cut nearest the playhead (or at the playhead, far from any). */
    func addLight(_ kind: VideoLightKind) {
        let cut = shown.starts.dropFirst().min { abs($0 - currentTime) < abs($1 - currentTime) }
        let middle = cut.flatMap { abs($0 - currentTime) < 1 ? $0 : nil } ?? currentTime
        let o = VideoOverlay(light: kind, start: max(0, editTime(middle) - 0.6), seconds: 1.2, seed: Int.random(in: 1...9999))
        edit { $0.overlays.append(o) }
        selected = o.id
    }

    /** The selected clip goes to the row above, over what follows it; the first clip has nothing under it and stays. */
    func liftSelected() {
        guard let i = selectedIndex, shown.clips.count > 1 else { return }
        let start = project.starts[i]
        let o = VideoOverlay(start: start, clip: project.clips[i])
        edit { p in
            p.clips.remove(at: i)
            p.overlays.append(o)
        }
        selected = o.id
    }

    /** Something above goes into the clip row, at the cut nearest to where it was. */
    func dropSelected() {
        guard let o = selectedOverlay, o.light == nil else { return }
        let gap = VideoDrag.insertion(shown, at: o.start)
        edit { p in
            p.overlays.removeAll { $0.id == o.id }
            p.clips.insert(o.clip, at: min(gap, p.clips.count))
        }
        selected = o.clip.id
    }

    func editTitle(_ id: UUID, _ key: String? = nil, _ change: @escaping (inout VideoTitle) -> Void) {
        edit(key.map { "\($0)-\(id)" }) { p in
            guard let i = p.titles.firstIndex(where: { $0.id == id }) else { return }
            change(&p.titles[i])
        }
    }

    func editOverlay(_ id: UUID, _ key: String? = nil, _ change: @escaping (inout VideoOverlay) -> Void) {
        edit(key.map { "\($0)-\(id)" }) { p in
            guard let i = p.overlays.firstIndex(where: { $0.id == id }) else { return }
            change(&p.overlays[i])
        }
    }

    func renameMarker(at t: Double, to name: String) {
        edit("marker-\(t)") { p in
            guard let i = p.markers.firstIndex(where: { abs($0.time - t) < 0.001 }) else { return }
            p.markers[i].name = name
        }
    }

    /** A marker on every beat of the music under the video. */
    func markBeats() {
        let times = beatTimes
        guard !times.isEmpty else { return }
        edit { p in
            for t in times where !p.markers.contains(where: { abs($0.time - t) < 0.02 }) { p.markers.append(VideoMarker(time: t)) }
            p.markers.sort { $0.time < $1.time }
        }
    }

    /** The beats of the music, on the timeline. */
    var beatTimes: [Double] {
        let end = shown.duration
        return shown.audio.filter { !$0.isVoice }.flatMap { beatTimes(of: $0, until: end) }.sorted()
    }

    /** The beats of one track, on a timeline that ends at [end]. */
    func beatTimes(of a: VideoAudio, until end: Double) -> [Double] {
        guard let b = beats[a.path] else { return [] }
        let used = soundLength(a)
        var out: [Double] = [], at = a.start
        repeat {
            out += b.filter { $0 >= a.sourceIn && $0 < a.sourceIn + used }.map { at + $0 - a.sourceIn }.filter { $0 < end }
            at += max(1, used)
        } while a.loop && at < end
        return out
    }

    /** Whether there are at least two shown clips (at least one cut to align). */
    var hasCutsToAlign: Bool { project.clips.filter { !$0.hidden }.count >= 2 }

    /** The music track Align Cuts to Beat will use: the selected music track, else the longest music track. */
    var songForBeatAlign: VideoAudio? {
        VideoBeatAlign.chooseSong(in: project, selected: selected) { material.media[$0.path]?.duration ?? 0 }
    }

    /** Whether Align Cuts to Beat can run on [song] right now (main edit only, at least one cut, non-voice song with beats). */
    func canAlignBeats(for song: VideoAudio?) -> Bool {
        guard versionID == nil, hasCutsToAlign, let song, !song.isVoice else { return false }
        return beats[song.path]?.isEmpty != true
    }

    /** Tooltip for the Align Cuts to Beat button. */
    func alignBeatsHelp(for song: VideoAudio?) -> String {
        guard versionID == nil else { return "Switch to the Main version to align cuts to the beat." }
        guard hasCutsToAlign else { return "Needs at least two clips on the timeline." }
        guard let song else { return "Add a music track first to align cuts to the beat." }
        if beats[song.path]?.isEmpty == true { return "No beats were found in \(song.name)." }
        return "Trims or extends each clip within its material so cuts land on the beat of \(song.name); longer shots prefer bar lines"
    }

    /**
     * Moves each cut between shown clips to a nearby beat of [songID] (else the selected or longest music track), in
     * one undo step. Runs immediately when the song's beats are already cached; otherwise detects them first.
     */
    func alignCutsToBeat(using songID: UUID? = nil) {
        guard versionID == nil else {
            message = "Switch to the Main version to align cuts to the beat."
            return
        }
        guard let song = VideoBeatAlign.chooseSong(in: project, selected: songID ?? selected, fileDuration: { material.media[$0.path]?.duration ?? 0 }) else {
            message = "Add a music track first to align cuts to the beat."
            return
        }
        guard hasCutsToAlign else {
            message = "There are no cuts to align yet."
            return
        }
        if let grid = beatGrids[song.path] {
            applyBeatAlign(song: song, grid: grid)
            return
        }
        if beats[song.path]?.isEmpty == true {
            message = "No beats were found in \(song.name)."
            return
        }
        let path = song.path, name = song.name, id = song.id
        Task {
            let url = URL(fileURLWithPath: path)
            if material.media[path] == nil { _ = try? await load(url) }
            let found: BeatGrid?? = await perform("Finding the beats in \(name)") { _ -> BeatGrid? in
                let samples = try await VideoTimeline.monoSamples(url)
                guard samples.count > 44_100 else { return nil }
                return MontageBeats.detect([samples], sampleRate: 44_100)
            }
            guard let unwrapped = found else { return }
            guard let grid = unwrapped else {
                beats[path] = []
                objectWillChange.send()
                message = "No beats were found in \(name)."
                return
            }
            beatGrids[path] = grid
            beats[path] = grid.beats
            objectWillChange.send()
            guard versionID == nil, let current = project.audio.first(where: { $0.id == id && !$0.isVoice }) else { return }
            applyBeatAlign(song: current, grid: grid)
        }
    }

    private func applyBeatAlign(song: VideoAudio, grid: BeatGrid) {
        let fileDuration = material.media[song.path]?.duration ?? 0
        let pieces = project.audio.filter { !$0.isVoice && $0.path == song.path }
        guard let period = VideoBeatAlign.beatPeriod(of: grid),
              !VideoBeatAlign.timelineBeats(
                  for: pieces.isEmpty ? [song] : pieces, grid: grid, fileDuration: fileDuration,
                  until: project.duration + Double(project.clips.count + 2) * period
              ).isEmpty
        else {
            message = "No beats were found in \(song.name)."
            return
        }
        var result: VideoBeatAlign.Result?
        edit(carry: false) { p in
            result = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: fileDuration)
        }
        if let result { message = result.summary(songName: song.name) }
    }

    // MARK: Copy and paste

    /** ⌘C: the selected clip's settings. */
    func copyGrade() {
        guard let clip = selectedClip else { return }
        copiedClip = clip
    }

    /** ⌘V: the copied look onto the selected clip. */
    func pasteGrade() { paste(VideoPasteParts()) }

    /** The chosen settings of the copied clip onto the selected ones (they keep their own source format) or onto [all]. */
    func paste(_ parts: VideoPasteParts, all: Bool = false) {
        guard let from = copiedClip else { return }
        let ids = all ? Set(shown.clips.map(\.id)) : selection
        edit { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                if parts.look {
                    let source = p.clips[i].grade.source
                    p.clips[i].grade = from.grade
                    p.clips[i].grade.source = source
                }
                if parts.framing {
                    p.setFraming(p.clips[i].id, in: versionID) { f in
                        f.crop = from.crop
                        f.fill = from.fill
                    }
                }
                if parts.speed, !p.clips[i].isPhoto {
                    p.clips[i].speed = from.speed
                    p.clips[i].between = from.between
                    p.clips[i].keepPitch = from.keepPitch
                    if let ramp = from.ramp { Self.setRamp(&p.clips[i], ramp.shape, ramp.factor) } else { p.clips[i].ramp = nil }
                    p.clips[i].conformed = from.isConformed(sourceFps: sourceFps(from), fps: p.fps)
                    if !p.clips[i].isConformed(sourceFps: sourceFps(p.clips[i]), fps: p.fps) { p.clips[i].conformed = false }
                }
                if parts.sound {
                    p.clips[i].volume = from.volume
                    p.clips[i].fadeIn = from.fadeIn
                    p.clips[i].fadeOut = from.fadeOut
                }
            }
        }
    }

    // MARK: Turning, speed, transitions

    /** Turns the selected clips by quarter turns (clockwise for positive [by]) with all that was placed on its picture. */
    func rotateSelected(_ by: Int) {
        let n = ((by % 4) + 4) % 4
        func turned(_ c: VideoCrop) -> VideoCrop {
            var c = c
            for _ in 0..<n { (c.centerX, c.centerY) = (1 - c.centerY, c.centerX) }
            return c
        }
        guard let clip = selectedClip else { return }
        let ids = alike(clip)
        edit { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                // The mirror comes after the turns, so a mirrored picture goes clockwise when they go back.
                p.clips[i].turns = (((p.clips[i].turns + (p.clips[i].flip ? -n : n)) % 4) + 4) % 4
                // A photo's move no longer fits a picture on its side.
                if n % 2 != 0 { p.clips[i].motion = nil }
                p.clips[i].crop = turned(p.clips[i].crop)
                p.clips[i].follow = p.clips[i].follow?.turned(n)
                p.clips[i].covers = p.clips[i].covers.map { $0.turned(n) }
                let key = p.clips[i].id.uuidString
                for v in p.versions.indices {
                    if let f = p.versions[v].framings[key] { p.versions[v].framings[key]?.crop = turned(f.crop) }
                }
            }
        }
    }

    func flipSelected() {
        guard let clip = selectedClip else { return }
        let ids = alike(clip)
        edit { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].flip.toggle()
                p.clips[i].crop.centerX = 1 - p.clips[i].crop.centerX
                p.clips[i].follow = p.clips[i].follow?.mirrored
                p.clips[i].covers = p.clips[i].covers.map(\.mirrored)
                let key = p.clips[i].id.uuidString
                for v in p.versions.indices {
                    if let f = p.versions[v].framings[key] { p.versions[v].framings[key]?.crop.centerX = 1 - f.crop.centerX }
                }
            }
        }
    }

    /** A speed that changes along the used part of [c]; nil shape = the same speed throughout. */
    static func setRamp(_ c: inout VideoClip, _ shape: VideoRampShape?, _ factor: Double) {
        c.ramp = shape.map { VideoSpeedRamp(shape: $0, factor: factor, from: c.sourceIn, to: c.sourceOut) }
        c.conformed = false
    }

    /** How the clips [ids] come in, each over the one before it. */
    func setTransition(_ kind: VideoTransitionKind, of ids: Set<UUID>) {
        edit { p in
            for id in ids {
                p.changeClip(id) { c in
                    c.transition = kind == .cut ? nil : VideoTransition(kind: kind, duration: c.transition?.duration ?? (kind == .leak || kind == .flare ? 1 : 0.5))
                }
            }
        }
    }

    /** Gives every clip the selected clip's grade (not its source format, which belongs to the file). */
    func applyGradeToAll() {
        guard let clip = selectedClip else { return }
        let kept = copiedClip
        copiedClip = clip
        paste(VideoPasteParts(), all: true)
        copiedClip = kept
    }

    // MARK: Versions

    func addVersion(_ name: String, _ width: Int, _ height: Int) {
        let v = VideoVersion(name: name, width: width, height: height)
        edit { p in
            p.versions.append(v)
            guard p.applied(v.id).isUpright else { return }
            p.freeWords(in: v.id, from: .upright)
            // Captions that are still to be written start free of the apps' buttons as well.
            if p.versions[p.versions.count - 1].captionY == nil, p.transcripts.isEmpty || !p.captions.burnIn {
                p.setCaptionY(min(p.captions.y, VideoCaptionSettings.uprightY), in: v.id)
            }
        }
        versionID = v.id
    }

    /** Moves the words [site] would draw over out of its way, in [version] (nil = the main one). */
    func freeWords(in version: UUID?, for site: VideoDestination) {
        guard let safe = site.safe else { return }
        edit { $0.freeWords(in: version, from: safe) }
    }

    func removeVersion(_ id: UUID) {
        if versionID == id { versionID = nil }
        edit { $0.versions.removeAll { $0.id == id } }
    }

    func editVersion(_ id: UUID, _ key: String? = nil, _ change: (inout VideoVersion) -> Void) {
        edit(key.map { "\($0)-\(id)" }) { p in
            guard let i = p.versions.firstIndex(where: { $0.id == id }) else { return }
            change(&p.versions[i])
        }
    }

    // MARK: While trimming

    /**
     * An edge of [id] is being dragged: the playhead stands on it, and the preview shows the frame there, the first one with
     * [start], else the last. A clip is shown without what a transition or a title would lay over that very frame.
     */
    func showEdge(_ id: UUID, start: Bool) {
        let p = shown
        if let a = p.audio.first(where: { $0.id == id }) {
            return seek(to: start ? a.start : a.start + soundLength(a) - p.minimumClip)
        }
        guard let at = VideoDrag.ends(p, id) else { return }
        // The player's own timeline is still the one from before the drag: only the playhead goes there.
        onEdge = true
        clock.time = start ? at.first : at.last
        if VideoDrag.alone(p, id) != nil {
            showFrame(ofClip: id, start: start)
        } else {
            var q = p
            q.audio = []
            showPeek(q, at: clock.time, note: start ? "First frame" : "Last frame")
        }
    }

    /** Shows the first or last frame of clip [id] over the preview. */
    func showFrame(ofClip id: UUID, start: Bool) {
        guard let q = VideoDrag.alone(shown, id), let c = q.clips.first else { return }
        let t = start ? 0 : max(0, q.duration - q.minimumClip)
        let name = start ? "First frame" : "Last frame"
        showPeek(q, at: t, note: c.isPhoto || c.hold != nil ? name : "\(name), \(VideoEditBar.clock(c.sourceTime(at: t))) in the file")
    }

    /**
     * Shows [p]'s frame at [t] over the preview, soon. One is made at a time, and of the places asked for meanwhile only the
     * newest is made next: giving up on a frame at each move of the mouse would show none until it rests.
     */
    private func showPeek(_ p: VideoProject, at t: Double, note: String) {
        peekEnd?.cancel()
        peekWanted = (p, t, note)
        guard peekTask == nil else { return }
        peekTask = Task { [weak self] in
            while let self, let next = self.peekWanted {
                self.peekWanted = nil
                let image = await Self.frame(next.project, self.material, self.aids, at: next.time)
                guard !Task.isCancelled else { return }
                if let image { self.peek = VideoPeek(image: image, note: next.note) }
            }
            self?.peekTask = nil
        }
    }

    /** One finished frame of [p], off the main thread. */
    private nonisolated static func frame(_ p: VideoProject, _ material: VideoMaterial, _ aids: VideoPreviewAids, at t: Double) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            guard let b = try? VideoTimeline.build(p, material, aids: aids, allowStaleBetween: true) else { return nil }
            let g = AVAssetImageGenerator(asset: b.composition)
            g.videoComposition = b.videoComposition
            g.maximumSize = CGSize(width: 1280, height: 1280)
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            return try? await g.image(at: VideoTimeline.time(t)).image
        }.value
    }

    func endPeek() {
        peekEnd?.cancel()
        peekEnd = nil
        peekTask?.cancel()
        peekTask = nil
        peekWanted = nil
        peek = nil
    }

    /** The drag is over: the frame stays until the player shows the new timeline, which would else flash the old one. */
    func endPeekOnceRebuilt() {
        peekTask?.cancel()
        peekTask = nil
        peekWanted = nil
        guard peek != nil else { return }
        peekEnd?.cancel()
        peekEnd = Task { [weak self] in
            while let self, self.isRebuilding, self.player.rate == 0, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
            guard !Task.isCancelled else { return }
            self?.endPeek()
        }
    }
}
