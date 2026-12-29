import Foundation

/**
 * Picks a sequence frame rate from a project's clips or from one clip (pure, shared with Windows later).
 * Phones often report slightly off rates such as 29.99 or 30.01 fps, so each clip's measured rate is snapped through
 * [VideoRate.nearest] before summing timeline durations.
 */
enum VideoFrameRateDetect {
    /** Within this many seconds, two rates count as covering the same amount of timeline time. */
    static let tieTolerance = 1e-6

    /**
     * The offered frame rate for one clip from its measured [sourceFps]; nil for photos and unknown rates.
     * Freeze frames of a video keep that video's file and rate, so they are accepted here.
     */
    static func rate(for clip: VideoClip, sourceFps: Double) -> Double? {
        guard !clip.isPhoto, sourceFps > 0, sourceFps.isFinite else { return nil }
        return VideoRate.nearest(sourceFps)
    }

    /**
     * The offered frame rate covering the most time on [project]'s clip row, or nil when no usable video clip is present.
     * Conformed clips (whose timeline length depends on [project.fps]) are weighed by their used source length so Detect
     * stays stable across rate changes. Photos, left-out clips, freeze frames, clips with an unknown rate, overlays and
     * sound tracks are ignored. Ties within [tieTolerance] go to the higher rate.
     */
    static func detect(from project: VideoProject, sourceFps: (VideoClip) -> Double) -> Double? {
        var totals: [Double: Double] = [:]
        for clip in project.clips where !clip.isPhoto && !clip.hidden && clip.hold == nil {
            let fps = sourceFps(clip)
            let duration = clip.isConformed(sourceFps: fps, fps: project.fps) ? max(0, clip.sourceOut - clip.sourceIn) : clip.duration
            guard fps > 0, fps.isFinite, duration > 0, duration.isFinite else { continue }
            totals[VideoRate.nearest(fps), default: 0] += duration
        }
        guard let best = totals.values.max() else { return nil }
        return totals.filter { best - $0.value <= tieTolerance }.keys.max()
    }
}
