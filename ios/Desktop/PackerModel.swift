import AppKit
import Combine
import QuickLookUI
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import enum RawBoyBrowseKit.PhotoSort
import enum ViewerFiles.CloudStatus

enum PackStatus: Equatable { case inspecting, ready, packing, done, failed }

/** One file in the Packer's list. */
struct PackItem: Identifiable {
    let url: URL
    /** The folder it came from (shown as its group), nil for a file added by itself. */
    var folder: String?
    /** When it was shot (EXIF date), else the file's date; orders the list. */
    var date: String?
    var size = 0
    var status = PackStatus.inspecting
    var info: PackInfo?
    /** After packing: what was written and what it is. */
    var result: PackInfo?
    var output: URL?
    var outputSize = 0
    var error: String?
    /** While packing: 0...1, as far as the encoder can tell. */
    var progress = 0.0

    var id: String { url.path }
}

/** A Quick Look panel for the Packer's files (the outputs of packed ones, else the sources). */
@MainActor
final class PackerQuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = PackerQuickLook()
    private var urls: [URL] = []

    func show(_ urls: [URL]) {
        guard !urls.isEmpty, let panel = QLPreviewPanel.shared() else { return }
        self.urls = urls
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { urls[index] as NSURL }
}

/**
 * RawBoy Packer's window: the file list, the settings, and the run. Files are inspected when added (two at a time); a run
 * packs them with up to `filesAtOnce` at a time (each its own native call on a big-stack thread), writing next to the
 * source or into a folder (mirroring the folders they came from), never over an existing file: the output's name is
 * reserved before packing starts and the DNG is written to a hidden `.partial` file that replaces it when finished.
 * Files can be added while a run goes on and join its queue. Settings are remembered. See `Packer` and `PackSettings`.
 */
@MainActor
final class PackerModel: ObservableObject {
    static let shared = PackerModel()

