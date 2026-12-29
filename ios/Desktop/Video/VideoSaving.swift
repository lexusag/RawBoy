import AppKit
import AVFoundation
import UniformTypeIdentifiers

/** A video that was open when RawBoy ended without saving it. */
struct VideoRecovery: Codable, Equatable {
    var project: VideoProject
    /** The project file it belongs to, if it was ever saved. */
    var path: String?
    /** Where this is kept. */
    var file: URL?

    var name: String { path.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "Untitled video" }

    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RawBoy Desktop/Video Autosave", isDirectory: true)

    private static func files(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    }

    /** The last one kept in [folder]. */
    static func newest(in folder: URL) -> VideoRecovery? {
        func date(_ u: URL) -> Date { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date ?? .distantPast }
        for f in files(in: folder).sorted(by: { date($0) > date($1) }) {
            guard let data = try? Data(contentsOf: f), var r = try? JSONDecoder().decode(VideoRecovery.self, from: data),
                  !r.project.clips.isEmpty else { continue }
            r.file = f
            return r
        }
        return nil
    }

    /** Removes the kept ones but [mine], which is still in use. */
    static func forget(in folder: URL, but mine: URL) {
        for f in files(in: folder) where f.lastPathComponent != mine.lastPathComponent { try? FileManager.default.removeItem(at: f) }
    }
}

/** A project file that couldn't be written, and why. */
struct VideoSaveFailure: Equatable {
    var url: URL
    var reason: String
}

// Projects as files: opening, saving, saving by itself, and finding clips that were moved.
extension VideoEditorModel {
    private static let autosaveKey = "desktop.video.autosave"

    /** Changes go to the project's file by themselves, two seconds after they are made (on unless switched off). */
    var autosaves: Bool {
        get { store.object(forKey: Self.autosaveKey) as? Bool ?? true }
        set {
            objectWillChange.send()
            store.set(newValue, forKey: Self.autosaveKey)
            if newValue { scheduleSave() }
        }
    }

    /** Whether New Project would change anything: not on an empty project that was never saved. */
    var canStartNew: Bool { projectURL != nil || project != VideoProject() }

    func newProject() {
        guard confirmDiscard() else { return }
        dropRecoveryFile()
        use(VideoProject(), url: nil, dirty: false)
    }

