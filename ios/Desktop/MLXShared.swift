import Foundation
import MLX

/**
 * Whose turn it is with MLX. Its state belongs to the process, and two models at once would take too much memory, so
 * `MusicMaker` and `DescribeEngine` take turns. `guardLock` owns `owner`, `musicWaiting` and `unloaders`; it is never
 * held across an `await` or a callback, so a turn may be taken on one thread and given back on another.
 */
enum MLXShared {
    enum Owner: Sendable { case music, describe }

    /** What MLX may keep of freed memory while a model works. */
    static let cacheLimit = 256 << 20

    private static let guardLock = NSLock()
    private static var owner: Owner?
    /** Music is asked for by the person at the Mac: descriptions for a client let it go first. */
    private static var musicWaiting = 0
    private static var unloaders: [Owner: @Sendable () -> Void] = [:]

    /** [unload] drops the weights [owner] keeps between jobs. It is called only by whoever has the turn. */
    static func registerUnloader(_ owner: Owner, unload: @escaping @Sendable () -> Void) {
        guardLock.withLock { unloaders[owner] = unload }
    }

    /** Takes the turn if it is free. Every `true` needs a `release()`. */
    static func tryAcquire(_ who: Owner) -> Bool {
        guardLock.withLock {
            guard owner == nil, who == .music || musicWaiting == 0 else { return false }
            owner = who
            return true
        }
    }

    static func release() {
        guardLock.withLock { owner = nil }
    }

    /** Drops the weights the others keep. Only for whoever has the turn. */
    static func evictOthers(keeping who: Owner) {
        let callbacks = guardLock.withLock { unloaders.filter { $0.key != who }.map(\.value) }
        for unload in callbacks { unload() }
        if !callbacks.isEmpty { Memory.clearCache() }
    }

    /** Waits for the turn without holding a thread. */
    static func acquireForDescribing(_ work: VideoWork) async throws {
        while !tryAcquire(.describe) {
            try work.check()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /** Waits, on the caller's thread, for the frame being described to be done; a second piece of music is refused. */
    static func acquireForMusic(_ work: VideoWork) throws {
        guardLock.withLock { musicWaiting += 1 }
        defer { guardLock.withLock { musicWaiting -= 1 } }
        while !tryAcquire(.music) {
            if guardLock.withLock({ owner == .music }) { throw VideoMusicFailure(message: "Music is already being made.") }
            try work.check()
            Thread.sleep(forTimeInterval: 0.05)
        }
    }
}
