import Foundation

/**
 * When the back wide camera is opened as the LiDAR depth camera (the same lens, with depth beside it), for tracking.
 * Only where it can do all the wide camera does: anything it lacks keeps the plain camera, so photos, video, exposure
 * and focus never change for the sake of tracking.
 */
enum LidarChoice {
    /**
     * Whether to try it at all: the setting, the back W, and in video mode no Apple Log (it has no depth with it), at
     * most 30 fps (depth comes no faster), and no stabilization (its frames are cropped and moved, the depth isn't).
     */
    static func wanted(setting: Bool, front: Bool, lens: String, video: Bool, appleLog: Bool, fps: Int,
                       stabilization: Bool) -> Bool {
        guard setting, !front, lens == "W" else { return false }
        return !video || (!appleLog && fps <= 30 && !stabilization)
    }

    /** What one camera offers, with the format it would run. */
    struct Abilities: Equatable {
        var customExposure = false
        var lockedExposure = false
        var lensPosition = false
        var whiteBalanceGains = false
        var focusPoint = false
        var focusRect = false
        var exposurePoint = false
        var autoFocus = false
        var continuousFocus = false
        var flash = false
        var systemTracking = false
        var smudgeDetection = false
        var stabilization = false
        var aperture: Float = 0
        var minIso: Float = 0
        var maxIso: Float = 0
        /** Seconds. */
        var minExposure = 0.0
        var maxExposure = 0.0
        /** The largest photo's pixels. */
        var photoPixels = 0
        /** Degrees, horizontal: the 1x framing and the lens zoom factors come from W's. */
        var fieldOfView: Float = 0
        /** The largest white balance gain (manual white and WB LOCK clamp to it). */
        var maxWhiteBalanceGain: Float = 0
    }

    /** What `lidar` can't do that `wide` can, by name (for the log); empty: nothing is lost. */
    static func missing(wide: Abilities, lidar: Abilities) -> [String] {
        var out: [String] = []
        let flags: [(String, KeyPath<Abilities, Bool>)] = [
            ("custom exposure", \.customExposure), ("locked exposure", \.lockedExposure),
            ("lens position", \.lensPosition), ("white balance gains", \.whiteBalanceGains),
            ("focus point", \.focusPoint), ("focus rectangle", \.focusRect), ("exposure point", \.exposurePoint),
            ("autofocus", \.autoFocus), ("continuous autofocus", \.continuousFocus), ("flash", \.flash),
            ("system focus tracking", \.systemTracking), ("smudge detection", \.smudgeDetection),
            ("stabilization", \.stabilization),
        ]
        for (name, has) in flags where wide[keyPath: has] && !lidar[keyPath: has] { out.append(name) }
        if abs(wide.aperture - lidar.aperture) > 0.05 { out.append("aperture") }
        if lidar.minIso > wide.minIso * 1.01 || lidar.maxIso < wide.maxIso * 0.99 { out.append("ISO range") }
        if lidar.minExposure > wide.minExposure * 1.01 || lidar.maxExposure < wide.maxExposure * 0.99 {
            out.append("shutter range")
        }
        if lidar.photoPixels < wide.photoPixels { out.append("photo size") }
        if abs(wide.fieldOfView - lidar.fieldOfView) > 0.5 { out.append("field of view") }
        if lidar.maxWhiteBalanceGain < wide.maxWhiteBalanceGain * 0.99 { out.append("white balance range") }
        return out
    }

    /** A depth format's size, for `depthFormat`. */
    struct Size: Equatable {
        let width: Int
        let height: Int
    }

    /**
     * The depth format for a video format of `video`'s shape (so both show the same field): the one nearest 320 px on
     * the long side, nil when none has its shape.
     */
    static func depthFormat(_ sizes: [Size], video: Size) -> Int? {
        guard video.width > 0, video.height > 0 else { return nil }
        let aspect = Double(video.width) / Double(video.height)
        return sizes.indices.filter { i in
            let s = sizes[i]
            return s.width > 0 && s.height > 0 && abs(Double(s.width) / Double(s.height) / aspect - 1) < 0.02
        }.min { abs(sizes[$0].width - 320) < abs(sizes[$1].width - 320) }
    }
}
