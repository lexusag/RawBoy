import Foundation

/**
 * Sensor exposure bounds queried dynamically from `AVCaptureDevice.Format` (`minISO`/`maxISO`,
 * `minExposureDuration`/`maxExposureDuration`), kept pure Foundation for macOS unit tests.
 */
struct BurstExposureLimits: Equatable, Sendable {
    let minIso: Float
    let maxIso: Float
    let minDurationNs: Int64
    let maxDurationNs: Int64
    let maxStillNs: Int64

    init(
        minIso: Float,
        maxIso: Float,
        minDurationNs: Int64,
        maxDurationNs: Int64,
        maxStillNs: Int64 = ExposureProgram.maxStillNs
    ) {
        self.minIso = min(minIso, maxIso)
        self.maxIso = max(minIso, maxIso)
        self.minDurationNs = min(minDurationNs, maxDurationNs)
        self.maxDurationNs = max(minDurationNs, maxDurationNs)
        self.maxStillNs = maxStillNs
    }

    func clamp(durationNs: Int64, iso: Float) -> (durationNs: Int64, iso: Float) {
        let clampedDur = min(max(durationNs, minDurationNs), maxDurationNs)
        let safeIso = iso.isFinite ? iso : minIso
        let clampedIso = min(max(safeIso, minIso), maxIso)
        return (clampedDur, clampedIso)
    }
}

/** One manual exposure slot inside a Bayer bracket chunk. */
struct BurstFrameSpec: Equatable, Sendable {
    let exposureNs: Int64
    let iso: Float
    /** Intended EV offset relative to the base frames (0 for normal frames, e.g. -2 for highlight tail frames). */
    let evOffset: Float

    /** Raw exposure gain (`durationSeconds * iso`), passed to `BurstMerger.addFrame` / `setGain`. */
    var gain: Double { Double(exposureNs) / 1e9 * Double(iso) }
}

/**
 * Pure planner for multi-frame Bayer RAW bracket capture (`AVCapturePhotoBracketSettings`).
 *
 * Dynamically adapts to `photoOutput.maxBracketedCapturePhotoCount` by chunking requested frames into slices of at
 * most `maxBracketCount`, gracefully falling back to a single shot when `maxBracketCount < 2`, clamping every frame's
 * ISO and duration to the lens's active format limits, and appending optional underexposed tail frames (e.g. `-2 EV`
 * highlight bracket).
 */
struct BurstCapturePlan: Equatable, Sendable {
    /** Bracket chunks to fire sequentially; each chunk has `1...maxBracketCount` frames. */
    let chunks: [[BurstFrameSpec]]
    /** True when the lens cannot bracket (`maxBracketCount < 2`) or only 1 total frame was requested. */
    let fallbackSingleShot: Bool
    /** Base exposure used for normal frames (frame 0). */
    let baseExposure: BurstFrameSpec

    /** Default tail EV offsets for Highlight Bracket (`T3.2`): two `-2 EV` frames appended to the burst. */
    static let highlightBracketTailOffsets: [Float] = [-2, -2]

    var totalFrames: Int { chunks.reduce(0) { $0 + $1.count } }

    /** Frames a burst asks for with these settings: the base frames, and the highlight bracket's tail when on. */
    static func plannedFrames(base: Int, highlightBracket: Bool) -> Int {
        max(1, base) + (highlightBracket ? highlightBracketTailOffsets.count : 0)
    }

    /** True when the plan includes at least one underexposed highlight-bracket tail frame. */
    var hasHighlightBracket: Bool { chunks.contains { $0.contains { $0.evOffset < 0 } } }

    /**
     * Computes the actual Highlight Protection (`DR`) headroom achieved by a Bayer burst so DNG `BaselineExposure`
     * patching matches what really reached the raw:
     * - Returns `0` when manual ISO/shutter or AE lock was active (DR was bypassed) or `requestedDrEv <= 0`.
     * - Otherwise delegates to `HighlightProtection.appliedDrEv`, accounting for ISO/duration clamping.
     */
    static func appliedDrEv(
        exposureEv: Float,
        actualCaptureEv: Float,
        requestedDrEv: Float,
        manualOrLocked: Bool
    ) -> Float {
        guard !manualOrLocked, requestedDrEv > 0 else { return 0 }
        return HighlightProtection.appliedDrEv(
            exposureEv: exposureEv,
            actualCaptureEv: actualCaptureEv,
            requestedDrEv: requestedDrEv
        )
    }

