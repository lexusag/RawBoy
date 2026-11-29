import Foundation

/**
 * How much of the viewfinder's develop the phone's GPU can afford at the camera's 30 fps: a governor fed each drawn
 * frame's GPU time (`ViewfinderRenderer`). Older iPhones (an iPhone 11's A13) ran the full develop late, so the
 * viewfinder stuttered; nobody here has one, so the phone measures it itself.
 *
 * Levels, cheapest change first: `full`; `noColorDenoise` (the viewfinder drops the colour denoise, as video already
 * does: its coarse stages are the most taps per pixel); `scale75` and `scale50` (the develop is drawn into a smaller
 * drawable, which Core Animation scales up). Photos are never affected: they are developed off screen.
 *
 * Every `window` seconds the mean GPU time is checked: above `downShare` of the frame budget the level steps down; a
 * level steps back up only when the cost it would bring back (`upCost`) still fits in `upShare` of the budget, at
 * least `upDwell` seconds after the last change. A step up that had to be undone within `regretSeconds` pins that
 * level as the floor for the session, so it never oscillates. Pure: time is passed in (tested in
 * ViewfinderQualityTests).
 */
public struct ViewfinderQuality: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable, CaseIterable {
        case full = 0, noColorDenoise, scale75, scale50

        /** Fraction of the view's native pixel size the develop is drawn at. */
        public var renderScale: Double {
            switch self {
            case .full, .noColorDenoise: 1
            case .scale75: 0.75
            case .scale50: 0.5
            }
        }

        /** The viewfinder leaves out the colour denoise. */
        public var dropsColorDenoise: Bool { self >= .noColorDenoise }

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /** One frame at the camera's 30 fps, ms. */
    public static let budgetMs = 1000.0 / 30
    static let window: TimeInterval = 2
    static let downShare = 0.8
    static let upShare = 0.55
    static let downDwell: TimeInterval = 2
    static let upDwell: TimeInterval = 10
    static let regretSeconds: TimeInterval = 20

    public private(set) var level = Level.full
    /** The cheapest level this session may step back up to (raised after a step up had to be undone). */
    public private(set) var floor = Level.full
    /** The last window's mean GPU time per frame, ms (0 until the first window ends). */
    public private(set) var meanGpuMs = 0.0

    private var windowStart: TimeInterval?
    private var sum = 0.0
    private var frames = 0
    private var lastChange: TimeInterval = -.infinity
    private var lastUp: TimeInterval = -.infinity

    public init() {}

    /**
     * How much dearer one step up from [level] makes a frame: the colour denoise roughly doubles the develop (a guess
     * on the safe side), a larger drawable costs its pixel count.
     */
    static func upCost(from level: Level) -> Double {
        switch level {
        case .full: 1
        case .noColorDenoise: 2
        case .scale75: 1 / (0.75 * 0.75)
        case .scale50: (0.75 * 0.75) / (0.5 * 0.5)
        }
    }

    /** One drawn frame that took [gpuMs] on the GPU at time [now] (seconds). True when the level changed. */
    public mutating func frame(gpuMs: Double, now: TimeInterval) -> Bool {
        guard gpuMs.isFinite, gpuMs >= 0 else { return false }
        if windowStart == nil { windowStart = now }
        sum += gpuMs
        frames += 1
        guard let start = windowStart, now - start >= Self.window, frames > 0 else { return false }
        let mean = sum / Double(frames)
        meanGpuMs = mean
        windowStart = now
        sum = 0
        frames = 0
        let budget = Self.budgetMs
        if mean > budget * Self.downShare, level < .scale50, now - lastChange >= Self.downDwell {
            if now - lastUp < Self.regretSeconds { floor = max(floor, Level(rawValue: level.rawValue + 1)!) }
            level = Level(rawValue: level.rawValue + 1)!
            lastChange = now
            return true
        }
        if level > floor, now - lastChange >= Self.upDwell, mean * Self.upCost(from: level) < budget * Self.upShare {
            level = Level(rawValue: level.rawValue - 1)!
            lastChange = now
            lastUp = now
            return true
        }
        return false
    }
}
