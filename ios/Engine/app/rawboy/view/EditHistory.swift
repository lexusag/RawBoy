import Foundation

/**
 * Undo and redo for a photo's edits. [record] is called with the state before each change; a run of quick changes
 * (one slider drag) is one step, a discrete action (`force`) always starts a new one. Same as EditHistory.kt and
 * RawBoy Web's EditHistory.ts.
 */
public struct EditHistory<T> {
    /** Metadata attached to one undo/redo step (label shown in the Edit menu; whether Claude made it). */
    public struct StepMeta: Equatable, Sendable {
        public var label: String?
        public var isAssistant: Bool

        public init(label: String? = nil, isAssistant: Bool = false) {
            self.label = label
            self.isAssistant = isAssistant
        }
    }

    /** Changes closer together than this belong to one step (a slider drag, a crop drag). */
    private static var coalesce: TimeInterval { 0.6 }

    private let limit: Int
    private var past: [T] = []
    private var pastMeta: [StepMeta] = []
    private var future: [T] = []
    private var futureMeta: [StepMeta] = []
    private var lastAt = -TimeInterval.infinity

    public init(limit: Int = 100) { self.limit = limit }

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var undoMeta: StepMeta? { pastMeta.last }
    public var redoMeta: StepMeta? { futureMeta.last }
    /** The state that the next `undo` call would restore, without modifying history. */
    public var peekUndo: T? { past.last }

    public mutating func record(_ before: T, force: Bool, label: String? = nil, isAssistant: Bool = false,
                                now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let prevWasAssistant = pastMeta.last?.isAssistant == true
        if force || isAssistant || prevWasAssistant || now - lastAt > Self.coalesce {
            past.append(before)
            pastMeta.append(StepMeta(label: label, isAssistant: isAssistant))
            if past.count > limit {
                past.removeFirst()
                pastMeta.removeFirst()
            }
        }
        future.removeAll()
        futureMeta.removeAll()
        // A slider moved right after a button or an assistant step is always a step of its own.
        lastAt = (force || isAssistant) ? -.infinity : now
    }

    /** The state to go back to from [current], or nil when there is none. */
    public mutating func undo(_ current: T) -> T? {
        guard let prev = past.popLast() else { return nil }
        let meta = pastMeta.popLast() ?? StepMeta()
        future.append(current)
        futureMeta.append(meta)
        lastAt = -.infinity
        return prev
    }

    public mutating func redo(_ current: T) -> T? {
        guard let next = future.popLast() else { return nil }
        let meta = futureMeta.popLast() ?? StepMeta()
        past.append(current)
        pastMeta.append(meta)
        lastAt = -.infinity
        return next
    }

    /** Forgets the last step without redo (a cancelled brush stroke). */
    public mutating func drop() -> T? {
        lastAt = -.infinity
        _ = pastMeta.popLast()
        return past.popLast()
    }

    public mutating func clear() {
        past.removeAll()
        pastMeta.removeAll()
        future.removeAll()
        futureMeta.removeAll()
        lastAt = -.infinity
    }
}