    func openPanel() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: VideoProject.fileExtension) ?? .json]
        panel.message = "Open a RawBoy video project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        do {
            let p = try VideoProject.decode(Data(contentsOf: url)).resolved(from: url.deletingLastPathComponent())
            dropRecoveryFile()
            use(p, url: url, dirty: false)
            selected = p.clips.first?.id
            noteRecent(url)
        } catch {
            message = "Cannot open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func save() {
        guard let url = projectURL else { return saveAs() }
        _ = write(to: url)
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: VideoProject.fileExtension) ?? .json]
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled video") + "." + VideoProject.fileExtension
        // Next to the media: the first clip's folder, if it is still there.
        if let first = project.clips.first {
            let folder = URL(fileURLWithPath: first.path).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: folder.path) { panel.directoryURL = folder }
        }
        panel.message = "Projects are saved next to the clips, which they name by relative path"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        _ = write(to: url)
    }

    /**
     * Writes the project to [url]; when that fails, [saveFailure] asks what to do (not when [quiet]). [force] makes the
     * folders that are missing and, where the file can't be swapped in whole, writes straight into it.
     */
    func write(to url: URL, force: Bool = false, quiet: Bool = false) -> Bool {
        do {
            let folder = url.deletingLastPathComponent()
            let data = try project.relativized(to: folder).encoded()
            if force {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                do { try data.write(to: url, options: .atomic) } catch { try data.write(to: url) }
            } else {
                try data.write(to: url, options: .atomic)
            }
            projectURL = url
            dirty = false
            unsaved = nil
            dropRecoveryFile()
            noteRecent(url)
            return true
        } catch {
            // A save by itself runs after every change: it asks once, not each time.
            if !(quiet && unsaved == url) { saveFailure = VideoSaveFailure(url: url, reason: error.localizedDescription) }
            unsaved = url
            return false
        }
    }

    // MARK: Opened before

    private static let recentKey = "desktop.video.recent"

    /** The projects opened or saved last, the newest first; those that are gone are left out. */
    var recent: [URL] {
        (store.stringArray(forKey: Self.recentKey) ?? []).filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    func noteRecent(_ url: URL) {
        let before = store.stringArray(forKey: Self.recentKey) ?? []
        guard before.first != url.path else { return }
        store.set(Array(([url.path] + before.filter { $0 != url.path }).prefix(5)), forKey: Self.recentKey)
    }

    // MARK: By itself

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /**
     * Writes unsaved changes: to the project's file, or, for a video never saved (or with autosave off, or a file that
     * can't be written), to a copy that is offered after a crash.
     */
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard dirty, !isDragging else { return }
        guard !project.clips.isEmpty else { return dropRecoveryFile() }
        if let url = projectURL, autosaves, FileManager.default.isWritableFile(atPath: url.path), write(to: url, quiet: true) { return }
        try? FileManager.default.createDirectory(at: recoveryFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let kept = VideoRecovery(project: project, path: projectURL?.path)
        try? JSONEncoder().encode(kept).write(to: recoveryFile, options: .atomic)
    }

    func dropRecoveryFile() {
        saveTask?.cancel()
        saveTask = nil
        try? FileManager.default.removeItem(at: recoveryFile)
    }

    /** Goes on with the video a crash left behind. */
    func openRecovery() {
        guard let r = recovery, confirmDiscard() else { return }
        use(r.project, url: r.path.map { URL(fileURLWithPath: $0) }, dirty: true)
        // Kept under this run's name before the old one goes.
        try? JSONEncoder().encode(VideoRecovery(project: r.project, path: r.path)).write(to: recoveryFile, options: .atomic)
        if FileManager.default.fileExists(atPath: recoveryFile.path), let old = r.file { try? FileManager.default.removeItem(at: old) }
        recovery = nil
    }

    func forgetRecovery() {
        VideoRecovery.forget(in: recoveryFile.deletingLastPathComponent(), but: recoveryFile)
        recovery = nil
    }

    /**
     * Reads and decodes a `.rbvideo` project file off `@MainActor`, resolving relative clip paths
     * from its containing folder. Refuses files exceeding [maxBytes].
     */
    nonisolated static func decodeProject(at url: URL, maxBytes: Int = 64 * 1024 * 1024) throws -> VideoProject {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        if let size = (attrs[.size] as? NSNumber)?.intValue, size > maxBytes {
            throw CocoaError(.fileReadTooLarge)
        }
        let data = try Data(contentsOf: url)
        return try VideoProject.decode(data).resolved(from: url.deletingLastPathComponent())
    }

    /**
     * Writes to an existing project file silently (no panels, no `saveFailure` alert, no `message`).
     * Returns true iff the file was written and `dirty` was cleared.
     */
    func writeSilently(to url: URL) -> Bool {
        guard FileManager.default.isWritableFile(atPath: url.path) else { return false }
        do {
            let folder = url.deletingLastPathComponent()
            let data = try project.relativized(to: folder).encoded()
            try data.write(to: url, options: .atomic)
            projectURL = url
            dirty = false
            unsaved = nil
            dropRecoveryFile()
            noteRecent(url)
            return true
        } catch {
            return false
        }
    }

    /**
     * Flushes what autosave would save without showing any panel or alert. Returns `nil` when no
     * unsaved changes remain; otherwise returns a clear reason why work would be lost.
     */
    func flushForProjectSwitch() -> String? {
        guard dirty else { return nil }
        if projectURL == nil, isEmpty, project.versions.isEmpty, project.markers.isEmpty { return nil }
        if let url = projectURL, autosaves {
            if writeSilently(to: url) { return nil }
            return "The current project '\(url.lastPathComponent)' has unsaved changes that could not be written to disk."
        }
        if projectURL == nil {
            return "The current project has never been saved."
        }
        return "Autosave is switched off and the current project has unsaved changes."
    }

    /** True when there is nothing unsaved, or the person chose to discard it. */
    func confirmDiscard() -> Bool {
        if projectURL != nil, autosaves { saveNow() }
        guard dirty, !project.clips.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard the changes to \(projectURL?.lastPathComponent ?? "this video")?"
        alert.informativeText = "They are not saved to a project file."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Moved files

    /** Looks for the missing files about the project and the clips that are still there, by name and then by length. */
    func lookForMissing() {
        guard !missing.isEmpty else { return }
        var folders = [projectURL?.deletingLastPathComponent()].compactMap { $0 }
        for p in project.sourcePaths where !missing.contains(p) {
            let f = URL(fileURLWithPath: p).deletingLastPathComponent()
            if !folders.contains(f), folders.count < 6 { folders.append(f) }
        }
        find(in: folders, asked: false)
    }

    /** Asks for the folder the missing files went to. */
    func locatePanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Choose the folder the missing files are in now (its folders are searched too)"
        panel.prompt = "Look Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        find(in: [url], asked: true)
    }

    func find(in folders: [URL], asked: Bool) {
        let lost = missing
        var lengths: [String: Double] = [:]
        for c in project.clips + project.overlays.map(\.clip) where !c.isPhoto { lengths[c.path] = c.sourceDuration }
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> [String: String] in
                var files: [VideoRelink.Candidate] = []
                for folder in folders {
                    if (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true {
                        files.append(VideoRelink.Candidate(path: folder.path, bytes: 0))
                        continue
                    }
                    let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                           options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    var n = 0
                    while let u = e?.nextObject() as? URL, n < 20_000 {
                        n += 1
                        if (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                            files.append(VideoRelink.Candidate(path: u.path, bytes: 0))
                        }
                    }
                }
                var out = VideoRelink.byName(lost, among: files)
                // Renamed: the same kind of file, as long to a hundredth of a second. Only when exactly one fits.
                for path in lost where out[path] == nil {
                    guard let wanted = lengths[path] else { continue }
                    let ext = (path as NSString).pathExtension.lowercased()
                    var fits: [String] = []
                    for f in files.filter({ ($0.path as NSString).pathExtension.lowercased() == ext }).prefix(400) {
                        let length = (try? await AVURLAsset(url: URL(fileURLWithPath: f.path)).load(.duration).seconds) ?? 0
                        if VideoRelink.matches(path: f.path, length: length, wantedPath: path, wanted: wanted) { fits.append(f.path) }
                    }
                    if fits.count == 1 { out[path] = fits[0] }
                }
                return out
            }.value
            guard !found.isEmpty else {
                if asked { message = "None of the missing files are there." }
                return
            }
            edit { $0 = $0.mappingPaths { found[$0] ?? $0 } }
            if found.count < lost.count, asked { message = "Found \(found.count) of \(lost.count) files." }
        }
    }
}
