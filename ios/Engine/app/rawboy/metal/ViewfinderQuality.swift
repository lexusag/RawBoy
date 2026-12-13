import Foundation

/**
 * How much of the viewfinder's develop the phone's GPU can afford at the camera's 30 fps: a governor fed each drawn
 * frame's GPU time (`ViewfinderRenderer`). Older iPhones (an iPhone 11's A13) ran the full develop late, so the
 * viewfinder stuttered; nobody here has one, so the phone measures it itself.
 *
 * The photo viewfinder starts at, and stays no finer than, `scale75` (the full develop on every screen pixel heats
 * the phone); the governor still steps down from there.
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
 *
 * Only the develop drawn to the screen grows with the level (`scalableMs`): the camera frame's linearisation and the
 * small copies cost the same at every level, so only the scalable part is multiplied by `upCost` (an iPhone 11 Pro's
 * tuning zip: 12-20 ms at `scale50`, which the old all-scalable guess put at 28-45 ms for `scale75`, so it never came
 * back). While a shot develops, the same GPU runs the photo and every viewfinder frame waits for it: those frames say
 * nothing about the viewfinder, so the renderer calls [skip] for them (the iPhone 11 Pro stepped down during its first
 * shot and stayed at half resolution).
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

    /** The last window's mean GPU time of the part that grows with the level, ms. */
    public private(set) var meanScalableMs = 0.0

    private var windowStart: TimeInterval?
    private var sum = 0.0
    private var scalableSum = 0.0
    private var frames = 0
    private var lastChange: TimeInterval = -.infinity
    private var lastUp: TimeInterval = -.infinity

    /** Starts at [floor] and never draws finer: a level picked for the phone's heat and battery, not its GPU. */
    public init(floor: Level = .full) {
        level = floor
        self.floor = floor
    }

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

    /**
     * Drops the window so far: its frames shared the GPU with something else (a shot's develop). The next window starts
     * with the next frame.
     */
    public mutating func skip() {
        windowStart = nil
        sum = 0
        scalableSum = 0
        frames = 0
    }

    /**
     * One drawn frame that took [gpuMs] on the GPU at time [now] (seconds), [scalableMs] of it in the part that grows
     * with the level (nil = all of it). True when the level changed.
     */
    public mutating func frame(gpuMs: Double, scalableMs: Double? = nil, now: TimeInterval) -> Bool {
        guard gpuMs.isFinite, gpuMs >= 0 else { return false }
        let scalable = scalableMs.map { $0.isFinite ? min(max($0, 0), gpuMs) : gpuMs } ?? gpuMs
        if windowStart == nil { windowStart = now }
        sum += gpuMs
        scalableSum += scalable
        frames += 1
        guard let start = windowStart, now - start >= Self.window, frames > 0 else { return false }
        let mean = sum / Double(frames)
        let meanScalable = scalableSum / Double(frames)
        meanGpuMs = mean
        meanScalableMs = meanScalable
        windowStart = now
        sum = 0
        scalableSum = 0
        frames = 0
        let budget = Self.budgetMs
        if mean > budget * Self.downShare, level < .scale50, now - lastChange >= Self.downDwell {
            if now - lastUp < Self.regretSeconds { floor = max(floor, Level(rawValue: level.rawValue + 1)!) }
            level = Level(rawValue: level.rawValue + 1)!
            lastChange = now
            return true
        }
        let fixed = mean - meanScalable
        if level > floor, now - lastChange >= Self.upDwell,
           fixed + meanScalable * Self.upCost(from: level) < budget * Self.upShare {
            level = Level(rawValue: level.rawValue - 1)!
            lastChange = now
            lastUp = now
            return true
        }
        return false
    }
}
