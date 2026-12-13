import Foundation

/**
 * When the back wide camera is opened as the LiDAR depth camera (the same lens, with depth beside it), for tracking:
 * only while a subject is followed (LidarSwap), the plain camera otherwise.
 * Only where it can do all the wide camera does: anything it lacks keeps the plain camera, so photos, video, exposure
 * and focus never change for the sake of tracking.
 */
enum LidarChoice {
    /**
     * Off: swapping cameras under a followed subject restarted the viewfinder, and colour and brightness jumped.
     * Nothing opens the LiDAR camera while this is false; the rest of the depth path stays unused.
     */
    static let swapsCamera = false

    /**
     * Whether to try it at all: the back W, and in video mode no Apple Log (it has no depth with it), at
     * most 30 fps (depth comes no faster), and no stabilization (its frames are cropped and moved, the depth isn't).
     */
    static func wanted(front: Bool, lens: String, video: Bool, appleLog: Bool, fps: Int,
                       stabilization: Bool) -> Bool {
        guard !front, lens == "W" else { return false }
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

    /**
     * The viewfinder calibration keys (CameraSettings.previewScales) of the back W, Bayer and ProRAW. Before the LiDAR
     * camera was opened only while tracking, it stood in for W all the time, and W's preview scale was learned on its
     * frames.
     */
    static let wideScaleKeys = ["W", "PW"]

    /**
     * The preview scales with W's learned values dropped, once, on a development build (`bundleId` ending in `.dev`,
     * which has data of its own and is the only build that opened the LiDAR camera all the time); nil when nothing is
     * to change. W then learns its scale again from its next shot (the first takes the full correction).
     */
    static func scalesWithoutLidarLearning(_ scales: [String: Float], bundleId: String?) -> [String: Float]? {
        guard bundleId?.hasSuffix(".dev") == true, wideScaleKeys.contains(where: { scales[$0] != nil }) else {
            return nil
        }
        return scales.filter { !wideScaleKeys.contains($0.key) }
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

/**
 * When the session swaps the plain W camera for the LiDAR camera (the same lens, with depth) and back. The plain camera
 * is the normal one; the LiDAR camera only while a subject is followed, and for `holdSeconds` after, so a re-tap
 * doesn't swap twice. A swap reopens the camera (a short gap in the frames), so never while it would cost something.
 */
enum LidarSwap {
    struct Inputs: Equatable {
        /** A subject is followed (the tracker started on it). */
        var tracking = false
        /** The open camera is the back W and the LiDAR camera may stand in for it now (LidarChoice, not refused). */
        var eligible = false
        /** The LiDAR camera is the one open. */
        var onLidar = false
        /** A video is being recorded (or about to start). */
        var recording = false
        /**
         * ISO and shutter or white balance set by hand, or AE / WB LOCK: the other camera would meter afresh, so it
         * would lose them.
         */
        var held = false
        /** The phone is hot (serious or worse). */
        var hot = false
        /** Seconds since the subject was last followed (0 while it is). */
        var sinceTracking: Double = .infinity
    }

    enum Action: Equatable {
        case toLidar, toPlain, stay
    }

    /** How long the LiDAR camera stays after tracking ends, s. */
    static let holdSeconds = 4.0

    /**
     * In video, whether the camera a swap opened needs a full start: its frames differ from what the renderer was
     * told, or it can't stabilize though stabilization is on.
     */
    static func needsRestart(sizeChanged: Bool, tierChanged: Bool, wantsStabilization: Bool, available: Bool,
                             stabilizes: Bool) -> Bool {
        sizeChanged || tierChanged || (wantsStabilization && available && !stabilizes)
    }

    /** A run time error this soon after a swap may be the swap's own. */
    static let errorGraceSeconds = 2.0

    /** Whether a run time error waits to be checked again instead of restarting the camera at once. */
    static func defersError(swapping: Bool, sinceSwap: Double?) -> Bool {
        swapping || (sinceSwap.map { $0 <= errorGraceSeconds } ?? false)
    }

    /** Whether the session got over an error at `errorAt`: running, with a frame after it and in the last half second. */
    static func recovered(running: Bool, lastFrame: Double, errorAt: Double, now: Double) -> Bool {
        running && lastFrame > errorAt && now - lastFrame < 0.5
    }

    static func decide(_ i: Inputs) -> Action {
        // A reopened camera drops frames of a recording (the controller refuses while a still is in flight).
        if i.recording { return .stay }
        if i.onLidar {
            // What is held by hand stays where it is: the LiDAR camera does all W does.
            if i.held { return .stay }
            if !i.eligible || i.hot { return .toPlain }
            if i.tracking { return .stay }
            return i.sinceTracking >= holdSeconds ? .toPlain : .stay
        }
        return i.tracking && i.eligible && !i.hot && !i.held ? .toLidar : .stay
    }
}
