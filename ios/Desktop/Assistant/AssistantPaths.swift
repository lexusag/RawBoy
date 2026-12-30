import Darwin
import Foundation
import RawBoyEngine
import UniformTypeIdentifiers

/**
 * Path validation (Foundation only), symlink resolution, folder approval policy, and exclusive file
 * naming/writing helpers for RawBoy Desktop's MCP assistant.
 *
 * Security invariants:
 * - Only absolute paths (starting with `/`, containing no NUL byte) are accepted.
 * - Symlinks are resolved component-by-component on BOTH sides (candidate and approved folder),
 *   including dangling symlinks and `..` after non-existent components, up to `maxSymlinkHops`.
 * - Comparisons are always whole-path-component comparisons (never string prefix checks) so sibling
 *   folders like `/Movies/Trip2` never match `/Movies/Trip`.
 * - Case sensitivity follows the volume of the nearest existing ancestor (overrideable for tests).
 * - `/`, the user's home folder itself, `/Users`, `/Volumes`, `~/Library` (and anything under it),
 *   and any path with a hidden component (`.something`) can never be approved.
 */
enum AssistantPaths {
    static let maxSymlinkHops = 40

    enum PathProblem: LocalizedError, Equatable, Sendable {
        case notAbsolute
        case invalidCharacters
        case tooManySymlinks
        case unapprovableFolder(String)

        var errorDescription: String? {
            switch self {
            case .notAbsolute:
                return "Path must be an absolute path starting with '/'."
            case .invalidCharacters:
                return "Path contains invalid characters."
            case .tooManySymlinks:
                return "Path contains too many symbolic links."
            case .unapprovableFolder(let reason):
                return reason
            }
        }
    }

    /** A fully resolved path split into whole components, plus whether its volume is case-sensitive. */
    struct ResolvedPath: Equatable, Sendable {
        /** Components after `/`; empty means `/`. */
        let components: [String]
        let caseSensitive: Bool

        var path: String {
            components.isEmpty ? "/" : "/" + components.joined(separator: "/")
        }

        var url: URL { URL(fileURLWithPath: path) }

        var parent: ResolvedPath {
            guard !components.isEmpty else { return self }
            return ResolvedPath(components: Array(components.dropLast()), caseSensitive: caseSensitive)
        }

        var lastComponent: String {
            components.last ?? "/"
        }
    }

    /**
     * Resolves [rawPath] strictly: requires an absolute path, follows every symbolic link along the
     * way (including dangling symlinks and `..` after symlinks or missing components), canonicalises
     * the longest existing prefix on disk, and detects volume case sensitivity.
     */
    static func resolve(_ rawPath: String, caseSensitiveOverride: Bool? = nil) throws -> ResolvedPath {
        guard !rawPath.isEmpty, rawPath.hasPrefix("/") else { throw PathProblem.notAbsolute }
        guard !rawPath.contains("\0") else { throw PathProblem.invalidCharacters }

        var resolved: [String] = []
        var pending = Array(rawPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init).reversed())
        var hops = 0

