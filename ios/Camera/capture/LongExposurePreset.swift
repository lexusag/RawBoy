import Foundation
import RawBoyEngine

/** Capture source backing a unified Long Exposure preset. */
enum LongExposureSource: String, Equatable, Sendable {
    /** Chained 12 MP Bayer RAW frames stacked in native `LongExposure` (Wave 5). */
    case bayer
    /** Live 30 fps Apple Log / HLG / SDR video accumulated in Metal (Wave 6). */
    case video30fps
}

/** Native accumulation algorithm for Bayer long-exposure stacking (mirrors `rawboy::LongExposureMode`). */
enum LongExposureAccumulation: Int32, Equatable, Sendable {
    case average = 0
    case lighten = 1
    case sigmaClip = 2
    case triple = 3
}

/**
 * Unified Long Exposure scene presets (T4.2 & T5.3).
 *
 * Wave 6 wires `.water` and `.nightTrails` through the 30 fps Apple Log / HLG / SDR Metal accumulator with a
 * post-capture Smooth / Trails / Hybrid look picker and 16-bit Linear Rec.2020 DNG output, alongside Wave 5's
 * 12 MP Bayer RAW presets (`.sky`, `.removePeople`, `.nightSteady`).
 */
enum LongExposurePreset: String, CaseIterable, Equatable, Sendable, Identifiable {
    case water
    case sky
    case removePeople
    case nightSteady
    case nightTrails

    var id: String { rawValue }

    /** All presets exposed in the Long Exposure bar (Wave 5 Bayer + Wave 6 30 fps Video). */
    static let availablePresets: [LongExposurePreset] = [.water, .sky, .removePeople, .nightSteady, .nightTrails]

    /** Bayer-backed presets. */
    static let bayerPresets: [LongExposurePreset] = [.sky, .removePeople, .nightSteady]

    /** 30 fps Metal video-backed presets. */
    static let videoPresets: [LongExposurePreset] = [.water, .nightTrails]

    /** Standard duration choices (seconds) shown in the Long Exposure duration selector. */
    static let durationOptions: [Int] = [3, 5, 10, 15, 30]

    /** Minimum and maximum supported duration in seconds. */
    static let minDurationSeconds = 2
    static let maxDurationSeconds = 60

    /** Capture source for this preset. */
    var source: LongExposureSource {
        switch self {
        case .water, .nightTrails: .video30fps
        case .sky, .removePeople, .nightSteady: .bayer
        }
    }

    /** True when this preset runs on the 30 fps Metal video accumulator pipeline (Apple Log / HLG / SDR). */
    var usesVideoPipeline: Bool { source == .video30fps }

    /** Default live preview & post-capture look for 30 fps video presets. */
    var defaultLook: LongExposureLook {
        switch self {
        case .nightTrails: .hybrid
        default: .smooth
        }
    }

    /** Native `LongExposureStacker.Mode` raw value used when capturing on the Bayer path. */
    var accumulation: LongExposureAccumulation {
        switch self {
        case .water, .sky: .average
        case .removePeople, .nightSteady: .sigmaClip
        case .nightTrails: .triple
        }
    }

    /** Default total exposure duration in seconds for this preset. */
    var defaultDurationSeconds: Int {
        switch self {
        case .water: 5
        case .sky: 15
        case .removePeople: 10
        case .nightSteady: 10
        case .nightTrails: 15
        }
    }

    /**
     * Gentle highlight headroom protection (in EV, <= 0) applied to automatic Bayer frames so bright water foam or
     * sunlit clouds avoid hard sensor clipping before stacking; compensated back in develop and DNG `BaselineExposure`.
     */
    var exposureBelowClipEv: Float {
        switch self {
        case .water, .sky: -0.5
        case .removePeople, .nightSteady, .nightTrails: 0
        }
    }

    /** Maximum per-frame shutter duration (nanoseconds) when AE chooses per-frame exposure at base ISO. */
    var maxFrameDurationNs: Int64 {
        switch self {
        case .nightSteady, .nightTrails: 1_000_000_000  // up to 1 s/frame in dark scenes
        case .water, .sky: 500_000_000                  // up to 0.5 s/frame
        case .removePeople: 250_000_000                 // up to 1/4 s/frame so passersby stay distinct
        }
    }

