import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/** One file waiting in, going through or done with the export queue. */
struct VideoExportJob: Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case running(progress: Double, pass: Int)
        case done(String)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    var url: URL
    /** The version as it is written, in the size it is written at. */
    let project: VideoProject
    let settings: VideoExportSettings
    let material: VideoMaterial
    let range: (start: Double, end: Double)
    var state: State = .waiting
    /** Non-nil when queued by the MCP assistant (`video_export`); nil for user exports. */
    var assistantJobID: String? = nil
    /** True for client exports: writes to a temp file and moves into a free name (`Name 2.mp4`), never overwriting. */
    var preserveExisting: Bool = false
    /** The name asked for, before a number was put after it; the numbers go on from it if [url] gets taken. */
    var desiredURL: URL? = nil
    /** Re-checked before encoding and before moving into place so revoked folder approvals stop the write. */
    var canWriteToFolder: (@Sendable () -> Bool)? = nil
    /** For client exports: names of visible clips/overlays not marked OK for Claude in that version (at most 40). */
    var unmarkedForClaude: [String] = []
    /** Total count of visible clips/overlays not marked OK for Claude in that version. */
    var unmarkedForClaudeCount: Int = 0

    var isActive: Bool {
        switch state {
        case .waiting, .running: true
        default: false
        }
    }
}

/** Planned video jobs and extras for a site or single-file export (shared by UI and MCP assistant). */
struct VideoExportPlan {
    struct VideoItem {
        let kind: String
        let fileName: String
        let project: VideoProject
        let settings: VideoExportSettings
        let range: (start: Double, end: Double)
        let versionID: UUID?
        let warnings: [String]
    }

    var videos: [VideoItem] = []
    var chapters: (fileName: String, text: String?, problem: String?)?
    var captions: [(fileName: String, text: String)] = []
    var cover: (fileName: String, project: VideoProject, versionID: UUID?, time: Double)?
    var skippedSites: [(site: String, reason: String)] = []
}

/** What goes out besides the videos when exporting for sites. */
struct VideoSiteChoice: Codable, Equatable {
    /** Destination ids. */
    var sites: Set<String> = ["youtube"]
    var cover = false
    var chapters = false
    var withoutMusic = false
    var captions = false
    /** Seconds of a preview clip for a members' post; 0 = none. */
    var preview: Double = 0
}

// Exporting: one file with chosen settings, or every site's file in one go; both go through the queue.
extension VideoEditorModel {
    private static let sitesKey = "desktop.video.sites"

    var siteChoice: VideoSiteChoice {
        get { store.data(forKey: Self.sitesKey).flatMap { try? JSONDecoder().decode(VideoSiteChoice.self, from: $0) } ?? VideoSiteChoice() }
        set {
            objectWillChange.send()
            if let d = try? JSONEncoder().encode(newValue) { store.set(d, forKey: Self.sitesKey) }
        }
    }

    func applyPreset(_ preset: VideoExportPreset) { exportSettings = preset.settings }