        while let comp = pending.popLast() {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !resolved.isEmpty { resolved.removeLast() }
                continue
            }
            let candidate = "/" + (resolved + [comp]).joined(separator: "/")
            var st = stat()
            if Darwin.lstat(candidate, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                hops += 1
                guard hops <= maxSymlinkHops else { throw PathProblem.tooManySymlinks }
                guard let target = readSymlink(atPath: candidate) else { throw PathProblem.tooManySymlinks }
                if target.hasPrefix("/") { resolved.removeAll() }
                let targetComps = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                for part in targetComps.reversed() { pending.append(part) }
            } else {
                resolved.append(comp)
            }
        }

        // Canonicalise the longest existing prefix (resolves APFS case and firmlinks like /var -> /private/var).
        var existingCount = resolved.count
        var canonicalPrefix: String?
        var existingURL = URL(fileURLWithPath: "/")
        while existingCount > 0 {
            let prefixPath = "/" + resolved.prefix(existingCount).joined(separator: "/")
            var st = stat()
            if Darwin.lstat(prefixPath, &st) == 0 {
                let u = URL(fileURLWithPath: prefixPath)
                existingURL = u
                if let vals = try? u.resourceValues(forKeys: [.canonicalPathKey]), let cp = vals.canonicalPath, !cp.isEmpty {
                    canonicalPrefix = cp
                } else {
                    canonicalPrefix = realpathString(prefixPath) ?? prefixPath
                }
                break
            }
            existingCount -= 1
        }

        var finalComponents = resolved
        if let canonicalPrefix {
            let prefixComps = canonicalPrefix.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            finalComponents = prefixComps + resolved.dropFirst(existingCount)
        }

        let caseSensitive: Bool
        if let override = caseSensitiveOverride {
            caseSensitive = override
        } else {
            let vals = try? existingURL.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            caseSensitive = vals?.volumeSupportsCaseSensitiveNames ?? false
        }

        return ResolvedPath(components: finalComponents, caseSensitive: caseSensitive)
    }

    private static func readSymlink(atPath path: String) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let len = Darwin.readlink(path, &buf, Int(PATH_MAX))
        guard len >= 0 else { return nil }
        buf[len] = 0
        return String(cString: buf)
    }

    private static func realpathString(_ path: String) -> String? {
        guard let ptr = Darwin.realpath(path, nil) else { return nil }
        defer { Darwin.free(ptr) }
        return String(cString: ptr)
    }

    /** Compares two whole path components respecting volume case sensitivity. */
    static func componentsEqual(_ a: String, _ b: String, caseSensitive: Bool) -> Bool {
        if caseSensitive { return a == b }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }

    /** True iff [candidate] is equal to [folder] or lies strictly inside it (whole components only). */
    static func isWithin(_ candidate: ResolvedPath, folder: ResolvedPath) -> Bool {
        guard candidate.components.count >= folder.components.count else { return false }
        let caseSensitive = candidate.caseSensitive && folder.caseSensitive
        for i in 0..<folder.components.count {
            if !componentsEqual(candidate.components[i], folder.components[i], caseSensitive: caseSensitive) {
                return false
            }
        }
        return true
    }

    /** True iff [a] and [b] refer to the exact same resolved path. */
    static func samePath(_ a: ResolvedPath, _ b: ResolvedPath) -> Bool {
        guard a.components.count == b.components.count else { return false }
        let caseSensitive = a.caseSensitive && b.caseSensitive
        for i in 0..<a.components.count {
            if !componentsEqual(a.components[i], b.components[i], caseSensitive: caseSensitive) {
                return false
            }
        }
        return true
    }

    /** True iff raw path strings [a] and [b] resolve to the same path. */
    static func samePath(_ a: String, _ b: String, caseSensitiveOverride: Bool? = nil) -> Bool {
        guard let ra = try? resolve(a, caseSensitiveOverride: caseSensitiveOverride),
              let rb = try? resolve(b, caseSensitiveOverride: caseSensitiveOverride)
        else { return false }
        return samePath(ra, rb)
    }

    /**
     * Checks whether [folder] is allowed to be approved by the user.
     * Refuses `/`, the home folder itself, `/Users`, `/Volumes`, `~/Library` (and anything inside it),
     * and any hidden folder (any path component starting with `.`).
     */
    static func approvalRefusalReason(
        for folder: ResolvedPath,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String? {
        if folder.components.isEmpty {
            return "The root folder '/' cannot be approved."
        }
        if folder.components.contains(where: { $0.hasPrefix(".") }) {
            return "Hidden folders cannot be approved."
        }
        let caseSensitive = folder.caseSensitive
        if folder.components.contains(where: isPackageName) {
            return "A folder inside an app or a library cannot be approved."
        }
        if systemFolders.contains(where: { isWithin(folder, folder: ResolvedPath(components: $0, caseSensitive: caseSensitive)) })
            || (folder.components.count <= 2 && componentsEqual(folder.components[0], "private", caseSensitive: caseSensitive)) {
            return "This folder belongs to macOS and cannot be approved."
        }
        // Also the way round to every other folder: /System/Volumes/Data/Users is /Users.
        if componentsEqual(folder.components[0], "System", caseSensitive: caseSensitive) {
            return "'/System' cannot be approved; name the folder by its usual path."
        }
        if folder.components.count == 1 {
            let root = folder.components[0]
            if componentsEqual(root, "Users", caseSensitive: caseSensitive) {
                return "'/Users' cannot be approved; choose a more specific folder."
            }
            if componentsEqual(root, "Volumes", caseSensitive: caseSensitive) {
                return "'/Volumes' cannot be approved; choose a folder on a specific volume."
            }
        }
        if let home = try? resolve(homeDirectory, caseSensitiveOverride: caseSensitive) {
            if samePath(folder, home) {
                return "Your home folder cannot be approved as a whole; choose a subfolder."
            }
            if isWithin(home, folder: folder) {
                return "This folder holds your whole home folder; choose a more specific one."
            }
            let library = ResolvedPath(components: home.components + ["Library"], caseSensitive: home.caseSensitive)
            if isWithin(folder, folder: library) {
                return "'~/Library' cannot be approved."
            }
        }
        return nil
    }

    private static let systemFolders: [[String]] = [
        ["Library"], ["Applications"], ["usr"], ["bin"], ["sbin"], ["dev"], ["opt"], ["cores"], ["private", "etc"], ["private", "var", "db"],
    ]

    /** Photos' library, an app, a Final Cut library: a folder on disk that the Finder shows as one thing. */
    static func isPackageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if ["photoslibrary", "fcpbundle", "imovielibrary", "tvlibrary", "musiclibrary", "lrdata", "lrlibrary", "aplibrary"].contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .package) == true
    }

    static func canApprove(
        _ folder: ResolvedPath,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> Bool {
        approvalRefusalReason(for: folder, homeDirectory: homeDirectory) == nil
    }

    /**
     * Returns true iff [rawPath] resolves inside at least one valid approved folder (re-resolving both
     * sides and refusing any forbidden/unapprovable folder even if one were placed in preferences).
     */
    static func isAllowed(
        _ rawPath: String,
        approvedFolders: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        caseSensitiveOverride: Bool? = nil
    ) -> Bool {
        guard let candidate = try? resolve(rawPath, caseSensitiveOverride: caseSensitiveOverride) else {
            return false
        }
        return isAllowed(candidate, approvedFolders: approvedFolders, homeDirectory: homeDirectory, caseSensitiveOverride: caseSensitiveOverride)
    }

    static func isAllowed(
        _ candidate: ResolvedPath,
        approvedFolders: [String],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        caseSensitiveOverride: Bool? = nil
    ) -> Bool {
        for rawFolder in approvedFolders {
            guard let folder = try? resolve(rawFolder, caseSensitiveOverride: caseSensitiveOverride),
                  canApprove(folder, homeDirectory: homeDirectory)
            else { continue }
            guard isWithin(candidate, folder: folder) else { continue }
            // What the Finder hides, or shows as one thing, wasn't what the user had in mind.
            let inside = candidate.components.dropFirst(folder.components.count)
            return !inside.contains { $0.hasPrefix(".") } && !inside.dropLast().contains(where: isPackageName)
        }
        return false
    }

    /** The files a project uses, resolved once, so that many paths can be looked up in it. Not for the main actor: it reads the disk. */
    struct ProjectFiles: Sendable {
        private let exact: Set<String>
        private let folded: Set<String>

        init(_ paths: [String]) {
            let all = paths.compactMap { try? AssistantPaths.resolve($0) }
            exact = Set(all.map(\.path))
            folded = Set(all.filter { !$0.caseSensitive }.map { $0.path.lowercased() })
        }

        func contains(_ file: ResolvedPath) -> Bool {
            exact.contains(file.path) || (!file.caseSensitive && folded.contains(file.path.lowercased()))
        }

        func contains(_ rawPath: String) -> Bool { (try? AssistantPaths.resolve(rawPath)).map(contains) ?? false }
    }

    /** Path of [child] relative to [folder], or nil if [child] is not strictly inside [folder]. */
    static func relativePath(of child: ResolvedPath, inside folder: ResolvedPath) -> String? {
        guard isWithin(child, folder: folder), child.components.count > folder.components.count else { return nil }
        return child.components.dropFirst(folder.components.count).joined(separator: "/")
    }

    // MARK: - Free-name picking and exclusive atomic writes

    /** Checks the stat result of [path] (following symlinks) as `.directory`, `.regular`, `.other`, or `nil` if missing. */
    enum EntryKind: Equatable, Sendable { case directory, regular, other }

    static func statEntry(atPath path: String) -> EntryKind? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return nil }
        if isDir.boolValue { return .directory }
        var st = Darwin.stat()
        if Darwin.lstat(path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFREG { return .regular }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                if let resolved = try? resolve(path), Darwin.lstat(resolved.path, &st) == 0 {
                    if (st.st_mode & S_IFMT) == S_IFDIR { return .directory }
                    if (st.st_mode & S_IFMT) == S_IFREG { return .regular }
                }
            }
            return .other
        }
        return .other
    }

    /** True when any filesystem entry (including a dangling symlink) exists at [path]. */
    static func entryExists(atPath path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0
    }

    /** Candidate file URL for attempt [index]: 1 -> `Name.ext`, 2 -> `Name 2.ext`, 3 -> `Name 3.ext`. */
    static func numberedURL(desired: URL, index: Int) -> URL {
        guard index > 1 else { return desired }
        let folder = desired.deletingLastPathComponent()
        let ext = desired.pathExtension
        let stem = desired.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
        return folder.appendingPathComponent(name)
    }

    /**
     * Picks the first free file URL in [desired]'s folder (`Name.ext`, `Name 2.ext`, `Name 3.ext`…)
     * that neither exists on disk (including dangling symlinks) nor collides with any path in [reserved].
     */
    static func pickFreeURL(desired: URL, reserved: [String], limit: Int = 10_000) -> URL? {
        let resolvedDir = try? resolve(desired.deletingLastPathComponent().path)
        let caseSensitive = resolvedDir?.caseSensitive ?? false
        let normalizedReserved: Set<String> = Set(reserved.map { raw in
            let p = (try? resolve(raw, caseSensitiveOverride: caseSensitive).path) ?? raw
            return caseSensitive ? p : p.lowercased()
        })
        for n in 1...limit {
            let candidate = numberedURL(desired: desired, index: n)
            if entryExists(atPath: candidate.path) { continue }
            let key = (try? resolve(candidate.path, caseSensitiveOverride: caseSensitive).path) ?? candidate.path
            let norm = caseSensitive ? key : key.lowercased()
            if !normalizedReserved.contains(norm) {
                return candidate
            }
        }
        return nil
    }

    /**
     * Writes [data] exclusively to [target] (never overwriting an existing file or dangling symlink,
     * even if one appears concurrently). Writes to a hidden sibling temp file first, then atomically
     * gives it its name ([place]). Throws `POSIXError(.EEXIST)` if [target] exists.
     */
    static func writeExclusive(_ data: Data, to target: URL) throws {
        let folder = target.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".rawboy-tmp-\(UUID().uuidString)")
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var wrote = false
        defer {
            Darwin.close(fd)
            if !wrote { _ = Darwin.unlink(temp.path) }
        }
        guard writeAll(fd: fd, data: data) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try place(temp, at: target)
        wrote = true
    }

    /**
     * Atomically writes generated WAV [data] into [folder] under the first free `Music N.wav` name
     * (matching `VideoMusicFinish.free(in:)`), never overwriting an existing file.
     */
    static func writeFreeMusicWAV(_ data: Data, in folder: URL, limit: Int = 10_000) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for n in 1...limit {
            let candidate = folder.appendingPathComponent("Music \(n).wav")
            do {
                try writeExclusive(data, to: candidate)
                return candidate
            } catch let posix as POSIXError where posix.code == .EEXIST {
                continue
            }
        }
        throw AssistantError(code: .failed, message: "Could not find a free 'Music N.wav' file name in '\(folder.lastPathComponent)'.")
    }

    /**
     * Atomically moves [tempFile] into place at [desired] or, if taken concurrently, `Name 2.ext`,
     * `Name 3.ext`… Never overwrites any existing file. Always removes [tempFile] on success or failure.
     * Re-checks [canProceed] right before linking so a revoked folder approval stops the move.
     * [startingAt] is the numbered name [pickFreeURL] gave for [desired]: the numbers go on from it.
     */
    static func moveIntoFreeURL(
        from tempFile: URL,
        desired: URL,
        startingAt: URL? = nil,
        canProceed: () -> Bool = { true },
        limit: Int = 10_000
    ) throws -> URL {
        defer { _ = Darwin.unlink(tempFile.path) }
        let first = startingAt.flatMap { start in (1...limit).first { numberedURL(desired: desired, index: $0).path == start.path } } ?? 1
        for n in first...limit {
            guard canProceed() else {
                throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
            }
            let candidate = numberedURL(desired: desired, index: n)
            do {
                try place(tempFile, at: candidate)
                return candidate
            } catch let posix as POSIXError where posix.code == .EEXIST {
                continue
            }
        }
        throw AssistantError(code: .failed, message: "Could not find a free file name for '\(desired.lastPathComponent)'.")
    }

    /**
     * Gives [temp] the name [target] if nothing has it (`EEXIST` otherwise). Where files can't have two names (ExFAT,
     * most network drives), an empty file claims the name first and [temp] is renamed over it: nothing is copied.
     */
    private static func place(_ temp: URL, at target: URL) throws {
        if Darwin.link(temp.path, target.path) == 0 {
            _ = Darwin.unlink(temp.path)
            return
        }
        if errno == EEXIST { throw POSIXError(.EEXIST) }
        try claimAndRename(temp, to: target)
    }

    static func claimAndRename(_ temp: URL, to target: URL) throws {
        let fd = Darwin.open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        Darwin.close(fd)
        guard Darwin.rename(temp.path, target.path) == 0 else {
            let problem = errno
            _ = Darwin.unlink(target.path)
            throw POSIXError(POSIXErrorCode(rawValue: problem) ?? .EIO)
        }
    }

    private static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }
}