    /** Whether global Bayer-safe micro-shake alignment should run for this preset. */
    var supportsMicroShakeAlign: Bool {
        switch self {
        case .water, .sky, .removePeople, .nightSteady: true
        case .nightTrails: false
        }
    }

    /** Plain English localization key (no camera/film brand trademarks). */
    var titleKey: String {
        switch self {
        case .water: "Water"
        case .sky: "Sky"
        case .removePeople: "Remove people"
        case .nightSteady: "Night steady"
        case .nightTrails: "Night trails"
        }
    }

    /** Short compact label for the preset pill bar. */
    var shortTitleKey: String {
        switch self {
        case .water: "Water"
        case .sky: "Sky"
        case .removePeople: "People"
        case .nightSteady: "Night"
        case .nightTrails: "Trails"
        }
    }

    var systemImage: String {
        switch self {
        case .water: "water.waves"
        case .sky: "cloud"
        case .removePeople: "person.slash"
        case .nightSteady: "moon.stars"
        case .nightTrails: "sparkles"
        }
    }
}

/**
 * When to say that Sharp subject needs Water or Trails: on coming into a Bayer preset with a subject tracked, at most
 * once a minute.
 */
struct SharpSubjectNote: Sendable {
    static let cooldownSeconds = 60.0

    private var applied = false
    private var lastShown: Double?

    /** True when the note is to be posted now. */
    mutating func update(applies: Bool, at time: Double) -> Bool {
        defer { applied = applies }
        guard applies, !applied else { return false }
        if let lastShown, time - lastShown < Self.cooldownSeconds { return false }
        lastShown = time
        return true
    }
}

/**
 * Pure capture plan for chained Bayer RAW long-exposure stacking (T4.2 & T4.3).
 *
 * Computes base-ISO / highlight-safe per-frame exposure (up to `preset.maxFrameDurationNs`, e.g. 1 s/frame for
 * `.nightSteady` in dark scenes), estimates frame count for the requested duration, sizes bracket chunks dynamically
 * against `maxBracketedCapturePhotoCount`, and appends optional `-2 EV` static highlight tail frames.
 */
struct LongExposurePlan: Equatable, Sendable {
    let preset: LongExposurePreset
    let durationSeconds: Int
    let frameSpec: BurstFrameSpec
    /** Optional underexposed tail frames (e.g. two `-2 EV` frames) for stationary sun/lamp highlight recovery. */
    let highlightTailSpecs: [BurstFrameSpec]
    /** Estimated normal frames to fill `durationSeconds`. */
    let targetFrames: Int
    /** Maximum frames per chained bracket request (1...maxBracketCount). */
    let chunkSize: Int
    /** Whether to run global Bayer-safe 4-level pyramid alignment on incoming frames. */
    let alignMicroShake: Bool
    /** Extra EV headroom requested below metered exposure (`>= 0`, from `drEv` + `preset.exposureBelowClipEv`). */
    let requestedHeadroomEv: Float

    /** Total planned frames including any `-2 EV` highlight tail frames. */
    var totalPlannedFrames: Int { targetFrames + highlightTailSpecs.count }

    /** Estimated minimum cadence per Bayer RAW frame on iOS (~6 fps ≈ 0.16 s/frame). */
    static let minFrameCadenceSeconds: Double = 0.16
    /** Hard cap on planned frames to keep capture responsive even for 60 s daylight shots. */
    static let maxPlannedFrames = 180

