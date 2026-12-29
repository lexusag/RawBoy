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
    let url: URL
    /** The version as it is written, in the size it is written at. */
    let project: VideoProject
    let settings: VideoExportSettings
    let material: VideoMaterial
    let range: (start: Double, end: Double)
    var state: State = .waiting

    var isActive: Bool {
        switch state {
        case .waiting, .running: true
        default: false
        }
    }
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

    // MARK: For the sites

    /** The version [site] gets: the one on screen if it fits, else the first that does (without an id: the main one); nil when none does. */
    func version(for site: VideoDestination) -> (id: UUID?, project: VideoProject)? {
        let all: [(id: UUID?, project: VideoProject)] = [(versionID, shown), (nil, project)] + project.versions.map { ($0.id, project.applied($0.id)) }
        // The shape it shows largest first, then what is on screen.
        let best = Double(site.bestWidth) / Double(site.bestHeight)
        func off(_ p: VideoProject) -> Double { abs(log(Double(p.width) / Double(p.height) / best)) }
        return all.filter { site.accepts(width: $0.project.width, height: $0.project.height) && $0.project.duration > 0 }
            .min { off($0.project) < off($1.project) - 1e-6 }
    }

    func project(for site: VideoDestination) -> VideoProject? { version(for: site)?.project }

    /** The name of version [id], as the versions' menu has it. */
    func versionName(_ id: UUID?) -> String { project.versions.first { $0.id == id }?.name ?? "Main" }

    /** What [site]'s file is made of: the version in the size it is sent in, and its settings. */
    func siteExport(_ site: VideoDestination) -> (project: VideoProject, settings: VideoExportSettings)? {
        guard var p = project(for: site) else { return nil }
        let size = site.size(p.width, p.height)
        p.width = size.width
        p.height = size.height
        if p.fps > site.maxFps + 0.01 { p.fps = site.maxFps }
        return (p, site.settings(width: size.width, height: size.height, fps: p.fps))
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
        for site in VideoDestination.all where choice.sites.contains(site.id) {
            guard let (p, s) = siteExport(site) else { continue }
            queue(p, s, p.exportRange, to: folder.appendingPathComponent(site.fileName(exportName)))
        }
        guard let first = VideoDestination.all.first(where: { choice.sites.contains($0.id) && project(for: $0) != nil }) ?? VideoDestination.all.first,
              let (p, s) = siteExport(first) ?? Optional((shown, exportSettings)) else { return }
        let ext = s.codec.fileExtension
        if choice.withoutMusic {
            queue(p.withoutMusic, s, p.exportRange, to: folder.appendingPathComponent("\(exportName) (no music).\(ext)"))
        }
        if choice.preview > 0 {
            queue(p, s, VideoExtras.preview(p, seconds: choice.preview), to: folder.appendingPathComponent("\(exportName) (preview).\(ext)"))
        }
        do {
            if choice.chapters {
                let c = VideoExtras.chapters(p.markers, range: p.exportRange)
                if let text = c.text { try Data(text.utf8).write(to: folder.appendingPathComponent("\(exportName) chapters.txt"), options: .atomic) }
                if let problem = c.problem { message = problem }
            }
            if choice.captions {
                for vtt in [false, true] {
                    let text = VideoCaptions.file(VideoCaptions.of(p), vtt: vtt, range: p.exportRange)
                    try Data(text.utf8).write(to: folder.appendingPathComponent("\(exportName).\(vtt ? "vtt" : "srt")"), options: .atomic)
                }
            }
        } catch {
            message = "Cannot write there: \(error.localizedDescription)"
        }
        if choice.cover {
            Task { await writeFrame(to: folder.appendingPathComponent("\(exportName) cover.jpg"), quiet: true) }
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
        guard !queueRunning, let job = jobs.first(where: { $0.state == .waiting }) else { return }
        queueRunning = true
        Task {
            await run(job)
            queueRunning = false
            runQueue()
        }
    }

    private func setState(_ id: UUID, _ state: VideoExportJob.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        // A cancelled job stays cancelled.
        if jobs[i].state == .cancelled, state != .cancelled { return }
        jobs[i].state = state
    }

    private func run(_ job: VideoExportJob) async {
        let id = job.id
        setState(id, .running(progress: 0, pass: 1))
        let exporter = VideoExporter()
        self.exporter = exporter
        let work = VideoWork()
        exportWork = work
        defer {
            self.exporter = nil
            exportWork = nil
        }
        let report: @Sendable (Double, Int) -> Void = { p, pass in
            Task { @MainActor [weak self] in
                guard let self, let j = self.jobs.first(where: { $0.id == id }), case .running = j.state else { return }
                self.setState(id, .running(progress: p, pass: pass))
            }
        }
        do {
            // A timeline of its own: the player keeps its composition.
            let covered = try await withCovers(job.project, job.material, work: work)
            if let note = crowdedNote(covered, from: job.range.start, to: job.range.end) { throw VideoFinder.Trouble(message: "Nothing was written. \(note)") }
            let (p, m) = try await withCopies(covered, job.material, work: work)
            let s = job.settings, even = p.evenLoudness
            let timeline = try VideoTimeline.build(p, m, deep: s.writesTenBit)
            let end = min(job.range.end, timeline.duration.seconds)
            let range = CMTimeRange(start: VideoTimeline.time(job.range.start), end: VideoTimeline.time(end))
            var result: VideoExporter.Result
            do {
                result = try await exporter.export(timeline, project: p, settings: s, range: range, evenLoudness: even,
                                                   to: job.url, onProgress: report)
            } catch is VideoExporter.Stalled {
                // It happens once in many exports, so a second try is all but sure to work, and nobody may be there to start it.
                let exporter = VideoExporter()
                self.exporter = exporter
                if jobs.first(where: { $0.id == id })?.state == .cancelled { throw CancellationError() }
                result = try await exporter.export(try VideoTimeline.build(p, m, deep: s.writesTenBit), project: p, settings: s, range: range,
                                                   evenLoudness: even, to: job.url, onProgress: report)
            }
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
                    result = try await (self.exporter ?? exporter).export(again, project: p, settings: s, range: range,
                                                       bitrate: corrected, evenLoudness: even, to: job.url, onProgress: second)
                    passes = "2 passes"
                }
            }
            let mb = Double(result.bytes) / 1_000_000
            setState(id, .done(String(format: "%.1f MB", mb) + ", " + passes))
            lastExport = job.url
        } catch is CancellationError {
            setState(id, .cancelled)
        } catch {
            let e = error as NSError
            setState(id, .failed([e.localizedDescription, e.localizedFailureReason].compactMap { $0 }.joined(separator: " ")))
        }
    }

    /** Stops the running export and drops the waiting ones. */
    func cancelExport() {
        for i in jobs.indices where jobs[i].isActive { jobs[i].state = .cancelled }
        exportWork?.cancel()
        exporter?.cancel()
    }

    func clearFinishedJobs() { jobs.removeAll { !$0.isActive } }

    func showLastExportInFinder() {
        if let url = lastExport { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