/**
 * Manages the user's approved folders (persisted in an injected `UserDefaults`), waiting approval
 * requests shown in the Video window (max 1 per folder, max 3 waiting), and folders declined during
 * the current enabled session (not asked again until *Let Claude edit* goes off and on).
 *
 * Ownership:
 * - `@MainActor` owns `approvedFolders`, `pendingRequests`, `deniedFolders`, persistence to `store`,
 *   and UI notifications.
 * - Every check reads `store` itself (`UserDefaults` is safe to read on any thread), so that a folder
 *   removed in one copy of the app counts at once in another, and in jobs that already run.
 */
@MainActor
final class AssistantFolderApprovals: ObservableObject {
    static let maxWaitingRequests = 3

    enum RequestOutcome: Equatable {
        case alreadyApproved
        case queued(VideoFolderRequest)
        case alreadyWaiting(VideoFolderRequest)
        case queueFull(folderName: String)
        case deniedPreviously(folderName: String)
        case forbidden(String)
    }

    @Published private(set) var approvedFolders: [String] = []
    @Published private(set) var pendingRequests: [VideoFolderRequest] = []
    private var deniedFolders: [AssistantPaths.ResolvedPath] = []

    private final class Approved: @unchecked Sendable {
        private let store: UserDefaults
        let homeDirectory: String
        let caseSensitiveOverride: Bool?