    @Published private(set) var items: [PackItem] = []
    @Published var settings: PackSettings { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey) } }
    /** Where packed files go: nil = next to each source. */
    @Published private(set) var outputFolder: URL? = UserDefaults.standard.string(forKey: PackerModel.folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    /** The finished run's message (title, body), until the next run or Clear. */
    @Published private(set) var finished: (title: String, body: String)?
    /** Files of the current run (grows when files are added during it), for the progress line. */
    @Published private(set) var runTotal = 0
    /** How many of them are finished (packed or failed). */
    @Published private(set) var runFinished = 0
    /** Bytes saved so far in this run (sources minus outputs of the packed files). */
    @Published private(set) var runSaved = 0
    /** The last file written, for "Show in Finder" after a run. */
    @Published private(set) var lastOutput: URL?
    /** How each folder's files are ordered: by shoot date (the default) or file name; remembered. */
    @Published private(set) var sort: PhotoSort = UserDefaults.standard.string(forKey: PackerModel.sortKey).flatMap(PhotoSort.init(rawValue:)) ?? .date

    private static let settingsKey = "packer.settings"
    private static let folderKey = "packer.output"
    private static let sortKey = "packer.sort"
    private static let onlineOnlyMessage = "Online only: download it first"
    private static let inspectLanes = 2
    private var lanes = 0
    private var claimed = Set<String>()
    /** The files the current run packs: those waiting when it began, and those added since. */
    private var runIds = Set<String>()
    private var runStart: Date?
    private var runDoneBytes = 0
    private var tokens: [String: Packer.CancelToken] = [:]

    init() {
        settings = (UserDefaults.standard.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(PackSettings.self, from: $0) } ?? PackSettings()).validated()
    }

    // MARK: Files

    /** The raws and DNGs among [urls] (folders searched, hidden files skipped), each with the folder it came from. */
    static func rawFiles(in urls: [URL]) -> [(URL, String?)] {
        func isRaw(_ u: URL) -> Bool {
            guard let t = UTType(filenameExtension: u.pathExtension.lowercased()) else { return false }
            return t.conforms(to: .rawImage) || u.pathExtension.lowercased() == "dng"
        }
        var out: [(URL, String?)] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                let found = (files?.compactMap { $0 as? URL } ?? []).filter(isRaw).sorted { $0.path < $1.path }
                // The group is the chosen folder's name, plus the subfolder a file lies in.
                let base = url.resolvingSymlinksInPath().path
                out += found.map { f in
                    let dir = f.deletingLastPathComponent().resolvingSymlinksInPath().path
                    // A file whose folder lies outside the chosen one (a symlink) goes in the chosen folder's group.
                    let rel = dir.hasPrefix(base + "/") ? String(dir.dropFirst(base.count)) : ""
                    return (f, url.lastPathComponent + rel)
                }
            } else if isRaw(url) {
                out.append((url, nil))
            }
        }
        return out
    }

    /**
     * Adds files and folders to the list (already listed ones are skipped) and reads what each is. Allowed during a run:
     * the new files join its queue once they have been read. Cloud placeholders are listed as failed without being read
     * (reading one would download it).
     */
    func add(_ urls: [URL]) {
        var known = Set(items.map(\.id))
        let fresh = Self.rawFiles(in: urls).filter { known.insert($0.0.path).inserted }
        if fresh.isEmpty { return }
        if !running { finished = nil }
        Task {
            let listed = await Task.detached(priority: .userInitiated) { () -> [(online: Bool, date: String?)] in
                fresh.map { file in
                    // Before anything reads the file: a capture date would download an online-only placeholder.
                    CloudStatus.isOnlineOnly(file.0) ? (true, nil) : (false, CaptureDate.read(file.0))
                }
            }.value
            var now = Set(items.map(\.id))
            for ((url, folder), entry) in zip(fresh, listed) where now.insert(url.path).inserted {
                var item = PackItem(url: url, folder: folder)
                item.size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                item.date = entry.date
                if entry.online {
                    item.status = .failed
                    item.error = Self.onlineOnlyMessage
                } else if running {
                    runIds.insert(item.id)
                    runTotal += 1
                }
                items.append(item)
            }
            inspectPending()
        }
    }

    /** Starts up to two inspect lanes on the files still to be read. */
    private func inspectPending() {
        while lanes < Self.inspectLanes, items.contains(where: { $0.status == .inspecting && !claimed.contains($0.id) }) {
            lanes += 1
            Task { await inspectLane() }
        }
    }

    private func inspectLane() async {
        while let next = items.first(where: { $0.status == .inspecting && !claimed.contains($0.id) }) {
            claimed.insert(next.id)
            let url = next.url
            // A retried placeholder is still a placeholder: never read it.
            let result: Result<PackInfo, Error>? = await Task.detached(priority: .userInitiated) { () -> Result<PackInfo, Error>? in
                CloudStatus.isOnlineOnly(url) ? nil : Result { try Packer.inspect(url) }
            }.value
            claimed.remove(next.id)
            var failed = false
            update(next.id) {
                switch result {
                case let .success(info)?:
                    $0.info = info
                    $0.status = .ready
                case let .failure(error)?:
                    $0.status = .failed
                    $0.error = error.localizedDescription
                    failed = true
                case nil:
                    $0.status = .failed
                    $0.error = Self.onlineOnlyMessage
                    failed = true
                }
            }
            // A file that can't be packed leaves the run's count.
            if failed, running, runIds.remove(next.id) != nil { runTotal -= 1 }
        }
        lanes -= 1
    }

    private func update(_ id: String, _ change: (inout PackItem) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[i])
    }

    /** Takes files off the list (never one being packed); a run's queue and count follow. */
    private func drop(_ ids: Set<String>) {
        let removable = Set(items.filter { ids.contains($0.id) && $0.status != .packing }.map(\.id))
        guard !removable.isEmpty else { return }
        if running {
            for item in items where removable.contains(item.id) {
                // Waiting files leave the run's count; finished ones stay counted as finished.
                let waiting = item.status == .ready || item.status == .inspecting
                if runIds.remove(item.id) != nil && waiting { runTotal -= 1 }
            }
        }
        items.removeAll { removable.contains($0.id) }
        refreshBadge()
    }

    func remove(_ id: String) { drop([id]) }

    func remove(_ ids: Set<String>) { drop(ids) }

    /** Orders each folder's files by [sort] from now on (remembered). */
    func setSort(_ sort: PhotoSort) {
        guard !running else { return }
        self.sort = sort
        UserDefaults.standard.set(sort.rawValue, forKey: Self.sortKey)
    }

    /** The list as shown: by folder, folders in the order they were added, each ordered by `sort`. Runs pack in this order. */
    var groups: [(folder: String?, items: [PackItem])] {
        PackerInfo.groupByFolder(items, sort: sort, folder: \.folder, date: \.date, name: \.url.lastPathComponent)
    }

    /** Removes a folder's files from the list (nil = the files added by themselves). */
    func removeFolder(_ folder: String?) {
        drop(Set(items.filter { $0.folder == folder }.map(\.id)))
    }

    func clear() {
        guard !running else { return }
        items = []
        finished = nil
    }

    /** Takes the packed and the failed files off the list. */
    func clearDone() {
        drop(Set(items.filter { $0.status == .done || $0.status == .failed }.map(\.id)))
    }

    var hasDone: Bool { items.contains { $0.status == .done || $0.status == .failed } }

    /** Tries failed files again: those that were read go back to waiting, the others are read again. */
    func retry(_ ids: Set<String>) {
        var reread = false
        for id in ids {
            guard let item = items.first(where: { $0.id == id }), item.status == .failed else { continue }
            update(id) {
                $0.error = nil
                $0.progress = 0
                $0.status = $0.info == nil ? .inspecting : .ready
            }
            reread = reread || item.info == nil
            if running {
                runIds.insert(id)
                runTotal += 1
            }
        }
        if reread { inspectPending() }
    }

    /** Puts packed files back to waiting: the next run writes them again under new names (-1, -2…). */
    func packAgain(_ ids: Set<String>) {
        for id in ids {
            guard items.first(where: { $0.id == id })?.status == .done else { continue }
            update(id) {
                $0.status = .ready
                $0.result = nil
                $0.output = nil
                $0.outputSize = 0
                $0.progress = 0
            }
            if running {
                runIds.insert(id)
                runTotal += 1
            }
        }
        finished = running ? finished : nil
    }

    func setOutputFolder(_ url: URL?) {
        outputFolder = url
        UserDefaults.standard.set(url?.path, forKey: Self.folderKey)
    }

    var inspected: [PackInfo] { items.compactMap(\.info) }
    var summary: [PackerInfo.Line] { PackerInfo.summarize(settings, inspected) }

    /** Files at once for this run: the setting, or Auto's choice. */
    var effectiveFilesAtOnce: Int { settings.filesAtOnce > 0 ? settings.filesAtOnce : autoFilesAtOnce() }

    // MARK: Run

    /** Files a run would pack now: waiting, or failed after being read. */
    var pendingCount: Int { items.filter { $0.status == .ready || $0.status == .failed && $0.info != nil }.count }

    var canStart: Bool { !running && pendingCount > 0 }

    /** The next waiting file of the run, in the list's order. */
    private func nextReady() -> String? {
        for group in groups {
            if let item = group.items.first(where: { $0.status == .ready && runIds.contains($0.id) }) { return item.id }
        }
        return nil
    }

    /** The folder a file is written to: the chosen one (with the folders the file came from under it), else beside the source. */
    nonisolated static func destinationFolder(source: URL, group: String?, root: URL?, subfolder: String = "") -> URL {
        var dir: URL
        if let root {
            dir = root
            if let group, !group.isEmpty { dir = root.appendingPathComponent(group, isDirectory: true) }
        } else {
            dir = source.deletingLastPathComponent()
        }
        // The subfolder is relative to where the file would otherwise go (the raw's own folder when saving beside it).
        let sub = PackerInfo.cleanSubfolder(subfolder)
        return sub.isEmpty ? dir : dir.appendingPathComponent(sub, isDirectory: true)
    }

    struct PackFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /**
     * Packs one file: reserves the output's name (created exclusively, so parallel files and other programs can't pick the
     * same one: -1, -2… when taken), writes the DNG to a hidden `.partial` file beside it, then replaces the reservation
     * with it in one step. Whatever fails or is cancelled leaves neither file. The result has the source's dates and, when
     * asked, its XMP sidecar copied as OUTPUTNAME.xmp.
     */
    nonisolated static func packOne(source: URL, group: String?, root: URL?, settings: PackSettings, threads: Int, cancel: Packer.CancelToken,
                                    onProgress: @escaping @Sendable (Double) -> Void) throws -> (PackInfo, URL, Int) {
        let fm = FileManager.default
        let dir = destinationFolder(source: source, group: group, root: root, subfolder: settings.subfolder)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let suffix = settings.nameSuffix ? settings.suffix : ""
        var counter = 0
        var destination: URL
        while true {
            destination = dir.appendingPathComponent(PackerInfo.outputName(source.lastPathComponent, counter: counter, suffix: suffix))
            let fd = open(destination.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                close(fd)
                break
            }
            guard errno == EEXIST, counter < 9999 else {
                throw PackFailure(message: "Can't create \(destination.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            counter += 1
        }
        let partial = dir.appendingPathComponent(".\(destination.lastPathComponent).partial")
        try? fm.removeItem(at: partial)
        do {
            let info = try Packer.pack(source, to: partial, settings: settings, threads: threads, cancel: cancel, onProgress: onProgress)
            guard rename(partial.path, destination.path) == 0 else {
                throw PackFailure(message: "Can't save \(destination.lastPathComponent): \(String(cString: strerror(errno)))")
            }
            if let date = (try? fm.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date {
                try? fm.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: destination.path)
            }
            if settings.copySidecars { copySidecar(of: source, besides: destination) }
            let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? 0
            // Only a written, non-empty DNG lets the original go; a failed move leaves the original where it is.
            if settings.trashSources, size > 0, destination.standardizedFileURL != source.standardizedFileURL {
                try? fm.trashItem(at: source, resultingItemURL: nil)
            }
            return (info, destination, size)
        } catch {
            try? fm.removeItem(at: partial)
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    /** The source's XMP sidecar (NAME.xmp, else NAME.EXT.xmp, any letter case) copied as OUTPUTNAME.xmp; an existing file is kept. */
    nonisolated static func copySidecar(of source: URL, besides output: URL) {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)) ?? []
        let stem = source.deletingPathExtension().lastPathComponent.lowercased()
        let full = source.lastPathComponent.lowercased()
        guard let name = names.first(where: { $0.lowercased() == stem + ".xmp" }) ?? names.first(where: { $0.lowercased() == full + ".xmp" }) else { return }
        let target = output.deletingPathExtension().appendingPathExtension("xmp")
        guard !fm.fileExists(atPath: target.path) else { return }
        try? fm.copyItem(at: source.deletingLastPathComponent().appendingPathComponent(name), to: target)
    }

    func start() {
        guard canStart else { return }
        for item in items where item.status == .failed && item.info != nil { update(item.id) { $0.status = .ready; $0.error = nil } }
        runIds = Set(items.filter { $0.status == .ready || $0.status == .inspecting }.map(\.id))
        running = true
        stopping = false
        finished = nil
        runTotal = runIds.count
        runFinished = 0
        runSaved = 0
        runDoneBytes = 0
        runStart = Date()
        refreshBadge()
        let settings = settings
        let atOnce = effectiveFilesAtOnce
        let threads = threadsPerFile(atOnce)
        let root = outputFolder
        Task {
            var run = PackerInfo.Run()
            await withTaskGroup(of: (String, Result<(PackInfo, URL, Int), Error>).self) { group in
                var active = 0
                while true {
                    // Files added during the run are picked up here as soon as a place is free.
                    while !stopping, active < atOnce, let id = nextReady(), let item = items.first(where: { $0.id == id }) {
                        update(id) { $0.status = .packing; $0.progress = 0; $0.error = nil }
                        let token = Packer.CancelToken()
                        tokens[id] = token
                        let source = item.url
                        let itemFolder = item.folder
                        group.addTask {
                            let result = await Task.detached(priority: .userInitiated) { () -> Result<(PackInfo, URL, Int), Error> in
                                Result {
                                    try Self.packOne(source: source, group: itemFolder, root: root, settings: settings, threads: threads, cancel: token) { fraction in
                                        Task { @MainActor in PackerModel.shared.setProgress(id, fraction) }
                                    }
                                }
                            }.value
                            return (id, result)
                        }
                        active += 1
                        refreshBadge()
                    }
                    if active == 0 {
                        // Nothing packing: wait for files still being read, else the run is over.
                        if !stopping, items.contains(where: { runIds.contains($0.id) && $0.status == .inspecting }) {
                            try? await Task.sleep(for: .milliseconds(200))
                            continue
                        }
                        break
                    }
                    guard let (id, result) = await group.next() else { break }
                    active -= 1
                    tokens[id] = nil
                    switch result {
                    case let .success((info, url, size)):
                        let before = items.first { $0.id == id }?.size ?? 0
                        update(id) { $0.status = .done; $0.result = info; $0.output = url; $0.outputSize = size; $0.progress = 1 }
                        run.done += 1
                        run.before += before
                        run.after += size
                        runDoneBytes += before
                        runSaved = run.before - run.after
                        runFinished += 1
                        lastOutput = url
                    case let .failure(error):
                        if (error as? Packer.PackError)?.isCancelled == true {
                            // Stopped on request: back to waiting, nothing written.
                            update(id) { $0.status = .ready; $0.progress = 0 }
                        } else {
                            update(id) { $0.status = .failed; $0.error = error.localizedDescription; $0.progress = 0 }
                            run.failed += 1
                            runFinished += 1
                        }
                    }
                    refreshBadge()
                }
            }
            run.stopped = stopping && items.contains { runIds.contains($0.id) && ($0.status == .ready || $0.status == .inspecting) }
            let message = PackerInfo.runMessage(run)
            running = false
            stopping = false
            runIds = []
            runStart = nil
            finished = message
            refreshBadge()
            notifyFinished(message)
        }
    }

    /** Stops the run: files being packed are cancelled (their partial output removed, they go back to waiting) and no more start. */
    func stop() {
        guard running else { return }
        stopping = true
        for token in tokens.values { token.cancel() }
    }

    private func setProgress(_ id: String, _ fraction: Double) {
        update(id) { if $0.status == .packing { $0.progress = max($0.progress, min(1, fraction)) } }
    }

    /** About how long the run still needs, from the speed so far (bytes of source per second); nil until there is a basis. */
    var timeLeft: TimeInterval? {
        guard running, !stopping, let start = runStart else { return nil }
        let elapsed = Date().timeIntervalSince(start)
        var processed = Double(runDoneBytes)
        var remaining = 0.0
        for item in items where runIds.contains(item.id) {
            let size = Double(item.size)
            switch item.status {
            case .packing:
                processed += size * item.progress
                remaining += size * (1 - item.progress)
            case .ready, .inspecting: remaining += size
            default: break
            }
        }
        guard elapsed >= 8, processed > 0 else { return nil }
        return elapsed / processed * remaining
    }

    /** The Dock icon's badge: files of the run still to do. */
    private func refreshBadge() {
        let left = running ? items.filter { runIds.contains($0.id) && ($0.status == .ready || $0.status == .packing || $0.status == .inspecting) }.count : 0
        NSApp.dockTile.badgeLabel = left > 0 ? "\(left)" : nil
    }

    /** A notification when a run ends while the Packer isn't in front (permission is asked the first time). */
    private func notifyFinished(_ message: (title: String, body: String)) {
        guard !NSApp.isActive || NSApp.keyWindow == nil else { return }
        Task {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            guard status == .authorized || status == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            try? await center.add(UNNotificationRequest(identifier: "packer.finished", content: content, trigger: nil))
        }
    }

    // MARK: Panels

    func addFilesPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.message = "Choose raws, DNGs or folders of them"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func chooseOutputPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Pack here"
        if panel.runModal() == .OK, let url = panel.url { setOutputFolder(url) }
    }

    func showInFinder(_ item: PackItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.output ?? item.url])
    }

    func showInFinder(_ ids: Set<String>) {
        let urls = items.filter { ids.contains($0.id) }.map { $0.output ?? $0.url }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /** Where the run's files went: the chosen folder, else the last file written beside its source. */
    func showOutputInFinder() {
        if let folder = outputFolder {
            NSWorkspace.shared.open(folder)
        } else if let last = lastOutput {
            NSWorkspace.shared.activateFileViewerSelecting([last])
        }
    }

    var canShowOutput: Bool { outputFolder != nil || lastOutput != nil }

    func quickLook(_ ids: Set<String>) {
        let urls = items.filter { ids.contains($0.id) }.map { $0.output ?? $0.url }
        PackerQuickLook.shared.show(urls)
    }
}
