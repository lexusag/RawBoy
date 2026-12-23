import Foundation

/**
 * Where this run of the app keeps files nothing else may touch. RawBoy Desktop can run several times at once, and copies
 * sharing one scratch folder would overwrite or empty each other's files, so on the Mac each process has a folder of its
 * own. iOS runs one copy of an app and uses the folder as it is.
 */
public enum ProcessScratch {
    static let prefix = "rawboy-pid-"

    /** The temporary folder exports are developed into before they go where they belong. */
    public static var temporary: URL { directory(in: FileManager.default.temporaryDirectory) }

    /** [base] on iOS; on macOS this process's own folder under it, made if missing. */
    public static func directory(in base: URL) -> URL {
        #if os(macOS)
        let dir = base.appendingPathComponent(prefix + String(getpid()), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
        #else
        return base
        #endif
    }

    /** Removes the folders under [base] of processes that have ended. Other files there are left alone. */
    public static func removeEnded(in base: URL) {
        #if os(macOS)
        let items = (try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let name = item.lastPathComponent
            guard name.hasPrefix(prefix), let pid = pid_t(name.dropFirst(prefix.count)), pid > 0 else { continue }
            // Signal 0 only asks whether the process exists.
            if kill(pid, 0) != 0 && errno == ESRCH { try? FileManager.default.removeItem(at: item) }
        }
        #endif
    }
}