        init(store: UserDefaults, homeDirectory: String, caseSensitiveOverride: Bool?) {
            self.store = store
            self.homeDirectory = homeDirectory
            self.caseSensitiveOverride = caseSensitiveOverride
        }

        /** The folders as they were allowed: one that has since become a link to another place doesn't count. */
        var current: [String] {
            (store.stringArray(forKey: AssistantPreferences.approvedFoldersKey) ?? []).filter { path in
                guard let now = try? AssistantPaths.resolve(path, caseSensitiveOverride: caseSensitiveOverride) else { return false }
                return now.path == path && AssistantPaths.canApprove(now, homeDirectory: homeDirectory)
            }
        }
    }

    private let store: UserDefaults
    private let homeDirectory: String
    private let caseSensitiveOverride: Bool?
    private let approved: Approved

    var onPendingChange: (([VideoFolderRequest]) -> Void)?

    init(
        store: UserDefaults = .standard,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        caseSensitiveOverride: Bool? = nil
    ) {
        self.store = store
        self.homeDirectory = homeDirectory
        self.caseSensitiveOverride = caseSensitiveOverride
        self.approved = Approved(store: store, homeDirectory: homeDirectory, caseSensitiveOverride: caseSensitiveOverride)
        refresh()
    }

    /** Thread-safe pre-use path check for background jobs. */
    nonisolated func isAllowedOffMain(_ rawPath: String) -> Bool {
        AssistantPaths.isAllowed(
            rawPath,
            approvedFolders: approved.current,
            homeDirectory: approved.homeDirectory,
            caseSensitiveOverride: approved.caseSensitiveOverride
        )
    }