    /**
     * Builds a defensive bracket plan.
     * - Parameters:
     *   - baseFrames: Number of normal-exposure frames requested (clamped to >= 1).
     *   - maxBracketCount: `photoOutput.maxBracketedCapturePhotoCount` queried at runtime.
     *   - meteredDurationNs: Current AE/manual exposure duration in nanoseconds.
     *   - meteredIso: Current AE/manual ISO.
     *   - baseEv: Exposure compensation EV applied to the base frames (0 = metered exposure).
     *   - tailEvOffsets: Optional per-frame EV offsets appended after base frames (e.g. `[-2, -2]` for highlight bracket).
     *   - maxChunkSeconds: Longest total exposure of one chunk (a started chunk can't be stopped); unlimited by default.
     *   - limits: Active lens format exposure bounds.
     */
    static func build(
        baseFrames: Int,
        maxBracketCount: Int,
        meteredDurationNs: Int64,
        meteredIso: Float,
        baseEv: Float = 0,
        tailEvOffsets: [Float] = [],
        maxChunkSeconds: Double = .infinity,
        limits: BurstExposureLimits
    ) -> BurstCapturePlan {
        let count = max(1, baseFrames)
        let baseSpec = makeSpec(
            ev: baseEv,
            baseDurationNs: meteredDurationNs,
            baseIso: meteredIso,
            evOffset: 0,
            limits: limits
        )

        let totalRequested = count + tailEvOffsets.count
        guard maxBracketCount >= 2, totalRequested >= 2 else {
            return BurstCapturePlan(chunks: [[baseSpec]], fallbackSingleShot: true, baseExposure: baseSpec)
        }

        var frames = [BurstFrameSpec](repeating: baseSpec, count: count)
        for tailEv in tailEvOffsets {
            let safeTail = tailEv.isFinite ? tailEv : 0
            let tailSpec = makeSpec(
                ev: safeTail,
                baseDurationNs: baseSpec.exposureNs,
                baseIso: baseSpec.iso,
                evOffset: safeTail,
                limits: limits
            )
            frames.append(tailSpec)
        }

        // A chunk can't be stopped once it is started, so long frames go in chunks of at most `maxChunkSeconds` of
        // exposure (at least one frame): Stop, heat and a missing callback are then met every few seconds.
        var chunks: [[BurstFrameSpec]] = []
        chunks.reserveCapacity((frames.count + maxBracketCount - 1) / maxBracketCount)
        var current: [BurstFrameSpec] = []
        var currentSeconds = 0.0
        for frame in frames {
            let seconds = Double(frame.exposureNs) / 1e9
            if !current.isEmpty, current.count >= maxBracketCount || currentSeconds + seconds > maxChunkSeconds {
                chunks.append(current)
                current = []
                currentSeconds = 0
            }
            current.append(frame)
            currentSeconds += seconds
        }
        if !current.isEmpty { chunks.append(current) }
        return BurstCapturePlan(chunks: chunks, fallbackSingleShot: false, baseExposure: baseSpec)
    }

    private static func makeSpec(
        ev: Float,
        baseDurationNs: Int64,
        baseIso: Float,
        evOffset: Float,
        limits: BurstExposureLimits
    ) -> BurstFrameSpec {
        let clampedBase = limits.clamp(durationNs: baseDurationNs, iso: baseIso)
        guard ev.isFinite, ev != 0 else {
            return BurstFrameSpec(exposureNs: clampedBase.durationNs, iso: clampedBase.iso, evOffset: evOffset)
        }
        let isoMinInt = max(1, Int(limits.minIso.rounded(.up)))
        let isoMaxInt = max(isoMinInt, Int(limits.maxIso.rounded(.down)))
        let prog = ExposureProgram.compute(
            ev: ev,
            t0Ns: clampedBase.durationNs,
            iso0: clampedBase.iso,
            isoMin: isoMinInt,
            isoMax: isoMaxInt,
            expMin: limits.minDurationNs,
            expMax: limits.maxDurationNs,
            maxStillNs: limits.maxStillNs
        )
        let final = limits.clamp(durationNs: prog.exposureNs, iso: Float(prog.iso))
        return BurstFrameSpec(exposureNs: final.durationNs, iso: final.iso, evOffset: evOffset)
    }
}

/**
 * Multi-frame Bayer RAW burst merge mode (mirrors Android's `BurstMode`).
 *
 * - `.off`: always shoot a single frame in the user's chosen base RAW format (`ProRAW` or `Bayer RAW`).
 * - `.auto`: automatically switch to Bayer RAW burst merge in low light (`LowLight`), and use the base RAW format
 *   in good light.
 * - `.on`: always capture a Bayer RAW burst merge (flash off).
 */
enum BurstMode: String, CaseIterable, Sendable {
    case off
    case auto
    case on

    func merges(lowLight: Bool) -> Bool {
        self == .on || (self == .auto && lowLight)
    }

    /**
     * Resolves persisted burst mode, migrating legacy `camera.mergeBurst == true` to `.on` only when the user was
     * actively on Bayer RAW; fresh installs and existing users without an explicit `burstMode` default to `.auto`.
     */
    static func migrate(storedRawValue: String?, legacyMergeBurst: Bool?, baseIsBayer: Bool) -> BurstMode {
        if let raw = storedRawValue, let mode = BurstMode(rawValue: raw) {
            return mode
        }
        if legacyMergeBurst == true && baseIsBayer {
            return .on
        }
        return .auto
    }
}

/**
 * Low-light criteria for `BurstMode.auto` (mirrors Android's `LowLight`).
 *
 * Measures the viewfinder's live exposure product `ISO × exposureSeconds` (higher = darker; follows manual
 * ISO/shutter too — switch Burst merge to Off for a single manual frame): sunny day ~0.1, bright indoors ~1–3,
 * dim indoors ~15–200+. A Schmitt trigger avoids flicker at the threshold: enters at `>= enterProduct` (6.0,
 * e.g. ISO 400 at 1/60 s) and exits only below `exitProduct` (4.0).
 */
enum LowLight {
    static let enterProduct: Float = 6.0
    static let exitProduct: Float = 4.0

    static func product(iso: Float, exposureSeconds: Float) -> Float {
        iso * exposureSeconds
    }

    /** Next low-light state given the previous one (hysteresis). Unknown exposure keeps `previous`. */
    static func next(previous: Bool, iso: Float, exposureSeconds: Float) -> Bool {
        guard iso.isFinite, iso > 0, exposureSeconds.isFinite, exposureSeconds > 0 else { return previous }
        let v = product(iso: iso, exposureSeconds: exposureSeconds)
        return previous ? v >= exitProduct : v >= enterProduct
    }
}
