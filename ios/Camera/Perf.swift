import Foundation
import os

/**
 * Timing marks for launch and capture: a log line `perf <name> <ms since the process started>` and a signpost event
 * (Instruments). Nothing but logging.
 */
enum Perf {
    private static let log = Logger(subsystem: "app.rawboy", category: "Perf")
    private static let signposter = OSSignposter(logger: log)
    private static let lock = OSAllocatedUnfairLock(initialState: Set<String>())

    private static let processStart: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }()

    static func mark(_ name: StaticString) {
        let ms = Int(Date().timeIntervalSince(processStart) * 1000)
        signposter.emitEvent(name)
        log.notice("perf \(String(describing: name), privacy: .public) \(ms) ms")
    }

    /** The first time only in this run (launch marks). */
    static func once(_ name: StaticString) {
        if lock.withLock({ $0.insert(String(describing: name)).inserted }) { mark(name) }
    }
}