    func isAllowed(_ rawPath: String) -> Bool {
        AssistantPaths.isAllowed(rawPath, approvedFolders: approved.current, homeDirectory: homeDirectory, caseSensitiveOverride: caseSensitiveOverride)
    }

    func isAllowed(_ resolved: AssistantPaths.ResolvedPath) -> Bool {
        AssistantPaths.isAllowed(resolved, approvedFolders: approved.current, homeDirectory: homeDirectory, caseSensitiveOverride: caseSensitiveOverride)
    }

    /**
     * Checks whether [folderPath] is approved; if not, either refuses it (forbidden or previously
     * denied) or adds a non-modal waiting request for the user in the Video window.
     */
    func requestApproval(for folderPath: String) -> RequestOutcome {
        let resolved: AssistantPaths.ResolvedPath
        do {
            resolved = try AssistantPaths.resolve(folderPath, caseSensitiveOverride: caseSensitiveOverride)
        } catch {
            return .forbidden(error.localizedDescription)
        }

        if isAllowed(resolved) { return .alreadyApproved }

        if let reason = AssistantPaths.approvalRefusalReason(for: resolved, homeDirectory: homeDirectory) {
            return .forbidden(reason)
        }

        let folderName = AssistantSanitize.cleanSingleLine(resolved.lastComponent)
        if deniedFolders.contains(where: { AssistantPaths.samePath($0, resolved) }) {
            return .deniedPreviously(folderName: folderName)
        }

        if let existing = pendingRequests.first(where: { req in
            (try? AssistantPaths.resolve(req.folderPath, caseSensitiveOverride: caseSensitiveOverride)).map {
                AssistantPaths.samePath($0, resolved)
            } ?? false
        }) {
            return .alreadyWaiting(existing)
        }

        if pendingRequests.count >= Self.maxWaitingRequests {
            return .queueFull(folderName: folderName)
        }

        let parent = resolved.parent
        let parentName = parent.components.isEmpty ? "/" : AssistantSanitize.cleanSingleLine(parent.lastComponent)
        let req = VideoFolderRequest(
            id: UUID(),
            folderPath: resolved.path,
            folderName: folderName,
            parentName: parentName
        )
        pendingRequests.append(req)
        onPendingChange?(pendingRequests)
        return .queued(req)
    }