    /** Keeps the sheet's settings under [name] (replacing a preset of that name). */
    func savePreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        userPresets.removeAll { $0.name == trimmed }
        userPresets.append(VideoExportPreset(name: trimmed, settings: exportSettings))
        storePresets()
    }

    func deletePreset(_ preset: VideoExportPreset) {
        userPresets.removeAll { $0.name == preset.name }
        storePresets()
    }

    private func storePresets() {
        if let data = try? JSONEncoder().encode(userPresets) { store.set(data, forKey: Self.presetsKey) }
    }

    private var exportName: String { projectURL?.deletingPathExtension().lastPathComponent ?? "RawBoy video" }
    private var exportFolder: URL? { project.clips.first.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() } }

    /**
     * Asks where to write the file, then adds the version on screen (its In-Out range, or all of it) to the export queue
     * with [exportSettings]. Edits made afterwards don't change a queued export.
     */
    func export() {
        guard shown.duration > 0 else { return }
        let panel = NSSavePanel()
        let ext = exportSettings.codec.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .movie]
        let part = version.map { " " + $0.name.replacingOccurrences(of: ":", with: "x") } ?? ""
        panel.nameFieldStringValue = exportName + part + "." + ext
        panel.directoryURL = exportFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        queue(shown, exportSettings, shown.exportRange, to: url)
        player.pause()
        runQueue()
    }

    private func queue(_ p: VideoProject, _ s: VideoExportSettings, _ range: (start: Double, end: Double), to url: URL) {
        jobs.removeAll { !$0.isActive && $0.url == url }
        jobs.append(VideoExportJob(url: url, project: p, settings: s, material: material, range: range))
    }

    /** Paths currently targeted by waiting/running exports or in-flight client extra writes. */
    var activeExportPaths: [String] {
        jobs.filter(\.isActive).map(\.url.path) + Array(reservedExportPaths)
    }

    func reserveExportPath(_ path: String) { reservedExportPaths.insert(path) }
    func releaseExportPath(_ path: String) { reservedExportPaths.remove(path) }

    /**
     * Queues one client export job using an immutable [project] and [material] snapshot. Picks a free
     * URL against disk and every waiting/running job, writes to a temp file and moves atomically into
     * place without ever overwriting. Returns nil only if no free filename can be chosen.
     */
    func queueClientExport(
        _ p: VideoProject,
        _ s: VideoExportSettings,
        _ range: (start: Double, end: Double),
        desiredURL: URL,
        material mat: VideoMaterial,
        assistantJobID: String,
        canWriteToFolder: @escaping @Sendable () -> Bool,
        unmarkedForClaude: [String] = [],
        unmarkedForClaudeCount: Int = 0,
        observer: @escaping @MainActor (VideoExportJob) -> Void
    ) -> (id: UUID, url: URL)? {
        guard let freeURL = AssistantPaths.pickFreeURL(desired: desiredURL, reserved: activeExportPaths) else {
            return nil
        }
        let job = VideoExportJob(
            url: freeURL,
            project: p,
            settings: s,
            material: mat,
            range: range,
            state: .waiting,
            assistantJobID: assistantJobID,
            preserveExisting: true,
            desiredURL: desiredURL,
            canWriteToFolder: canWriteToFolder,
            unmarkedForClaude: unmarkedForClaude,
            unmarkedForClaudeCount: unmarkedForClaudeCount
        )
        jobs.append(job)
        exportObservers[job.id] = observer
        runQueue()
        return (job.id, freeURL)
    }

    // MARK: For the sites

    /**
     * Pure version selection for [site] inside [project]: considers [preferredVersion] (the one on
     * screen for UI calls, or the client's chosen version) first on ties, then main and every other
     * version (none of them with [only]); returns the closest aspect ratio that [site] accepts, or nil when none fits.
     */
    static func version(for site: VideoDestination, in project: VideoProject, preferredVersion: UUID? = nil, only: Bool = false) -> (id: UUID?, project: VideoProject)? {
        var all: [(id: UUID?, project: VideoProject)] = []
        if let preferredVersion, project.versions.contains(where: { $0.id == preferredVersion }) {
            all.append((preferredVersion, project.applied(preferredVersion)))
        }
        if !only {
            all.append((nil, project))
            for v in project.versions where v.id != preferredVersion {
                all.append((v.id, project.applied(v.id)))
            }
        }
        let best = Double(site.bestWidth) / Double(site.bestHeight)
        func off(_ p: VideoProject) -> Double { abs(log(Double(p.width) / Double(p.height) / best)) }
        return all.filter { site.accepts(width: $0.project.width, height: $0.project.height) && $0.project.duration > 0 }
            .min { off($0.project) < off($1.project) - 1e-6 }
    }

    /** The version [site] gets: the one on screen if it fits, else the first that does (without an id: the main one); nil when none does. */
    func version(for site: VideoDestination) -> (id: UUID?, project: VideoProject)? {
        Self.version(for: site, in: project, preferredVersion: versionID)
    }

    func project(for site: VideoDestination) -> VideoProject? { version(for: site)?.project }

    /** The name of version [id], as the versions' menu has it. */
    func versionName(_ id: UUID?) -> String { project.versions.first { $0.id == id }?.name ?? "Main" }

    /** Pure `siteExport`: the version in the size [site] wants, and its settings. */
    static func siteExport(_ site: VideoDestination, in project: VideoProject, preferredVersion: UUID? = nil, only: Bool = false) -> (id: UUID?, project: VideoProject, settings: VideoExportSettings)? {
        guard let picked = version(for: site, in: project, preferredVersion: preferredVersion, only: only) else { return nil }
        var p = picked.project
        let size = site.size(p.width, p.height)
        p.width = size.width
        p.height = size.height
        if p.fps > site.maxFps + 0.01 { p.fps = site.maxFps }
        return (picked.id, p, site.settings(width: size.width, height: size.height, fps: p.fps))
    }

    /** What [site]'s file is made of: the version in the size it is sent in, and its settings. */
    func siteExport(_ site: VideoDestination) -> (project: VideoProject, settings: VideoExportSettings)? {
        Self.siteExport(site, in: project, preferredVersion: versionID).map { ($0.project, $0.settings) }
    }

    /** Shared extras rules used by both `exportForSites(_:to:)` and `video_export`. */
    private static func appendExtras(
        to plan: inout VideoExportPlan,
        baseProject p: VideoProject,
        baseSettings s: VideoExportSettings,
        versionID: UUID?,
        baseName: String,
        withoutMusic: Bool,
        previewSeconds: Double,
        chapters: Bool,
        captions: Bool,
        cover: Bool,
        coverTime: Double
    ) {
        let ext = s.codec.fileExtension
        if withoutMusic {
            plan.videos.append(VideoExportPlan.VideoItem(
                kind: "without_music",
                fileName: "\(baseName) (no music).\(ext)",
                project: p.withoutMusic,
                settings: s,
                range: p.exportRange,
                versionID: versionID,
                warnings: []
            ))
        }
        if previewSeconds > 0 {
            plan.videos.append(VideoExportPlan.VideoItem(
                kind: "preview",
                fileName: "\(baseName) (preview).\(ext)",
                project: p,
                settings: s,
                range: VideoExtras.preview(p, seconds: previewSeconds),
                versionID: versionID,
                warnings: []
            ))
        }
        if chapters {
            let c = VideoExtras.chapters(p.markers, range: p.exportRange)
            plan.chapters = ("\(baseName) chapters.txt", c.text, c.problem)
        }
        if captions {
            let caps = VideoCaptions.of(p)
            for vtt in [false, true] {
                let text = VideoCaptions.file(caps, vtt: vtt, range: p.exportRange)
                plan.captions.append(("\(baseName).\(vtt ? "vtt" : "srt")", text))
            }
        }
        if cover {
            plan.cover = ("\(baseName) cover.jpg", p, versionID, coverTime)
        }
    }

    /** Shared plan builder for site exports (used by both UI `exportForSites` and MCP `video_export`). */
    static func planForSites(
        sites: Set<String>,
        in project: VideoProject,
        preferredVersion: UUID?,
        only: Bool = false,
        baseName: String,
        fallbackSettings: VideoExportSettings,
        withoutMusic: Bool,
        previewSeconds: Double,
        chapters: Bool,
        captions: Bool,
        cover: Bool,
        coverTime: Double?
    ) -> VideoExportPlan {
        var plan = VideoExportPlan()
        for site in VideoDestination.all where sites.contains(site.id) {
            guard let made = siteExport(site, in: project, preferredVersion: preferredVersion, only: only) else {
                let shape = site.bestWidth > site.bestHeight ? "a wide (16:9)" : "an upright (9:16)"
                plan.skippedSites.append((site.id, "\(only ? "The version asked for doesn't have" : "No version has") a shape \(site.name) takes (needs \(shape) version)."))
                continue
            }
            plan.videos.append(VideoExportPlan.VideoItem(
                kind: site.id,
                fileName: site.fileName(baseName),
                project: made.project,
                settings: made.settings,
                range: made.project.exportRange,
                versionID: made.id,
                warnings: site.problems(made.project)
            ))
        }
        let firstSite = VideoDestination.all.first(where: { sites.contains($0.id) && version(for: $0, in: project, preferredVersion: preferredVersion, only: only) != nil })
            ?? VideoDestination.all.first
        let baseExport: (id: UUID?, project: VideoProject, settings: VideoExportSettings)
        if let firstSite, let made = siteExport(firstSite, in: project, preferredVersion: preferredVersion, only: only) {
            baseExport = made
        } else {
            baseExport = (preferredVersion, project.applied(preferredVersion), fallbackSettings)
        }
        appendExtras(
            to: &plan,
            baseProject: baseExport.project,
            baseSettings: baseExport.settings,
            versionID: baseExport.id,
            baseName: baseName,
            withoutMusic: withoutMusic,
            previewSeconds: previewSeconds,
            chapters: chapters,
            captions: captions,
            cover: cover,
            coverTime: coverTime ?? baseExport.project.exportRange.start
        )
        return plan
    }

    /** Shared plan builder for single-file (`settings`) exports with optional extras. */
    static func planForSettings(
        _ settings: VideoExportSettings,
        in project: VideoProject,
        versionID: UUID?,
        baseName: String,
        withoutMusic: Bool,
        previewSeconds: Double,
        chapters: Bool,
        captions: Bool,
        cover: Bool,
        coverTime: Double?
    ) -> VideoExportPlan {
        let p = project.applied(versionID)
        var plan = VideoExportPlan()
        let ext = settings.codec.fileExtension
        plan.videos.append(VideoExportPlan.VideoItem(
            kind: "video",
            fileName: "\(baseName).\(ext)",
            project: p,
            settings: settings,
            range: p.exportRange,
            versionID: versionID,
            warnings: []
        ))
        appendExtras(
            to: &plan,
            baseProject: p,
            baseSettings: settings,
            versionID: versionID,
            baseName: baseName,
            withoutMusic: withoutMusic,
            previewSeconds: previewSeconds,
            chapters: chapters,
            captions: captions,
            cover: cover,
            coverTime: coverTime ?? p.exportRange.start
        )
        return plan
    }

    /** Asks for a folder and writes a file for every ticked site, and the extras. */
    func exportForSites() {
        let choice = siteChoice
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = exportFolder
        panel.prompt = "Export Here"
        panel.message = "Choose the folder for the files; files of the same name are replaced"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        player.pause()
        exportForSites(choice, to: folder)
        runQueue()
    }

    func exportForSites(_ choice: VideoSiteChoice, to folder: URL) {
        let plan = Self.planForSites(
            sites: choice.sites,
            in: project,
            preferredVersion: versionID,
            baseName: exportName,
            fallbackSettings: exportSettings,
            withoutMusic: choice.withoutMusic,
            previewSeconds: choice.preview,
            chapters: choice.chapters,
            captions: choice.captions,
            cover: choice.cover,
            coverTime: currentTime
        )
        for item in plan.videos {
            queue(item.project, item.settings, item.range, to: folder.appendingPathComponent(item.fileName))
        }
        do {
            if let ch = plan.chapters {
                if let text = ch.text { try Data(text.utf8).write(to: folder.appendingPathComponent(ch.fileName), options: .atomic) }
                if let problem = ch.problem { message = problem }
            }
            for cap in plan.captions {
                try Data(cap.text.utf8).write(to: folder.appendingPathComponent(cap.fileName), options: .atomic)
            }
        } catch {
            message = "Cannot write there: \(error.localizedDescription)"
        }
        if let cov = plan.cover {
            Task { await writeFrame(to: folder.appendingPathComponent(cov.fileName), quiet: true) }
        }
    }

    /** Saves the captions as a file for the sites that take one. */
    func saveCaptions(vtt: Bool) {
        let captions = VideoCaptions.of(shown)
        guard !captions.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: vtt ? "vtt" : "srt") ?? .plainText]
        panel.nameFieldStringValue = exportName + (vtt ? ".vtt" : ".srt")
        panel.directoryURL = exportFolder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(VideoCaptions.file(captions, vtt: vtt, range: shown.exportRange).utf8).write(to: url, options: .atomic)
            lastExport = url
        } catch {
            message = "Cannot save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    // MARK: The queue

    func runQueue() {
        guard !queueRunning, jobs.contains(where: { $0.state == .waiting }) else { return }
        queueRunning = true
        Task {
            await beforeExport?()
            while let job = jobs.first(where: { $0.state == .waiting }) {
                await run(job)
            }
            queueRunning = false
            afterExports?()
        }
    }

    private func setState(_ id: UUID, _ state: VideoExportJob.State, url: URL? = nil) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        // A cancelled job stays cancelled.
        if jobs[i].state == .cancelled { return }
        if let url { jobs[i].url = url }
        jobs[i].state = state
        let updated = jobs[i]
        if let observer = exportObservers[id] {
            if !updated.isActive { exportObservers.removeValue(forKey: id) }
            observer(updated)
        }
    }

    private func run(_ job: VideoExportJob) async {
        let id = job.id
        runningJobID = id
        setState(id, .running(progress: 0, pass: 1))
        let exporter = VideoExporter()
        self.exporter = exporter
        let work = VideoWork()
        exportWork = work
        let tempURL: URL? = job.preserveExisting
            ? job.url.deletingLastPathComponent().appendingPathComponent(".rawboy-export-\(id.uuidString).part.\(job.settings.codec.fileExtension)")
            : nil
        var movedTemp = false
        defer {
            endTurn(id)
            if exportWaiting == id { exportWaiting = nil }
            self.exporter = nil
            exportWork = nil
            if runningJobID == id { runningJobID = nil }
            if let tempURL, !movedTemp { try? FileManager.default.removeItem(at: tempURL) }
        }
        let report: @Sendable (Double, Int) -> Void = { p, pass in
            Task { @MainActor [weak self] in
                guard let self, let j = self.jobs.first(where: { $0.id == id }), case .running = j.state else { return }
                self.setState(id, .running(progress: p, pass: pass))
            }
        }
        do {
            if let canWrite = job.canWriteToFolder, !canWrite() {
                throw VideoExporter.Failure(message: "Folder is no longer approved for Claude exports.")
            }
            // Behind another job from the start: it shows as queued while what it needs is made, too.
            exportWaiting = jobLine.isEmpty ? nil : id
            // A timeline of its own: the player keeps its composition.
            let covered = try await withCovers(job.project, job.material, work: work)
            if let note = crowdedNote(covered, from: job.range.start, to: job.range.end) { throw VideoFinder.Trouble(message: "Nothing was written. \(note)") }
            let (p, m) = try await withCopies(covered, job.material, work: work)
            // What it needed was made in turns of their own; writing takes one too, so nothing else works meanwhile.
            exportWaiting = jobLine.isEmpty ? nil : id
            let turn = await takeTurn(id, work)
            exportWaiting = nil
            guard turn else { throw CancellationError() }
            if let canWrite = job.canWriteToFolder, !canWrite() {
                throw VideoExporter.Failure(message: "Folder is no longer approved for Claude exports.")
            }
            let s = job.settings, even = p.evenLoudness
            let timeline = try VideoTimeline.build(p, m, deep: s.writesTenBit)
            let end = min(job.range.end, timeline.duration.seconds)
            let range = CMTimeRange(start: VideoTimeline.time(job.range.start), end: VideoTimeline.time(end))
            let writeTarget = tempURL ?? job.url
            var result = try await exporter.export(timeline, project: p, settings: s, range: range, evenLoudness: even,
                                                   to: writeTarget, onProgress: report)
            var passes = "\(result.passes) pass\(result.passes == 1 ? "" : "es")"
            // A size target the encoder could do in one pass only: RawBoy's own second pass corrects the bitrate.
            if s.multiPass, s.codec.hasRateControl, s.rateMode == .fileSize, result.passes <= 1 {
                let duration = range.duration.seconds
                let target = s.targetMB * 1_000_000
                if let first = VideoExportMath.videoBitrate(s, duration: duration), target > 0,
                   abs(Double(result.bytes) - target) / target > 0.04 {
                    let corrected = VideoExportMath.correctedBitrate(previous: first, actualBytes: Double(result.bytes),
                                                                     targetBytes: target, duration: duration,
                                                                     audioBitsPerSecond: s.audioBitsPerSecond)
                    let again = try VideoTimeline.build(p, m, deep: s.writesTenBit)
                    let second: @Sendable (Double, Int) -> Void = { p, _ in report(p, 2) }
                    result = try await exporter.export(again, project: p, settings: s, range: range,
                                                       bitrate: corrected, evenLoudness: even, to: writeTarget, onProgress: second)
                    passes = "2 passes"
                }
            }
            if work.isCancelled || jobs.first(where: { $0.id == id })?.state == .cancelled {
                throw CancellationError()
            }
            var finalURL = job.url
            if let tempURL {
                let picked = job.url, desired = job.desiredURL ?? job.url
                let allowed = job.canWriteToFolder ?? { true }
                // From here on the file is finished: a Cancel comes too late, so that none is left behind by a "cancelled" job.
                finishingJobID = id
                defer { finishingJobID = nil }
                finalURL = try await Task.detached(priority: .userInitiated) {
                    try AssistantPaths.moveIntoFreeURL(from: tempURL, desired: desired, startingAt: picked, canProceed: allowed)
                }.value
                movedTemp = true
            }
            let mb = Double(result.bytes) / 1_000_000
            setState(id, .done(String(format: "%.1f MB", mb) + ", " + passes), url: finalURL)
            lastExport = finalURL
        } catch is CancellationError {
            setState(id, .cancelled)
        } catch {
            let e = error as NSError
            setState(id, .failed([e.localizedDescription, e.localizedFailureReason].compactMap { $0 }.joined(separator: " ")))
        }
    }

    /** Stops one active export job (waiting or running) without touching any other job in the queue. */
    func cancelExport(id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].isActive, id != finishingJobID else { return }
        setState(id, .cancelled)
        if runningJobID == id {
            exportWork?.cancel()
            exporter?.cancel()
        }
    }

    /** Stops the running export and drops the waiting ones. */
    func cancelExport() {
        let activeIDs = jobs.filter(\.isActive).map(\.id).filter { $0 != finishingJobID }
        for id in activeIDs { setState(id, .cancelled) }
        exportWork?.cancel()
        exporter?.cancel()
    }

    func clearFinishedJobs() { jobs.removeAll { !$0.isActive } }

    func showLastExportInFinder() {
        if let url = lastExport { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