    static func build(
        preset: LongExposurePreset,
        durationSeconds: Int,
        maxBracketCount: Int,
        meteredDurationNs: Int64,
        meteredIso: Float,
        exposureEv: Float = 0,
        drEv: Float = 0,
        alignMicroShake: Bool = true,
        highlightBracket: Bool = false,
        manualOrLocked: Bool = false,
        limits: BurstExposureLimits
    ) -> LongExposurePlan {
        let clampedDuration = min(max(durationSeconds, LongExposurePreset.minDurationSeconds), LongExposurePreset.maxDurationSeconds)
        let clampedMetered = limits.clamp(durationNs: meteredDurationNs, iso: meteredIso)

        let requestedHeadroom: Float
        let frameSpec: BurstFrameSpec

        if manualOrLocked {
            // User stays in control: never silently override manual ISO/shutter or locked AE.
            requestedHeadroom = 0
            frameSpec = BurstFrameSpec(exposureNs: clampedMetered.durationNs, iso: clampedMetered.iso, evOffset: 0)
        } else {
            let extraClipEv = highlightBracket ? 0 : max(0, -preset.exposureBelowClipEv)
            requestedHeadroom = max(0, drEv) + extraClipEv
            let targetEv = exposureEv - requestedHeadroom
            let targetGain = (Double(clampedMetered.durationNs) / 1e9) * Double(clampedMetered.iso) * pow(2.0, Double(targetEv))

            // Prefer base ISO (`limits.minIso`) with longer per-frame shutter up to `preset.maxFrameDurationNs`
            // (e.g. 1 s/frame in dark scenes) so each frame maximizes SNR and natural motion blur.
            let maxFrameNs = min(limits.maxDurationNs, max(limits.minDurationNs, preset.maxFrameDurationNs))
            let maxFrameSec = Double(maxFrameNs) / 1e9
            let minFrameSec = Double(limits.minDurationNs) / 1e9

            let idealSecAtBaseIso = targetGain / Double(max(1.0, limits.minIso))
            let chosenSec: Double
            let chosenIso: Float
            if idealSecAtBaseIso <= minFrameSec {
                chosenSec = minFrameSec
                chosenIso = limits.minIso
            } else if idealSecAtBaseIso <= maxFrameSec {
                chosenSec = idealSecAtBaseIso
                chosenIso = limits.minIso
            } else {
                chosenSec = maxFrameSec
                chosenIso = Float(targetGain / maxFrameSec)
            }
            let clamped = limits.clamp(durationNs: Int64((chosenSec * 1e9).rounded()), iso: chosenIso)
            frameSpec = BurstFrameSpec(exposureNs: clamped.durationNs, iso: clamped.iso, evOffset: 0)
        }

        let perFrameSec = Double(frameSpec.exposureNs) / 1e9
        let cadenceSec = max(perFrameSec, Self.minFrameCadenceSeconds)
        let rawCount = Int((Double(clampedDuration) / cadenceSec).rounded(.down))
        let targetFrames = min(max(2, rawCount), Self.maxPlannedFrames)
        let chunkSize = max(1, min(max(1, maxBracketCount), targetFrames))

        var tailSpecs: [BurstFrameSpec] = []
        if highlightBracket {
            let isoMinInt = max(1, Int(limits.minIso.rounded(.up)))
            let isoMaxInt = max(isoMinInt, Int(limits.maxIso.rounded(.down)))
            for evOff in BurstCapturePlan.highlightBracketTailOffsets {
                let prog = ExposureProgram.compute(
                    ev: evOff,
                    t0Ns: frameSpec.exposureNs,
                    iso0: frameSpec.iso,
                    isoMin: isoMinInt,
                    isoMax: isoMaxInt,
                    expMin: limits.minDurationNs,
                    expMax: limits.maxDurationNs,
                    maxStillNs: limits.maxStillNs
                )
                let final = limits.clamp(durationNs: prog.exposureNs, iso: Float(prog.iso))
                tailSpecs.append(BurstFrameSpec(exposureNs: final.durationNs, iso: final.iso, evOffset: evOff))
            }
        }

        return LongExposurePlan(
            preset: preset,
            durationSeconds: clampedDuration,
            frameSpec: frameSpec,
            highlightTailSpecs: tailSpecs,
            targetFrames: targetFrames,
            chunkSize: chunkSize,
            alignMicroShake: alignMicroShake && preset.supportsMicroShakeAlign,
            requestedHeadroomEv: requestedHeadroom
        )
    }