    /** Called ONLY from the in-app UI when the user clicks Allow or Don't Allow. */
    func answer(id: UUID, allow: Bool) {
        guard let idx = pendingRequests.firstIndex(where: { $0.id == id }) else { return }
        let req = pendingRequests.remove(at: idx)
        if allow {
            refresh()
            if let resolved = try? AssistantPaths.resolve(req.folderPath, caseSensitiveOverride: caseSensitiveOverride),
               resolved.path == req.folderPath,
               AssistantPaths.canApprove(resolved, homeDirectory: homeDirectory) {
                if !approvedFolders.contains(where: { existing in
                    (try? AssistantPaths.resolve(existing, caseSensitiveOverride: caseSensitiveOverride)).map {
                        AssistantPaths.samePath($0, resolved)
                    } ?? false
                }) {
                    approvedFolders.append(resolved.path)
                    saveToStore()
                }
                deniedFolders.removeAll { AssistantPaths.samePath($0, resolved) }
            }
        } else {
            if let resolved = try? AssistantPaths.resolve(req.folderPath, caseSensitiveOverride: caseSensitiveOverride),
               !deniedFolders.contains(where: { AssistantPaths.samePath($0, resolved) }) {
                deniedFolders.append(resolved)
            }
        }
        onPendingChange?(pendingRequests)
    }

