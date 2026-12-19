import Foundation

/** Phase of an active multi-frame capture (Bayer burst merge or long exposure stack). */
enum StackPhase: Equatable, Sendable {
    /** Capturing frames; tapping shutter again requests a clean early stop keeping frames captured so far. */
    case capturing
    /** Early stop requested; waiting for the current bracket chunk to finish before merging. */
    case stopping
    /** Frame capture finished; merging frames and writing the DNG on a background thread. */
    case merging
}

/**
 * Pure-Swift progress state for multi-frame captures (T3.4).
 * Drives the radial shutter progress ring, compact frame/time counter, and early-stop state machine.
 */
struct StackProgress: Equatable, Sendable {
    var captured: Int
    var total: Int
    var elapsedSeconds: Double
    var phase: StackPhase

    init(captured: Int = 0, total: Int, elapsedSeconds: Double = 0, phase: StackPhase = .capturing) {
        let safeTotal = max(1, total)
        self.total = safeTotal
        self.captured = min(max(0, captured), safeTotal)
        self.elapsedSeconds = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
        self.phase = phase
    }

    static func start(total: Int) -> StackProgress {
        StackProgress(captured: 0, total: total, elapsedSeconds: 0, phase: .capturing)
    }

    /** Normalized progress in `0...1` for the radial shutter ring. */
    var fraction: Double {
        if phase == .merging { return 1.0 }
        return min(max(Double(captured) / Double(max(1, total)), 0), 1)
    }

    /** True while tapping the shutter again can stop the capture early and keep frames captured so far. */
    var canStopEarly: Bool { phase == .capturing }

    /** A second shutter tap sooner than this after the first stops nothing: a double tap by accident is not a stop. */
    static let tapStopGuardSeconds = 1.0

    /**
     * True when a shutter tap may stop the capture: capturing, a frame already in, and the capture a moment old. The
     * thermal stop doesn't ask (`canStopEarly`).
     */
    func canStopByTap(sinceStart seconds: Double) -> Bool {
        canStopEarly && captured >= 1 && seconds >= Self.tapStopGuardSeconds
    }

    /** Compact frame and elapsed-time counter (e.g. `"3/8"` or `"3/8 · 2s"`). */
    var counterText: String {
        let frames = "\(captured)/\(total)"
        if elapsedSeconds >= 1.0 {
            return "\(frames) · \(tr("%ss", Int(elapsedSeconds.rounded(.down))))"
        }
        return frames
    }

    mutating func advance(captured: Int, total: Int? = nil, elapsedSeconds: Double) {
        if let total { self.total = max(1, total) }
        self.captured = min(max(0, captured), self.total)
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }

    mutating func tick(elapsedSeconds: Double) {
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }

    mutating func requestStop() {
        if phase == .capturing {
            phase = .stopping
        }
    }

    mutating func beginMerging(elapsedSeconds: Double) {
        phase = .merging
        if elapsedSeconds.isFinite {
            self.elapsedSeconds = max(0, elapsedSeconds)
        }
    }
}