    /**
     * One frame exposed as a photo is (DOUBLE mode's shots, `CameraController.captureBayerFrame`): the metered exposure
     * moved by `exposureEv` along `ExposureProgram`'s line, or as metered with ISO and shutter by hand or AE locked. No
     * alignment and no highlight tail.
     */
    static func single(
        preset: LongExposurePreset,
        meteredDurationNs: Int64,
        meteredIso: Float,
        exposureEv: Float = 0,
        manualOrLocked: Bool = false,
        limits: BurstExposureLimits
    ) -> LongExposurePlan {
        let metered = limits.clamp(durationNs: meteredDurationNs, iso: meteredIso)
        var spec = BurstFrameSpec(exposureNs: metered.durationNs, iso: metered.iso, evOffset: 0)
        if !manualOrLocked, exposureEv != 0, exposureEv.isFinite {
            let isoMin = max(1, Int(limits.minIso.rounded(.up)))
            let isoMax = max(isoMin, Int(limits.maxIso.rounded(.down)))
            let prog = ExposureProgram.compute(
                ev: exposureEv,
                t0Ns: metered.durationNs,
                iso0: metered.iso,
                isoMin: isoMin,
                isoMax: isoMax,
                expMin: limits.minDurationNs,
                expMax: limits.maxDurationNs,
                maxStillNs: limits.maxStillNs
            )
            let clamped = limits.clamp(durationNs: prog.exposureNs, iso: Float(prog.iso))
            spec = BurstFrameSpec(exposureNs: clamped.durationNs, iso: clamped.iso, evOffset: 0)
        }
        return LongExposurePlan(
            preset: preset,
            durationSeconds: LongExposurePreset.minDurationSeconds,
            frameSpec: spec,
            highlightTailSpecs: [],
            targetFrames: 1,
            chunkSize: 1,
            alignMicroShake: false,
            requestedHeadroomEv: 0
        )
    }

    /**
     * Builds the next chunk of normal-exposure frames to capture, bounded by `chunkSize` and remaining target frames.
     * Returns empty when `capturedFrames >= targetFrames`.
     */
    func nextNormalChunk(capturedFrames: Int) -> [BurstFrameSpec] {
        let remaining = targetFrames - capturedFrames
        guard remaining > 0 else { return [] }
        return [BurstFrameSpec](repeating: frameSpec, count: min(chunkSize, remaining))
    }
}

extension LongExposureLook {
    /** Plain English localization key for the post-capture look picker (Smooth / Trails / Hybrid). */
    var titleKey: String {
        switch self {
        case .smooth: "Smooth"
        case .trails: "Trails"
        case .hybrid: "Hybrid"
        }
    }
}

/**
 * Shutter for the 30 fps video long exposures (Water, Night trails): the camera's own exposure in daylight is a
 * thousandth of a second or so, so a mean or a maximum of 30 such frames a second is a row of dots where water or
 * a car moved, with gaps between. Lengthening the shutter to about [target] (with the ISO lowered by the same factor, so
 * the brightness is the metered one) leaves a continuous smear. Dim scenes already expose that long and stay as they are.
 */
enum LongExposureShutter {
    /** Seconds; 3/4 of a frame at 30 fps. */
    static let target = 1.0 / 40.0

    /**
     * The shutter and ISO to hold in place of the metered `seconds` / `iso`, or nil when the metered shutter is already
     * about the target or the change would be too small to matter. Same `seconds * iso`, clamped to the format's
     * ranges and to the frame time `maxSeconds` (below which the lowest ISO sets the shutter, as in a bright scene).
     */
    static func plan(seconds: Double, iso: Float, minIso: Float, maxIso: Float,
                     minSeconds: Double, maxSeconds: Double) -> (seconds: Double, iso: Float)? {
        guard seconds > 0, iso > 0, minIso > 0, maxSeconds >= minSeconds else { return nil }
        let gain = seconds * Double(iso)
        let longest = min(target, maxSeconds)
        guard seconds < longest * 0.9 else { return nil }
        var time = longest
        var newIso = gain / time
        if newIso < Double(minIso) {
            newIso = Double(minIso)
            time = gain / newIso
        }
        guard newIso <= Double(maxIso), time >= minSeconds, time > seconds * 1.1 else { return nil }
        return (time, Float(newIso))
    }
}

/** Maps upright portrait viewfinder frames + device hold angle to TIFF/EXIF Orientation (1..8) for Linear RGB DNGs. */
enum LinearDngOrientation {
    static func exif(deviceDegrees: Int, isFront: Bool, mirrorSelfie: Bool) -> Int {
        let turns = CameraOrientation.videoTurns(deviceDegrees: deviceDegrees)
        let unmirror = isFront && !mirrorSelfie
        switch (turns, unmirror) {
        case (0, false): return 1
        case (1, false): return 6
        case (2, false): return 3
        case (3, false): return 8
        case (0, true): return 2
        case (1, true): return 5
        case (2, true): return 4
        default: return 7
        }
    }
}