    /** Removes a previously approved folder (from Settings › Claude). */
    func removeApproved(_ path: String) {
        refresh()
        let target = try? AssistantPaths.resolve(path, caseSensitiveOverride: caseSensitiveOverride)
        approvedFolders.removeAll { existing in
            if existing == path { return true }
            if let target, let other = try? AssistantPaths.resolve(existing, caseSensitiveOverride: caseSensitiveOverride) {
                return AssistantPaths.samePath(target, other)
            }
            return false
        }
        saveToStore()
    }

    /** Clears waiting requests only (Stop, quit). Previously declined folders stay declined until switch off/on. */
    func clearPending() {
        guard !pendingRequests.isEmpty else { return }
        pendingRequests.removeAll()
        onPendingChange?(pendingRequests)
    }

    /** Clears both waiting requests and session denials (when *Let Claude edit* goes off or on). */
    func resetSession() {
        deniedFolders.removeAll()
        clearPending()
    }

    /** Reads the list again: another copy of the app may have changed it. */
    func refresh() {
        let now = approved.current
        if now != approvedFolders { approvedFolders = now }
    }

    private func saveToStore() {
        store.set(approvedFolders, forKey: AssistantPreferences.approvedFoldersKey)
    }
}

// MARK: - Media discovery protocol (keeps Assistant/ independent of DesktopModel)

struct AssistantMediaEntry: Equatable, Sendable {
    let relativePath: String
    let kind: String
    let bytes: Int64
    let modified: String
}

struct AssistantMediaScan: Equatable, Sendable {
    let entries: [AssistantMediaEntry]
    let stoppedCounting: Bool
    /** Folders inside that couldn't be opened. */
    var unreadableFolders = 0
}

/**
 * Finds video, photo and audio files in a folder off `@MainActor`.
 * The app's implementation delegates video/photo classification to `DesktopModel.videoFiles(in:)`
 * and `DesktopModel.photoFiles(in:)`; tests use `DefaultAssistantMediaFinder`.
 */
protocol AssistantMediaFinding: Sendable {
    func filterVideos(_ files: [URL]) -> [URL]
    func filterPhotos(_ files: [URL]) -> [URL]
}

extension AssistantMediaFinding {
    /**
     * Walks [folder] away from `@MainActor`, never following any symbolic link outside [folder],
     * cancelling promptly on Task cancellation, and stopping cleanly once [maxEntries] filesystem
     * entries have been visited.
     */
    func findMedia(
        in folder: AssistantPaths.ResolvedPath,
        kinds: Set<String>,
        maxEntries: Int = 10_000,
        canProceed: () -> Bool = { true }
    ) throws -> AssistantMediaScan {
        let rootURL = folder.url
        let fm = FileManager.default
        var stack: [URL] = [rootURL]
        var visited = 0
        var stoppedCounting = false
        var unreadable = 0
        var candidateFiles: [URL] = []

        while let dir = stack.popLast() {
            try Task.checkCancellation()
            guard canProceed() else {
                throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
            }
            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                guard dir != rootURL else {
                    throw AssistantError(code: .failed, message: "RawBoy Desktop can't read the folder '\(folder.lastComponent)': \(error.localizedDescription) If macOS refuses it, the user can allow it in System Settings › Privacy & Security › Files and Folders.")
                }
                unreadable += 1
                continue
            }

            // Sort descending so stack pop visits in ascending deterministic order.
            for child in children.sorted(by: { $0.path > $1.path }) {
                try Task.checkCancellation()
                visited += 1
                if visited > maxEntries {
                    stoppedCounting = true
                    break
                }
                let values = try? child.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .isPackageKey, .isHiddenKey])
                if values?.isHidden == true || values?.isPackage == true { continue }

                if values?.isSymbolicLink == true {
                    // Never follow a symlinked directory, and never follow a file symlink out of [folder].
                    guard let resolved = try? AssistantPaths.resolve(child.path),
                          AssistantPaths.isWithin(resolved, folder: folder)
                    else { continue }
                    guard AssistantPaths.statEntry(atPath: resolved.path) == .regular else { continue }
                    candidateFiles.append(child)
                } else if values?.isDirectory == true {
                    stack.append(child)
                } else if values?.isRegularFile == true {
                    candidateFiles.append(child)
                }
            }
            if stoppedCounting { break }
        }

        try Task.checkCancellation()
        guard canProceed() else {
            throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
        }

        // Classify via protocol (`DesktopModel.videoFiles` / `photoFiles`), plus audio files.
        let videos = filterVideos(candidateFiles)
        // Deduplicate generated `-flat.mov` and foreign proxies beside their sources (same rule as DesktopModel.videoFiles).
        let generated = Set(videos.compactMap { u -> String? in
            if u.pathExtension.lowercased() == "rbraw" {
                return RawTakeConverter.outputURL(for: u).standardizedFileURL.path
            }
            if VideoConverter.isForeign(u) {
                return VideoConverter.localProxyURL(for: u).standardizedFileURL.path
            }
            return nil
        })
        let videoSet = Set(videos.map { $0.standardizedFileURL.path }.filter { !generated.contains($0) })
        let nonVideo = candidateFiles.filter { !videoSet.contains($0.standardizedFileURL.path) && !generated.contains($0.standardizedFileURL.path) }
        let photoSet = Set(filterPhotos(nonVideo).map { $0.standardizedFileURL.path })

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        var entries: [AssistantMediaEntry] = []
        var seenResolved = Set<String>()
        for file in candidateFiles {
            try Task.checkCancellation()
            let stdPath = file.standardizedFileURL.path
            if generated.contains(stdPath) { continue }
            let kind: String?
            if videoSet.contains(stdPath) {
                kind = "video"
            } else if photoSet.contains(stdPath) {
                kind = "photo"
            } else if Self.isAudioFile(file) {
                kind = "audio"
            } else {
                kind = nil
            }
            guard let kind, kinds.contains(kind) else { continue }
            guard let resolvedFile = try? AssistantPaths.resolve(file.path),
                  AssistantPaths.isWithin(resolvedFile, folder: folder)
            else { continue }
            guard seenResolved.insert(resolvedFile.path).inserted else { continue }
            guard let rel = AssistantPaths.relativePath(of: resolvedFile, inside: folder) else { continue }
            let attrs = try? fm.attributesOfItem(atPath: resolvedFile.path)
            let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attrs?[.modificationDate] as? Date).map { iso.string(from: $0) } ?? ""
            entries.append(AssistantMediaEntry(relativePath: rel, kind: kind, bytes: bytes, modified: modified))
        }

        entries.sort { $0.relativePath < $1.relativePath }
        return AssistantMediaScan(entries: entries, stoppedCounting: stoppedCounting, unreadableFolders: unreadable)
    }

    private static func isAudioFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return UTType(filenameExtension: ext)?.conforms(to: .audio) == true
    }
}

/** Standalone implementation for `RawBoyEngineTestsMac` (no `DesktopModel` dependency). */
struct DefaultAssistantMediaFinder: AssistantMediaFinding {
    func filterVideos(_ files: [URL]) -> [URL] {
        files.filter { u in
            let ext = u.pathExtension.lowercased()
            if ext == "rbraw" || VideoConverter.isForeign(u) { return true }
            return UTType(filenameExtension: ext)?.conforms(to: .movie) == true
        }
    }

    func filterPhotos(_ files: [URL]) -> [URL] {
        files.filter { u in
            guard let t = UTType(filenameExtension: u.pathExtension.lowercased()) else { return false }
            return t.conforms(to: .image)
        }
    }
}
