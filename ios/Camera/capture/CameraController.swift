@preconcurrency import AVFoundation
import Darwin
import Foundation
import ImageIO
import os
import RawBoyEngine
import UIKit

/**
 * The camera (AVFoundation): one lens at a time streaming upright sRGB frames for the viewfinder, plus raw stills
 * as DNG. Each lens is a physical camera (Bayer RAW isn't available on the virtual multi-camera devices), so
 * switching lenses reconfigures the session. All session work runs on [queue]. Port of the role of Android's
 * Camera2 CameraController; the Pixel-specific workarounds there (YUV matrix, tone curve, manual flash) don't apply.
 */
final class CameraController: NSObject, @unchecked Sendable {
    /** Front camera stills are saved mirrored (Settings › Mirror front camera). The queue's own; set through [setMirrorFront]. */
    private var mirrorFront = false
    func setMirrorFront(_ on: Bool) { queue.async { self.mirrorFront = on } }
    /** A lens the app offers. */
    struct Info: Equatable {
        let label: String
        let deviceId: String
        let isFront: Bool
        let hasFlash: Bool
        /** 35 mm equivalent focal length, for ordering UW < W < T. */
        let equivalentFocal: Double
        /** Optical zoom factor relative to W (1.0), from the virtual multi-camera's switch-over factors or FOV. */
        let zoomFactor: Float
        /** Lens aperture (f-number, e.g. 1.78, 2.8); 0 if unknown. */
        let fNumber: Float
        /** Largest photo pixel count supported by this sensor (e.g. ~48 MP vs 12 MP). */
        let maxPhotoPixels: Int

        static func == (a: Info, b: Info) -> Bool { a.deviceId == b.deviceId }
    }

    /** What the camera reports for the current frame. */
    struct FrameState {
        /** As-shot white (CIE xy) from the camera's white balance gains. */
        var whiteXY: [Double]?
        /**
         * The device's white balance gains over the ones its automatic white balance would pick now (gray world, also
         * while the gains are locked), per camera channel: the cast white set by hand puts on the frames, 1 under AWB.
         */
        var gainCast: [Float]?
        var iso: Float = 0
        /** Current exposure duration in seconds (0 = unknown), for scene recognition. */
        var exposureSeconds: Float = 0
        /**
         * EV the frames carry over AE's metering: a still's manual exposure (Exposure, ExposureProgram) while it is
         * set, else 0. The live develop takes it out, so the viewfinder doesn't jump while a shot is exposed by hand.
         */
        var compensationEv: Float = 0
        /** The sensor's ISO and exposure time range, for the shutter speed and ISO readout (stillExposure). */
        var isoRange: ClosedRange<Float> = 0...0
        var exposureRangeNs: ClosedRange<Int64> = 0...0
        /** Faces in upright normalised coordinates (as shown). */
        var faces: [CGRect] = []
        var focusing = false
        /**
         * Side of the focus lock's AF box as a share of the short side: focusSize where the device takes a focus
         * rectangle (iOS 26), else the area Apple picks around the point (about the metering spot).
         */
        var focusBox = CameraController.spotSize
    }

    struct CaptureResult {
        /** The DNG, or the phone's JPEG on a lens without RAW (shootsJpeg). */
        let dng: Data
        let iso: Float
        /** Exposure duration in seconds at the shutter (0 = unknown, falls back to DNG EXIF). */
        let exposureSeconds: Float
        /**
         * EV the raw got over AE's metered exposure (Exposure's manual exposure or ProRAW AE target bias, as the
         * camera applied it; 0 at the metered exposure): the develop takes it back out (AutoTone captureEv) and adds
         * the Exposure setting.
         */
        let compensationEv: Float
        /**
         * Highlight Protection (`DR`) underexposure actually achieved (EV >= 0), tracked separately from user
         * `exposureEv` so saved DNGs get `baselineExposureDelta: +drEv`.
         */
        var drEv: Float = 0
        /** Taken with the LiDAR camera standing in for W: its raw doesn't calibrate W's viewfinder. */
        var lidar = false
        /** True when this shot ran through the ProRAW AE target-bias (.balanced) path. */
        var usedTargetBias = false
        /** True when ProRAW used `.speed` prioritization (needs viewfinder `matchKey` matching). */
        var usedSpeedPrioritization = false
    }

    /** Result of a multi-frame Bayer RAW burst capture (`captureBayerBurst`). */
    struct BayerBurstResult: Sendable {
        /** Merged (or single-frame fallback) 16-bit Bayer CFA DNG data. */
        let dng: Data
        /** Number of raw frames actually captured and merged (>= 1). */
        let framesCaptured: Int
        /** Total frames originally planned. */
        let requestedFrames: Int
        /** Effective frame count (`1 + sum(frameWeights)`), used to scale develop denoise. */
        let effectiveFrames: Float
        /** Per-alternate-frame mean tile weights (0...1), for diagnostics. */
        let frameWeights: [Float]
        /** Extra EV added to DNG `BaselineExposure` (non-zero when highlight bracket extended range). */
        let extraBaselineEv: Float
        /** Highlight range the tail frames won over the base frames, EV (`BurstMerger.recoveredEv`). */
        let recoveredEv: Float
        let iso: Float
        let exposureSeconds: Float
        let compensationEv: Float
        /** Actual Highlight Protection (`DR`) underexposure achieved (EV >= 0), accounting for locks/clamping. */
        let drEv: Float
        let lidar: Bool
        let wasFallbackSingleShot: Bool
        let wasCancelledEarly: Bool
    }

    /** Result of a chained Bayer RAW long-exposure capture (`captureBayerLongExposure`, T4.2 & T4.3). */
    struct BayerLongExposureResult: Sendable {
        /** Stacked (or single-frame fallback) 16-bit Bayer CFA DNG data. */
        let dng: Data
        /** Number of 0 EV frames actually captured and stacked (>= 1). */
        let framesCaptured: Int
        /** Number of -2 EV static highlight tail frames captured (0 when highlight protection was off or stopped early). */
        let highlightFramesCaptured: Int
        /** Estimated total frames originally planned. */
        let requestedFrames: Int
        let preset: LongExposurePreset
        /** Extra EV added to DNG `BaselineExposure` (non-zero when -2 EV highlight tail extended range). */
        let extraBaselineEv: Float
        let iso: Float
        let exposureSeconds: Float
        let compensationEv: Float
        /** Actual highlight-protection / preset below-clip headroom achieved (EV >= 0). */
        let drEv: Float
        let lidar: Bool
        let wasFallbackSingleShot: Bool
        let wasCancelledEarly: Bool
    }

    /**
     * A still being exposed by hand (Exposure != 0): AE's metered exposure it started from, and how many captures
     * still use the manual exposure (back-to-back shots share it). The camera queue's own; nil = AE runs.
     */
    private var manual: (meteredNs: Int64, meteredIso: Float, captures: Int)?
    /**
     * Bumped each time `manual` is dropped by a lens switch (configure): the fallback timer of a manual exposure that
     * started before it must not then write its stale compensation. The camera queue's own.
     */
    private var manualEpoch = 0
    /** In-flight ProRAW target-bias captures sharing AE bias; cleared back to 0 when the last finishes. Queue-owned. */
    private var proRawBiasCaptures = 0
    /** Pre-bias AE metered gain (s x ISO) shared across back-to-back target-bias shots. Queue-owned. */
    private var proRawBiasMeteredGain: Double?
    /** Bumped on lens switch or mode switch so stale target-bias completions never clobber a newer state. Queue-owned. */
    private var proRawBiasEpoch = 0
    #if DEBUG
    /** Debug A/B mode for ProRAW shots when exposureEv != 0 (`CameraSettings.proRawExposureMode`). Queue-owned. */
    private var proRawExposureMode = ProRawExposureMode.customExposure

    func setProRawExposureMode(_ mode: ProRawExposureMode) {
        queue.async {
            guard self.proRawExposureMode != mode else { return }
            self.proRawExposureMode = mode
            self.proRawBiasCaptures = 0
            self.proRawBiasMeteredGain = nil
            self.proRawBiasEpoch += 1
            if mode == .customExposure, !self.shootsJpeg, let device = self.input?.device {
                self.clearExposureBias(device)
                if self.manual == nil && self.hand == nil {
                    self.stateLock.withLock {
                        self.state.compensationEv = 0
                        self.stillMeteredGain = nil
                    }
                }
            }
            Self.log.notice("ProRAW EV mode (Debug): \(mode.rawValue, privacy: .public)")
        }
    }
    #endif

    /**
     * Applies AE `setExposureTargetBias(ev)` while keeping continuous AE active (used for ProRAW Highlight Protection
     * `.balanced` captures and Debug A/B testing), then waits briefly for AE (`t x ISO`) to converge and calls [ready]
     * on the queue with the actual measured EV change relative to the pre-bias metering (or nil if unavailable).
     * Each non-nil call must be matched by `endTargetBiasExposure(epoch:)`.
     */
    private func beginTargetBiasExposure(ev: Float, ready: @escaping (Float?) -> Void) {
        guard let device = input?.device else { ready(nil); return }
        let target = min(max(ev, device.minExposureTargetBias), device.maxExposureTargetBias)
        let curDur = device.exposureDuration.seconds
        let curIso = device.iso
        let meteredGain = proRawBiasMeteredGain ?? (curDur.isFinite && curDur > 0 && curIso > 0 ? curDur * Double(curIso) : 0)
        guard meteredGain > 0, meteredGain.isFinite else { ready(nil); return }
        do {
            try device.lockForConfiguration()
        } catch {
            Self.log.error("target bias exposure: \(error.localizedDescription, privacy: .public)")
            ready(nil)
            return
        }
        proRawBiasCaptures += 1
        proRawBiasMeteredGain = meteredGain
        stateLock.withLock { stillMeteredGain = meteredGain }
        let epoch = proRawBiasEpoch
        if device.exposureMode != .continuousAutoExposure, device.isExposureModeSupported(.continuousAutoExposure) {
            device.exposureMode = .continuousAutoExposure
        }
        let once = Once()
        let finish = { [weak self] in
            guard let self, once.first() else { return }
            guard epoch == self.proRawBiasEpoch else { ready(nil); return }
            let measured = Self.capturedEv(device, meteredGain: meteredGain)
            let bias = device.exposureTargetBias
            self.stateLock.withLock { self.state.compensationEv = measured }
            let msg = String(
                format: "target bias %.2fEV converged: deviceBias=%.2fEV measured=%.2fEV iso=%.0f dur=%.5fs adjusting=%@",
                ev, bias, measured, device.iso, device.exposureDuration.seconds,
                device.isAdjustingExposure ? "true" : "false"
            )
            Self.log.notice("\(msg, privacy: .public)")
            ready(measured)
        }
        // Poll until AE's actual t x ISO converges within 0.15 EV of target, settles, or hits the deadline (~0.75 s).
        let deadline = DispatchTime.now() + 0.75
        func waitForConvergence() {
            guard epoch == self.proRawBiasEpoch else { finish(); return }
            let measured = Self.capturedEv(device, meteredGain: meteredGain)
            let close = abs(measured - target) <= 0.15
            let settled = !device.isAdjustingExposure && abs(measured) >= 0.05
            if close || settled || DispatchTime.now() >= deadline {
                finish()
                return
            }
            self.queue.asyncAfter(deadline: .now() + 0.04) { waitForConvergence() }
        }
        device.setExposureTargetBias(target) { [weak self] _ in
            self?.queue.async { waitForConvergence() }
        }
        device.unlockForConfiguration()
        queue.asyncAfter(deadline: .now() + 1) { finish() }
    }

    /** Restores AE exposure target bias to 0 once the last in-flight target-bias ProRAW shot finishes. Queue-owned. */
    private func endTargetBiasExposure(epoch: Int) {
        guard epoch == proRawBiasEpoch else { return }
        guard proRawBiasCaptures > 0 else { return }
        proRawBiasCaptures -= 1
        if proRawBiasCaptures > 0 { return }
        proRawBiasMeteredGain = nil
        if !shootsJpeg, let device = input?.device {
            clearExposureBias(device)
        }
        if manual == nil && hand == nil && !shootsJpeg {
            stateLock.withLock {
                state.compensationEv = 0
                stillMeteredGain = nil
            }
        }
    }

    /** White balance set by hand (CIE xy of the chosen kelvin), locked as device gains; nil = AE/WB LOCK or auto. The queue's own. */
    private var manualWhite: [Double]?

    /** ISO and shutter speed set by hand (photo mode); nil = AE (or AE LOCK). The camera queue's own. */
    private var hand: ManualExposure?
    /** Counts setManualExposure calls: a drag only applies its latest value. Guarded by stateLock. */
    private var handRequest = 0
    /** Runs while video's auto ISO holds the shutter. Queue only. */
    private var autoIsoTimer: DispatchSourceTimer?

    /**
     * The Exposure setting for a lens without RAW (shootsJpeg): AE's target bias, so the phone exposes and tones its
     * photo (Smart HDR included) at that EV; adding the EV to its finished JPEG only pushed the highlights into the
     * shoulder. The frames carry it too (FrameState.compensationEv), so the live develop takes it out as for a manual
     * raw, and the shot's develop takes it back out of the Exposure. Raw lenses meter at 0 (manual stills instead).
     * The queue's own.
     */
    private var jpegExposureEv: Float = 0
    /** Guarded by stateLock; written on the queue. */
    private var videoTierValue = VideoTier.sdr
    private var activeVideoFpsValue = VideoFrameRate.fps30.rawValue
    private var videoSummaryValue = ""

    /** The active video capture tier (Apple Log, 10-bit HLG, or SDR) negotiated for the current lens. */
    var activeVideoTier: VideoTier { stateLock.withLock { videoTierValue } }
    /** The active video frame rate (24 or 30 fps). */
    var activeVideoFps: Int { stateLock.withLock { activeVideoFpsValue } }
    /** Human-readable active video format summary for diagnostics and debug settings. */
    var activeVideoSummary: String { stateLock.withLock { videoSummaryValue } }
    /**
     * Video stabilization on the open lens: `lens` = a format chosen with it on would stabilize, `active` = the
     * running format does (one chosen with it off needn't, and then only a restart turns it on).
     */
    var videoStabilizationSupport: (lens: Bool, active: Bool) { stateLock.withLock { stabilizationSupportValue } }
    private var stabilizationSupportValue = (lens: false, active: false)

    /**
     * The frames and the photo are Display P3: a lens without RAW (or Tier 3 SDR video) keeps the phone's colours past
     * sRGB instead of the ISP clipping them; the viewfinder's linearisation takes P3 primaries. Raw photo lenses stay
     * sRGB, which the photo viewfinder's fits were made on.
     */
    var framesDisplayP3: Bool { stateLock.withLock { displayP3 } }
    /** Guarded by stateLock; written on the queue. */
    private var displayP3 = false

    /** Switches [device] to Display P3 where its format offers it (a JPEG lens). Call on the queue. */
    private func useDisplayP3(_ device: AVCaptureDevice) {
        guard device.activeFormat.supportedColorSpaces.contains(.P3_D65) else { return }
        do {
            try device.lockForConfiguration()
            device.activeColorSpace = .P3_D65
            device.unlockForConfiguration()
            stateLock.withLock { displayP3 = true }
        } catch {
            Self.log.error("P3: \(error.localizedDescription)")
        }
    }

    /** Sets the Exposure for lenses without RAW (see jpegExposureEv); applied at once when the current lens is one. */
    func setJpegExposure(_ ev: Float) {
        queue.async {
            self.jpegExposureEv = ev
            self.applyJpegBias()
        }
    }

    /** AE's target bias = the Exposure on a JPEG lens. Call on the queue. */
    private func applyJpegBias() {
        guard stateLock.withLock({ jpegOnly }), let device = input?.device else { return }
        let target = min(max(jpegExposureEv, device.minExposureTargetBias), device.maxExposureTargetBias)
        // ISO and shutter held (a series): the bias does nothing to the frames, and their compensation is the hand's.
        if device.exposureTargetBias == target {
            if hand == nil { stateLock.withLock { state.compensationEv = target } }
            return
        }
        do {
            try device.lockForConfiguration()
            device.setExposureTargetBias(target) { [weak self] _ in
                guard let self else { return }
                self.queue.async {
                    guard self.stateLock.withLock({ self.jpegOnly }), self.hand == nil else { return }
                    self.stateLock.withLock { self.state.compensationEv = target }
                }
            }
            device.unlockForConfiguration()
            Self.log.notice("JPEG lens exposure bias \(target) EV")
        } catch {
            Self.log.error("exposure bias: \(error.localizedDescription)")
        }
    }

    /** AE meters at 0: an exposure target bias left from an older version (Brightness) is cleared. Call on the queue. */
    private func clearExposureBias(_ device: AVCaptureDevice) {
        guard device.exposureTargetBias != 0 else { return }
        do {
            try device.lockForConfiguration()
            device.setExposureTargetBias(0, completionHandler: nil)
            device.unlockForConfiguration()
        } catch {
            Self.log.error("exposure bias: \(error.localizedDescription)")
        }
    }

    /**
     * The manual exposure a still at [ev] would get now (the shutter speed and ISO readout), from the frames' metered
     * exposure; nil before the first frame.
     */
    func stillExposure(ev: Float) -> ExposureProgram.Exposure? {
        let st = frames
        guard st.iso > 0, st.exposureSeconds > 0, st.isoRange.upperBound > 0 else { return nil }
        let t0 = Int64((Double(st.exposureSeconds) * 1e9).rounded())
        if ev == 0 || st.compensationEv != 0 { return ExposureProgram.Exposure(exposureNs: t0, iso: Int(st.iso.rounded())) }
        return ExposureProgram.compute(ev: ev, t0Ns: t0, iso0: st.iso, isoMin: Int(st.isoRange.lowerBound.rounded(.up)),
                                       isoMax: Int(st.isoRange.upperBound), expMin: st.exposureRangeNs.lowerBound,
                                       expMax: st.exposureRangeNs.upperBound, maxStillNs: ExposureProgram.maxStillNs)
    }

    /** Whether this lens takes ISO and shutter speed by hand. */
    var canSetExposure: Bool {
        stateLock.withLock { frameContext.device }?.isExposureModeSupported(.custom) ?? false
    }

    /** The lens's ISO and time ranges for ISO and shutter by hand; nil before the camera is open. */
    var exposureRanges: (iso: ClosedRange<Float>, ns: ClosedRange<Int64>)? {
        guard let format = activeDevice?.activeFormat else { return nil }
        let low = Int64((format.minExposureDuration.seconds * 1e9).rounded(.up))
        var high = Int64((format.maxExposureDuration.seconds * 1e9).rounded(.down))
        if videoFormat { high = min(high, 1_000_000_000 / Int64(max(1, videoFps))) }
        guard format.minISO <= format.maxISO, low > 0, low <= high else { return nil }
        return (format.minISO...format.maxISO, low...high)
    }

    /** Whether this lens's gains can't reach `white` (CIE xy): the lock then holds the nearest. */
    func clampsWhite(_ white: [Double]) -> Bool {
        guard let device = activeDevice, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
              let xy = ManualWhite.chromaticity(white) else { return false }
        let gains = device.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceChromaticityValues(x: xy.x, y: xy.y))
        return ManualWhite.isOutOfRange(red: gains.redGain, green: gains.greenGain, blue: gains.blueGain,
                                        maxGain: device.maxWhiteBalanceGain)
    }

    /**
     * Holds ISO and shutter speed at `value`, in the viewfinder and for stills, until nil gives the exposure back to
     * AE. A still being exposed keeps its own values: endManualExposure applies this one after it.
     */
    func setManualExposure(_ value: ManualExposure?) {
        let request = stateLock.withLock { handRequest += 1; return handRequest }
        queue.async {
            guard self.stateLock.withLock({ self.handRequest }) == request else { return }
            let held = self.hand != nil
            self.hand = value
            if held || value != nil { self.applyManualExposure() }
        }
    }

    /**
     * Brings the device to `hand`, or back to AE / AE LOCK when it has just been let go. FrameState.compensationEv
     * follows once the frames are at the new values, so the live develop takes out exactly what they carry. Call on the
     * queue.
     */
    private func applyManualExposure() {
        autoIsoTimer?.cancel()
        autoIsoTimer = nil
        guard manual == nil, let device = input?.device else { return }
        do {
            try device.lockForConfiguration()
        } catch {
            Self.log.error("ISO/shutter: \(error.localizedDescription)")
            return
        }
        defer { device.unlockForConfiguration() }
        guard let hand, device.isExposureModeSupported(.custom) else {
            stateLock.withLock { state.compensationEv = 0 }
            let mode: AVCaptureDevice.ExposureMode = exposureLocked ? .locked : .continuousAutoExposure
            if device.isExposureModeSupported(mode) { device.exposureMode = mode }
            // A long shutter lengthened the frame duration, which the camera doesn't shorten again by itself.
            // Video's is pinned to its frame rate and was never touched.
            if !videoFormat { device.activeVideoMaxFrameDuration = .invalid }
            return
        }
        // Back to the format's own before each value: a shorter shutter after a long one gets its frame rate back.
        // Not in video, where the shutter fits in the frame and the frame rate stays.
        if !videoFormat { device.activeVideoMaxFrameDuration = .invalid }
        let ns = videoFormat ? min(hand.exposureNs, 1_000_000_000 / Int64(max(1, videoFps))) : hand.exposureNs
        if hand.autoIso {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
            timer.setEventHandler { [weak self] in self?.stepAutoIso() }
            timer.resume()
            autoIsoTimer = timer
        }
        // Auto ISO starts from the ISO the camera is at, not from the one the hand last held.
        setCustomExposure(device, ns: ns, iso: hand.autoIso ? device.iso : hand.iso) { [weak self] in
            guard let self, self.hand == hand, self.manual == nil, let device = self.input?.device else { return }
            // Video's develop takes the compensation out of its frames, which would undo the hand there.
            let applied = self.videoFormat ? 0 : Self.capturedEv(device, meteredGain: hand.meteredGain)
            self.stateLock.withLock { self.state.compensationEv = applied }
            Self.log.notice("ISO/shutter by hand applied: asked ISO \(hand.iso, privacy: .public) \(hand.exposureNs, privacy: .public) ns (\(hand.capturedEv, privacy: .public) EV), device ISO \(device.iso, privacy: .public) \(device.exposureDuration.seconds, privacy: .public) s (\(applied, privacy: .public) EV), mode \(device.exposureMode.rawValue, privacy: .public)")
        }
    }

    /**
     * Custom exposure within the active format's limits (AVFoundation raises outside them); [applied] runs on the queue
     * once the frames are at it. Call with the device locked for configuration.
     */
    private func setCustomExposure(_ device: AVCaptureDevice, ns: Int64, iso: Float, applied: @escaping () -> Void) {
        let format = device.activeFormat
        var duration = CMTime(value: ns, timescale: 1_000_000_000)
        duration = CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(format.maxExposureDuration, duration))
        device.setExposureModeCustom(duration: duration, iso: min(max(iso, format.minISO), format.maxISO)) { [weak self] _ in
            self?.queue.async { applied() }
        }
    }

    /** EV the device's exposure as it is now carries over `meteredGain` (s x ISO). */
    private static func capturedEv(_ device: AVCaptureDevice, meteredGain: Double) -> Float {
        ExposureProgram.capturedEv(exposureNs: Int64((device.exposureDuration.seconds * 1e9).rounded()), iso: device.iso,
                                   meteredGain: meteredGain)
    }

    /**
     * Sets the manual exposure for a still at [ev] over AE's metering (kept from an earlier manual shot still in
     * flight), then calls [ready] on the queue with the EV the camera applied; [ready] gets nil where the device can't
     * (no custom exposure). Call on the queue; each non-nil call must be matched by endManualExposure.
     */
    private func beginManualExposure(ev: Float, ready: @escaping (Float?) -> Void) {
        guard let device = input?.device, device.isExposureModeSupported(.custom) else { ready(nil); return }
        // With ISO and shutter set by hand, the still takes exactly those, counted from the metering they took over.
        let metered: (Int64, Float)
        let meteredGain: Double
        let target: (ns: Int64, iso: Float)
        if let hand {
            // Kept as AE's metering (not the hand's values): a later EV still, or AE LOCK, starts from it.
            metered = (hand.exposureNs, Float(hand.meteredGain * 1e9 / Double(hand.exposureNs)))
            meteredGain = hand.meteredGain
            target = (hand.exposureNs, hand.iso)
        } else {
            let format = device.activeFormat
            metered = manual.map { ($0.meteredNs, $0.meteredIso) }
                ?? (Int64((device.exposureDuration.seconds * 1e9).rounded()), device.iso)
            guard metered.0 > 0, metered.1 > 0 else { ready(nil); return }
            meteredGain = Double(metered.0) / 1e9 * Double(metered.1)
            let program = ExposureProgram.compute(
                ev: ev, t0Ns: metered.0, iso0: metered.1, isoMin: Int(format.minISO.rounded(.up)), isoMax: Int(format.maxISO),
                expMin: Int64((format.minExposureDuration.seconds * 1e9).rounded(.up)),
                expMax: Int64((format.maxExposureDuration.seconds * 1e9).rounded(.down)),
                maxStillNs: ExposureProgram.maxStillNs)
            target = (program.exposureNs, Float(program.iso))
        }
        do {
            try device.lockForConfiguration()
        } catch {
            Self.log.error("manual exposure: \(error.localizedDescription)")
            ready(nil)
            return
        }
        manual = (metered.0, metered.1, (manual?.captures ?? 0) + 1)
        stateLock.withLock { stillMeteredGain = meteredGain }
        let epoch = manualEpoch
        // Once: the frames at the new exposure have arrived, or (no completion, e.g. the session was interrupted) a
        // second has passed and the shot goes ahead at what the camera reports.
        let once = Once()
        let proceed = { [weak self] in
            guard let self, once.first() else { return }
            // The lens was switched meanwhile: this exposure belonged to the old one, the shot goes at AE's own.
            guard epoch == self.manualEpoch else { ready(nil); return }
            // What the camera applied (it may round the time or ISO), measured against the same metering.
            let applied = Self.capturedEv(device, meteredGain: meteredGain)
            self.stateLock.withLock { self.state.compensationEv = applied }
            Self.log.notice("exposure \(ev) EV: \(target.ns) ns ISO \(target.iso), raw \(applied) EV")
            ready(applied)
        }
        setCustomExposure(device, ns: target.ns, iso: target.iso) { proceed() }
        device.unlockForConfiguration()
        queue.asyncAfter(deadline: .now() + 1) { proceed() }
    }

    /** One manual still is done: AE takes over once none is left (or the lock holds AE's exposure). Call on the queue. */
    private func endManualExposure() {
        guard var m = manual else {
            if hand == nil { stateLock.withLock { state.compensationEv = 0 } }
            return
        }
        m.captures -= 1
        if m.captures > 0 { manual = m; return }
        manual = nil
        stateLock.withLock { stillMeteredGain = nil }
        // ISO and shutter by hand (possibly moved while the still was exposed) stay on.
        if hand != nil { applyManualExposure(); return }
        stateLock.withLock { state.compensationEv = 0 }
        guard let device = input?.device else { return }
        do {
            try device.lockForConfiguration()
            if exposureLocked {
                // Back to the exposure the lock held.
                setCustomExposure(device, ns: m.meteredNs, iso: m.meteredIso) {}
            } else if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
                // ISO and shutter by hand let go during this still: give the frame rate back too.
                device.activeVideoMaxFrameDuration = .invalid
            }
            device.unlockForConfiguration()
        } catch {
            Self.log.error("end manual exposure: \(error.localizedDescription)")
        }
    }

    struct Failure: LocalizedError {
        let message: String
        /** The lens offers no raw format at all (an iPhone 11 Pro's ultra-wide or selfie camera): the view model drops it. */
        var noRaw = false
        var errorDescription: String? { message }
    }

    /**
     * Lenses (device unique IDs) found to have no raw format on this phone, so `lenses` leaves them out: the iPhone 11
     * and 11 Pro's ultra-wide and selfie cameras, whose button failed with "this camera has no RAW" (and, remembered as the last
     * lens, failed the next launch too). Learned on the phone, not listed by model.
     */
    private static let noRawKey = "camera.noRawLenses"

    static var lensesWithoutRaw: Set<String> { Set(UserDefaults.standard.stringArray(forKey: noRawKey) ?? []) }

    /**
     * The current lens has no raw format and shoots the phone's JPEG instead (Settings › Cameras without RAW, see
     * start's nonRaw): one frame at AE's exposure, developed like a JPEG in Auto. Set by start.
     */
    var shootsJpeg: Bool { stateLock.withLock { jpegOnly } }
    /** Guarded by stateLock; written on the queue. */
    private var jpegOnly = false

    /** Remembers that [lens] has no raw format. Never the back wide camera, which every iPhone records raw on. */
    static func markWithoutRaw(_ lens: Info) {
        guard lens.isFront || lens.label != "W" else { return }
        UserDefaults.standard.set(Array(lensesWithoutRaw.union([lens.deviceId])).sorted(), forKey: noRawKey)
    }

    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCamera")

    let session = AVCaptureSession()

    /** observeSession's notification tokens, removed with the controller. */
    private var sessionObservers: [NSObjectProtocol] = []

    deinit {
        sessionObservers.forEach(NotificationCenter.default.removeObserver)
    }

    override init() {
        super.init()
        observeSession()
    }
    let queue = DispatchQueue(label: "RawBoy-camera")
    private let frameQueue = DispatchQueue(label: "RawBoy-frames", qos: .userInteractive)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let audioQueue = DispatchQueue(label: "RawBoy-audio", qos: .userInitiated)
    private var audioInput: AVCaptureDeviceInput?
    /**
     * The microphone should be in the session while the camera runs in video format: set by `setVideoMode`, applied by
     * `configure` inside its own begin/commit when the mode switch is deferred to the restart (the camera queue's own).
     */
    private var micWanted = false
    /**
     * What `audioSettings()` hands the main thread, so it never waits for the camera queue: whether the microphone is
     * in the session and the writer settings recommended for it (nil until known). Under `stateLock`; refreshed on the
     * queue by `refreshAudioSettings` once a (re)configuration is committed.
     */
    private var audioState: (micIn: Bool, settings: [String: Any]?) = (false, nil)
    /** Video mode's state, applied after each (re)configuration; the camera queue's own. */
    private var videoStabilizationOn = false
    /**
     * Depth for tracking (LiDAR, see LidarChoice): the output is in the session only while the LiDAR camera is the
     * input, and its connection is on only while a subject is followed. The camera queue's own.
     */
    private let depthOutput = AVCaptureDepthDataOutput()
    private let depthQueue = DispatchQueue(label: "RawBoy-depth", qos: .userInitiated)
    private var depthAttached = false
    private var depthWanted = false
    private var depthHot = false
    /** The LiDAR camera is the open one, standing in for W (setLidar). The camera queue's own. */
    private var standIn = false
    /** The raw format `start` was asked for, which a swap (setLidar) opens again. The camera queue's own. */
    private var askedFormat = RawFormat.proRaw
    /**
     * A swap set the old camera's exposure on the new one and waits for it to take (seedExposure): nothing else sets
     * automatic exposure meanwhile, so AE carries on from there instead of from the new camera's own. The queue's own.
     */
    private var seedingExposure = false
    /** Under stateLock: whether the LiDAR camera may stand in for the open one now, and whether it does. */
    private var lidarState = (possible: false, inUse: false)

    /** The LiDAR camera may stand in for the open camera (the back W, LidarChoice, not refused). */
    var lidarPossible: Bool { stateLock.withLock { lidarState.possible } }
    /** The LiDAR camera is the open one. */
    var lidarInUse: Bool { stateLock.withLock { lidarState.inUse } }

    /** When the last viewfinder frame came (system uptime). Under stateLock. */
    private var lastVideoFrame: TimeInterval = 0

    /** Whether the session runs and delivers frames since `errorAt`. Asked on the queue, so after a swap under way. */
    func recovered(since errorAt: TimeInterval) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async {
                let frame = self.stateLock.withLock { self.lastVideoFrame }
                c.resume(returning: LidarSwap.recovered(running: self.session.isRunning, lastFrame: frame, errorAt: errorAt,
                                                        now: ProcessInfo.processInfo.systemUptime))
            }
        }
    }
    /**
     * Modes (photo per raw format, video per rate and tier) in which the LiDAR camera was found not to do all W does:
     * not tried again, so the camera doesn't open twice at each launch. Kept for this app and iOS build: an update
     * of either tries them again. The app's build is told by its executable's date too, as sideloaded builds all
     * carry the same number.
     */
    private var lidarRefused = Set(UserDefaults.standard.stringArray(forKey: CameraController.lidarRefusedKey) ?? [])
    private static let lidarRefusedKey = "camera.lidarRefused"
    private static let lidarBuild: String = {
        let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let built = (try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970
        return "\(ProcessInfo.processInfo.operatingSystemVersionString) \(number) \(Int(built ?? 0))"
    }()
    private var exposureLocked = false
    private var whiteBalanceLocked = false
    /**
     * Video mode runs the camera on its 1080p video format instead of the photo format: the photo format (4032 px) offers
     * no standard video stabilization, the video formats do. No raw stills then (video mode takes none); the camera
     * restarts on each switch of mode. The camera queue's own.
     */
    private var videoFormat = false
    /** When focusAt last set the exposure point (uptime; the camera queue's own): a followed subject re-meters seldom. */
    private var followMeteredAt: TimeInterval = 0
    private var videoFps: Int = VideoFrameRate.fps30.rawValue
    private var videoTierPreference: VideoTierPreference = .auto
    private var photoOutputAttached = false
    private var input: AVCaptureDeviceInput? {
        didSet { stateLock.withLock { frameContext.device = input?.device } }
    }
    /**
     * `AVCaptureConnection.videoRotationAngle` that makes the active lens upright in portrait (90° on back lenses and
     * iPhone ≤ 16 front; 0° on iPhone 17/Pro/Air front). Read from the fresh video connection's default angle in
     * `orientConnection`, guarded by [queue].
     */
    private var portraitCaptureAngle = 90
    private var rawType: OSType?
    /** Settings' Instant capture (setInstantCapture); on the camera queue. */
    private var instantCapture = true
    /**
     * The shutter sound can't be turned off: before iOS 18, or where the law requires it (Japan, Korea…), which
     * AVFoundation reports as no shutter sound suppression. Set by start.
     */
    private(set) var shutterSoundRequired: Bool {
        get { stateLock.withLock { shutterSoundRequiredValue } }
        set { stateLock.withLock { shutterSoundRequiredValue = newValue } }
    }
    private var shutterSoundRequiredValue = true
    private var current: Info? {
        didSet { stateLock.withLock { frameContext.front = current?.isFront == true } }
    }
    /**
     * What the frame and metadata queues need of the camera queue's `input` and `current`, kept under `stateLock`: they
     * read it on every frame while a lens switch changes it.
     */
    private struct FrameContext {
        var device: AVCaptureDevice?
        var front = false
    }
    private var frameContext = FrameContext()
    /** The device of the lens in use (its system pressure is watched for heat), or nil before the camera is open. */
    var activeDevice: AVCaptureDevice? { stateLock.withLock { frameContext.device } }
    private var captures: [Int64: PhotoDelegate] = [:]
    /** The owner wants the session running (set by start, cleared by stop; on the queue). A media services reset restarts it only then. */
    private var wantRunning = false
    /** Idle power saving (queue). */
    private var idleFps: Int?
    private var idleQuiet = false
    /** The photo camera's highest frame rate: the viewfinder shows no more, and every frame costs heat. */
    private static let photoFps = 24
    /** Between pause and resume (queue): the lens smudge timer waits. */
    private var asleep = false
    private var held: Held?
    private let stateLock = NSLock()
    private var state = FrameState()
    private var configured = false
    /** Log the next frame's size (after each start), to check its orientation. Set on the camera queue, cleared on the frame queue. */
    private var logNextFrame: Bool {
        get { stateLock.withLock { logNextFrameFlag } }
        set { stateLock.withLock { logNextFrameFlag = newValue } }
    }
    private var logNextFrameFlag = true
    /** The callbacks below are set from the main thread and called from the frame, audio and notification queues. */
    private let callbackLock = NSLock()
    private var frameCallback: ((CVPixelBuffer, CMTime) -> Void)?
    private var audioCallback: ((CMSampleBuffer) -> Void)?
    private var qrCallback: ((String) -> Void)?
    private var detectionCallback: (([SubjectPick.Detection]) -> Void)?
    /** Under stateLock: the detected faces don't steer exposure now. */
    private var facesOff = false
    /** When a callback last had a face (under stateLock). */
    private var facesAt: TimeInterval = 0
    private var lensSmudgeCallback: ((String, LensSmudgeReading) -> Void)?
    private var interruptedCallback: ((AVCaptureSession.InterruptionReason?) -> Void)?
    private var interruptionEndedCallback: (() -> Void)?
    private var runtimeErrorCallback: ((AVError?) -> Void)?
    private var depthCallback: ((CVPixelBuffer, CMTime) -> Void)?

    /** Each depth picture (DepthFloat32, the sensor's landscape frame) with its time, while depth is on (depth queue). */
    var onDepth: ((CVPixelBuffer, CMTime) -> Void)? {
        get { callbackLock.withLock { depthCallback } }
        set { callbackLock.withLock { depthCallback = newValue } }
    }

    /** Each viewfinder frame with its presentation time (frame queue). */
    var onFrame: ((CVPixelBuffer, CMTime) -> Void)? {
        get { callbackLock.withLock { frameCallback } }
        set { callbackLock.withLock { frameCallback = newValue } }
    }

    /** A microphone buffer while video mode's microphone is on (audio queue). */
    var onAudio: ((CMSampleBuffer) -> Void)? {
        get { callbackLock.withLock { audioCallback } }
        set { callbackLock.withLock { audioCallback = newValue } }
    }

    /** The text of a QR code the camera sees (frame queue), while setScanQr is on. */
    var onQr: ((String) -> Void)? {
        get { callbackLock.withLock { qrCallback } }
        set { callbackLock.withLock { qrCallback = newValue } }
    }

    /** The faces the camera sees (frame queue), for tracking. */
    var onDetections: (([SubjectPick.Detection]) -> Void)? {
        get { callbackLock.withLock { detectionCallback } }
        set { callbackLock.withLock { detectionCallback = newValue } }
    }

    /** The lens smudge detection's latest result for the device with this unique ID (camera queue), every `smudgePollSeconds`. */
    var onLensSmudge: ((String, LensSmudgeReading) -> Void)? {
        get { callbackLock.withLock { lensSmudgeCallback } }
        set { callbackLock.withLock { lensSmudgeCallback = newValue } }
    }

    /** The session stopped on its own (a call, Siri, another app using the camera, heat): the picture is frozen until it ends. */
    var onInterrupted: ((AVCaptureSession.InterruptionReason?) -> Void)? {
        get { callbackLock.withLock { interruptedCallback } }
        set { callbackLock.withLock { interruptedCallback = newValue } }
    }
    var onInterruptionEnded: (() -> Void)? {
        get { callbackLock.withLock { interruptionEndedCallback } }
        set { callbackLock.withLock { interruptionEndedCallback = newValue } }
    }
    /** The session failed at run time (after the media services were reset it was started again here). */
    var onRuntimeError: ((AVError?) -> Void)? {
        get { callbackLock.withLock { runtimeErrorCallback } }
        set { callbackLock.withLock { runtimeErrorCallback = newValue } }
    }
    /** Guarded by queue. */
    private var scanQr = false
    /** The model wants lens smudge detection (setting on, not hot, photo mode); guarded by queue. */
    private var smudgeWanted = false
    /** Reads the detection's status while it runs; guarded by queue. */
    private var smudgeTimer: DispatchSourceTimer?
    /**
     * The camera's detection runs once per 10 s; the status is read every 15 s, so each reading is a fresh run. The
     * detection costs power, which is why it is only on while the warning can show (`setLensSmudgeDetection`).
     */
    private static let smudgeDetectionSeconds = 10.0
    private static let smudgePollSeconds = 15.0

    /** The camera's latest frame metadata. */
    var frames: FrameState { stateLock.withLock { state } }
    /** The highest ISO of the lens in use now (0 until a camera runs). */
    var currentMaxIso: Float { stateLock.withLock { frameContext.device?.activeFormat.maxISO ?? 0 } }

    /**
     * The metadata of the frame presented at `time` (its own ISO and exposure time, the compensation it carries), or the
     * latest when that frame has left the history: the live develop analyses a copy made a few frames back.
     */
    func frame(at time: CMTime) -> FrameState {
        stateLock.withLock {
            if let hit = history.value(at: time) { return hit }
            Self.log.notice("frame history miss at \(time.seconds, privacy: .public) s: the latest frame's state stands in")
            return state
        }
    }

    /** The last frames' metadata by presentation time (guarded by stateLock). */
    private var history = FrameHistory<FrameState>(capacity: 60)
    /**
     * AE's metered exposure (s x ISO) a still's manual exposure is counted from while one is set, else nil (guarded by
     * stateLock): each frame's compensation is then its own ISO and time over it, from the first frame at the new
     * exposure, where the completion handler's value arrives a few frames late.
     */
    private var stillMeteredGain: Double?

    /** The raw stills' full upright size for the current lens (sizes grain like the final), set by [start]. */
    private(set) var rawSize: CGSize {
        get { stateLock.withLock { rawSizeValue } }
        set { stateLock.withLock { rawSizeValue = newValue } }
    }
    private var rawSizeValue = CGSize(width: 3024, height: 4032)
    /** Default (~12 MP) and optional high-res (~48 MP, ProRAW) photo dimensions for the active lens; guarded by queue. */
    private var defaultPhotoDimensions = CMVideoDimensions(width: 4032, height: 3024)
    private var hiResPhotoDimensions: CMVideoDimensions?

    /**
     * Lenses with a raw format, per side, in UW, W, T order. [nonRaw] (Settings › Cameras without RAW): those found
     * to have none are listed too; they shoot JPEG.
     */
    static func lenses(front: Bool, nonRaw: Bool = false) -> [Info] {
        let types: [AVCaptureDevice.DeviceType] = front
            ? [.builtInWideAngleCamera]
            : [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera]
        let withoutRaw = nonRaw ? Set<String>() : lensesWithoutRaw
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video,
                                                      position: front ? .front : .back).devices
            .filter { !withoutRaw.contains($0.uniqueID) }
        let zoomFactors = front ? [:] : calibratedZoomFactors(for: devices)
        let sorted = devices.map { d -> (AVCaptureDevice, Double) in
            // Approximate 35 mm equivalents, only for ordering (iPhone 17 Pro: 13, 24, 100 mm).
            let focal: Double = switch d.deviceType {
            case .builtInUltraWideCamera: 13
            case .builtInTelephotoCamera: 100
            default: 24
            }
            return (d, focal)
        }.sorted { $0.1 < $1.1 }
        return sorted.map { d, focal in
            let label = front ? "W" : d.deviceType == .builtInUltraWideCamera ? "UW" : d.deviceType == .builtInTelephotoCamera ? "T" : "W"
            let fallbackFactor: Float = switch d.deviceType {
            case .builtInUltraWideCamera: 0.5
            case .builtInTelephotoCamera: 3.0
            default: 1.0
            }
            let factor = zoomFactors[d.uniqueID] ?? fallbackFactor
            let maxPx = d.formats.flatMap(\.supportedMaxPhotoDimensions)
                .map { Int($0.width) * Int($0.height) }.max() ?? 12_000_000
            return Info(label: label, deviceId: d.uniqueID, isFront: front, hasFlash: d.hasFlash,
                        equivalentFocal: focal, zoomFactor: factor, fNumber: d.lensAperture, maxPhotoPixels: maxPx)
        }
    }

    /**
     * Exact optical zoom factor relative to W (`1.0`) for each back physical camera, read from Apple's virtual
     * multi-camera `virtualDeviceSwitchOverVideoZoomFactors` (e.g. `[2, 10]` -> UW `0.5`, W `1.0`, T `5.0`; `[2, 8]`
     * -> T `4.0`), falling back to `videoFieldOfView` ratios if no virtual device covers a lens.
     */
    private static func calibratedZoomFactors(for devices: [AVCaptureDevice]) -> [String: Float] {
        var result: [String: Float] = [:]
        let virtualTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
        ]
        for vType in virtualTypes {
            guard let virtual = AVCaptureDevice.default(vType, for: .video, position: .back) else { continue }
            let constituents = virtual.constituentDevices
            let switches = virtual.virtualDeviceSwitchOverVideoZoomFactors.map(\.floatValue)
            guard constituents.count == switches.count + 1 else { continue }
            // Raw factors relative to the widest constituent (index 0 = 1.0).
            var raw: [Float] = [1.0]
            raw.append(contentsOf: switches)
            guard let wideIdx = constituents.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera }),
                  raw[wideIdx] > 0 else { continue }
            let wideRaw = raw[wideIdx]
            for (i, dev) in constituents.enumerated() where result[dev.uniqueID] == nil {
                result[dev.uniqueID] = raw[i] / wideRaw
            }
        }
        // Fallback via FOV tangent ratio for any physical camera not covered by a virtual device.
        if let wide = devices.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
            let wideFov = wide.activeFormat.videoFieldOfView
            if wideFov > 1 {
                let wideTan = tan(wideFov * .pi / 360)
                for dev in devices where result[dev.uniqueID] == nil {
                    let fov = dev.activeFormat.videoFieldOfView
                    if fov > 1 {
                        result[dev.uniqueID] = wideTan / tan(fov * .pi / 360)
                    }
                }
            }
        }
        return result
    }

    /**
     * The tuning data's device report: the current lens's raw formats as the photo output lists them, ProRAW support,
     * the still size in use, and per-lens Bayer/ProRAW bracket limits and raw pixel formats.
     */
    func outputReport() async -> [String] {
        await withCheckedContinuation { (c: CheckedContinuation<[String], Never>) in
            queue.async {
                let types = self.photoOutput.availableRawPhotoPixelFormatTypes.map { t in
                    DeviceReport.fourcc(t) + (AVCapturePhotoOutput.isAppleProRAWPixelFormat(t) ? " (ProRAW)" : "")
                }
                let d = self.photoOutput.maxPhotoDimensions
                var lines = [
                    "currentLens: \(self.current?.label ?? "none")\(self.current?.isFront == true ? " front" : "")",
                    "rawTypes: \(types.joined(separator: ", "))",
                    "proRawSupported: \(self.photoOutput.isAppleProRAWSupported)",
                    "stillSize: \(d.width)x\(d.height)",
                    "currentMaxBracket: \(self.photoOutput.maxBracketedCapturePhotoCount)",
                    "currentBracketOis: \(self.photoOutput.isLensStabilizationDuringBracketedCaptureSupported)",
                ]
                if let device = self.input?.device {
                    let candidates = Self.videoCandidates(for: device, targetFps: self.videoFps)
                    let hasLog = candidates.contains { $0.colorSpaces.contains(.appleLog) && $0.isTenBitX420 }
                    let hasHlg = candidates.contains { $0.colorSpaces.contains(.hlgBT2020) && $0.isTenBitX420 }
                    let x420Count = candidates.filter(\.isTenBitX420).count
                    lines.append("videoCapabilities: appleLog=\(hasLog), hlg=\(hasHlg), x420Formats=\(x420Count)")
                }
                let summary = self.activeVideoSummary
                if !summary.isEmpty { lines.append("videoActive: \(summary)") }
                #if DEBUG
                lines.append(contentsOf: self.probeLensRawCapabilities())
                #endif
                c.resume(returning: lines)
            }
        }
    }

    /** How many frames one bracketed capture can hold on the current lens (DR's tail frames need at least 3). */
    var maxBracketCount: Int { photoOutput.maxBracketedCapturePhotoCount }

    #if DEBUG

    /**
     * Probes every physical camera's Bayer and ProRAW `maxBracketedCapturePhotoCount` and available raw pixel formats
     * without starting a second session. DEBUG-only so Release *Collect tuning data* never reconfigures the live
     * session or stalls the camera queue. For the currently open lens in photo mode, reads directly from `photoOutput`
     * (temporarily toggling `isAppleProRAWEnabled` only when fully idle); for other lenses, commits a scratch session
     * without calling `startRunning()`. Call on the queue.
     */
    private func probeLensRawCapabilities() -> [String] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera,
        ]
        let devices = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        var lines: [String] = []
        let activeId = input?.device.uniqueID
        for device in devices {
            let side = device.position == .front ? "front" : device.position == .back ? "back" : "other"
            let label: String = switch device.deviceType {
            case .builtInUltraWideCamera: "UW"
            case .builtInTelephotoCamera: "T"
            default: "W"
            }
            if device.uniqueID == activeId, !videoFormat, photoOutputAttached {
                lines.append(formatLensCapabilityLine(side: side, label: label, fromLiveOutput: photoOutput))
                continue
            }
            if device.uniqueID == activeId {
                lines.append("lensRaw \(side) \(label): activeInVideoMode=true")
                continue
            }
            let scratch = AVCaptureSession()
            scratch.beginConfiguration()
            if scratch.canSetSessionPreset(.photo) { scratch.sessionPreset = .photo }
            guard let devInput = try? AVCaptureDeviceInput(device: device), scratch.canAddInput(devInput) else {
                scratch.commitConfiguration()
                continue
            }
            let po = AVCapturePhotoOutput()
            guard scratch.canAddOutput(po) else {
                scratch.commitConfiguration()
                continue
            }
            scratch.addInput(devInput)
            scratch.addOutput(po)
            scratch.commitConfiguration()

            let proRawSupported = po.isAppleProRAWSupported
            let bayerTypes = po.availableRawPhotoPixelFormatTypes.map(DeviceReport.fourcc)
            let bayerMax = po.maxBracketedCapturePhotoCount
            let bayerOis = po.isLensStabilizationDuringBracketedCaptureSupported

            var proRawTypes: [String] = []
            var proRawMax = 0
            if proRawSupported {
                scratch.beginConfiguration()
                po.isAppleProRAWEnabled = true
                scratch.commitConfiguration()
                proRawTypes = po.availableRawPhotoPixelFormatTypes
                    .filter { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
                    .map(DeviceReport.fourcc)
                proRawMax = po.maxBracketedCapturePhotoCount
            }

            scratch.beginConfiguration()
            scratch.removeOutput(po)
            scratch.removeInput(devInput)
            scratch.commitConfiguration()

            lines.append(
                "lensRaw \(side) \(label): bayerMaxBracket=\(bayerMax) bayerOis=\(bayerOis) "
                    + "bayerTypes=[\(bayerTypes.joined(separator: ","))] "
                    + "proRawSupported=\(proRawSupported) proRawMaxBracket=\(proRawMax) "
                    + "proRawTypes=[\(proRawTypes.joined(separator: ","))]"
            )
        }
        return lines
    }

    /** Reads both Bayer and ProRAW bracket limits from the live photo output, restoring its state afterwards. */
    private func formatLensCapabilityLine(side: String, label: String, fromLiveOutput po: AVCapturePhotoOutput) -> String {
        let proRawSupported = po.isAppleProRAWSupported
        let prevProRaw = po.isAppleProRAWEnabled
        let prevDims = po.maxPhotoDimensions
        let canToggleLive = captures.isEmpty && (manual?.captures ?? 0) == 0
            && proRawBiasCaptures == 0 && activeBurstProbe == nil

        var bayerTypes: [String] = []
        var bayerMax = 0
        var bayerOis = false
        var proRawTypes: [String] = []
        var proRawMax = 0

        if !prevProRaw {
            bayerTypes = po.availableRawPhotoPixelFormatTypes.map(DeviceReport.fourcc)
            bayerMax = po.maxBracketedCapturePhotoCount
            bayerOis = po.isLensStabilizationDuringBracketedCaptureSupported
            if proRawSupported && canToggleLive {
                session.beginConfiguration()
                po.isAppleProRAWEnabled = true
                session.commitConfiguration()
                proRawTypes = po.availableRawPhotoPixelFormatTypes
                    .filter { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
                    .map(DeviceReport.fourcc)
                proRawMax = po.maxBracketedCapturePhotoCount
                session.beginConfiguration()
                po.isAppleProRAWEnabled = prevProRaw
                po.maxPhotoDimensions = prevDims
                session.commitConfiguration()
            }
        } else {
            proRawTypes = po.availableRawPhotoPixelFormatTypes
                .filter { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
                .map(DeviceReport.fourcc)
            proRawMax = po.maxBracketedCapturePhotoCount
            if canToggleLive {
                session.beginConfiguration()
                po.isAppleProRAWEnabled = false
                session.commitConfiguration()
                bayerTypes = po.availableRawPhotoPixelFormatTypes.map(DeviceReport.fourcc)
                bayerMax = po.maxBracketedCapturePhotoCount
                bayerOis = po.isLensStabilizationDuringBracketedCaptureSupported
                session.beginConfiguration()
                po.isAppleProRAWEnabled = prevProRaw
                po.maxPhotoDimensions = prevDims
                session.commitConfiguration()
            }
        }

        return "lensRaw \(side) \(label): bayerMaxBracket=\(bayerMax) bayerOis=\(bayerOis) "
            + "bayerTypes=[\(bayerTypes.joined(separator: ","))] "
            + "proRawSupported=\(proRawSupported) proRawMaxBracket=\(proRawMax) "
            + "proRawTypes=[\(proRawTypes.joined(separator: ","))]"
    }
    #endif

    /**
     * Starts (or switches to) [lens], recording [format] (falling back to the other raw format, then failing; with
     * [nonRaw], a lens without any raw format shoots JPEG instead: shootsJpeg). Always the lens itself: the LiDAR
     * camera stands in for W only while a subject is followed (setLidar).
     */
    func start(_ lens: Info, format: RawFormat, video: Bool = false,
               videoFps: Int = VideoFrameRate.fps30.rawValue,
               videoTier: VideoTierPreference = .auto,
               nonRaw: Bool = false) async throws -> RawFormat {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<RawFormat, Error>) in
            queue.async {
                // Also when configure throws half way (the microphone may already be in): and after startRunning, when
                // the output's recommended writer settings are known.
                defer { self.refreshAudioSettings() }
                self.asleep = false
                do {
                    self.videoFormat = video
                    self.videoFps = videoFps
                    self.videoTierPreference = videoTier
                    self.askedFormat = format
                    var used: RawFormat?
                    do {
                        used = try self.configure(lens, format)
                    } catch let failure as Failure where failure.noRaw {
                        // Once more, with the session's configuration committed: the photo output lists its raw
                        // formats only once it is part of a committed session, which on the first start it isn't
                        // yet.
                        do {
                            used = try self.configure(lens, format)
                        } catch let again as Failure where again.noRaw && nonRaw {
                            // Really none (Settings › Cameras without RAW): the phone's JPEG.
                            used = try self.configure(lens, format, jpeg: true)
                        }
                    }
                    guard let used else { throw Failure(message: "camera not ready") }
                    // After the commit: it rebuilds the connections for a new input, dropping their settings
                    // (the selfie camera came out sideways and stretched).
                    self.orientConnection(front: lens.isFront)
                    self.orientDepth()
                    self.applyFrameRate()
                    // Again, now that the format is the session's: the detectors it offers depend on it.
                    self.updateMetadataTypes()
                    // Only once the configuration is committed: startRunning inside it throws.
                    self.wantRunning = true
                    if !self.session.isRunning { self.session.startRunning() }
                    self.noteLidar()
                    c.resume(returning: used)
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - LiDAR

    private func lidarKey(_ format: RawFormat) -> String {
        let mode = videoFormat ? "video \(videoFps) \(videoTierPreference.rawValue)" : "photo \(format.rawValue)"
        return "\(mode), \(Self.lidarBuild)"
    }

    /** The LiDAR camera to open for [lens], or nil to open the lens itself. On the queue. */
    private func lidarDevice(for lens: Info, format: RawFormat) -> AVCaptureDevice? {
        guard LidarChoice.swapsCamera, !lens.isFront, lens.label == "W", !lidarRefused.contains(lidarKey(format)),
              let lidar = AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back),
              let wide = AVCaptureDevice(uniqueID: lens.deviceId) else { return nil }
        guard videoFormat else {
            return LidarChoice.wanted(front: false, lens: lens.label, video: false, appleLog: false,
                                      fps: videoFps, stabilization: false) ? lidar : nil
        }
        // Video: both cameras must come to the same format, else the recording would change.
        func choose(_ device: AVCaptureDevice) -> (choice: VideoFormatChoice, format: AVCaptureDevice.Format)? {
            let choice = VideoFormatSelection.choose(candidates: Self.videoCandidates(for: device, targetFps: videoFps),
                                                     preferredTier: videoTierPreference,
                                                     wantStabilization: videoStabilizationOn)
            guard let choice, choice.formatIndex < device.formats.count else { return nil }
            return (choice, device.formats[choice.formatIndex])
        }
        guard let w = choose(wide), let l = choose(lidar),
              LidarChoice.wanted(front: false, lens: lens.label, video: true,
                                 appleLog: w.choice.tier == .appleLog, fps: videoFps,
                                 stabilization: videoStabilizationOn) else { return nil }
        let a = CMVideoFormatDescriptionGetDimensions(w.format.formatDescription)
        let b = CMVideoFormatDescriptionGetDimensions(l.format.formatDescription)
        guard w.choice.tier == l.choice.tier, w.choice.colorSpace == l.choice.colorSpace,
              w.choice.isTenBitYuv == l.choice.isTenBitYuv, a.width == b.width, a.height == b.height,
              !l.format.supportedDepthDataFormats.isEmpty else {
            refuseLidar("no video format like W's", format)
            return nil
        }
        return lidar
    }

    /** [lasting]: something the camera lacks, remembered over launches; else an error, tried again at the next. */
    private func refuseLidar(_ why: String, _ format: RawFormat, lasting: Bool = true) {
        let key = lidarKey(format)
        lidarRefused.insert(key)
        if lasting {
            var kept = UserDefaults.standard.stringArray(forKey: Self.lidarRefusedKey) ?? []
            kept = kept.filter { $0.hasSuffix(Self.lidarBuild) && $0 != key } + [key]
            UserDefaults.standard.set(kept, forKey: Self.lidarRefusedKey)
        }
        Self.log.notice("lidar not used (\(key, privacy: .public)): \(why, privacy: .public)")
        ObjectFinder.record("lidar not used (\(key)): \(why)")
    }

    /** What the LiDAR camera's configuration doesn't offer of what the app turns on with W; empty: nothing. */
    private func lidarLacksOutputs() -> [String] {
        let wanted: [AVMetadataObject.ObjectType] = [.face, .qr]
        // The system's tracked object is the format's to offer (abilities).
        var lost = wanted.filter { !metadataOutput.availableMetadataObjectTypes.contains($0) }.map(\.rawValue)
        if !videoFormat, #available(iOS 17.0, *) {
            if !photoOutput.isZeroShutterLagSupported { lost.append("zero shutter lag") }
            if !photoOutput.isResponsiveCaptureSupported { lost.append("responsive capture") }
            if !photoOutput.isFastCapturePrioritizationSupported { lost.append("fast capture") }
        }
        return lost
    }

    /**
     * [lens] opened as the LiDAR camera, when it then does everything the lens itself does; nil when it doesn't (the
     * caller configures the lens, which takes the LiDAR camera out again).
     */
    private func configureLidar(_ lidar: AVCaptureDevice, _ lens: Info, _ format: RawFormat) -> RawFormat? {
        // What W shoots, for the comparison below (the plain W is the open camera when this is called).
        let photoSize = (defaultPhotoDimensions, hiResPhotoDimensions)
        do {
            let used: RawFormat
            do {
                used = try configure(lens, format, lidar: lidar, keep: true)
            } catch let failure as Failure where failure.noRaw {
                // As for the lens itself: raw formats are listed only once the session has the output.
                used = try configure(lens, format, lidar: lidar, keep: true)
            }
            guard videoFormat || used == format else {
                refuseLidar("no \(format.rawValue)", format)
                return nil
            }
            guard let wide = AVCaptureDevice(uniqueID: lens.deviceId),
                  let reference = videoFormat ? wideVideoFormat(wide) : Self.photoFormat(of: wide) else {
                refuseLidar("no format to compare with", format)
                return nil
            }
            let lost = LidarChoice.missing(wide: Self.abilities(wide, reference),
                                           lidar: Self.abilities(lidar, lidar.activeFormat)) + lidarLacksOutputs()
            guard lost.isEmpty else {
                refuseLidar("lacks " + lost.joined(separator: ", "), format)
                return nil
            }
            // The photos taken while tracking must be W's: the same size, and a 48 MP crop where W has one.
            func same(_ a: CMVideoDimensions?, _ b: CMVideoDimensions?) -> Bool {
                a?.width == b?.width && a?.height == b?.height
            }
            guard videoFormat || (same(photoSize.0, defaultPhotoDimensions) && same(photoSize.1, hiResPhotoDimensions)) else {
                refuseLidar("lacks photo size", format)
                return nil
            }
            guard depthAttached else {
                refuseLidar("no depth beside this format", format)
                return nil
            }
            Self.log.notice("lidar camera in use (\(self.lidarKey(format), privacy: .public))")
            ObjectFinder.record("lidar camera in use (\(lidarKey(format)))")
            return used
        } catch let failure as Failure where failure.noRaw {
            // Twice without any raw format: something the camera lacks, not a passing error. Remembered, or every
            // launch would open the camera twice more for it.
            refuseLidar("no raw format", format)
            return nil
        } catch {
            refuseLidar(error.localizedDescription, format, lasting: false)
            return nil
        }
    }

    private func noteStandIn(_ on: Bool) {
        standIn = on
        stateLock.withLock { lidarState.inUse = on }
    }

    /** Notes whether the LiDAR camera may stand in for the open one now, and whether it does. On the queue. */
    private func noteLidar() {
        let possible = current.map { lidarDevice(for: $0, format: askedFormat) != nil } ?? false
        stateLock.withLock { lidarState = (possible, standIn) }
    }

    /**
     * Swaps the open W for the LiDAR camera ([on]) or back, keeping everything the session has: the lens, its format,
     * the outputs and what they detect, frame rate, stabilization, ISO and shutter by hand, the frames' history. AE and
     * the white balance carry on from the old camera's values (seedExposure). The viewfinder gets no frames for the
     * moment it takes; what tracking set on the camera (focus point, system tracking) the caller sets again.
     * `.refused` when [lensId] is no longer open, a still is in flight, or the LiDAR camera can't stand in; `.failed`
     * when neither camera could be configured: the session needs a new start.
     */
    func setLidar(_ on: Bool, lensId: String) async -> LidarResult {
        await withCheckedContinuation { (c: CheckedContinuation<LidarResult, Never>) in
            queue.async { c.resume(returning: self.swapLidar(on, lensId: lensId)) }
        }
    }

    private func swapLidar(_ on: Bool, lensId: String) -> LidarResult {
        guard configured, wantRunning, !asleep, let lens = current, lens.deviceId == lensId, standIn != on,
              captures.isEmpty, manual == nil, let old = input?.device else { return .refused }
        let lidar = on ? lidarDevice(for: lens, format: askedFormat) : nil
        if on && lidar == nil {
            noteLidar()
            return .refused
        }
        let began = ProcessInfo.processInfo.systemUptime
        let seed = ExposureSeed(duration: old.exposureDuration, iso: old.iso, gains: old.deviceWhiteBalanceGains)
        var used: RawFormat?
        if let lidar { used = configureLidar(lidar, lens, askedFormat) }
        if used == nil {
            do {
                do {
                    used = try configure(lens, askedFormat, keep: true)
                } catch let failure as Failure where failure.noRaw {
                    used = try configure(lens, askedFormat, keep: true)
                }
            } catch {
                Self.log.error("lidar swap: \(error.localizedDescription, privacy: .public)")
                ObjectFinder.record("lidar swap failed: \(error.localizedDescription)")
                noteStandIn(false)
                return .failed
            }
        }
        // As start does after its configuration.
        orientConnection(front: lens.isFront)
        orientDepth()
        applyFrameRate()
        updateMetadataTypes()
        if let device = input?.device, device !== old { seedExposure(device, seed) }
        if hand != nil { applyManualExposure() }
        if !session.isRunning { session.startRunning() }
        noteLidar()
        let ms = Int((ProcessInfo.processInfo.systemUptime - began) * 1000)
        let name = input?.device.localizedName ?? "none"
        let format = input.map { String(describing: $0.device.activeFormat) } ?? ""
        Self.log.notice("lidar \(on ? "on" : "off", privacy: .public): \(self.standIn ? "LiDAR camera" : "plain camera", privacy: .public) (\(name, privacy: .public)) in \(ms) ms, format \(format, privacy: .public), colorSpace \(self.input?.device.activeColorSpace.rawValue ?? -1), video HDR \(self.input?.device.isVideoHDREnabled ?? false)")
        ObjectFinder.record("lidar \(on ? "on" : "off"): \(standIn ? "LiDAR camera" : "plain camera") in \(ms) ms")
        return standIn == on ? .done : .refused
    }

    enum LidarResult { case done, refused, failed }

    /** The old camera's exposure and white balance, for the camera a swap opens. */
    private struct ExposureSeed {
        let duration: CMTime
        let iso: Float
        let gains: AVCaptureDevice.WhiteBalanceGains
    }

    /**
     * Starts [device]'s automatic exposure and white balance from [seed] (the camera it replaced): set by hand first,
     * then automatic again once the frames are at them, so the picture doesn't jump to the new camera's own idea and
     * back. What is held (ISO and shutter by hand, AE / WB LOCK) is left alone. On the queue.
     */
    private func seedExposure(_ device: AVCaptureDevice, _ seed: ExposureSeed) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        if hand == nil, manual == nil, !exposureLocked, device.isExposureModeSupported(.custom),
           device.isExposureModeSupported(.continuousAutoExposure), seed.duration.isNumeric, seed.duration.seconds > 0,
           seed.iso.isFinite, seed.iso > 0 {
            seedingExposure = true
            let once = Once()
            let resume = { [weak self, weak device] in
                guard let self, let device, once.first() else { return }
                self.seedingExposure = false
                guard self.input?.device === device, self.hand == nil, self.manual == nil, !self.exposureLocked,
                      device.exposureMode == .custom, (try? device.lockForConfiguration()) != nil else { return }
                device.exposureMode = .continuousAutoExposure
                device.unlockForConfiguration()
            }
            setCustomExposure(device, ns: Int64((seed.duration.seconds * 1e9).rounded()), iso: seed.iso) { resume() }
            queue.asyncAfter(deadline: .now() + 0.5) { resume() }
        }
        if !whiteBalanceLocked, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
           device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance), seed.gains.redGain.isFinite {
            let safe = ManualWhite.lockable(red: seed.gains.redGain, green: seed.gains.greenGain, blue: seed.gains.blueGain,
                                            maxGain: device.maxWhiteBalanceGain)
            device.setWhiteBalanceModeLocked(with: AVCaptureDevice.WhiteBalanceGains(
                redGain: safe.red, greenGain: safe.green, blueGain: safe.blue)) { [weak self, weak device] _ in
                self?.queue.async {
                    guard let self, let device, self.input?.device === device, !self.whiteBalanceLocked,
                          device.whiteBalanceMode == .locked, (try? device.lockForConfiguration()) != nil else { return }
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                    device.unlockForConfiguration()
                }
            }
        }
    }

    /** The format the photo preset takes on [device]: the largest 8-bit one for highest quality photos. */
    private static func photoFormat(of device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        device.formats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                && $0.supportedColorSpaces.contains(.sRGB)
                && $0.isHighestPhotoQualitySupported
        }.max {
            let a = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            let b = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
            return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
        }
    }

    private func wideVideoFormat(_ wide: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let choice = VideoFormatSelection.choose(candidates: Self.videoCandidates(for: wide, targetFps: videoFps),
                                                 preferredTier: videoTierPreference,
                                                 wantStabilization: videoStabilizationOn)
        guard let choice, choice.formatIndex < wide.formats.count else { return nil }
        return wide.formats[choice.formatIndex]
    }

    private static func abilities(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format) -> LidarChoice.Abilities {
        var a = LidarChoice.Abilities()
        a.customExposure = device.isExposureModeSupported(.custom)
        a.lockedExposure = device.isExposureModeSupported(.locked)
        a.lensPosition = device.isLockingFocusWithCustomLensPositionSupported
        a.whiteBalanceGains = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        a.focusPoint = device.isFocusPointOfInterestSupported
        if #available(iOS 26.0, *) { a.focusRect = device.isFocusRectOfInterestSupported }
        a.exposurePoint = device.isExposurePointOfInterestSupported
        a.autoFocus = device.isFocusModeSupported(.autoFocus)
        a.continuousFocus = device.isFocusModeSupported(.continuousAutoFocus)
        a.flash = device.hasFlash
        if #available(iOS 26.0, *) { a.smudgeDetection = format.isCameraLensSmudgeDetectionSupported }
        a.stabilization = format.isVideoStabilizationModeSupported(.standard)
        a.aperture = device.lensAperture
        a.minIso = format.minISO
        a.maxIso = format.maxISO
        a.minExposure = format.minExposureDuration.seconds
        a.maxExposure = format.maxExposureDuration.seconds
        a.photoPixels = format.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
        a.fieldOfView = format.videoFieldOfView
        a.maxWhiteBalanceGain = device.maxWhiteBalanceGain
        return a
    }

    /** Inside a configuration, the LiDAR camera the input: its depth output, off until a subject is followed. */
    private func attachDepth(_ device: AVCaptureDevice) {
        guard !depthAttached, session.canAddOutput(depthOutput) else { return }
        session.addOutput(depthOutput)
        depthAttached = true
        depthOutput.isFilteringEnabled = true
        depthOutput.alwaysDiscardsLateDepthData = true
        depthOutput.setDelegate(self, callbackQueue: depthQueue)
        let formats = device.activeFormat.supportedDepthDataFormats.filter {
            let t = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return t == kCVPixelFormatType_DepthFloat32 || t == kCVPixelFormatType_DepthFloat16
        }
        func size(_ f: AVCaptureDevice.Format) -> LidarChoice.Size {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return LidarChoice.Size(width: Int(d.width), height: Int(d.height))
        }
        guard let i = LidarChoice.depthFormat(formats.map(size), video: size(device.activeFormat)),
              (try? device.lockForConfiguration()) != nil else {
            detachDepth()
            return
        }
        device.activeDepthDataFormat = formats[i]
        device.unlockForConfiguration()
        let depth = size(formats[i])
        Self.log.notice("depth \(depth.width)x\(depth.height) beside the video")
        orientDepth()
    }

    /** The sensor's own landscape frame, as the video's frames (orientConnection); again after a commit. */
    private func orientDepth() {
        guard depthAttached, let c = depthOutput.connection(with: .depthData) else { return }
        if c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        applyDepth()
    }

    private func detachDepth() {
        guard depthAttached else { return }
        depthOutput.setDelegate(nil, callbackQueue: nil)
        session.removeOutput(depthOutput)
        depthAttached = false
    }

    /** Depth frames only while a subject is followed, the phone isn't hot and the frames aren't stabilized. */
    private func applyDepth() {
        guard depthAttached, let c = depthOutput.connection(with: .depthData) else { return }
        let on = depthWanted && !depthHot && !asleep && !(videoFormat && videoStabilizationOn)
        if c.isEnabled != on {
            c.isEnabled = on
            Self.log.notice("depth \(on ? "on" : "off", privacy: .public)")
        }
    }

    /** A subject is being followed (or no longer). No reconfiguration: the depth connection alone goes on and off. */
    func setDepthWanted(_ on: Bool) {
        queue.async {
            self.depthWanted = on
            self.applyDepth()
        }
    }

    /** The phone is hot (serious or worse): no depth. */
    func setDepthHot(_ on: Bool) {
        queue.async {
            self.depthHot = on
            self.applyDepth()
        }
    }

    /** Sets [choice]'s active format and colour space on [device] (locked by the caller). */
    private func apply(_ choice: VideoFormatChoice?, to device: AVCaptureDevice) {
        guard let choice, choice.formatIndex < device.formats.count else { return }
        let fmt = device.formats[choice.formatIndex]
        device.activeFormat = fmt
        let avColorSpace: AVCaptureColorSpace = switch choice.colorSpace {
        case .appleLog: .appleLog
        case .hlgBT2020: .HLG_BT2020
        case .p3D65: .P3_D65
        case .sRGB: .sRGB
        }
        if fmt.supportedColorSpaces.contains(avColorSpace) {
            device.activeColorSpace = avColorSpace
        }
        if choice.tier == .sdr && fmt.isVideoHDRSupported {
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
    }

    /**
     * Hands [device] back in the state photo mode starts from: an 8-bit 4:2:0 format that supports sRGB, sRGB, and
     * the default frame durations. A video mode leaves a 10-bit Apple Log / HLG format with a pinned frame rate on
     * it; the session then raised inside `_setActiveFormat:…sessionPreset:` (from `addInput`) when it re-picked the
     * format for `.photo` (TestFlight 1.26.4 (25), iPhone 17 Pro Max, after #629 had moved the abort from
     * `setSessionPreset` to `addInput`). Called with the device out of the session.
     */
    private func resetToPhotoState(of device: AVCaptureDevice) {
        let eightBit = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let current = device.activeFormat
        let isPlain = CMFormatDescriptionGetMediaSubType(current.formatDescription) == eightBit
            && current.supportedColorSpaces.contains(.sRGB)
        let plain: AVCaptureDevice.Format? = isPlain ? nil : device.formats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == eightBit
                && $0.supportedColorSpaces.contains(.sRGB)
                && $0.isHighestPhotoQualitySupported
        }.max {
            let a = CMVideoFormatDescriptionGetDimensions($0.formatDescription)
            let b = CMVideoFormatDescriptionGetDimensions($1.formatDescription)
            return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
        }
        let pinned = device.activeVideoMinFrameDuration.isValid
        guard plain != nil || pinned || device.activeColorSpace != .sRGB else { return }
        do {
            try device.lockForConfiguration()
            device.activeVideoMinFrameDuration = .invalid
            device.activeVideoMaxFrameDuration = .invalid
            if let plain { device.activeFormat = plain }
            if device.activeColorSpace != .sRGB, device.activeFormat.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            device.unlockForConfiguration()
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            Self.log.notice("photo state restored: \(dims.width)x\(dims.height), colorSpace \(device.activeColorSpace.rawValue)")
        } catch {
            Self.log.error("photo state reset: \(error.localizedDescription, privacy: .public)")
        }
    }

    /**
     * [jpeg]: the lens has no raw format; shoot the phone's JPEG (shootsJpeg). [lidar]: the LiDAR camera that stands in
     * for the lens (the same optics, with depth); `current` stays the lens, so everything kept by lens is unchanged.
     * [keep]: the same lens opened as the other camera (setLidar), not a new lens: what is held (ISO and shutter by
     * hand, the frames' history, depth asked for, the tracked object asked for) stays.
     */
    private func configure(_ lens: Info, _ format: RawFormat, jpeg: Bool = false,
                           lidar: AVCaptureDevice? = nil, keep: Bool = false) throws -> RawFormat {
        guard let device = lidar ?? AVCaptureDevice(uniqueID: lens.deviceId) else {
            throw Failure(message: "camera not found")
        }
        // A new input follows nothing yet: the view model asks for depth again with the next track.
        if !keep { depthWanted = false }
        noteStandIn(false)
        seedingExposure = false
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        // Take the old input out first, handing its device back in a state every preset accepts. Setting the preset
        // makes the session re-pick the device's active format; with a video mode's 10-bit Apple Log / HLG format and
        // colour space still on an attached device, that raised inside `setSessionPreset` and aborted the app
        // (TestFlight 1.26.2 (24), iPhone 17 Pro Max, switching between video and photo).
        let oldInput = input
        if let input {
            // With the LiDAR camera's depth output (the next camera may have none).
            detachDepth()
            session.removeInput(input)
            resetToPhotoState(of: input.device)
            if proRawBiasCaptures > 0 {
                clearExposureBias(input.device)
            }
            // A tapped focus point stays on the device otherwise, and is there again when the lens returns.
            releaseFocusArea(of: input.device)
            self.input = nil
        }
        // The old input goes first (above), so a new one that can't be made or added would leave the session without any:
        // put the old one back then, and the viewfinder keeps showing the previous lens.
        func restoreOldInput() {
            guard let oldInput, session.canAddInput(oldInput) else { return }
            session.addInput(oldInput)
            input = oldInput
        }
        // Video mode picks an explicit 10-bit Apple Log / HLG / SDR activeFormat via `.inputPriority`.
        let preset: AVCaptureSession.Preset = videoFormat ? .inputPriority : .photo
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        // Explicit colour space control (sRGB/P3 for photos; Apple Log / HLG / P3 for video).
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        let newInput: AVCaptureDeviceInput
        do {
            newInput = try AVCaptureDeviceInput(device: device)
        } catch {
            restoreOldInput()
            throw error
        }
        guard session.canAddInput(newInput) else {
            restoreOldInput()
            throw Failure(message: "cannot use this camera")
        }
        // Logged first: if the abort recurs, the last line shows which device state the session choked on.
        Self.log.notice("adding input \(lens.label, privacy: .public): preset \(preset.rawValue, privacy: .public), format \(String(describing: device.activeFormat), privacy: .public), colorSpace \(device.activeColorSpace.rawValue), minDuration \(device.activeVideoMinFrameDuration.seconds)")
        // The session picks the preset's format to suit the outputs too: with video mode's 10-bit x420 still asked of
        // the frame output, no `.photo` format matched and `addInput` raised "Unsupported format ((null))" (TestFlight
        // 1.26.9 (27), iPhone 17 Pro Max, video → photo; the console showed the reason). Take the output out while
        // the input goes in and hand it back as BGRA, which every format offers.
        let bgra = kCVPixelFormatType_32BGRA
        let outputPixelFormat = videoOutput.videoSettings?[kCVPixelBufferPixelFormatTypeKey as String] as? OSType
        let detachOutput = !videoFormat && configured && outputPixelFormat != nil && outputPixelFormat != bgra
            && session.outputs.contains(videoOutput)
        if detachOutput { session.removeOutput(videoOutput) }
        session.addInput(newInput)
        input = newInput
        if detachOutput {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: bgra]
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
        }
        if !configured {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }
            if session.canAddOutput(metadataOutput) {
                session.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(self, queue: frameQueue)
            }
            configured = true
        }
        // Detach photoOutput in video mode so it never conflicts with Apple Log or 10-bit x420 formats.
        if videoFormat {
            if photoOutputAttached {
                session.removeOutput(photoOutput)
                photoOutputAttached = false
            }
        } else if !photoOutputAttached, session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutputAttached = true
        }
        updateMetadataTypes()
        // The microphone joins (video format) or leaves (photo) in this same configuration, so a mode switch needs no
        // configuration of its own before the restart.
        if !setMicrophone(videoFormat && micWanted, inConfiguration: true) {
            Self.log.error("microphone could not join the session: video will be silent")
        }

        // A new lens meters afresh: a manual exposure in flight belonged to the old one, and so do ISO and shutter by hand.
        // A swap (keep) happens with no still in flight, and keeps ISO and shutter by hand.
        if !keep {
            manual = nil
            manualEpoch += 1
            proRawBiasCaptures = 0
            proRawBiasMeteredGain = nil
            proRawBiasEpoch += 1
            hand = nil
            stateLock.withLock {
                state.compensationEv = 0
                stillMeteredGain = nil
                history.removeAll()
            }
        }
        stateLock.withLock { jpegOnly = false }

        if videoFormat {
            let candidates = Self.videoCandidates(for: device, targetFps: videoFps)
            var choice = VideoFormatSelection.choose(
                candidates: candidates,
                preferredTier: videoTierPreference,
                wantStabilization: videoStabilizationOn)

            try device.lockForConfiguration()
            // The output's pixel formats follow the device's active format, so the format goes first: asking for 10-bit
            // x420 while a photo format is still active makes `setVideoSettings` raise (an iPhone 13 Pro Max aborted).
            apply(choice, to: device)
            // Let the session take the format before the output is asked about its pixel formats.
            session.commitConfiguration()
            session.beginConfiguration()
            let x420 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            if choice?.isTenBitYuv == true, !videoOutput.availableVideoPixelFormatTypes.contains(x420) {
                Self.log.error("10-bit x420 output not offered on this format; falling back to SDR")
                choice = VideoFormatSelection.choose(candidates: candidates, preferredTier: .sdr,
                                                     wantStabilization: videoStabilizationOn)
                apply(choice, to: device)
                session.commitConfiguration()
                session.beginConfiguration()
            }
            let pixelFormat: OSType = choice?.isTenBitYuv == true ? x420 : kCVPixelFormatType_32BGRA
            // `setVideoSettings` raises (and aborts the app) for a format the output doesn't offer.
            if videoOutput.availableVideoPixelFormatTypes.contains(pixelFormat) {
                videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
            }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            // Video focus changes ease instead of snapping.
            if device.isSmoothAutoFocusSupported { device.isSmoothAutoFocusEnabled = true }
            device.unlockForConfiguration()
            if lidar != nil { attachDepth(device) }

            let activeFmt = device.activeFormat
            let dims = CMVideoFormatDescriptionGetDimensions(activeFmt.formatDescription)
            let fourcc = DeviceReport.fourcc(CMFormatDescriptionGetMediaSubType(activeFmt.formatDescription))
            let resolvedTier = choice?.tier ?? .sdr
            // Whatever the switch says now: the viewfinder's button must not go once it has turned stabilization off.
            let stabilized = VideoFormatSelection.choose(candidates: candidates, preferredTier: videoTierPreference,
                                                         wantStabilization: true)
            let lensStabilizes = candidates.first { $0.index == stabilized?.formatIndex }?.supportsStabilization ?? false
            let activeStabilizes = activeFmt.isVideoStabilizationModeSupported(.standard)
                || activeFmt.isVideoStabilizationModeSupported(.auto)
            let isP3 = device.activeColorSpace == .P3_D65
            let summary = "\(resolvedTier.label) · \(dims.width)×\(dims.height) \(fourcc) @ \(videoFps) fps"
            stateLock.withLock {
                displayP3 = isP3
                videoTierValue = resolvedTier
                activeVideoFpsValue = videoFps
                videoSummaryValue = summary
                stabilizationSupportValue = (lensStabilizes, activeStabilizes)
            }
            clearExposureBias(device)
            applyExposureLock(device)

            applyLensSmudgeDetection(device, lensId: lens.deviceId)
            rawType = nil
            rawSize = CGSize(width: 1080, height: 1920)
            current = lens
            noteStandIn(lidar != nil)
            logNextFrame = true
            applyDepth()
            Self.log.notice("camera \(lens.label, privacy: .public) (\(device.localizedName, privacy: .public)): video \(summary, privacy: .public), colorSpace \(device.activeColorSpace.rawValue), requested \(self.videoTierPreference.rawValue, privacy: .public)")
            return format
        }

        // Photo mode: restore 8-bit BGRA viewfinder output and sRGB linearisation.
        videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        try device.lockForConfiguration()
        if device.activeColorSpace != .sRGB, device.activeFormat.supportedColorSpaces.contains(.sRGB) {
            device.activeColorSpace = .sRGB
        }
        stateLock.withLock { displayP3 = false }
        if device.activeFormat.isVideoHDRSupported {
            // No local tone mapping in the preview: the viewfinder's linearisation assumes a plain curve.
            device.automaticallyAdjustsVideoHDREnabled = false
            device.isVideoHDREnabled = false
        }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isSmoothAutoFocusSupported { device.isSmoothAutoFocusEnabled = false }
        device.unlockForConfiguration()
        clearExposureBias(device)
        applyExposureLock(device)

        // Depth first, and committed: the raw formats listed below are then those beside it.
        if lidar != nil {
            session.commitConfiguration()
            session.beginConfiguration()
            attachDepth(device)
            session.commitConfiguration()
            session.beginConfiguration()
        }

        // Raw: Bayer first (or ProRAW when asked), the other as fallback.
        photoOutput.maxPhotoQualityPrioritization = .quality
        if photoOutput.isAppleProRAWSupported { photoOutput.isAppleProRAWEnabled = format == .proRaw }
        let types = photoOutput.availableRawPhotoPixelFormatTypes
        let bayer = types.first { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        let proRaw = types.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        var used = format
        rawType = format == .proRaw ? (proRaw ?? bayer) : (bayer ?? proRaw)
        if rawType == nil, format == .bayer, photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
            rawType = photoOutput.availableRawPhotoPixelFormatTypes.first { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        }
        if let rawType {
            used = AVCapturePhotoOutput.isAppleProRAWPixelFormat(rawType) ? .proRaw : .bayer
            if used == .bayer && photoOutput.isAppleProRAWEnabled { photoOutput.isAppleProRAWEnabled = false }
        } else if jpeg && photoOutput.availablePhotoCodecTypes.contains(.jpeg) {
            if photoOutput.isAppleProRAWEnabled { photoOutput.isAppleProRAWEnabled = false }
            stateLock.withLock { jpegOnly = true }
            useDisplayP3(device)
            applyJpegBias()
        } else {
            throw Failure(message: "this camera has no RAW", noRaw: true)
        }
        // Default 12 MP stills; on 48 MP sensors in ProRAW mode, also allow 48 MP for zoomed sensor-crop shots without
        // restarting the session (each shot picks 12 MP vs 48 MP via `settings.maxPhotoDimensions`).
        let supported = device.activeFormat.supportedMaxPhotoDimensions
        if let largest = supported.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            let capped = supported.filter { Int($0.width) * Int($0.height) <= 13_000_000 }
                .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) ?? largest
            defaultPhotoDimensions = capped
            let largestPx = Int(largest.width) * Int(largest.height)
            let canHiRes = used == .proRaw && rawType != nil && largestPx >= 36_000_000 && largestPx > Int(capped.width) * Int(capped.height)
            hiResPhotoDimensions = canHiRes ? largest : nil
            photoOutput.maxPhotoDimensions = hiResPhotoDimensions ?? defaultPhotoDimensions
            rawSize = CGSize(width: Int(min(capped.width, capped.height)), height: Int(max(capped.width, capped.height)))
        }
        applyInstantCapture()
        if #available(iOS 18.0, *) {
            shutterSoundRequired = !photoOutput.isShutterSoundSuppressionSupported
        }
        applyLensSmudgeDetection(device, lensId: lens.deviceId)
        current = lens
        noteStandIn(lidar != nil)
        logNextFrame = true
        applyDepth()
        Self.log.notice("camera \(lens.label, privacy: .public) (\(device.localizedName, privacy: .public)): \(self.rawType == nil ? "JPEG" : used.rawValue, privacy: .public), raw \(Int(self.rawSize.width))x\(Int(self.rawSize.height))")
        return used
    }

    /**
     * Frames in the sensor's own landscape orientation, unmirrored: the viewfinder turns them upright (and mirrors the
     * selfie camera) itself, see [viewfinderRotation]. Asking the connection to do it worked for the back lenses but
     * left the selfie camera's frames sideways after a switch. Reads the connection's default `videoRotationAngle`
     * before zeroing it so [portraitCaptureAngle] works across sensor mountings (including iPhone 17 front).
     */
    private func orientConnection(front: Bool) {
        guard let c = videoOutput.connection(with: .video) else { return }
        let defaultAngle = Int(c.videoRotationAngle.rounded())
        portraitCaptureAngle = CameraOrientation.portraitAngle(fromDefaultVideoAngle: defaultAngle)
        if c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = false
        }
        if c.isVideoRotationAngleSupported(0) { c.videoRotationAngle = 0 }
        Self.log.notice("viewfinder connection: default \(defaultAngle), portraitCapture \(self.portraitCaptureAngle), rotation \(c.videoRotationAngle), mirrored \(c.isVideoMirrored)")
        applyVideoStabilization()
    }

    /**
     * Look for QR codes too: AVFoundation's own detector, as the system camera's (no frames copied for it). Applied
     * now if the camera runs, else at the next start.
     */
    /**
     * Instant capture (settings.instantCapture): the shutter never waits for the previous photo. Responsive capture
     * (iOS 17) starts the next exposure while earlier photos are still processing, and fast-capture prioritisation
     * lets the camera trade processing for speed when presses come quickly. Each is used only where the current
     * camera and format report support (RAW and ProRAW support varies by iPhone); otherwise shots go as before.
     * Zero shutter lag is not used: it is not offered for RAW.
     */
    func setInstantCapture(_ on: Bool) {
        queue.async {
            self.instantCapture = on
            if self.configured { self.applyInstantCapture() }
        }
    }

    /** On the camera queue, after the photo output's format is set. */
    private func applyInstantCapture() {
        guard #available(iOS 17.0, *) else { return }
        let responsive = instantCapture && photoOutput.isResponsiveCaptureSupported
        if photoOutput.isResponsiveCaptureEnabled != responsive { photoOutput.isResponsiveCaptureEnabled = responsive }
        let fast = instantCapture && photoOutput.isFastCapturePrioritizationSupported
        if photoOutput.isFastCapturePrioritizationEnabled != fast { photoOutput.isFastCapturePrioritizationEnabled = fast }
        Self.log.notice("instant capture: responsive \(self.photoOutput.isResponsiveCaptureEnabled), fast \(self.photoOutput.isFastCapturePrioritizationEnabled)")
    }

    func setScanQr(_ on: Bool) {
        queue.async {
            self.scanQr = on
            if self.configured { self.updateMetadataTypes() }
        }
    }

    /**
     * Lens smudge detection (iOS 26) for the "wipe the lens" warning: on while [on], in photo mode, where the lens'
     * active format supports it. Turning it on or off reconfigures the capture pipeline, so a running session gets it
     * inside its own begin/commit; `configure` applies it for each new lens or format.
     */
    func setLensSmudgeDetection(_ on: Bool) {
        queue.async {
            guard self.smudgeWanted != on else { return }
            self.smudgeWanted = on
            // Video has no detection: nothing to change now, and reconfiguring would drop frames of a recording.
            guard self.configured, !self.videoFormat, let device = self.input?.device else { return }
            self.session.beginConfiguration()
            self.applyLensSmudgeDetection(device)
            self.session.commitConfiguration()
        }
    }

    /** On the camera queue, inside a configuration, with [device]'s final format set. */
    private func applyLensSmudgeDetection(_ device: AVCaptureDevice, lensId: String? = nil) {
        smudgeTimer?.cancel()
        smudgeTimer = nil
        guard #available(iOS 26.0, *) else { return }
        // The setter raises for a format without support; a format change had already put the device's flag back to off.
        let on = smudgeWanted && !videoFormat && device.activeFormat.isCameraLensSmudgeDetectionSupported
        if on != device.isCameraLensSmudgeDetectionEnabled {
            do {
                try device.lockForConfiguration()
                device.setCameraLensSmudgeDetectionEnabled(on, detectionInterval: CMTime(seconds: Self.smudgeDetectionSeconds, preferredTimescale: 1))
                device.unlockForConfiguration()
            } catch {
                Self.log.error("lens smudge detection: \(error.localizedDescription, privacy: .public)")
                return
            }
        }
        guard on, !asleep else { return }
        // The lens's ID, not the device's: the LiDAR camera stands in for W.
        let id = lensId ?? current?.deviceId ?? device.uniqueID
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.smudgePollSeconds, repeating: Self.smudgePollSeconds, leeway: .seconds(2))
        timer.setEventHandler { [weak self, weak device] in
            guard let self, let device else { return }
            let reading: LensSmudgeReading
            switch device.cameraLensSmudgeDetectionStatus {
            case .smudged: reading = .smudged
            case .smudgeNotDetected: reading = .clean
            default: reading = .unknown
            }
            Self.log.notice("lens smudge: \(String(describing: reading), privacy: .public)")
            self.onLensSmudge?(id, reading)
        }
        smudgeTimer = timer
        timer.resume()
    }

    /**
     * Faces in photo mode (they steer the live and the shot's exposure, and tracking picks among them) and QR codes
     * (scanQr). Nothing here depends on tracking: changing the types reconfigures the session, and brightness and white
     * balance jump. Tracking's bodies and animals come from Vision on the video frames (VisionSubjects).
     */
    private func updateMetadataTypes() {
        let available = metadataOutput.availableMetadataObjectTypes
        var wanted: [AVMetadataObject.ObjectType] = []
        if !idleQuiet {
            if !videoFormat { wanted = [.face] }
            if scanQr { wanted.append(.qr) }
        }
        metadataOutput.metadataObjectTypes = wanted.filter { available.contains($0) }
        let missing = wanted.filter { !available.contains($0) }.map(\.rawValue)
        Self.log.notice("metadata types (\(self.videoFormat ? "video" : "photo", privacy: .public)): missing \(missing, privacy: .public), on \(self.metadataOutput.metadataObjectTypes.map(\.rawValue), privacy: .public)")
        // Video exposure doesn't follow faces, and no stale boxes to come back to when photo mode resumes.
        let facesOff = videoFormat || idleQuiet
        stateLock.withLock {
            self.facesOff = facesOff
            if facesOff { state.faces = [] }
        }
    }

    /** The camera's own face detector is on (photo mode); else tracking looks for faces itself. */
    var metadataFaces: Bool { stateLock.withLock { !facesOff } }

    /** Clockwise quarter turns from a sensor-oriented buffer to the portrait UI: the 90° AVFoundation uses. */
    static let viewfinderRotation = 1

    /** The system is holding the session (a call, heat...). */
    var isInterrupted: Bool { session.isInterrupted }

    /**
     * A call, Siri or another app using the camera stops the session without any call of ours, and a media services
     * reset kills it: both are reported so the screen doesn't sit on a frozen picture saying "ready" (and a recording
     * ends cleanly), and after a reset the session is started again.
     */
    private func observeSession() {
        let center = NotificationCenter.default
        sessionObservers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
            let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
            let reason = raw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
            Self.log.notice("session interrupted: \(reason.map { "\($0.rawValue)" } ?? "unknown", privacy: .public)")
            self?.onInterrupted?(reason)
        })
        sessionObservers.append(center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
            Self.log.notice("session interruption ended")
            self?.onInterruptionEnded?()
        })
        sessionObservers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
            Self.log.error("session runtime error: \(error?.localizedDescription ?? "unknown", privacy: .public)")
            // The media services were reset: the session is stopped for good until it is started again.
            // Only while the owner wants it running: after stop() (backgrounded) a restart would light the camera again.
            if error?.code == .mediaServicesWereReset {
                queue.async { if self.wantRunning, !self.session.isRunning { self.session.startRunning() } }
            }
            onRuntimeError?(error)
        })
    }

    // MARK: - Idle

    /**
     * Nobody is using the camera: it delivers at most [fps] frames a second (nil: as usual). On top of the video's
     * pinned rate, which comes back with nil.
     */
    func setIdleFps(_ fps: Int?) {
        queue.async {
            guard self.idleFps != fps else { return }
            self.idleFps = fps
            if self.configured { self.applyFrameRate() }
        }
    }

    /** No face or QR detection while the screen is dimmed. */
    func setIdleQuiet(_ quiet: Bool) {
        queue.async {
            guard self.idleQuiet != quiet else { return }
            self.idleQuiet = quiet
            if self.configured { self.updateMetadataTypes() }
        }
    }

    /** What the person held when the camera went to sleep: put back if the restart lost it. */
    private struct Held {
        var exposureMode: AVCaptureDevice.ExposureMode
        var duration: CMTime
        var iso: Float
        var whiteBalanceMode: AVCaptureDevice.WhiteBalanceMode
        var gains: AVCaptureDevice.WhiteBalanceGains
        var focusMode: AVCaptureDevice.FocusMode
        var lensPosition: Float
    }

    /**
     Sleep: the viewfinder gets no frames; everything configured (lens, format, zoom, locks) stays for [resume]. The
     session keeps running: the volume buttons and Camera Control reach the app only while it does, and they wake it.
     */
    func pause() {
        queue.async {
            self.wantRunning = false
            self.asleep = true
            self.smudgeTimer?.cancel()
            self.smudgeTimer = nil
            if let d = self.input?.device {
                self.held = Held(exposureMode: d.exposureMode, duration: d.exposureDuration, iso: d.iso,
                                 whiteBalanceMode: d.whiteBalanceMode, gains: d.deviceWhiteBalanceGains,
                                 focusMode: d.focusMode, lensPosition: d.lensPosition)
            }
            self.videoOutput.connection(with: .video)?.isEnabled = false
            self.applyDepth()
        }
    }

    /** Awake again after [pause]. */
    func resume() {
        queue.async {
            guard self.configured else { return }
            self.wantRunning = true
            self.asleep = false
            self.videoOutput.connection(with: .video)?.isEnabled = true
            self.applyDepth()
            if self.smudgeWanted, let device = self.input?.device {
                self.session.beginConfiguration()
                self.applyLensSmudgeDetection(device)
                self.session.commitConfiguration()
            }
            if !self.session.isRunning { self.session.startRunning() }
            guard let held = self.held, let device = self.input?.device else { return }
            self.held = nil
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                // ISO and shutter by hand, or AE LOCK.
                // AVFoundation raises on a value outside the lens's range, and what the device reported isn't always in it.
                if held.exposureMode == .custom || held.exposureMode == .locked, device.exposureMode != held.exposureMode,
                   device.isExposureModeSupported(.custom), held.duration.isNumeric, held.iso.isFinite {
                    let format = device.activeFormat
                    let duration = CMTimeClampToRange(held.duration, range: CMTimeRange(
                        start: format.minExposureDuration, end: format.maxExposureDuration))
                    device.setExposureModeCustom(duration: duration, iso: min(max(held.iso, format.minISO), format.maxISO),
                                                 completionHandler: nil)
                }
                if held.whiteBalanceMode == .locked, device.whiteBalanceMode != .locked,
                   device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                    let safe = ManualWhite.lockable(red: held.gains.redGain, green: held.gains.greenGain,
                                                    blue: held.gains.blueGain, maxGain: device.maxWhiteBalanceGain)
                    device.setWhiteBalanceModeLocked(with: AVCaptureDevice.WhiteBalanceGains(
                        redGain: safe.red, greenGain: safe.green, blueGain: safe.blue), completionHandler: nil)
                }
                if held.focusMode == .locked, device.focusMode != .locked,
                   device.isLockingFocusWithCustomLensPositionSupported, held.lensPosition.isFinite {
                    device.setFocusModeLocked(lensPosition: min(max(held.lensPosition, 0), 1), completionHandler: nil)
                }
            } catch {
                Self.log.error("restore after sleep: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func stop() {
        queue.async {
            self.wantRunning = false
            self.held = nil
            self.smudgeTimer?.cancel()
            self.smudgeTimer = nil
            self.exposureLocked = false
            self.whiteBalanceLocked = false
            self.asleep = false
            if let device = self.input?.device {
                if self.proRawBiasCaptures > 0 {
                    self.clearExposureBias(device)
                    self.proRawBiasCaptures = 0
                    self.proRawBiasMeteredGain = nil
                    self.proRawBiasEpoch += 1
                    self.stateLock.withLock { self.stillMeteredGain = nil }
                }
                self.releaseFocusArea(of: device)
            }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    // MARK: - Video

    /**
     * Video mode on or off: the microphone joins the session (when [audio]) so recordings carry sound, and the camera's
     * own video stabilization is applied to the viewfinder's frames (which are the video). Photos are never
     * stabilized: it crops the picture a little and delays it. Returns whether the microphone is in.
     *
     * [deferToRestart]: the caller restarts the session through `start` right after (the video format needs it), so
     * nothing is reconfigured here: the wanted state (microphone, stabilization) is stored and `start`'s `configure`
     * applies it inside its own configuration. Then the result is whether the microphone *will* be in (audio asked
     * for, authorized, and a microphone exists). Without that restart the microphone would stay as it was.
     */
    func setVideoMode(_ on: Bool, audio: Bool, stabilization: Bool, deferToRestart: Bool = false) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async {
                self.videoStabilizationOn = on && stabilization
                if deferToRestart {
                    let willHaveMic = on && audio && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
                        && AVCaptureDevice.default(for: .audio) != nil
                    self.micWanted = willHaveMic
                    c.resume(returning: willHaveMic)
                    return
                }
                let hasMic = on && audio && self.setMicrophone(true)
                if !on || !hasMic { _ = self.setMicrophone(false) }
                self.micWanted = hasMic
                self.applyVideoStabilization()
                self.refreshAudioSettings()
                c.resume(returning: hasMic)
            }
        }
    }

    /**
     * The microphone in or out of a running video session (TIMELAPSE has no sound, VIDEO has): the session is not
     * restarted. Returns whether it is in.
     */
    func setMicrophoneWanted(_ on: Bool) async -> Bool {
        await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            queue.async {
                let hasMic = on && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && self.setMicrophone(true)
                if !hasMic { _ = self.setMicrophone(false) }
                self.micWanted = hasMic
                self.refreshAudioSettings()
                c.resume(returning: hasMic)
            }
        }
    }

    /** Stabilization on or off now (the Settings switch or the viewfinder button in video mode). */
    func setVideoStabilization(_ on: Bool, done: @escaping () -> Void = {}) {
        queue.async {
            self.videoStabilizationOn = on
            self.applyVideoStabilization()
            self.applyDepth()
            // The LiDAR camera's depth isn't stabilized: it doesn't stand in meanwhile (LidarChoice.wanted).
            if self.configured { self.noteLidar() }
            done()
        }
    }

    /**
     * The microphone's input and output in or out of the session; on the queue. False when it can't be added.
     * [inConfiguration]: the caller already holds a begin/commit pair (`configure`), so this one opens none.
     */
    private func setMicrophone(_ on: Bool, inConfiguration: Bool = false) -> Bool {
        if on {
            if audioInput != nil { return true }
            guard let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic) else {
                return false
            }
            if !inConfiguration { session.beginConfiguration() }
            defer { if !inConfiguration { session.commitConfiguration() } }
            guard session.canAddInput(input), session.canAddOutput(audioOutput) else { return false }
            session.addInput(input)
            session.addOutput(audioOutput)
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            audioInput = input
            // Both microphones, as the system camera's stereo video, where the device offers it.
            if #available(iOS 18.0, *), input.isMultichannelAudioModeSupported(.stereo) { input.multichannelAudioMode = .stereo }
        } else if let input = audioInput {
            if !inConfiguration { session.beginConfiguration() }
            audioOutput.setSampleBufferDelegate(nil, queue: nil)
            session.removeOutput(audioOutput)
            session.removeInput(input)
            if !inConfiguration { session.commitConfiguration() }
            audioInput = nil
        }
        return true
    }

    /**
     * Caches what `audioSettings()` returns; on the queue, after a configuration is committed (the output's recommended
     * settings come from its connection, which exists only once the session has taken the output).
     */
    private func refreshAudioSettings() {
        let micIn = audioInput != nil
        let settings = micIn ? audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mp4) as? [String: Any] : nil
        stateLock.withLock { audioState = (micIn, settings) }
    }

    /** Used when the microphone is in but the output hasn't reported recommended settings: plain stereo AAC. */
    private static let fallbackAudioSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC,
        AVSampleRateKey: 48_000,
        AVNumberOfChannelsKey: 2,
        AVEncoderBitRateKey: 160_000,
    ]

    /**
     * The recommended AAC settings for an MP4 from the microphone output; nil without the microphone. Reads the cache
     * (`refreshAudioSettings`), never the camera queue: it is called from the main thread when a recording starts.
     */
    func audioSettings() -> [String: Any]? {
        let state = stateLock.withLock { audioState }
        guard state.micIn else { return nil }
        return state.settings ?? Self.fallbackAudioSettings
    }

    /**
     * Video mode records at a steady 24 or 30 fps: the frame duration is pinned so the camera raises its ISO in dim
     * light instead of stretching exposures past 1/fps and delivering fewer frames. Photo mode keeps the camera's
     * default range. On the queue, after the configuration is committed.
     */
    /** One step of video's auto ISO: the shutter stays, the ISO moves towards the metered exposure. */
    private func stepAutoIso() {
        guard let hand, hand.autoIso, manual == nil, let device = input?.device, device.exposureMode == .custom, !device.isAdjustingExposure,
              let iso = AutoIso.next(iso: device.iso, offset: device.exposureTargetOffset,
                                     range: device.activeFormat.minISO...device.activeFormat.maxISO),
              (try? device.lockForConfiguration()) != nil else { return }
        device.setExposureModeCustom(duration: AVCaptureDevice.currentExposureDuration, iso: iso, completionHandler: nil)
        device.unlockForConfiguration()
    }

    private func applyFrameRate() {
        guard let device = input?.device else { return }
        let fps = max(1, videoFps)
        let target = CMTime(value: 1, timescale: CMTimeScale(fps))
        // A hair of tolerance for float noise only: a range topping out at 29.97 must not "fit" 30 fps (pinning a
        // frame duration outside the format's range raises an exception).
        let fits = device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(fps) + 0.01 && Double(fps) <= $0.maxFrameRate + 0.01
        }
        let idle = idleFps.flatMap { rate -> CMTime? in
            device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(rate) && Double(rate) <= $0.maxFrameRate
            } ? CMTime(value: 1, timescale: CMTimeScale(rate)) : nil
        }
        let capped = videoFormat ? nil : device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameRate <= Double(Self.photoFps) && Double(Self.photoFps) <= $0.maxFrameRate
        } ? CMTime(value: 1, timescale: CMTimeScale(Self.photoFps)) : nil
        do {
            try device.lockForConfiguration()
            if let idle {
                // From the default range each time: a minimum longer than a pinned maximum raises.
                device.activeVideoMinFrameDuration = .invalid
                device.activeVideoMaxFrameDuration = .invalid
                device.activeVideoMaxFrameDuration = idle
                device.activeVideoMinFrameDuration = idle
            } else if videoFormat && fits {
                device.activeVideoMinFrameDuration = target
                device.activeVideoMaxFrameDuration = target
            } else {
                device.activeVideoMinFrameDuration = .invalid
                device.activeVideoMaxFrameDuration = .invalid
                // The shortest frame only: the longest stays the camera's own, so a dim scene still gets its time.
                if let capped {
                    // A shortest frame longer than the longest raises.
                    if CMTimeCompare(device.activeVideoMaxFrameDuration, capped) < 0 { device.activeVideoMaxFrameDuration = capped }
                    device.activeVideoMinFrameDuration = capped
                }
            }
            device.unlockForConfiguration()
            let d = device.activeVideoMinFrameDuration
            Self.log.notice("frame rate: target \(fps) fps, pinned \(self.videoFormat && fits), photo cap \(capped != nil), min duration \(d.seconds)")
        } catch {
            Self.log.error("frame rate: \(error.localizedDescription)")
        }
    }

    /** Maps a device's `AVCaptureDevice.Format` list into pure `VideoFormatCandidate`s for `VideoFormatSelection`. */
    private static func videoCandidates(for device: AVCaptureDevice, targetFps: Int) -> [VideoFormatCandidate] {
        let fps = Double(targetFps)
        return device.formats.enumerated().map { idx, fmt in
            let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            let subType = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
            var spaces = Set<VideoFormatCandidate.ColorSpace>()
            for cs in fmt.supportedColorSpaces {
                switch cs {
                case .sRGB: spaces.insert(.sRGB)
                case .P3_D65: spaces.insert(.p3D65)
                case .HLG_BT2020: spaces.insert(.hlgBT2020)
                case .appleLog: spaces.insert(.appleLog)
                default: break
                }
            }
            // As applyFrameRate: 29.97 fps formats don't count for 30.
            let supportsFps = fmt.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps + 0.01 && fps <= $0.maxFrameRate + 0.01
            }
            let supportsStab = fmt.isVideoStabilizationModeSupported(.standard)
                || fmt.isVideoStabilizationModeSupported(.auto)
            return VideoFormatCandidate(
                index: idx,
                width: Int(dims.width),
                height: Int(dims.height),
                mediaSubType: subType,
                colorSpaces: spaces,
                supportsTargetFps: supportsFps,
                supportsStabilization: supportsStab,
                isBinned: fmt.isVideoBinned,
                isVideoHDRSupported: fmt.isVideoHDRSupported
            )
        }
    }

    /**
     * The camera's own stabilization (standard mode: a moderate crop and delay, over cinematic's larger ones) on the
     * viewfinder connection, or off. The photo stream is separate and never stabilized. On the queue.
     */
    private func applyVideoStabilization() {
        guard let c = videoOutput.connection(with: .video), let device = input?.device else { return }
        // Standard (a moderate crop and delay) where the format offers it, else the camera's own pick.
        let format = device.activeFormat
        let want: AVCaptureVideoStabilizationMode = !videoStabilizationOn ? .off
            : format.isVideoStabilizationModeSupported(.standard) ? .standard
            : format.isVideoStabilizationModeSupported(.auto) ? .auto : .off
        if c.preferredVideoStabilizationMode != want { c.preferredVideoStabilizationMode = want }
        let modes = [AVCaptureVideoStabilizationMode.off, .standard, .cinematic, .cinematicExtended, .previewOptimized, .auto].filter { device.activeFormat.isVideoStabilizationModeSupported($0) }.map(\.rawValue)
        Self.log.notice("video stabilization: format supports \(modes) on \(Int(CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription).width))px, asked \(self.videoStabilizationOn), preferred \(want.rawValue), active \(c.activeVideoStabilizationMode.rawValue)")
    }

    /** Whether this lens can lock its white balance at a chosen kelvin (the WB scale). */
    var canSetWhiteBalance: Bool {
        guard let device = stateLock.withLock({ frameContext.device }) else { return false }
        return device.isLockingWhiteBalanceWithCustomDeviceGainsSupported && device.isWhiteBalanceModeSupported(.locked)
    }

    /**
     * Exposure (AE LOCK) and white balance stay where they are until released; with `white` (CIE xy) the white balance
     * is locked at that white instead of where the automatic one was.
     */
    func setLocks(exposure: Bool, whiteBalance: Bool, white: [Double]? = nil) {
        queue.async {
            self.exposureLocked = exposure
            self.whiteBalanceLocked = whiteBalance
            self.manualWhite = whiteBalance ? white : nil
            if let device = self.input?.device {
                self.applyExposureLock(device)
            }
        }
    }

    /**
     * Video long exposures: holds the exposure the camera has metered at about `LongExposureShutter.target` instead of
     * its own (in daylight a very short one), the ISO lowered to match, so the frames leave no gaps between them.
     * Call after [setLocks]; the next [setLocks] that lets exposure go (`applyExposureLock`) returns to auto.
     */
    func lengthenShutterForLongExposure() {
        queue.async {
            guard self.hand == nil, let device = self.input?.device, device.isExposureModeSupported(.custom) else { return }
            let fmt = device.activeFormat
            let frame = device.activeVideoMinFrameDuration.seconds
            guard let plan = LongExposureShutter.plan(
                seconds: device.exposureDuration.seconds, iso: device.iso,
                minIso: fmt.minISO, maxIso: fmt.maxISO,
                minSeconds: fmt.minExposureDuration.seconds,
                maxSeconds: min(fmt.maxExposureDuration.seconds, frame.isFinite && frame > 0 ? frame : 1.0 / 30.0))
            else { return }
            do {
                try device.lockForConfiguration()
                device.setExposureModeCustom(duration: CMTime(seconds: plan.seconds, preferredTimescale: 1_000_000_000),
                                             iso: plan.iso, completionHandler: nil)
                device.unlockForConfiguration()
                Self.log.notice("longExpVideo shutter 1/\(Int((1 / plan.seconds).rounded())) iso \(Int(plan.iso))")
            } catch {
                Self.log.error("long exposure shutter: \(error.localizedDescription)")
            }
        }
    }

    private func applyExposureLock(_ device: AVCaptureDevice) {
        let expMode: AVCaptureDevice.ExposureMode = exposureLocked ? .locked : .continuousAutoExposure
        let wbMode: AVCaptureDevice.WhiteBalanceMode = whiteBalanceLocked ? .locked : .continuousAutoWhiteBalance
        // ISO and shutter by hand keep their custom exposure, and so does a still being exposed at its own EV (white
        // balance touched meanwhile): AE taking over mid-capture gave a raw the develop took for the EV asked.
        // `endManualExposure` puts AE or the lock's exposure back once that still is done.
        let setExp = hand == nil && manual == nil && device.exposureMode != expMode && device.isExposureModeSupported(expMode)
        var gains: AVCaptureDevice.WhiteBalanceGains?
        if whiteBalanceLocked, let white = manualWhite.flatMap(ManualWhite.chromaticity),
           device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
           device.isWhiteBalanceModeSupported(.locked) {
            let asked = device.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceChromaticityValues(
                x: white.x, y: white.y))
            let safe = ManualWhite.lockable(red: asked.redGain, green: asked.greenGain, blue: asked.blueGain,
                                            maxGain: device.maxWhiteBalanceGain)
            gains = AVCaptureDevice.WhiteBalanceGains(redGain: safe.red, greenGain: safe.green, blueGain: safe.blue)
        }
        let setWb = gains == nil && device.whiteBalanceMode != wbMode && device.isWhiteBalanceModeSupported(wbMode)
        guard setExp || setWb || gains != nil else { return }
        do {
            try device.lockForConfiguration()
            if setExp { device.exposureMode = expMode }
            if setWb { device.whiteBalanceMode = wbMode }
            if let gains { device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil) }
            device.unlockForConfiguration()
        } catch {
            Self.log.error("exposure/WB lock: \(error.localizedDescription)")
        }
    }

    // MARK: - Focus

    /**
     * Tap focus: side of the AF box as a share of the short side, where the device takes a focus rectangle (5%, as
     * Android's CameraController.FOCUS_SIZE; never under the device's minimum).
     */
    static let focusSize = 0.05
    /** The metering spot's side (MeterArea.spotSize), about the focus ring and Apple's own area around a point. */
    static let spotSize = 0.16

    /**
     * Focus (and meter) at a point of the viewfinder (upright normalised, as shown) and keep it there. `follow`: a
     * tracked subject (SubjectTracker), which moves in depth too: continuous autofocus on the box instead of one
     * scan held; called again with each move. `meter` false: the tracked subject is out of sight, so exposure meters
     * the centre meanwhile (on the last spot it brightened whatever was left there) and a followed focus is held
     * where it was (continuous autofocus would move on to the background).
     */
    func focusAt(_ x: Double, _ y: Double, follow: Bool = false, meter: Bool = true) {
        queue.async {
            guard let device = self.input?.device, let lens = self.current else { return }
            // Device coordinates are the sensor's landscape frame; the viewfinder shows it turned 90° (mirrored
            // for the selfie camera).
            let point = lens.isFront ? CGPoint(x: y, y: x) : CGPoint(x: y, y: 1 - x)
            do {
                try device.lockForConfiguration()
                var box = Self.spotSize
                let mode: AVCaptureDevice.FocusMode = !follow ? .autoFocus : meter ? .continuousAutoFocus : .locked
                // A followed subject that barely moved, in the same mode: setting the box and mode again would only
                // restart the focus search (tracking calls this several times a second).
                var unchanged = false
                if #available(iOS 26.0, *), device.isFocusRectOfInterestSupported {
                    // A small box, so a thin subject isn't outvoted by the background around it; exposure keeps its
                    // own (larger) area around the point.
                    let rect = Self.focusRect(around: point, device: device)
                    let old = device.focusRectOfInterest
                    unchanged = follow && device.focusMode == mode && !SubjectPick.refocuses(
                        from: CGPoint(x: old.midX, y: old.midY), to: CGPoint(x: rect.midX, y: rect.midY),
                        video: self.videoFormat)
                    if !unchanged { device.focusRectOfInterest = rect }
                    box = Self.shortSideShare(rect, device: device)
                } else if device.isFocusPointOfInterestSupported {
                    unchanged = follow && device.focusMode == mode
                        && !SubjectPick.refocuses(from: device.focusPointOfInterest, to: point, video: self.videoFormat)
                    if !unchanged { device.focusPointOfInterest = point }
                }
                // Faces would pull focus away from the tapped point (iOS 15.4+); back to automatic on release.
                // Only on a lens that focuses: fixed-focus ones (iPhone 12 Pro's ultra-wide and selfie, listed under
                // Settings › Cameras without RAW) raise an exception for these, which crashed the app on a tap.
                if Self.canFocus(device), device.automaticallyAdjustsFaceDrivenAutoFocusEnabled
                    || device.isFaceDrivenAutoFocusEnabled {
                    device.automaticallyAdjustsFaceDrivenAutoFocusEnabled = false
                    device.isFaceDrivenAutoFocusEnabled = false
                }
                // Nor may they pull exposure off it. ISO and shutter by hand: a tap or tracking is focus only.
                if self.hand == nil, device.isExposurePointOfInterestSupported, device.automaticallyAdjustsFaceDrivenAutoExposureEnabled
                    || device.isFaceDrivenAutoExposureEnabled {
                    device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = false
                    device.isFaceDrivenAutoExposureEnabled = false
                }
                if !unchanged {
                    // Setting the mode is also what applies a new point or rectangle of interest.
                    // The tap's one-shot scan still running (a subject lost right after it): left to finish, it holds by itself.
                    let scanning = mode == .locked && device.focusMode == .autoFocus
                    if !scanning, device.isFocusModeSupported(mode) { device.focusMode = mode }
                }
                let metered = meter ? point : CGPoint(x: 0.5, y: 0.5)
                // Setting the point and mode again restarts AE, which pumps: a followed subject re-meters only in photo,
                // after a real move, and not too often (SubjectPick.remeters).
                let now = ProcessInfo.processInfo.systemUptime
                let held = device.exposureMode == .continuousAutoExposure
                    && !SubjectPick.remeters(follow: follow, video: self.videoFormat, from: device.exposurePointOfInterest,
                                             to: metered, sinceLast: now - self.followMeteredAt)
                if !held, self.hand == nil, device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure), !self.exposureLocked {
                    device.exposurePointOfInterest = metered
                    self.followMeteredAt = now
                    // A manual still (Exposure off 0) is being captured: its custom exposure must hold until the frame
                    // is taken (tracking calls this ~15 times a second). endManualExposure brings AE back afterwards.
                    // ISO and shutter by hand stay too.
                    // A swap's seeded exposure goes automatic by itself once the frames are at it (seedExposure).
                    if self.manual == nil && self.hand == nil && !self.seedingExposure {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.unlockForConfiguration()
                self.stateLock.withLock { self.state.focusBox = box }
            } catch {
                Self.log.error("focus: \(error.localizedDescription)")
            }
        }
    }

    /**
     * A box Self.focusSize of the short side around `point` (device coordinates, 0...1 across the landscape frame,
     * so a square is narrower than it is tall there), at least the device's minimum and moved inside the frame.
     */
    @available(iOS 26.0, *)
    private static func focusRect(around point: CGPoint, device: AVCaptureDevice) -> CGRect {
        let aspect = landscapeAspect(device)
        let minimum = device.minFocusRectOfInterestSize
        let w = min(1, max(CGFloat(focusSize / aspect), minimum.width))
        let h = min(1, max(CGFloat(focusSize), minimum.height))
        return CGRect(x: min(max(point.x - w / 2, 0), 1 - w), y: min(max(point.y - h / 2, 0), 1 - h), width: w, height: h)
    }

    /** The side of a square as large as [rect] (device coordinates), as a share of the short side. */
    private static func shortSideShare(_ rect: CGRect, device: AVCaptureDevice) -> Double {
        max(Double(rect.width) * landscapeAspect(device), Double(rect.height))
    }

    /** Whether the lens can focus at all (a fixed-focus lens offers only `.locked`). */
    private static func canFocus(_ device: AVCaptureDevice) -> Bool {
        device.isFocusModeSupported(.autoFocus) || device.isFocusModeSupported(.continuousAutoFocus)
    }

    /** Long side over short side of the device's frames. */
    private static func landscapeAspect(_ device: AVCaptureDevice) -> Double {
        let d = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        return Double(max(d.width, d.height)) / Double(max(1, min(d.width, d.height)))
    }

    func releaseFocus() {
        queue.async {
            guard let device = self.input?.device else { return }
            self.releaseFocusArea(of: device)
        }
    }

    /**
     * [device] back to continuous focus and metering on the centre, with faces leading focus again; on the queue. A
     * locked exposure keeps its point, and a manual one (a still's, or set by hand) its mode.
     */
    private func releaseFocusArea(of device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            let centre = CGPoint(x: 0.5, y: 0.5)
            // Also resets a focus rectangle to the default one around the centre.
            if device.isFocusPointOfInterestSupported { device.focusPointOfInterest = centre }
            if Self.canFocus(device) { device.automaticallyAdjustsFaceDrivenAutoFocusEnabled = true }
            if device.isExposurePointOfInterestSupported { device.automaticallyAdjustsFaceDrivenAutoExposureEnabled = true }
            if device.isExposurePointOfInterestSupported, !exposureLocked {
                device.exposurePointOfInterest = centre
                // The point is only taken up when the mode is set again.
                if manual == nil, hand == nil, !seedingExposure, device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.unlockForConfiguration()
        } catch {
            Self.log.error("focus release: \(error.localizedDescription)")
        }
    }

    // MARK: - Capture

    /**
     * Takes a raw still; [onShutter] runs when the camera captures it (shutter feedback). [deviceDegrees] is how the
     * phone is held clockwise from upright portrait (0, 90, 180, 270). [gps]: ImageIO's GPS dictionary for the DNG
     * (LocationTracker.gpsMetadata), or nil. [shutterSound] false silences the system's click where that is allowed
     * (shutterSoundRequired). [exposureEv]: the Exposure setting; a still without flash at != 0 is exposed by hand
     * along ExposureProgram (flash shots keep the iPhone's flash AE, and the develop adds the whole EV). [drEv]:
     * Highlight Protection headroom (0, 1, or 2 EV); underexposes ProRAW via AE target bias (.balanced) and Bayer via
     * ExposureProgram manual exposure, auto-bypassed on flash, JPEG-only lenses, or manual ISO/shutter.
     */
    func captureDng(flash: FlashMode, shutterSound: Bool, deviceDegrees: Int = 0, gps: [String: Any]? = nil,
                    exposureEv: Float = 0, drEv: Float = 0, hiRes: Bool = false,
                    onShutter: @escaping @Sendable () -> Void) async throws -> CaptureResult {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<CaptureResult, Error>) in
            queue.async {
                #if DEBUG
                guard self.activeBurstProbe == nil else {
                    c.resume(throwing: Failure(message: "burst probe in progress"))
                    return
                }
                #endif
                guard !self.activeBayerBurst else {
                    c.resume(throwing: Failure(message: "burst capture in progress"))
                    return
                }
                let jpeg = self.shootsJpeg
                guard self.rawType != nil || jpeg else {
                    c.resume(throwing: Failure(message: "camera not ready"))
                    return
                }
                let effectiveDrEv: Float = (drEv > 0 && flash == .off && !jpeg && self.hand == nil) ? drEv : 0
                let targetEv = HighlightProtection.captureTargetEv(exposureEv: exposureEv, drEv: effectiveDrEv)
                let isProRaw = self.rawType.map { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) } ?? false
                // ProRAW Highlight Protection (and Debug .targetBias A/B): keep continuous AE + .balanced so Apple's
                // multi-frame fusion stays active while shifting exposure by targetEv via setExposureTargetBias.
                #if DEBUG
                let wantTargetBias = effectiveDrEv > 0 || (self.proRawExposureMode == .targetBias && exposureEv != 0)
                #else
                let wantTargetBias = effectiveDrEv > 0
                #endif
                if wantTargetBias, isProRaw, flash == .off, !jpeg,
                   self.manual == nil, self.hand == nil, !self.exposureLocked {
                    if targetEv != 0 {
                        self.beginTargetBiasExposure(ev: targetEv) { applied in
                            if applied == nil {
                                Self.log.warning("target bias \(targetEv, privacy: .public) EV unavailable; falling back to plain AE")
                            }
                            self.shoot(flash: flash, shutterSound: shutterSound, deviceDegrees: deviceDegrees, gps: gps,
                                       manualEv: nil, biasEv: applied, userExposureEv: exposureEv,
                                       requestedDrEv: effectiveDrEv, hiRes: hiRes, onShutter: onShutter, c)
                        }
                    } else {
                        // exposureEv and drEv cancel to 0 EV: AE already sits at 0 EV with .balanced prioritization.
                        self.shoot(flash: flash, shutterSound: shutterSound, deviceDegrees: deviceDegrees, gps: gps,
                                   manualEv: nil, biasEv: nil, userExposureEv: exposureEv,
                                   requestedDrEv: effectiveDrEv, hiRes: hiRes, onShutter: onShutter, c)
                    }
                    return
                }
                // A shot in flight still holds a manual exposure: this one goes through it too (at its own EV). A JPEG
                // lens keeps AE, biased by the Exposure (applyJpegBias).
                if (targetEv != 0 || self.manual != nil || self.hand != nil) && flash == .off && !jpeg {
                    self.beginManualExposure(ev: targetEv) { applied in
                        self.shoot(flash: flash, shutterSound: shutterSound, deviceDegrees: deviceDegrees, gps: gps,
                                   manualEv: applied, userExposureEv: exposureEv, requestedDrEv: effectiveDrEv,
                                   hiRes: hiRes, onShutter: onShutter, c)
                    }
                } else {
                    self.shoot(flash: flash, shutterSound: shutterSound, deviceDegrees: deviceDegrees, gps: gps,
                               manualEv: nil, userExposureEv: exposureEv, requestedDrEv: effectiveDrEv,
                               hiRes: hiRes, onShutter: onShutter, c)
                }
            }
        }
    }

    /**
     * Returns once no still is in flight (every shot has been delivered or has failed, a manual exposure still waiting
     * to fire counts too), or after [timeout] seconds, whichever comes first. The view model awaits it before a lens
     * switch or a photo/video switch: `configure` takes the input (and in video mode the photo output) out of the
     * session, which would fail a shot that is still being processed. Never blocks the camera queue: it polls on it.
     */
    func waitForCaptures(timeout: TimeInterval = 2) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async {
                self.pollCaptures(until: DispatchTime.now() + timeout) { c.resume() }
            }
        }
    }

    /** On the queue: calls [done] once nothing is in flight, or at [deadline]. */
    private func pollCaptures(until deadline: DispatchTime, _ done: @escaping () -> Void) {
        #if DEBUG
        let debugIdle = activeBurstProbe == nil
        #else
        let debugIdle = true
        #endif
        if (captures.isEmpty && (manual?.captures ?? 0) == 0 && proRawBiasCaptures == 0 && !activeBayerBurst && debugIdle)
            || DispatchTime.now() >= deadline {
            done()
            return
        }
        queue.asyncAfter(deadline: .now() + 0.05) { self.pollCaptures(until: deadline, done) }
    }

    /**
     * Takes the still now, on the queue. [manualEv]: the EV a manual exposure (beginManualExposure) gave the raw, nil
     * at AE's own exposure; a manual shot ends it when done. [biasEv]: ProRAW AE target bias EV (Highlight Protection
     * or Debug A/B). [userExposureEv] and [requestedDrEv]: user Exposure setting and active DR EV for computing the
     * actual DR headroom achieved.
     */
    private func shoot(flash: FlashMode, shutterSound: Bool, deviceDegrees: Int, gps: [String: Any]?, manualEv: Float?,
                       biasEv: Float? = nil, userExposureEv: Float = 0, requestedDrEv: Float = 0, held: Bool = false,
                       photo: AVVideoCodecType? = nil, hiRes: Bool,
                       onShutter: @escaping @Sendable () -> Void, _ c: CheckedContinuation<CaptureResult, Error>) {
        let jpeg = self.shootsJpeg
        let biasEpoch = self.proRawBiasEpoch
        #if DEBUG
        guard self.activeBurstProbe == nil else {
            if manualEv != nil { self.endManualExposure() }
            if biasEv != nil { self.endTargetBiasExposure(epoch: biasEpoch) }
            c.resume(throwing: Failure(message: "burst probe in progress"))
            return
        }
        #endif
        guard !self.activeBayerBurst else {
            if manualEv != nil { self.endManualExposure() }
            if biasEv != nil { self.endTargetBiasExposure(epoch: biasEpoch) }
            c.resume(throwing: Failure(message: "burst capture in progress"))
            return
        }
        // The shutter can land between an interruption starting and the status reaching the screen, or after a switch
        // to video took the photo output's connection away: capturePhoto on an inactive connection raises.
        guard self.session.isRunning, self.photoOutput.connection(with: .video)?.isActive == true else {
            Self.log.notice("shoot: session not running or photo connection inactive")
            if manualEv != nil { self.endManualExposure() }
            if biasEv != nil { self.endTargetBiasExposure(epoch: biasEpoch) }
            c.resume(throwing: Failure(message: "camera not ready"))
            return
        }
        let epoch = self.manualEpoch
        let settings: AVCapturePhotoSettings
        var usedSpeed = false
        if let photo {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: self.photoOutput.availablePhotoCodecTypes.contains(photo) ? photo : .jpeg])
            // One frame at the exposure held: what the phone merges and brightens frame by frame would flicker in a clip.
            settings.photoQualityPrioritization = .speed
            usedSpeed = true
        } else if let rawType = self.rawType {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            // ProRAW at its default (balanced) prioritisation merges frames of its own choosing in low light: an ISO
            // 2500 1/125 s shot by hand came out of the DNG as ISO 800 1/44 s with BaselineExposure +1. A manual
            // exposure (ISO and shutter by hand, or Exposure != 0) asks for speed, so the raw is the exposure set.
            // AE LOCK too, at Exposure 0 as well: a merged capture would override the held exposure, and the shot is
            // matched to the viewfinder as a manual one.
            if biasEv != nil, AVCapturePhotoOutput.isAppleProRAWPixelFormat(rawType) {
                settings.photoQualityPrioritization = .balanced
            } else if held || manualEv != nil || (self.exposureLocked && flash == .off), AVCapturePhotoOutput.isAppleProRAWPixelFormat(rawType) {
                settings.photoQualityPrioritization = .speed
                usedSpeed = true
            }
        } else if jpeg {
            // A lens without RAW: the phone's own processed photo, as HEIF where offered (less compression damage
            // than its JPEG at the same size; decoded through ImageIO, colour managed, so P3 stays P3), else JPEG
            // (our own JPEG reader, as Auto's).
            let codec: AVVideoCodecType = self.photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
            settings.photoQualityPrioritization = self.photoOutput.maxPhotoQualityPrioritization
        } else {
            if manualEv != nil { self.endManualExposure() }
            if biasEv != nil { self.endTargetBiasExposure(epoch: biasEpoch) }
            c.resume(throwing: Failure(message: "camera not ready"))
            return
        }
        settings.maxPhotoDimensions = (hiRes ? self.hiResPhotoDimensions : nil) ?? self.defaultPhotoDimensions
        if self.current?.hasFlash == true, self.photoOutput.supportedFlashModes.contains(.on) {
            settings.flashMode = flash == .on ? .on : .off
        }
        if #available(iOS 18.0, *), self.photoOutput.isShutterSoundSuppressionSupported {
            settings.isShutterSoundSuppressionEnabled = !shutterSound
        }
        // The photo's orientation: how the phone is held, level with the horizon, relative to this sensor's
        // portrait mounting angle (avoids RotationCoordinator resetting to portrait on lens switches or tilt).
        let isFront = self.current?.isFront == true
        let angle = CGFloat(CameraOrientation.photoRotationAngle(
            portraitAngle: self.portraitCaptureAngle, deviceDegrees: deviceDegrees, isFront: isFront))
        if let connection = self.photoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = isFront && self.mirrorFront
            }
            Self.log.notice("capture orientation: device \(deviceDegrees)°, portrait \(self.portraitCaptureAngle)°, front \(isFront) -> angle \(Int(angle))°")
        }
        let iso = self.input?.device.iso ?? 0
        let rawDur = self.input?.device.exposureDuration.seconds ?? 0
        let exposureSeconds: Float = rawDur.isFinite && rawDur > 0 ? Float(rawDur) : 0
        // What the photo carries over AE's metering: a raw's manual exposure, ProRAW target bias, or a JPEG lens's AE bias.
        // A plain shot taken while a target-bias one is still in flight is exposed at that bias too (it stays on the
        // device until the last such shot is done): it carries what was measured, or it would come out that much darker.
        let biased = jpeg || self.proRawBiasCaptures > 0
        let compensation = manualEv ?? biasEv ?? (biased ? stateLock.withLock { state.compensationEv } : 0)
        let appliedDr = HighlightProtection.appliedDrEv(exposureEv: userExposureEv, actualCaptureEv: compensation,
                                                        requestedDrEv: requestedDrEv)
        let deviceBias = self.input?.device.exposureTargetBias ?? 0
        let prioLabel: String = switch settings.photoQualityPrioritization {
        case .speed: "speed"
        case .balanced: "balanced"
        case .quality: "quality"
        @unknown default: "\(settings.photoQualityPrioritization.rawValue)"
        }
        let manualStr = manualEv.map { String(format: "%.2f", $0) } ?? "nil"
        let biasStr = biasEv.map { String(format: "%.2f", $0) } ?? "nil"
        let shootMsg = String(
            format: "shoot: proRaw=%@ prio=%@ targetBias=%.2fEV iso=%.0f dur=%.5fs manualEv=%@ biasEv=%@ drEv=%.2f",
            self.photoOutput.isAppleProRAWEnabled ? "true" : "false", prioLabel,
            deviceBias, iso, exposureSeconds, manualStr, biasStr, appliedDr
        )
        Self.log.notice("\(shootMsg, privacy: .public)")
        let onLidar = self.standIn
        let delegate = PhotoDelegate(gps: gps, processed: jpeg || photo != nil, onShutter: onShutter) { [weak self] result in
            self?.queue.async {
                self?.captures[settings.uniqueID] = nil
                // A lens switch since this shot began reset the manual exposure (and counted it out): the next shot's
                // may be in force now, and this one must not end it.
                if manualEv != nil, let self, self.manualEpoch == epoch { self.endManualExposure() }
                if biasEv != nil, let self { self.endTargetBiasExposure(epoch: biasEpoch) }
            }
            switch result {
            case let .success(data):
                c.resume(returning: CaptureResult(dng: data, iso: iso, exposureSeconds: exposureSeconds,
                                                 compensationEv: compensation, drEv: appliedDr, lidar: onLidar,
                                                 usedTargetBias: biasEv != nil, usedSpeedPrioritization: usedSpeed))
            case let .failure(error): c.resume(throwing: error)
            }
        }
        self.captures[settings.uniqueID] = delegate
        self.photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    // MARK: - RAW series

    /**
     * One frame of a RAW timelapse: at the exposure the camera already holds (`setManualExposure`), with nothing set or let go
     * around it, no flash and no sound where the law allows. The result says the ISO and time the frame was taken at.
     * [photo]: the phone's own finished photo in that codec instead of the raw.
     */
    func captureHeld(deviceDegrees: Int, photo: AVVideoCodecType? = nil) async throws -> CaptureResult {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                // Its exposure is counted from the series' start, not from AE's metering: no compensation is noted here.
                self.shoot(flash: .off, shutterSound: false, deviceDegrees: deviceDegrees, gps: nil, manualEv: nil, held: true,
                           photo: photo, hiRes: false, onShutter: {}, c)
            }
        }
    }

    /** Focus stays where it is for a whole series, or goes back to following the scene. */
    func holdFocus(_ hold: Bool) {
        queue.async {
            guard let device = self.input?.device else { return }
            guard hold else { return self.releaseFocusArea(of: device) }
            guard device.isFocusModeSupported(.locked), (try? device.lockForConfiguration()) != nil else { return }
            device.focusMode = .locked
            device.unlockForConfiguration()
        }
    }

    /** EV the scene meters over (+) or under (-) the camera's own aim at the exposure it holds now; nil before it is open. */
    var meteredOffset: Double? { activeDevice.map { Double($0.exposureTargetOffset) } }

    /** Focus or exposure is still moving. */
    var isSettling: Bool { activeDevice.map { $0.isAdjustingFocus || $0.isAdjustingExposure || $0.isAdjustingWhiteBalance } ?? false }

    /** True the first time only; used on the camera queue. */
    private final class Once: @unchecked Sendable {
        private var done = false
        func first() -> Bool {
            if done { return false }
            done = true
            return true
        }
    }

    /** One still: the DNG data (or, [processed], the JPEG of a lens without RAW), or why it failed. */
    private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate, AVCapturePhotoFileDataRepresentationCustomizer {
        private let gps: [String: Any]?
        private let processed: Bool
        private let onShutter: @Sendable () -> Void
        private let done: (Result<Data, Error>) -> Void
        private var data: Data?

        init(gps: [String: Any]?, processed: Bool = false, onShutter: @escaping @Sendable () -> Void,
             done: @escaping (Result<Data, Error>) -> Void) {
            self.gps = gps
            self.processed = processed
            self.onShutter = onShutter
            self.done = done
        }

        /** Geotagging: the photo's own metadata plus the GPS dictionary. */
        func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
            guard let gps else { return nil }
            var metadata = photo.metadata
            metadata[kCGImagePropertyGPSDictionary as String] = gps
            return metadata
        }

        func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
            onShutter()
        }

        /**
         * AVFoundation calls this on its own callback queue, not the camera queue (`capturePhoto` is only started there),
         * so the DNG encode in fileDataRepresentation never holds up focus, exposure or session configuration; only its
         * time is logged (Console, category RawBoyCamera), to see the 48 MP cost.
         */
        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            if photo.isRawPhoto || processed {
                let start = CFAbsoluteTimeGetCurrent()
                data = gps == nil ? photo.fileDataRepresentation() : photo.fileDataRepresentation(with: self)
                let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                let size = data?.count ?? 0
                CameraController.log.notice("fileDataRepresentation: \(ms) ms, \(size / 1_000_000) MB, raw \(photo.isRawPhoto), geotag \(self.gps != nil)")
            }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                         error: Error?) {
            if let error {
                done(.failure(error))
            } else if let data {
                done(.success(data))
            } else {
                done(.failure(Failure(message: "no raw data")))
            }
        }
    }

    // ---- Multi-frame Bayer RAW bracket capture & streaming merge (T2.3) ----

    /** Longest exposure inside one bracket chunk of a Night shot (Stop and heat are only met between chunks). */
    nonisolated static let maxNightChunkSeconds = 3.0

    /**
     * How long a chunk may take before it is given up: its exposures, a few seconds a frame to process, and a margin. A
     * missing `didFinishCaptureFor` otherwise holds the photo output (`activeBayerBurst`) and the shutter for good.
     */
    nonisolated static func chunkTimeoutSeconds(_ chunk: [BurstFrameSpec]) -> Double {
        chunk.reduce(0.0) { $0 + Double($1.exposureNs) / 1e9 + 3.0 } + 10.0
    }

    /** True on `queue` while `captureBayerBurst` owns the photo output. */
    private var activeBayerBurst = false
    /** Active chunk delegate for `captureBayerBurst`; kept on `queue` until the bracket completes. */
    private var activeBayerBurstDelegate: BayerBurstChunkDelegate?

    /**
     * Captures a multi-frame Bayer RAW burst using `AVCapturePhotoBracketSettings`, streaming each frame immediately
     * into `BurstMerger` so only the reference DNG and active accumulator stay resident, then writes a merged 16-bit
     * CFA DNG via `MergedDngWriter`.
     *
     * Dynamically queries `maxBracketedCapturePhotoCount` (chunking larger bursts and falling back to a single shot
     * when `< 2`), supports optional underexposed tail frames (`tailEvOffsets`, e.g. `[-2, -2]`), stops cleanly on
     * cancellation / `shouldStop` / session interruption returning frames captured so far, and always restores ProRAW
     * and exposure state on exit.
     */
    func captureBayerBurst(
        baseFrames: Int,
        night: NightRequest? = nil,
        tailEvOffsets: [Float] = [],
        extendHighlights: Bool = false,
        shutterSound: Bool,
        deviceDegrees: Int = 0,
        gps: [String: Any]? = nil,
        exposureEv: Float = 0,
        drEv: Float = 0,
        trackedSubject: BurstSubjectSeedBox? = nil,
        motion: BurstMotionSource? = nil,
        shouldStop: @escaping @Sendable () -> Bool = { false },
        onShutter: @escaping @Sendable () -> Void,
        onProgress: @escaping @Sendable (_ received: Int, _ total: Int) -> Void = { _, _ in },
        onMerging: @escaping @Sendable () -> Void = {}
    ) async throws -> BayerBurstResult {
        struct BurstSetup {
            let front: Bool
            let bayerType: OSType
            let plan: BurstCapturePlan
            let requestedFrames: Int
            let ois: Bool
            let meteredGain: Double
            let lidar: Bool
            let restoreProRaw: Bool
            let prevDims: CMVideoDimensions
            let prevExposureMode: AVCaptureDevice.ExposureMode
            let prevDuration: CMTime
            let prevIso: Float
            let hadHand: Bool
            let hadExposureLock: Bool
            /** Focal length in raw pixels, to turn the gyroscope's rate into a frame's smear. */
            let focalPx: Double
        }

        let setup: BurstSetup = try await withCheckedThrowingContinuation { c in
            queue.async {
                #if DEBUG
                guard self.activeBurstProbe == nil else {
                    c.resume(throwing: Failure(message: "burst probe in progress"))
                    return
                }
                #endif
                guard self.session.isRunning, !self.videoFormat, self.photoOutputAttached,
                      self.photoOutput.connection(with: .video)?.isActive == true,
                      self.captures.isEmpty, !self.activeBayerBurst,
                      let device = self.input?.device else {
                    c.resume(throwing: Failure(message: "camera not ready for burst"))
                    return
                }
                let prevProRaw = self.photoOutput.isAppleProRAWEnabled
                let prevDims = self.photoOutput.maxPhotoDimensions
                if prevProRaw {
                    self.session.beginConfiguration()
                    self.photoOutput.isAppleProRAWEnabled = false
                    self.session.commitConfiguration()
                }
                guard let bayerType = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                    AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                }) else {
                    if prevProRaw {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = true
                        self.photoOutput.maxPhotoDimensions = prevDims
                        self.session.commitConfiguration()
                    }
                    c.resume(throwing: Failure(message: "no Bayer RAW format on this lens"))
                    return
                }

                // Orient photo connection once for the whole burst (same rule as `shoot`).
                let isFront = self.current?.isFront == true
                let angle = CGFloat(CameraOrientation.photoRotationAngle(
                    portraitAngle: self.portraitCaptureAngle, deviceDegrees: deviceDegrees, isFront: isFront))
                if let connection = self.photoOutput.connection(with: .video),
                   connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                    if connection.isVideoMirroringSupported {
                        connection.automaticallyAdjustsVideoMirroring = false
                        connection.isVideoMirrored = isFront && self.mirrorFront
                    }
                }

                let fmt = device.activeFormat
                let minDurNs = Int64(max(1.0, (fmt.minExposureDuration.seconds * 1e9).rounded()))
                let maxDurNs = Int64(max(Double(minDurNs), (fmt.maxExposureDuration.seconds * 1e9).rounded()))
                let limits = BurstExposureLimits(
                    minIso: fmt.minISO,
                    maxIso: fmt.maxISO,
                    minDurationNs: minDurNs,
                    maxDurationNs: maxDurNs
                )
                let curDurSec = device.exposureDuration.seconds
                let meteredDurNs = Int64(max(Double(minDurNs), ((curDurSec.isFinite && curDurSec > 0 ? curDurSec : 1.0 / 60.0) * 1e9).rounded()))
                let meteredIso = device.iso
                let meteredGain = Double(meteredDurNs) / 1e9 * Double(meteredIso)
                let targetEv = HighlightProtection.captureTargetEv(exposureEv: exposureEv, drEv: drEv)
                let effectiveBaseEv: Float = (self.hand != nil || self.exposureLocked) ? 0 : targetEv
                let effectiveTailOffsets: [Float] = extendHighlights ? tailEvOffsets : []
                let maxBracket = self.photoOutput.maxBracketedCapturePhotoCount
                // Night: the same light per frame over a longer exposure at a lower ISO, by how the phone is held.
                // ISO and shutter by hand win: the frames are then the user's, only more of them.
                let nightPlan: NightPlan? = self.hand == nil
                    ? night.flatMap {
                        NightPlan.make(mode: $0.mode, state: $0.state, meteredDurationNs: meteredDurNs,
                                       meteredIso: meteredIso, limits: limits, baseFrames: baseFrames)
                    } : nil
                #if DEBUG
                if let nightPlan {
                    NSLog("RawBoy night plan: %d frames x %.3f s ISO %.0f (metered %.3f s ISO %.0f)",
                          nightPlan.frames, Double(nightPlan.frameDurationNs) / 1e9, nightPlan.iso,
                          Double(meteredDurNs) / 1e9, meteredIso)
                }
                #endif
                // Shaky hands (gyroscope): shorter frames, more of them, same light. Auto exposure only. On a Night
                // shot it works on Night's frames, so a hand shakier than the hold said still shortens them.
                let focalPx = MotionLog.focalPx(
                    widthPx: Int(self.photoOutput.maxPhotoDimensions.width),
                    fieldOfViewDegrees: Double(fmt.videoFieldOfView))
                var planBaseFrames = baseFrames
                var planDurNs = nightPlan?.frameDurationNs ?? meteredDurNs
                var planIso = nightPlan?.iso ?? meteredIso
                let advisedDurNs = planDurNs
                let advisedIso = planIso
                if self.hand == nil, !self.exposureLocked, let motion,
                   let advice = BurstMotionMeter.advice(
                       rate: motion.recentRate, focalPx: focalPx, meteredNs: advisedDurNs, meteredIso: advisedIso,
                       baseFrames: max(1, baseFrames), limits: limits,
                       maxDarkerEv: nightPlan == nil ? 0 : BurstMotionMeter.nightMaxDarkerEv,
                       maxFrames: nightPlan == nil ? BurstMotionMeter.maxFrames : BurstMotionMeter.nightMaxFrames) {
                    planBaseFrames = advice.baseFrames
                    planDurNs = advice.exposureNs
                    planIso = advice.iso
                    let msg = String(
                        format: "bayerBurst motion: rate=%.3f rad/s, 1/%.0f s ISO %.0f x%d -> 1/%.0f s ISO %.0f x%d",
                        motion.recentRate ?? 0, 1e9 / Double(advisedDurNs), advisedIso, baseFrames,
                        1e9 / Double(planDurNs), planIso, planBaseFrames)
                    Self.log.notice("\(msg, privacy: .public)")
                } else if let rate = motion?.recentRate {
                    Self.log.notice("bayerBurst motion: rate=\(String(format: "%.3f", rate), privacy: .public) rad/s, plan kept")
                }
                let plan = BurstCapturePlan.build(
                    baseFrames: planBaseFrames,
                    maxBracketCount: maxBracket,
                    meteredDurationNs: planDurNs,
                    meteredIso: planIso,
                    baseEv: effectiveBaseEv,
                    tailEvOffsets: effectiveTailOffsets,
                    maxChunkSeconds: nightPlan == nil ? .infinity : Self.maxNightChunkSeconds,
                    limits: limits
                )
                let ois = self.photoOutput.isLensStabilizationDuringBracketedCaptureSupported
                let requestedFrames = max(1, planBaseFrames) + effectiveTailOffsets.count
                self.activeBayerBurst = true
                c.resume(returning: BurstSetup(
                    front: isFront,
                    bayerType: bayerType,
                    plan: plan,
                    requestedFrames: requestedFrames,
                    ois: ois,
                    meteredGain: meteredGain,
                    lidar: self.standIn,
                    restoreProRaw: prevProRaw,
                    prevDims: prevDims,
                    prevExposureMode: device.exposureMode,
                    prevDuration: device.exposureDuration,
                    prevIso: device.iso,
                    hadHand: self.hand != nil,
                    hadExposureLock: self.exposureLocked,
                    focalPx: focalPx
                ))
            }
        }

        let restoreState: @Sendable () async -> Void = { [weak self] in
            guard let self else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                self.queue.async {
                    self.activeBayerBurstDelegate = nil
                    self.activeBayerBurst = false
                    if setup.restoreProRaw, self.photoOutputAttached, self.photoOutput.isAppleProRAWSupported {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = true
                        self.photoOutput.maxPhotoDimensions = setup.prevDims
                        self.session.commitConfiguration()
                    }
                    // Read live hand / exposureLocked state on `queue` (never stale setup flags) so mid-burst
                    // AE-lock releases or manual ISO/shutter edits are respected instead of overwritten.
                    if self.hand != nil {
                        self.applyManualExposure()
                    } else if let device = self.input?.device {
                        if self.exposureLocked {
                            let fmt = device.activeFormat
                            let dur = CMTimeClampToRange(
                                setup.prevDuration,
                                range: CMTimeRange(start: fmt.minExposureDuration, end: fmt.maxExposureDuration)
                            )
                            let iso = min(max(setup.prevIso, fmt.minISO), fmt.maxISO)
                            if device.isExposureModeSupported(.custom) {
                                // Setting it without the lock raises.
                                if (try? device.lockForConfiguration()) != nil {
                                    device.setExposureModeCustom(duration: dur, iso: iso)
                                    device.unlockForConfiguration()
                                }
                            }
                        } else {
                            let autoMode: AVCaptureDevice.ExposureMode =
                                (setup.prevExposureMode == .autoExpose || setup.prevExposureMode == .continuousAutoExposure)
                                ? setup.prevExposureMode
                                : .continuousAutoExposure
                            if device.exposureMode != autoMode, device.isExposureModeSupported(autoMode) {
                                if (try? device.lockForConfiguration()) != nil {
                                    device.exposureMode = autoMode
                                    device.unlockForConfiguration()
                                }
                            }
                        }
                    }
                    c.resume()
                }
            }
        }

        // Graceful single-shot fallback when the lens does not support bracketing (< 2 frames).
        if setup.plan.fallbackSingleShot {
            await restoreState()
            let single = try await captureDng(
                flash: .off,
                shutterSound: shutterSound,
                deviceDegrees: deviceDegrees,
                gps: gps,
                exposureEv: exposureEv,
                drEv: drEv,
                onShutter: onShutter
            )
            return BayerBurstResult(
                dng: single.dng,
                framesCaptured: 1,
                requestedFrames: setup.requestedFrames,
                effectiveFrames: 1,
                frameWeights: [],
                extraBaselineEv: 0,
                recoveredEv: 0,
                iso: single.iso,
                exposureSeconds: single.exposureSeconds,
                compensationEv: single.compensationEv,
                drEv: single.drEv,
                lidar: single.lidar,
                wasFallbackSingleShot: true,
                wasCancelledEarly: false
            )
        }

        let interruptedFlag = AtomicFlag()
        let interruptObs = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil
        ) { _ in
            interruptedFlag.set()
        }

        // A subject tracked at the shutter (and the setting on, which the caller checked) picks the reference frame by
        // the subject's sharpness and keeps its pixels over movers; nil leaves the plain streaming merge as it was.
        // Without a tracked subject the first frames are still held, so the steadiest one (pixels + gyroscope) is the
        // reference; a nil seed scores the whole frame and skips the subject blend.
        let trackedBurst = (trackedSubject ?? (motion != nil ? BurstSubjectSeedBox(nil) : nil)).map {
            BurstMergeSession.TrackedBurst(seed: $0, front: setup.front, availableMB: Self.procAvailableMemoryMB())
        }
        let mergeSession = BurstMergeSession(extendHighlights: extendHighlights, tracked: trackedBurst)
        #if DEBUG
        let dump = BurstFrameDump.begin(motionRate: motion?.recentRate)
        #endif
        let totalPlanned = setup.plan.totalFrames
        var wasCancelledEarly = false
        var fatalError: Error?

        for (chunkIdx, chunk) in setup.plan.chunks.enumerated() {
            if chunkIdx > 0 && (mergeSession.cannotMerge || shouldStop() || Task.isCancelled || interruptedFlag.isSet) {
                if !mergeSession.cannotMerge { wasCancelledEarly = true }
                break
            }
            do {
                try await runBayerBracketChunk(
                    bayerType: setup.bayerType,
                    chunk: chunk,
                    ois: setup.ois,
                    shutterSound: shutterSound,
                    isFirstChunk: chunkIdx == 0,
                    gps: gps,
                    mergeSession: mergeSession,
                    totalPlanned: totalPlanned,
                    motion: motion,
                    focalPx: setup.focalPx,
                    onShutter: onShutter,
                    onProgress: onProgress
                )
            } catch {
                if mergeSession.framesCaptured > 0 {
                    Self.log.notice("bayerBurst chunk \(chunkIdx) stopped early (\(mergeSession.framesCaptured)/\(totalPlanned) frames): \(error.localizedDescription, privacy: .public)")
                    wasCancelledEarly = true
                    break
                } else {
                    fatalError = error
                    break
                }
            }
            if mergeSession.cannotMerge {
                break
            }
            if shouldStop() || Task.isCancelled || interruptedFlag.isSet {
                if mergeSession.framesCaptured < totalPlanned {
                    wasCancelledEarly = true
                }
                break
            }
        }

        NotificationCenter.default.removeObserver(interruptObs)
        await restoreState()

        if let fatalError {
            mergeSession.abort()
            throw fatalError
        }

        onMerging()
        let fellBackToSingle = mergeSession.cannotMerge
        let finished = try await mergeSession.finished()
        #if DEBUG
        dump?.finish(framesRequested: setup.requestedFrames)
        #endif
        let baseSpec = setup.plan.baseExposure
        let manualOrLocked = setup.hadHand || setup.hadExposureLock
        let compEv = manualOrLocked
            ? 0
            : ExposureProgram.capturedEv(exposureNs: baseSpec.exposureNs, iso: baseSpec.iso, meteredGain: setup.meteredGain)
        let appliedDr = BurstCapturePlan.appliedDrEv(
            exposureEv: exposureEv,
            actualCaptureEv: compEv,
            requestedDrEv: drEv,
            manualOrLocked: manualOrLocked
        )

        let weightStr = finished.weights.map { String(format: "%.2f", $0) }.joined(separator: ",")
        let logMsg = String(
            format: "bayerBurst done: %d/%d frames eff=%.2f drEv=%.2f extraEv=%.2f weights=[%@] fallback=%@ cancelled=%@ avail=%.0fMB",
            finished.framesCaptured, totalPlanned, finished.effectiveFrames, appliedDr, finished.extraBaselineEv,
            weightStr, fellBackToSingle ? "true" : "false", wasCancelledEarly ? "true" : "false",
            Self.procAvailableMemoryMB()
        )
        Self.log.notice("\(logMsg, privacy: .public)")

        return BayerBurstResult(
            dng: finished.dng,
            framesCaptured: finished.framesCaptured,
            requestedFrames: setup.requestedFrames,
            effectiveFrames: finished.effectiveFrames,
            frameWeights: finished.weights,
            extraBaselineEv: finished.extraBaselineEv,
            recoveredEv: finished.recoveredEv,
            iso: baseSpec.iso,
            exposureSeconds: Float(Double(baseSpec.exposureNs) / 1e9),
            compensationEv: compEv,
            drEv: appliedDr,
            lidar: setup.lidar,
            wasFallbackSingleShot: fellBackToSingle,
            wasCancelledEarly: wasCancelledEarly
        )
    }

    private func runBayerBracketChunk(
        bayerType: OSType,
        chunk: [BurstFrameSpec],
        ois: Bool,
        shutterSound: Bool,
        isFirstChunk: Bool,
        gps: [String: Any]?,
        mergeSession: BurstMergeSession,
        totalPlanned: Int,
        motion: BurstMotionSource?,
        focalPx: Double,
        onShutter: @escaping @Sendable () -> Void,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.session.isRunning, self.photoOutput.connection(with: .video)?.isActive == true else {
                    c.resume(throwing: Failure(message: "camera session inactive"))
                    return
                }
let gate = ChunkGate()
                let bracketed = chunk.map { spec in
                    AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                        exposureDuration: CMTime(value: spec.exposureNs, timescale: 1_000_000_000),
                        iso: spec.iso
                    )
                }
                let settings = AVCapturePhotoBracketSettings(
                    rawPixelFormatType: bayerType, processedFormat: nil, bracketedSettings: bracketed
                )
                settings.isLensStabilizationEnabled = ois
                if #available(iOS 18.0, *), self.photoOutput.isShutterSoundSuppressionSupported {
                    settings.isShutterSoundSuppressionEnabled = !shutterSound
                }
                let delegate = BayerBurstChunkDelegate(
                    chunk: chunk,
                    gps: gps,
                    isFirstChunk: isFirstChunk,
                    mergeSession: mergeSession,
                    totalPlanned: totalPlanned,
                    gate: gate,
                    motion: motion,
                    focalPx: focalPx,
                    onShutter: onShutter,
                    onProgress: onProgress
                ) { [weak self] result in
                    // A chunk the watchdog gave up on may still report: once only.
                    guard gate.finish() else { return }
                    self?.queue.async { self?.activeBayerBurstDelegate = nil }
                    c.resume(with: result)
                }
                self.activeBayerBurstDelegate = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
                let limit = Self.chunkTimeoutSeconds(chunk)
                self.queue.asyncAfter(deadline: .now() + limit) { [weak self] in
                    // Given up: late frames are ignored (`abandon`), so nothing reaches a merge that has moved on.
                    guard gate.abandon() else { return }
                    Self.log.error("bayerBurst chunk timed out after \(Int(limit)) s")
                    self?.activeBayerBurstDelegate = nil
                    c.resume(throwing: Failure(message: "capture timed out"))
                }
            }
        }
    }

    /** One chunk's end, decided once: finished by the delegate, or given up by the watchdog. */
    private final class ChunkGate: @unchecked Sendable {
        private let lock = NSLock()
        private var ended = false
        private var gaveUp = false
        /** True the first time the delegate ends the chunk (and the watchdog hasn't). */
        func finish() -> Bool {
            lock.withLock {
                if ended { return false }
                ended = true
                return true
            }
        }
        /** True the first time, when the chunk hasn't ended: it is given up and its late frames are dropped. */
        func abandon() -> Bool {
            lock.withLock {
                if ended { return false }
                ended = true
                gaveUp = true
                return true
            }
        }
        var isAbandoned: Bool { lock.withLock { gaveUp } }
    }

    /** Thread-safe one-way boolean flag for session interruption checks during a multi-chunk burst. */
    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isSet: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }

    /**
     * Thread-safe streaming accumulator for one Bayer burst capture: keeps frame 0's reference DNG, streams every
     * frame's 16-bit Bayer pixels into `BurstMerger` immediately (using `CVPixelBuffer` zero-copy when verified
     * bit-identical to stage-1, else `MergedDngWriter.extractStage1`), and writes the merged CFA DNG on `finish()`.
     */
    private final class BurstMergeSession: @unchecked Sendable {
        private let lock = NSLock()
        private let extendHighlights: Bool
        private var refDng: Data?
        private var width = 0
        private var height = 0
        private var canStreamPixelBuffer = false
        private var merger: BurstMerger?
        private var capturedCount = 0
        /** Frames left out for a gyroscope smear (see `BurstFrameFilter`); they still count as received. */
        private var rejectedCount = 0
        /** The chosen reference's gyroscope smear, the yardstick for leaving later frames out; nil = unknown. */
        private var referenceBlurPx: Double?
        private var fellBackToSingle = false
        private var ingestError: Error?

        /**
         * Subject-aware merge, set only when a subject was tracked at the shutter; nil =
         * every line below the `tracked` checks is skipped and the plain streaming path runs unchanged.
         */
        struct TrackedBurst: @unchecked Sendable {
            let seed: BurstSubjectSeedBox
            let front: Bool
            let availableMB: Double
        }
        private struct TrackedMeta {
            let layout: BurstSubject.Layout
            let noiseScale: Float
            let noiseOffset: Float
            let orientation: Int
        }
        private let tracked: TrackedBurst?
        /** The first frames, held until the reference is chosen; nil once chosen (or when not tracking). */
        private var window: BurstReferenceWindow?
        private var trackedMeta: TrackedMeta?
        /** The chosen reference's plane and the subject's place when it arrived, kept for the subject blend. */
        private var protection: (pixels: [UInt16], seed: BurstSubject.Seed?)?

        init(extendHighlights: Bool, tracked: TrackedBurst? = nil) {
            self.extendHighlights = extendHighlights
            self.tracked = tracked
        }

        var framesCaptured: Int { lock.withLock { capturedCount + rejectedCount } }
        var cannotMerge: Bool { lock.withLock { fellBackToSingle } }

        func ingest(
            photo: AVCapturePhoto,
            gain: Double,
            gps: [String: Any]?,
            customizer: AVCapturePhotoFileDataRepresentationCustomizer,
            blurPx: Double? = nil
        ) -> Int {
            if let tracked, lock.withLock({ refDng == nil || window != nil }) {
                return ingestTracked(photo: photo, gain: gain, gps: gps, customizer: customizer, tracked: tracked, blurPx: blurPx)
            }
            return autoreleasepool {
                lock.lock()
                let isRef = (refDng == nil)
                let streamPB = canStreamPixelBuffer
                let expectedW = width
                let expectedH = height
                let activeMerger = merger
                lock.unlock()

                if isRef {
                    guard let dngData = (gps == nil ? photo.fileDataRepresentation() : photo.fileDataRepresentation(with: customizer)) else {
                        lock.withLock { if ingestError == nil { ingestError = Failure(message: "reference frame has no DNG data") } }
                        return framesCaptured
                    }
                    do {
                        let s1 = try MergedDngWriter.extractStage1(from: dngData)
                        guard let m = BurstMerger(
                            width: s1.width,
                            height: s1.height,
                            black: s1.black,
                            white: s1.white,
                            noiseScale: s1.noiseScale,
                            noiseOffset: s1.noiseOffset,
                            levelsKnown: true,
                            extendHighlights: extendHighlights
                        ) else {
                            throw Failure(message: "failed to create BurstMerger")
                        }
                        m.setColor(cfa: s1.cfa, neutral: s1.asShotNeutral)
                        let idx = m.addFrame(samples: s1.pixels, gain: gain)
                        if idx >= 0 { m.setGain(frame: idx, gain: gain) }

                        let pbMatches = Self.pixelBufferMatchesStage1(photo.pixelBuffer, stage1: s1)
                        return lock.withLock {
                            refDng = dngData
                            width = s1.width
                            height = s1.height
                            canStreamPixelBuffer = pbMatches
                            merger = m
                            capturedCount = 1
                            return capturedCount
                        }
                    } catch {
                        // Keep frame 0's raw DNG and save it as a single shot rather than losing the photo when
                        // stage-1 validation rejects an unsupported DNG layout or merger allocation fails.
                        CameraController.log.warning("bayerBurst reference cannot merge, keeping single shot: \(error.localizedDescription, privacy: .public)")
                        return lock.withLock {
                            refDng = dngData
                            merger = nil
                            capturedCount = 1
                            fellBackToSingle = true
                            return capturedCount
                        }
                    }
                }

                guard let activeMerger else { return framesCaptured }

                // A late frame the gyroscope saw smeared far more than the reference would only blur the merge.
                let skip: Bool = lock.withLock {
                    let drop = BurstFrameFilter.shouldReject(
                        blurPx: blurPx, referenceBlurPx: referenceBlurPx, kept: capturedCount)
                    if drop { rejectedCount += 1 }
                    return drop
                }
                if skip {
                    CameraController.log.notice("bayerBurst motion: frame left out, smear \(String(format: "%.1f", blurPx ?? 0), privacy: .public) px")
                    return framesCaptured
                }

                // Fast path: stream directly from CVPixelBuffer when frame 0 verified it bit-identical to stage-1.
                if streamPB, let pb = photo.pixelBuffer,
                   CVPixelBufferGetWidth(pb) == expectedW,
                   CVPixelBufferGetHeight(pb) == expectedH,
                   CVPixelBufferGetBytesPerRow(pb) >= expectedW * 2 {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                    if let base = CVPixelBufferGetBaseAddress(pb) {
                        let rowStride = CVPixelBufferGetBytesPerRow(pb)
                        let idx = activeMerger.addFrame(bytes: base, rowStride: rowStride, gain: gain)
                        if idx >= 0 {
                            activeMerger.setGain(frame: idx, gain: gain)
                            return lock.withLock {
                                capturedCount += 1
                                return capturedCount
                            }
                        }
                    }
                }

                // Defensive fallback: extract stage-1 Bayer pixels from the frame's DNG bytes.
                guard let frameDng = photo.fileDataRepresentation() else { return framesCaptured }
                do {
                    let s1 = try MergedDngWriter.extractStage1(from: frameDng)
                    guard s1.width == expectedW, s1.height == expectedH else { return framesCaptured }
                    let idx = activeMerger.addFrame(samples: s1.pixels, gain: gain)
                    if idx >= 0 {
                        activeMerger.setGain(frame: idx, gain: gain)
                        return lock.withLock {
                            capturedCount += 1
                            return capturedCount
                        }
                    }
                } catch {
                    CameraController.log.warning("bayerBurst frame extract skipped: \(error.localizedDescription, privacy: .public)")
                }
                return framesCaptured
            }
        }

        /**
         * The tracked-subject path for the frames up to the reference choice: frame 0's DNG stays the template (every
         * frame of a bracket chunk is exposed alike), and the first `capacity` frames' Bayer planes are held until
         * `resolveWindow` hands the sharpest to the merger first. Returns the frames captured so far.
         */
        private func ingestTracked(
            photo: AVCapturePhoto,
            gain: Double,
            gps: [String: Any]?,
            customizer: AVCapturePhotoFileDataRepresentationCustomizer,
            tracked: TrackedBurst,
            blurPx: Double?
        ) -> Int {
            autoreleasepool {
                lock.lock()
                let isRef = (refDng == nil)
                let streamPB = canStreamPixelBuffer
                let expectedW = width
                let expectedH = height
                let held = window
                lock.unlock()

                if isRef {
                    guard let dngData = (gps == nil ? photo.fileDataRepresentation() : photo.fileDataRepresentation(with: customizer)) else {
                        lock.withLock { if ingestError == nil { ingestError = Failure(message: "reference frame has no DNG data") } }
                        return framesCaptured
                    }
                    do {
                        let s1 = try MergedDngWriter.extractStage1(from: dngData)
                        let pbMatches = Self.pixelBufferMatchesStage1(photo.pixelBuffer, stage1: s1)
                        let layout = BurstSubject.Layout(
                            width: s1.width, height: s1.height, black: s1.black, white: s1.white, cfa: s1.cfa,
                            neutral: s1.asShotNeutral)
                        let capacity = BurstSubject.windowSize(
                            width: s1.width, height: s1.height, availableMB: tracked.availableMB)
                        if capacity < 2 {
                            // No room to hold frames: stream from frame 0 as the plain path does.
                            guard let m = BurstMerger(
                                width: s1.width, height: s1.height, black: s1.black, white: s1.white,
                                noiseScale: s1.noiseScale, noiseOffset: s1.noiseOffset, levelsKnown: true,
                                extendHighlights: extendHighlights
                            ) else {
                                throw Failure(message: "failed to create BurstMerger")
                            }
                            m.setColor(cfa: s1.cfa, neutral: s1.asShotNeutral)
                            let idx = m.addFrame(samples: s1.pixels, gain: gain)
                            if idx >= 0 { m.setGain(frame: idx, gain: gain) }
                            CameraController.log.notice("bayerBurst tracked: no room for a reference window (\(Int(tracked.availableMB), privacy: .public) MB free), frame 0 is the reference")
                            return lock.withLock {
                                refDng = dngData
                                width = s1.width
                                height = s1.height
                                canStreamPixelBuffer = pbMatches
                                merger = m
                                capturedCount = 1
                                return capturedCount
                            }
                        }
                        let win = BurstReferenceWindow(capacity: capacity, layout: layout, front: tracked.front)
                        win.add(pixels: s1.pixels, gain: gain, seed: tracked.seed.seed, blurPx: blurPx)
                        let orientationTag = (photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue ?? 1
                        return lock.withLock {
                            refDng = dngData
                            width = s1.width
                            height = s1.height
                            canStreamPixelBuffer = pbMatches
                            window = win
                            trackedMeta = TrackedMeta(
                                layout: layout, noiseScale: s1.noiseScale, noiseOffset: s1.noiseOffset,
                                orientation: (1...8).contains(orientationTag) ? orientationTag : 1)
                            capturedCount = 1
                            return capturedCount
                        }
                    } catch {
                        CameraController.log.warning("bayerBurst reference cannot merge, keeping single shot: \(error.localizedDescription, privacy: .public)")
                        return lock.withLock {
                            refDng = dngData
                            merger = nil
                            capturedCount = 1
                            fellBackToSingle = true
                            return capturedCount
                        }
                    }
                }

                guard let held, let pixels = Self.planePixels(of: photo, streamPixelBuffer: streamPB, width: expectedW, height: expectedH)
                else { return framesCaptured }
                held.add(pixels: pixels, gain: gain, seed: tracked.seed.seed, blurPx: blurPx)
                let n = lock.withLock {
                    capturedCount += 1
                    return capturedCount
                }
                if held.isFull { resolveWindow() }
                return n
            }
        }

        /** Chooses the reference among the held frames and hands them to a new merger, the chosen one first. */
        private func resolveWindow() {
            let (held, meta) = lock.withLock { (window, trackedMeta) }
            guard let held, let meta else { return }
            let started = Date()
            let resolved = held.resolve()
            ObjectFinder.record("burst window frames=\(resolved.frames.count) ms=\(Int(Date().timeIntervalSince(started) * 1000))")
            guard !resolved.frames.isEmpty,
                  let m = BurstMerger(
                    width: meta.layout.width, height: meta.layout.height, black: meta.layout.black,
                    white: meta.layout.white, noiseScale: meta.noiseScale, noiseOffset: meta.noiseOffset,
                    levelsKnown: true, extendHighlights: extendHighlights
                  ) else {
                lock.withLock {
                    window = nil
                    merger = nil
                    fellBackToSingle = true
                }
                return
            }
            m.setColor(cfa: meta.layout.cfa, neutral: meta.layout.neutral)
            for frame in resolved.frames {
                let idx = m.addFrame(samples: frame.pixels, gain: frame.gain)
                if idx >= 0 { m.setGain(frame: idx, gain: frame.gain) }
            }
            let scores = resolved.scores.map { String(format: "%.3g", $0) }.joined(separator: ",")
            CameraController.log.notice("bayerBurst tracked: reference \(resolved.chosen, privacy: .public) of \(resolved.scores.count, privacy: .public) scores=[\(scores, privacy: .public)] in \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public) ms")
            lock.withLock {
                merger = m
                window = nil
                referenceBlurPx = resolved.chosenBlurPx
                if let first = resolved.frames.first {
                    protection = (first.pixels, first.seed)
                }
            }
        }

        /** A frame's Bayer plane from the pixel buffer when frame 0 verified it equals the DNG's, else from the DNG. */
        private static func planePixels(of photo: AVCapturePhoto, streamPixelBuffer: Bool, width: Int, height: Int) -> [UInt16]? {
            if streamPixelBuffer, let pb = photo.pixelBuffer,
               CVPixelBufferGetWidth(pb) == width, CVPixelBufferGetHeight(pb) == height,
               CVPixelBufferGetBytesPerRow(pb) >= width * 2 {
                CVPixelBufferLockBaseAddress(pb, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let stride = CVPixelBufferGetBytesPerRow(pb)
                    return [UInt16](unsafeUninitializedCapacity: width * height) { buf, count in
                        for y in 0..<height {
                            memcpy(buf.baseAddress! + y * width, base + y * stride, width * 2)
                        }
                        count = width * height
                    }
                }
            }
            guard let dng = photo.fileDataRepresentation(), let s1 = try? MergedDngWriter.extractStage1(from: dng),
                  s1.width == width, s1.height == height else { return nil }
            return s1.pixels
        }

        /**
         * The merged plane with the reference's pixels put back over the tracked subject where it moved
         * (`BurstSubject.protect`), or nil when nothing applies: no reference kept, a highlight extension changed the
         * levels, no subject place, or nothing moved.
         */
        private func subjectProtected(merged: UnsafePointer<UInt16>,
                                      levels: BurstMerger.OutputLevels) -> (pixels: [UInt16], blended: Double)? {
            let (prot, meta) = lock.withLock { (protection, trackedMeta) }
            guard let tracked, let prot, let meta,
                  let seed = prot.seed ?? tracked.seed.seed else { return nil }
            let started = Date()
            guard let made = BurstSubjectMask.make(
                reference: prot.pixels, layout: meta.layout, seed: seed, front: tracked.front,
                orientation: meta.orientation) else {
                CameraController.log.notice("bayerBurst tracked: no subject mask, merge kept as is")
                ObjectFinder.record("burst mask none")
                return nil
            }
            let result = prot.pixels.withUnsafeBufferPointer {
                BurstSubject.protect(
                    merged: merged, reference: $0, layout: meta.layout, noiseScale: meta.noiseScale,
                    noiseOffset: meta.noiseOffset, mask: made.mask,
                    output: BurstSubject.Output(
                        black: levels.black, white: levels.white, extraBaselineEv: levels.extraBaselineEv))
            }
            CameraController.log.notice("bayerBurst tracked: subject \(made.kind.rawValue, privacy: .public) mask coverage=\(String(format: "%.3f", made.mask.coverage), privacy: .public) blended=\(String(format: "%.4f", result.blended), privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000), privacy: .public) ms")
            ObjectFinder.record("burst mask kind=\(made.kind.rawValue) coverage=\(String(format: "%.3f", made.mask.coverage)) blended=\(String(format: "%.4f", result.blended))")
            return result.blended > 0 ? result : nil
        }

        struct Finished {
            let dng: Data
            let framesCaptured: Int
            let effectiveFrames: Float
            let weights: [Float]
            let extraBaselineEv: Float
            var recoveredEv: Float = 0
        }

        private static let finishQueue = DispatchQueue(label: "app.rawboy.camera.burstFinish", qos: .userInitiated)

        /** `finish` off the Swift concurrency pool: a Vision mask and a full-plane blend would hold one of its threads. */
        func finished() async throws -> Finished {
            try await withCheckedThrowingContinuation { c in
                Self.finishQueue.async { c.resume(with: Result { try self.finish() }) }
            }
        }

        private func finish() throws -> Finished {
            // The burst ended before the window filled: choose among what came.
            if tracked != nil { resolveWindow() }
            let (ref, m, count, w, h, err) = lock.withLock {
                (refDng, merger, capturedCount, width, height, ingestError)
            }
            defer {
                m?.close()
                lock.withLock {
                    merger = nil
                    refDng = nil
                    window = nil
                    protection = nil
                }
            }
            guard let ref, count >= 1 else {
                throw err ?? Failure(message: "no Bayer frames captured")
            }
            if count == 1 || m == nil {
                return Finished(dng: ref, framesCaptured: 1, effectiveFrames: 1, weights: [], extraBaselineEv: 0)
            }
            guard let m, let ptr = m.finishPointer() else {
                return Finished(dng: ref, framesCaptured: 1, effectiveFrames: 1, weights: [], extraBaselineEv: 0)
            }
            let levels = m.outputLevels()
            let weights = m.frameWeights()
            var eff = max(1, m.effectiveFrames)
            let extended = levels.extraBaselineEv > 0
            // Tracking off (or nothing moved): nil, and the merged plane is written as it is.
            let patched = tracked == nil ? nil : subjectProtected(merged: ptr, levels: levels)
            if let patched { eff = BurstSubject.effectiveFrames(eff, blended: patched.blended) }
            func write(_ pixels: UnsafePointer<UInt16>) throws -> Data {
                try MergedDngWriter.writeMergedCfa(
                    referenceDng: ref,
                    pixels: pixels,
                    width: w,
                    height: h,
                    black: extended ? levels.black : nil,
                    white: extended ? levels.white : 0,
                    extraBaselineEv: levels.extraBaselineEv,
                    effectiveFrames: eff
                )
            }
            let mergedDng = try patched.map { try $0.pixels.withUnsafeBufferPointer { try write($0.baseAddress!) } } ?? write(ptr)
            return Finished(
                dng: mergedDng,
                framesCaptured: count,
                effectiveFrames: eff,
                weights: weights,
                extraBaselineEv: levels.extraBaselineEv,
                recoveredEv: m.recoveredEv
            )
        }

        func abort() {
            lock.withLock {
                merger?.close()
                merger = nil
                refDng = nil
                window = nil
                protection = nil
            }
        }

        /** Verifies that `CVPixelBuffer` has identical dimensions, 16-bit Bayer layout, and sample values to stage-1. */
        private static func pixelBufferMatchesStage1(_ pb: CVPixelBuffer?, stage1: MergedDngWriter.Stage1) -> Bool {
            guard let pb else { return false }
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            let is14Bayer = fmt == kCVPixelFormatType_14Bayer_GRBG
                || fmt == kCVPixelFormatType_14Bayer_RGGB
                || fmt == kCVPixelFormatType_14Bayer_BGGR
                || fmt == kCVPixelFormatType_14Bayer_GBRG
            guard is14Bayer,
                  CVPixelBufferGetWidth(pb) == stage1.width,
                  CVPixelBufferGetHeight(pb) == stage1.height,
                  CVPixelBufferGetBytesPerRow(pb) >= stage1.width * 2 else {
                return false
            }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return false }
            let rowBytes = CVPixelBufferGetBytesPerRow(pb)
            let stepY = max(1, stage1.height / 4)
            let stepX = max(1, stage1.width / 4)
            for yi in 0..<4 {
                let y = min(stage1.height - 1, yi * stepY + stepY / 2)
                let rowPtr = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt16.self)
                for xi in 0..<4 {
                    let x = min(stage1.width - 1, xi * stepX + stepX / 2)
                    if rowPtr[x] != stage1.pixels[y * stage1.width + x] {
                        return false
                    }
                }
            }
            return true
        }
    }

    /** Streams one bracket chunk's `AVCapturePhoto` callbacks directly into `BurstMergeSession`. */
    private final class BayerBurstChunkDelegate: NSObject, AVCapturePhotoCaptureDelegate, AVCapturePhotoFileDataRepresentationCustomizer {
        private let chunk: [BurstFrameSpec]
        private let gps: [String: Any]?
        private let isFirstChunk: Bool
        private let mergeSession: BurstMergeSession
        private let totalPlanned: Int
        private let gate: ChunkGate
        private let motion: BurstMotionSource?
        private let focalPx: Double
        private let onShutter: @Sendable () -> Void
        private let onProgress: @Sendable (Int, Int) -> Void
        private let done: (Result<Void, Error>) -> Void
        private var shutterFired = false
        private var slotIndex = 0

        init(
            chunk: [BurstFrameSpec],
            gps: [String: Any]?,
            isFirstChunk: Bool,
            mergeSession: BurstMergeSession,
            totalPlanned: Int,
            gate: ChunkGate,
            motion: BurstMotionSource?,
            focalPx: Double,
            onShutter: @escaping @Sendable () -> Void,
            onProgress: @escaping @Sendable (Int, Int) -> Void,
            done: @escaping (Result<Void, Error>) -> Void
        ) {
            self.gate = gate
            self.chunk = chunk
            self.gps = gps
            self.isFirstChunk = isFirstChunk
            self.mergeSession = mergeSession
            self.totalPlanned = totalPlanned
            self.motion = motion
            self.focalPx = focalPx
            self.onShutter = onShutter
            self.onProgress = onProgress
            self.done = done
        }

        func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
            guard let gps else { return nil }
            var metadata = photo.metadata
            metadata[kCGImagePropertyGPSDictionary as String] = gps
            return metadata
        }

        func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
            if isFirstChunk && !shutterFired {
                shutterFired = true
                onShutter()
            }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            let idx = slotIndex
            slotIndex += 1
            guard error == nil, photo.isRawPhoto, !gate.isAbandoned else { return }
            let slot = max(0, min(photo.photoCount - 1, chunk.count - 1))
            let fallbackSpec = (photo.photoCount >= 1 ? chunk[slot] : (idx < chunk.count ? chunk[idx] : chunk.last!))
            let gain = Self.actualGain(from: photo, fallback: fallbackSpec.gain)
            let blurPx = frameBlurPx(photo, fallback: fallbackSpec)
            #if DEBUG
            BurstFrameDump.current?.add(photo: photo, gain: gain,
                                        exposureSeconds: Double(fallbackSpec.exposureNs) / 1e9, blurPx: blurPx)
            #endif
            let received = mergeSession.ingest(photo: photo, gain: gain, gps: gps, customizer: self, blurPx: blurPx)
            onProgress(received, totalPlanned)
        }

        /** The frame's smear in raw pixels from the gyroscope over its exposure; nil without motion data. */
        private func frameBlurPx(_ photo: AVCapturePhoto, fallback: BurstFrameSpec) -> Double? {
            guard let motion else { return nil }
            var exposure = Double(fallback.exposureNs) / 1e9
            if let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
               let t = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue, t.isFinite, t > 0 {
                exposure = t
            }
            let ts = photo.timestamp
            guard ts.isValid, ts.seconds.isFinite else { return nil }
            // `AVCapturePhoto.timestamp` marks the exposure start on the host clock, as CoreMotion's does.
            return motion.blurPx(ts.seconds, exposure, focalPx)
        }

        /** Actual exposure gain (t x ISO) from EXIF metadata, else `photo.bracketSettings`, else the planned fallback. */
        private static func actualGain(from photo: AVCapturePhoto, fallback: Double) -> Double {
            if let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
               let expTime = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
               expTime.isFinite, expTime > 0 {
                let isoVal: Double? =
                    (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
                    ?? (exif[kCGImagePropertyExifISOSpeedRatings as String] as? NSNumber)?.doubleValue
                if let iso = isoVal, iso.isFinite, iso > 0 {
                    return expTime * iso
                }
            }
            if let manual = photo.bracketSettings as? AVCaptureManualExposureBracketedStillImageSettings {
                let sec = manual.exposureDuration.seconds
                let iso = Double(manual.iso)
                if sec.isFinite, sec > 0, iso.isFinite, iso > 0 {
                    return sec * iso
                }
            }
            return fallback
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                         error: Error?) {
            if let error {
                done(.failure(error))
            } else {
                done(.success(()))
            }
        }
    }

    // ---- Chained Bayer RAW long-exposure stacking (T4.2 & T4.3) ----

    /** Active chunk delegate for `captureBayerLongExposure`; kept on `queue` until each chunk finishes. */
    private var activeLongExposureDelegate: LongExposureChunkDelegate?

    /**
     * Captures a chained Bayer RAW long exposure using `LongExposurePlan` and streams every frame immediately into
     * `LongExposureStacker` (`Average`, `SigmaClip`, `Lighten`, or `Triple`) with optional Bayer-safe 4-level pyramid
     * micro-shake alignment (`alignMicroShake`) and optional `-2 EV` static highlight tail frames (`highlightBracket`),
     * then writes a 16-bit CFA DNG via `MergedDngWriter`.
     */
    func captureBayerLongExposure(
        preset: LongExposurePreset,
        durationSeconds: Int,
        alignMicroShake: Bool = true,
        highlightBracket: Bool = false,
        shutterSound: Bool,
        deviceDegrees: Int = 0,
        gps: [String: Any]? = nil,
        exposureEv: Float = 0,
        drEv: Float = 0,
        singleFrame: Bool = false,
        shouldStop: @escaping @Sendable () -> Bool = { false },
        onShutter: @escaping @Sendable () -> Void,
        onProgress: @escaping @Sendable (_ received: Int, _ total: Int) -> Void = { _, _ in },
        onMerging: @escaping @Sendable () -> Void = {}
    ) async throws -> BayerLongExposureResult {
        struct LongExpSetup {
            let bayerType: OSType
            let plan: LongExposurePlan
            let ois: Bool
            let meteredGain: Double
            let lidar: Bool
            let restoreProRaw: Bool
            let prevDims: CMVideoDimensions
            let prevExposureMode: AVCaptureDevice.ExposureMode
            let prevDuration: CMTime
            let prevIso: Float
            let hadHand: Bool
            let hadExposureLock: Bool
        }

        let setup: LongExpSetup = try await withCheckedThrowingContinuation { c in
            queue.async {
                #if DEBUG
                guard self.activeBurstProbe == nil else {
                    c.resume(throwing: Failure(message: "burst probe in progress"))
                    return
                }
                #endif
                guard self.session.isRunning, !self.videoFormat, self.photoOutputAttached,
                      self.photoOutput.connection(with: .video)?.isActive == true,
                      self.captures.isEmpty, !self.activeBayerBurst,
                      let device = self.input?.device else {
                    c.resume(throwing: Failure(message: "camera not ready for long exposure"))
                    return
                }
                let prevProRaw = self.photoOutput.isAppleProRAWEnabled
                let prevDims = self.photoOutput.maxPhotoDimensions
                if prevProRaw {
                    self.session.beginConfiguration()
                    self.photoOutput.isAppleProRAWEnabled = false
                    self.session.commitConfiguration()
                }
                guard let bayerType = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                    AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                }) else {
                    if prevProRaw {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = true
                        self.photoOutput.maxPhotoDimensions = prevDims
                        self.session.commitConfiguration()
                    }
                    c.resume(throwing: Failure(message: "no Bayer RAW format on this lens"))
                    return
                }

                let isFront = self.current?.isFront == true
                let angle = CGFloat(CameraOrientation.photoRotationAngle(
                    portraitAngle: self.portraitCaptureAngle, deviceDegrees: deviceDegrees, isFront: isFront))
                if let connection = self.photoOutput.connection(with: .video),
                   connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                    if connection.isVideoMirroringSupported {
                        connection.automaticallyAdjustsVideoMirroring = false
                        connection.isVideoMirrored = isFront && self.mirrorFront
                    }
                }

                let fmt = device.activeFormat
                let minDurNs = Int64(max(1.0, (fmt.minExposureDuration.seconds * 1e9).rounded()))
                let maxDurNs = Int64(max(Double(minDurNs), (fmt.maxExposureDuration.seconds * 1e9).rounded()))
                let limits = BurstExposureLimits(
                    minIso: fmt.minISO,
                    maxIso: fmt.maxISO,
                    minDurationNs: minDurNs,
                    maxDurationNs: maxDurNs
                )
                let curDurSec = device.exposureDuration.seconds
                let meteredDurNs = Int64(max(Double(minDurNs), ((curDurSec.isFinite && curDurSec > 0 ? curDurSec : 1.0 / 60.0) * 1e9).rounded()))
                let meteredIso = device.iso
                let meteredGain = Double(meteredDurNs) / 1e9 * Double(meteredIso)
                let manualOrLocked = (self.hand != nil || self.exposureLocked)
                let maxBracket = self.photoOutput.maxBracketedCapturePhotoCount
                // DOUBLE mode: one frame exposed as a photo is (`captureBayerFrame`).
                let plan = singleFrame ? LongExposurePlan.single(
                    preset: preset,
                    meteredDurationNs: meteredDurNs,
                    meteredIso: meteredIso,
                    exposureEv: exposureEv,
                    manualOrLocked: manualOrLocked,
                    limits: limits
                ) : LongExposurePlan.build(
                    preset: preset,
                    durationSeconds: durationSeconds,
                    maxBracketCount: maxBracket,
                    meteredDurationNs: meteredDurNs,
                    meteredIso: meteredIso,
                    exposureEv: exposureEv,
                    drEv: drEv,
                    alignMicroShake: alignMicroShake,
                    highlightBracket: highlightBracket,
                    manualOrLocked: manualOrLocked,
                    limits: limits
                )
                let ois = self.photoOutput.isLensStabilizationDuringBracketedCaptureSupported
                self.activeBayerBurst = true
                c.resume(returning: LongExpSetup(
                    bayerType: bayerType,
                    plan: plan,
                    ois: ois,
                    meteredGain: meteredGain,
                    lidar: self.standIn,
                    restoreProRaw: prevProRaw,
                    prevDims: prevDims,
                    prevExposureMode: device.exposureMode,
                    prevDuration: device.exposureDuration,
                    prevIso: device.iso,
                    hadHand: self.hand != nil,
                    hadExposureLock: self.exposureLocked
                ))
            }
        }

        let restoreState: @Sendable () async -> Void = { [weak self] in
            guard let self else { return }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                self.queue.async {
                    self.activeLongExposureDelegate = nil
                    self.activeBayerBurst = false
                    if setup.restoreProRaw, self.photoOutputAttached, self.photoOutput.isAppleProRAWSupported {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = true
                        self.photoOutput.maxPhotoDimensions = setup.prevDims
                        self.session.commitConfiguration()
                    }
                    if self.hand != nil {
                        self.applyManualExposure()
                    } else if let device = self.input?.device {
                        if self.exposureLocked {
                            let fmt = device.activeFormat
                            let dur = CMTimeClampToRange(
                                setup.prevDuration,
                                range: CMTimeRange(start: fmt.minExposureDuration, end: fmt.maxExposureDuration)
                            )
                            let iso = min(max(setup.prevIso, fmt.minISO), fmt.maxISO)
                            if device.isExposureModeSupported(.custom) {
                                // Setting it without the lock raises.
                                if (try? device.lockForConfiguration()) != nil {
                                    device.setExposureModeCustom(duration: dur, iso: iso)
                                    device.unlockForConfiguration()
                                }
                            }
                        } else {
                            let autoMode: AVCaptureDevice.ExposureMode =
                                (setup.prevExposureMode == .autoExpose || setup.prevExposureMode == .continuousAutoExposure)
                                ? setup.prevExposureMode
                                : .continuousAutoExposure
                            if device.exposureMode != autoMode, device.isExposureModeSupported(autoMode) {
                                if (try? device.lockForConfiguration()) != nil {
                                    device.exposureMode = autoMode
                                    device.unlockForConfiguration()
                                }
                            }
                        }
                    }
                    c.resume()
                }
            }
        }

        let interruptedFlag = AtomicFlag()
        let interruptObs = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil
        ) { _ in
            interruptedFlag.set()
        }

        let availStartMB = Self.procAvailableMemoryMB()
        var minAvailMB = availStartMB
        // Gate memory-heavier modes on older/constrained iPhones: SigmaClip needs ~168 MB at 12 MP (vs ~48 MB for
        // Average), and -2 EV static highlight tail lazily adds ~72 MB. Fall back cleanly when headroom is tight.
        let requestedMode = LongExposureStacker.Mode(rawValue: setup.plan.preset.accumulation.rawValue) ?? .average
        let stackMode: LongExposureStacker.Mode
        if requestedMode == .sigmaClip && availStartMB > 0 && availStartMB < 450 {
            Self.log.notice("bayerLongExp low memory (\(Int(availStartMB)) MB): downgrading SigmaClip to Average")
            stackMode = .average
        } else {
            stackMode = requestedMode
        }
        let allowHighlightTail = !setup.plan.highlightTailSpecs.isEmpty && (availStartMB <= 0 || availStartMB >= 350)
        if !setup.plan.highlightTailSpecs.isEmpty && !allowHighlightTail {
            Self.log.notice("bayerLongExp low memory (\(Int(availStartMB)) MB): skipping -2 EV highlight tail")
        }
        let stackSession = LongExposureStackSession(
            mode: stackMode,
            alignMicroShake: setup.plan.alignMicroShake,
            extendHighlights: allowHighlightTail
        )
        let totalPlanned = setup.plan.targetFrames + (allowHighlightTail ? setup.plan.highlightTailSpecs.count : 0)
        let started = Date()
        var wasCancelledEarly = false
        var fatalError: Error?
        var chunkIdx = 0

        // Chain normal-exposure Bayer bracket chunks until target duration or frame count is reached.
        while true {
            if chunkIdx > 0 {
                if stackSession.cannotStack { break }
                if shouldStop() || Task.isCancelled || interruptedFlag.isSet {
                    wasCancelledEarly = true
                    break
                }
                if stackSession.normalFrames >= 2 && Date().timeIntervalSince(started) >= Double(setup.plan.durationSeconds) {
                    break
                }
            }
            let chunk = setup.plan.nextNormalChunk(capturedFrames: stackSession.normalFrames)
            if chunk.isEmpty { break }
            do {
                try await runLongExposureChunk(
                    bayerType: setup.bayerType,
                    chunk: chunk,
                    isHighlightChunk: false,
                    ois: setup.ois,
                    shutterSound: shutterSound,
                    isFirstChunk: chunkIdx == 0,
                    gps: gps,
                    stackSession: stackSession,
                    totalPlanned: totalPlanned,
                    onShutter: onShutter,
                    onProgress: onProgress
                )
            } catch {
                if stackSession.normalFrames > 0 {
                    Self.log.notice("bayerLongExp chunk \(chunkIdx) stopped early (\(stackSession.normalFrames) frames): \(error.localizedDescription, privacy: .public)")
                    wasCancelledEarly = true
                    break
                } else {
                    fatalError = error
                    break
                }
            }
            let curAvail = Self.procAvailableMemoryMB()
            if curAvail > 0 { minAvailMB = min(minAvailMB, curAvail) }
            chunkIdx += 1
        }

        // Optional -2 EV static highlight tail frames (T4.3) when not cancelled early and memory headroom allows.
        if fatalError == nil && !wasCancelledEarly && !stackSession.cannotStack
            && allowHighlightTail && stackSession.normalFrames >= 1
            && !shouldStop() && !Task.isCancelled && !interruptedFlag.isSet {
            do {
                try await runLongExposureChunk(
                    bayerType: setup.bayerType,
                    chunk: setup.plan.highlightTailSpecs,
                    isHighlightChunk: true,
                    ois: setup.ois,
                    shutterSound: false,
                    isFirstChunk: false,
                    gps: nil,
                    stackSession: stackSession,
                    totalPlanned: totalPlanned,
                    onShutter: {},
                    onProgress: onProgress
                )
            } catch {
                Self.log.notice("bayerLongExp highlight tail skipped: \(error.localizedDescription, privacy: .public)")
            }
        }

        NotificationCenter.default.removeObserver(interruptObs)
        await restoreState()

        if let fatalError {
            stackSession.abort()
            throw fatalError
        }

        onMerging()
        let fellBackToSingle = stackSession.cannotStack
        let finished = try stackSession.finish()
        let endAvail = Self.procAvailableMemoryMB()
        if endAvail > 0 { minAvailMB = min(minAvailMB, endAvail) }
        let spec = setup.plan.frameSpec
        let manualOrLocked = setup.hadHand || setup.hadExposureLock
        let compEv = manualOrLocked
            ? 0
            : ExposureProgram.capturedEv(exposureNs: spec.exposureNs, iso: spec.iso, meteredGain: setup.meteredGain)
        let appliedDr = BurstCapturePlan.appliedDrEv(
            exposureEv: exposureEv,
            actualCaptureEv: compEv,
            requestedDrEv: setup.plan.requestedHeadroomEv,
            manualOrLocked: manualOrLocked
        )

        let logMsg = String(
            format: "bayerLongExp done: preset=%@ mode=%d %d+%d/%d frames dur=%ds align=%d drEv=%.2f extraEv=%.2f fallback=%@ cancelled=%@ minAvail=%.0fMB avail=%.0fMB",
            preset.rawValue, stackMode.rawValue, finished.normalFrames, finished.highlightFrames, totalPlanned,
            setup.plan.durationSeconds, setup.plan.alignMicroShake ? 1 : 0, appliedDr, finished.extraBaselineEv,
            fellBackToSingle ? "true" : "false", wasCancelledEarly ? "true" : "false", minAvailMB, endAvail
        )
        Self.log.notice("\(logMsg, privacy: .public)")

        return BayerLongExposureResult(
            dng: finished.dng,
            framesCaptured: finished.normalFrames,
            highlightFramesCaptured: finished.highlightFrames,
            requestedFrames: totalPlanned,
            preset: preset,
            extraBaselineEv: finished.extraBaselineEv,
            iso: spec.iso,
            exposureSeconds: Float(Double(spec.exposureNs) / 1e9),
            compensationEv: compEv,
            drEv: appliedDr,
            lidar: setup.lidar,
            wasFallbackSingleShot: fellBackToSingle,
            wasCancelledEarly: wasCancelledEarly
        )
    }

    /**
     * One 12 MP Bayer RAW frame as a DNG, exposed as a photo is (Exposure's program, or as metered with ISO and shutter
     * by hand or AE locked), whatever the lens's RAW setting: DOUBLE mode's shots, which the long exposure stack lays
     * over each other (`DoubleExposure.merge`). Runs through `captureBayerLongExposure`'s setup (ProRAW off for the shot)
     * with a one-frame plan.
     */
    func captureBayerFrame(
        shutterSound: Bool,
        deviceDegrees: Int = 0,
        gps: [String: Any]? = nil,
        exposureEv: Float = 0,
        onShutter: @escaping @Sendable () -> Void
    ) async throws -> BayerLongExposureResult {
        try await captureBayerLongExposure(
            preset: .sky,
            durationSeconds: LongExposurePreset.minDurationSeconds,
            alignMicroShake: false,
            highlightBracket: false,
            shutterSound: shutterSound,
            deviceDegrees: deviceDegrees,
            gps: gps,
            exposureEv: exposureEv,
            drEv: 0,
            singleFrame: true,
            onShutter: onShutter
        )
    }

    private func runLongExposureChunk(
        bayerType: OSType,
        chunk: [BurstFrameSpec],
        isHighlightChunk: Bool,
        ois: Bool,
        shutterSound: Bool,
        isFirstChunk: Bool,
        gps: [String: Any]?,
        stackSession: LongExposureStackSession,
        totalPlanned: Int,
        onShutter: @escaping @Sendable () -> Void,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws {
        // Same watchdog as the burst chunk: a missing didFinishCaptureFor must not hold the output and the shutter for good.
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            queue.async {
                guard self.session.isRunning, self.photoOutput.connection(with: .video)?.isActive == true else {
                    c.resume(throwing: Failure(message: "camera session inactive"))
                    return
                }
                let gate = ChunkGate()
                let bracketed = chunk.map { spec in
                    AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                        exposureDuration: CMTime(value: spec.exposureNs, timescale: 1_000_000_000),
                        iso: spec.iso
                    )
                }
                let settings = AVCapturePhotoBracketSettings(
                    rawPixelFormatType: bayerType, processedFormat: nil, bracketedSettings: bracketed
                )
                settings.isLensStabilizationEnabled = ois
                if #available(iOS 18.0, *), self.photoOutput.isShutterSoundSuppressionSupported {
                    settings.isShutterSoundSuppressionEnabled = !shutterSound
                }
                let delegate = LongExposureChunkDelegate(
                    chunk: chunk,
                    isHighlightChunk: isHighlightChunk,
                    gps: gps,
                    isFirstChunk: isFirstChunk,
                    stackSession: stackSession,
                    totalPlanned: totalPlanned,
                    gate: gate,
                    onShutter: onShutter,
                    onProgress: onProgress
                ) { [weak self] result in
                    // A chunk the watchdog gave up on may still report: once only.
                    guard gate.finish() else { return }
                    self?.queue.async { self?.activeLongExposureDelegate = nil }
                    c.resume(with: result)
                }
                self.activeLongExposureDelegate = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
                let limit = Self.chunkTimeoutSeconds(chunk)
                self.queue.asyncAfter(deadline: .now() + limit) { [weak self] in
                    // Given up: late frames are ignored (`abandon`), so nothing reaches a stack that has moved on.
                    guard gate.abandon() else { return }
                    Self.log.error("longExposure chunk timed out after \(Int(limit)) s")
                    self?.activeLongExposureDelegate = nil
                    c.resume(throwing: Failure(message: "capture timed out"))
                }
            }
        }
    }

    /**
     * Thread-safe streaming accumulator for one Bayer long-exposure capture: keeps frame 0's reference DNG, streams
     * every frame's 16-bit Bayer pixels into `LongExposureStacker` immediately (zero-copy `CVPixelBuffer` when verified
     * bit-identical to stage-1, else `MergedDngWriter.extractStage1`), and writes the stacked CFA DNG on `finish()`.
     */
    private final class LongExposureStackSession: @unchecked Sendable {
        private let lock = NSLock()
        private let mode: LongExposureStacker.Mode
        private let alignMicroShake: Bool
        private let extendHighlights: Bool
        private var refDng: Data?
        private var refGain: Double = 1.0
        private var width = 0
        private var height = 0
        private var canStreamPixelBuffer = false
        private var stacker: LongExposureStacker?
        private var normalCount = 0
        private var hlCount = 0
        private var fellBackToSingle = false
        private var ingestError: Error?

        init(mode: LongExposureStacker.Mode, alignMicroShake: Bool, extendHighlights: Bool) {
            self.mode = mode
            self.alignMicroShake = alignMicroShake
            self.extendHighlights = extendHighlights
        }

        var normalFrames: Int { lock.withLock { normalCount } }
        var totalFrames: Int { lock.withLock { normalCount + hlCount } }
        var cannotStack: Bool { lock.withLock { fellBackToSingle } }

        func ingest(
            photo: AVCapturePhoto,
            gain: Double,
            isHighlight: Bool,
            gps: [String: Any]?,
            customizer: AVCapturePhotoFileDataRepresentationCustomizer
        ) -> Int {
            autoreleasepool {
                lock.lock()
                let isRef = (refDng == nil)
                let streamPB = canStreamPixelBuffer
                let expectedW = width
                let expectedH = height
                let activeStacker = stacker
                let baseGain = refGain
                lock.unlock()

                if isRef {
                    guard !isHighlight,
                          let dngData = (gps == nil ? photo.fileDataRepresentation() : photo.fileDataRepresentation(with: customizer)) else {
                        lock.withLock { if ingestError == nil { ingestError = Failure(message: "reference frame has no DNG data") } }
                        return totalFrames
                    }
                    do {
                        let s1 = try MergedDngWriter.extractStage1(from: dngData)
                        guard let st = LongExposureStacker(
                            width: s1.width,
                            height: s1.height,
                            mode: mode,
                            black: s1.black,
                            white: s1.white,
                            noiseScale: s1.noiseScale,
                            noiseOffset: s1.noiseOffset,
                            alignMicroShake: alignMicroShake,
                            extendHighlights: extendHighlights
                        ) else {
                            throw Failure(message: "failed to create LongExposureStacker")
                        }
                        _ = st.addFrame(samples: s1.pixels)
                        let pbMatches = Self.pixelBufferMatchesStage1(photo.pixelBuffer, stage1: s1)
                        return lock.withLock {
                            refDng = dngData
                            refGain = gain > 0 ? gain : 1.0
                            width = s1.width
                            height = s1.height
                            canStreamPixelBuffer = pbMatches
                            stacker = st
                            normalCount = 1
                            return normalCount + hlCount
                        }
                    } catch {
                        CameraController.log.warning("bayerLongExp reference cannot stack, keeping single shot: \(error.localizedDescription, privacy: .public)")
                        return lock.withLock {
                            refDng = dngData
                            stacker = nil
                            normalCount = 1
                            fellBackToSingle = true
                            return normalCount + hlCount
                        }
                    }
                }

                guard let activeStacker else { return totalFrames }
                let relGain = Float((gain > 0 && baseGain > 0) ? (baseGain / gain) : 4.0)

                if streamPB, let pb = photo.pixelBuffer,
                   CVPixelBufferGetWidth(pb) == expectedW,
                   CVPixelBufferGetHeight(pb) == expectedH,
                   CVPixelBufferGetBytesPerRow(pb) >= expectedW * 2 {
                    CVPixelBufferLockBaseAddress(pb, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
                    if let base = CVPixelBufferGetBaseAddress(pb) {
                        let rowStride = CVPixelBufferGetBytesPerRow(pb)
                        let rc = isHighlight
                            ? activeStacker.addHighlightFrame(bytes: base, rowStride: rowStride, relGain: relGain)
                            : activeStacker.addFrame(bytes: base, rowStride: rowStride)
                        if rc >= 0 {
                            return lock.withLock {
                                if isHighlight { hlCount += 1 } else { normalCount += 1 }
                                return normalCount + hlCount
                            }
                        }
                    }
                }

                guard let frameDng = photo.fileDataRepresentation() else { return totalFrames }
                do {
                    let s1 = try MergedDngWriter.extractStage1(from: frameDng)
                    guard s1.width == expectedW, s1.height == expectedH else { return totalFrames }
                    let rc = isHighlight
                        ? activeStacker.addHighlightFrame(samples: s1.pixels, relGain: relGain)
                        : activeStacker.addFrame(samples: s1.pixels)
                    if rc >= 0 {
                        return lock.withLock {
                            if isHighlight { hlCount += 1 } else { normalCount += 1 }
                            return normalCount + hlCount
                        }
                    }
                } catch {
                    CameraController.log.warning("bayerLongExp frame extract skipped: \(error.localizedDescription, privacy: .public)")
                }
                return totalFrames
            }
        }

        struct Finished {
            let dng: Data
            let normalFrames: Int
            let highlightFrames: Int
            let extraBaselineEv: Float
        }

        func finish() throws -> Finished {
            let (ref, st, nCount, hCount, w, h, err) = lock.withLock {
                (refDng, stacker, normalCount, hlCount, width, height, ingestError)
            }
            defer {
                st?.close()
                lock.withLock {
                    stacker = nil
                    refDng = nil
                }
            }
            guard let ref, nCount >= 1 else {
                throw err ?? Failure(message: "no Bayer frames captured")
            }
            if (nCount == 1 && hCount == 0) || st == nil {
                return Finished(dng: ref, normalFrames: 1, highlightFrames: 0, extraBaselineEv: 0)
            }
            guard let st, let ptr = st.finishPointer() else {
                return Finished(dng: ref, normalFrames: 1, highlightFrames: 0, extraBaselineEv: 0)
            }
            let levels = st.outputLevels()
            let extended = levels.extraBaselineEv > 0
            let stackedDng = try MergedDngWriter.writeMergedCfa(
                referenceDng: ref,
                pixels: ptr,
                width: w,
                height: h,
                black: extended ? levels.black : nil,
                white: extended ? levels.white : 0,
                extraBaselineEv: levels.extraBaselineEv,
                effectiveFrames: Float(max(1, nCount))
            )
            return Finished(
                dng: stackedDng,
                normalFrames: nCount,
                highlightFrames: hCount,
                extraBaselineEv: levels.extraBaselineEv
            )
        }

        func abort() {
            lock.withLock {
                stacker?.close()
                stacker = nil
                refDng = nil
            }
        }

        private static func pixelBufferMatchesStage1(_ pb: CVPixelBuffer?, stage1: MergedDngWriter.Stage1) -> Bool {
            guard let pb else { return false }
            let fmt = CVPixelBufferGetPixelFormatType(pb)
            let is14Bayer = fmt == kCVPixelFormatType_14Bayer_GRBG
                || fmt == kCVPixelFormatType_14Bayer_RGGB
                || fmt == kCVPixelFormatType_14Bayer_BGGR
                || fmt == kCVPixelFormatType_14Bayer_GBRG
            guard is14Bayer,
                  CVPixelBufferGetWidth(pb) == stage1.width,
                  CVPixelBufferGetHeight(pb) == stage1.height,
                  CVPixelBufferGetBytesPerRow(pb) >= stage1.width * 2 else {
                return false
            }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pb) else { return false }
            let rowBytes = CVPixelBufferGetBytesPerRow(pb)
            let stepY = max(1, stage1.height / 4)
            let stepX = max(1, stage1.width / 4)
            for yi in 0..<4 {
                let y = min(stage1.height - 1, yi * stepY + stepY / 2)
                let rowPtr = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt16.self)
                for xi in 0..<4 {
                    let x = min(stage1.width - 1, xi * stepX + stepX / 2)
                    if rowPtr[x] != stage1.pixels[y * stage1.width + x] {
                        return false
                    }
                }
            }
            return true
        }
    }

    /** Streams one chained Bayer long-exposure chunk directly into `LongExposureStackSession`. */
    private final class LongExposureChunkDelegate: NSObject, AVCapturePhotoCaptureDelegate, AVCapturePhotoFileDataRepresentationCustomizer {
        private let chunk: [BurstFrameSpec]
        private let isHighlightChunk: Bool
        private let gps: [String: Any]?
        private let isFirstChunk: Bool
        private let stackSession: LongExposureStackSession
        private let totalPlanned: Int
        private let gate: ChunkGate
        private let onShutter: @Sendable () -> Void
        private let onProgress: @Sendable (Int, Int) -> Void
        private let done: (Result<Void, Error>) -> Void
        private var shutterFired = false
        private var slotIndex = 0

        init(
            chunk: [BurstFrameSpec],
            isHighlightChunk: Bool,
            gps: [String: Any]?,
            isFirstChunk: Bool,
            stackSession: LongExposureStackSession,
            totalPlanned: Int,
            gate: ChunkGate,
            onShutter: @escaping @Sendable () -> Void,
            onProgress: @escaping @Sendable (Int, Int) -> Void,
            done: @escaping (Result<Void, Error>) -> Void
        ) {
            self.chunk = chunk
            self.isHighlightChunk = isHighlightChunk
            self.gps = gps
            self.isFirstChunk = isFirstChunk
            self.stackSession = stackSession
            self.totalPlanned = totalPlanned
            self.gate = gate
            self.onShutter = onShutter
            self.onProgress = onProgress
            self.done = done
        }

        func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? {
            guard let gps else { return nil }
            var metadata = photo.metadata
            metadata[kCGImagePropertyGPSDictionary as String] = gps
            return metadata
        }

        func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
            if isFirstChunk && !shutterFired {
                shutterFired = true
                onShutter()
            }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            let idx = slotIndex
            slotIndex += 1
            guard error == nil, photo.isRawPhoto, !gate.isAbandoned else { return }
            let slot = max(0, min(photo.photoCount - 1, chunk.count - 1))
            let fallbackSpec = (photo.photoCount >= 1 ? chunk[slot] : (idx < chunk.count ? chunk[idx] : chunk.last!))
            let gain = Self.actualGain(from: photo, fallback: fallbackSpec.gain)
            let received = stackSession.ingest(
                photo: photo,
                gain: gain,
                isHighlight: isHighlightChunk,
                gps: gps,
                customizer: self
            )
            onProgress(received, totalPlanned)
        }

        private static func actualGain(from photo: AVCapturePhoto, fallback: Double) -> Double {
            if let exif = photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any],
               let expTime = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue,
               expTime.isFinite, expTime > 0 {
                let isoVal: Double? =
                    (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue
                    ?? (exif[kCGImagePropertyExifISOSpeedRatings as String] as? NSNumber)?.doubleValue
                if let iso = isoVal, iso.isFinite, iso > 0 {
                    return expTime * iso
                }
            }
            if let manual = photo.bracketSettings as? AVCaptureManualExposureBracketedStillImageSettings {
                let sec = manual.exposureDuration.seconds
                let iso = Double(manual.iso)
                if sec.isFinite, sec > 0, iso.isFinite, iso > 0 {
                    return sec * iso
                }
            }
            return fallback
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                         error: Error?) {
            if let error {
                done(.failure(error))
            } else {
                done(.success(()))
            }
        }
    }

    #if DEBUG
    /** Active delegate for `probeBayerBurst`; kept on `queue` until the bracket finishes. */
    private var activeBurstProbe: BurstProbeDelegate?

    /**
     * Fires `brackets` back-to-back Bayer RAW brackets of up to `maxFramesPerBracket` (clamped to
     * `maxBracketedCapturePhotoCount`), logging per-frame intervals, inter-bracket pauses, peak `phys_footprint` /
     * minimum `os_proc_available_memory`, and thermal transitions via OSLog (`privacy: .public`).
     */
    func probeBayerBurst(brackets: Int = 3, maxFramesPerBracket: Int = 8,
                         onProgress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> String {
        let totalBrackets = max(1, brackets)
        let setup: (bayerType: OSType, frameCount: Int, duration: CMTime, iso: Float, ois: Bool,
                    lensDesc: String, restoreProRaw: Bool, prevDims: CMVideoDimensions) =
            try await withCheckedThrowingContinuation { c in
                queue.async {
                    guard self.session.isRunning, !self.videoFormat, self.photoOutputAttached,
                          self.photoOutput.connection(with: .video)?.isActive == true,
                          self.captures.isEmpty, self.activeBurstProbe == nil,
                          let device = self.input?.device else {
                        c.resume(throwing: Failure(message: "camera not ready for burst probe"))
                        return
                    }
                    let prevProRaw = self.photoOutput.isAppleProRAWEnabled
                    let prevDims = self.photoOutput.maxPhotoDimensions
                    if prevProRaw {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = false
                        self.session.commitConfiguration()
                    }
                    guard let bayerType = self.photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                        AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
                    }) else {
                        if prevProRaw {
                            self.session.beginConfiguration()
                            self.photoOutput.isAppleProRAWEnabled = true
                            self.photoOutput.maxPhotoDimensions = prevDims
                            self.session.commitConfiguration()
                        }
                        c.resume(throwing: Failure(message: "no Bayer RAW format on this lens"))
                        return
                    }
                    let maxCount = self.photoOutput.maxBracketedCapturePhotoCount
                    guard maxCount > 0 else {
                        if prevProRaw {
                            self.session.beginConfiguration()
                            self.photoOutput.isAppleProRAWEnabled = true
                            self.photoOutput.maxPhotoDimensions = prevDims
                            self.session.commitConfiguration()
                        }
                        c.resume(throwing: Failure(message: "bracketed capture not supported on this lens"))
                        return
                    }
                    let frameCount = min(max(1, maxFramesPerBracket), maxCount)
                    let fmt = device.activeFormat
                    let dur = CMTimeMaximum(fmt.minExposureDuration, CMTimeMinimum(fmt.maxExposureDuration, device.exposureDuration))
                    let iso = min(max(device.iso, fmt.minISO), fmt.maxISO)
                    let ois = self.photoOutput.isLensStabilizationDuringBracketedCaptureSupported
                    let lensDesc = "\(self.current?.label ?? "?")\(self.current?.isFront == true ? " front" : "")"
                    c.resume(returning: (bayerType, frameCount, dur, iso, ois, lensDesc, prevProRaw, prevDims))
                }
            }

        let probeStart = CFAbsoluteTimeGetCurrent()
        let startThermal = ProcessInfo.processInfo.thermalState
        let startFootprint = Self.processFootprintMB()
        let startAvail = Self.procAvailableMemoryMB()
        var peakFootprint = startFootprint
        var minAvail = startAvail
        let thermalBox = ThermalLogBox(initial: DeviceReport.thermal(startThermal))
        let thermalObs = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { _ in
            let name = DeviceReport.thermal(ProcessInfo.processInfo.thermalState)
            thermalBox.append(name)
            Self.log.notice("burstProbe thermal transition -> \(name, privacy: .public)")
        }

        let startMsg = String(
            format: "burstProbe start: lens=%@ fmt=%@ brackets=%dx%d iso=%d dur=%.4fs ois=%@ footprint=%.1fMB avail=%.1fMB thermal=%@",
            setup.lensDesc, DeviceReport.fourcc(setup.bayerType), totalBrackets, setup.frameCount,
            Int(setup.iso), setup.duration.seconds, setup.ois ? "true" : "false",
            startFootprint, startAvail, DeviceReport.thermal(startThermal)
        )
        Self.log.notice("\(startMsg, privacy: .public)")

        var totalFrames = 0
        var allIntervalsMs: [Double] = []
        var interBracketMs: [Double] = []
        var prevBracketEnd: CFAbsoluteTime?
        var probeError: Error?

        for b in 0..<totalBrackets {
            onProgress("Bracket \(b + 1)/\(totalBrackets) (\(setup.frameCount) frames)…")
            do {
                let stats = try await runSingleBayerBracketProbe(
                    bracketIndex: b,
                    bayerType: setup.bayerType,
                    frameCount: setup.frameCount,
                    duration: setup.duration,
                    iso: setup.iso,
                    ois: setup.ois,
                    prevBracketEnd: prevBracketEnd
                )
                totalFrames += stats.framesReceived
                allIntervalsMs.append(contentsOf: stats.frameIntervalsMs)
                if let pause = stats.interBracketPauseMs { interBracketMs.append(pause) }
                if stats.peakFootprintMB > peakFootprint { peakFootprint = stats.peakFootprintMB }
                if stats.minAvailMB >= 0 && (minAvail < 0 || stats.minAvailMB < minAvail) { minAvail = stats.minAvailMB }
                prevBracketEnd = stats.finishedAt
            } catch {
                probeError = error
                Self.log.error("burstProbe bracket \(b) failed: \(error.localizedDescription, privacy: .public)")
                break
            }
        }

        NotificationCenter.default.removeObserver(thermalObs)
        if setup.restoreProRaw {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                queue.async {
                    if self.photoOutputAttached, self.photoOutput.isAppleProRAWSupported {
                        self.session.beginConfiguration()
                        self.photoOutput.isAppleProRAWEnabled = true
                        self.photoOutput.maxPhotoDimensions = setup.prevDims
                        self.session.commitConfiguration()
                    }
                    c.resume()
                }
            }
        }

        if let probeError { throw probeError }

        let totalSec = CFAbsoluteTimeGetCurrent() - probeStart
        let meanInterval = allIntervalsMs.isEmpty ? 0 : allIntervalsMs.reduce(0, +) / Double(allIntervalsMs.count)
        let meanPause = interBracketMs.isEmpty ? 0 : interBracketMs.reduce(0, +) / Double(interBracketMs.count)
        let thermals = thermalBox.joined()
        let summary = String(
            format: "%dx%d (%d frames) in %.2fs · dt %.0fms · gap %.0fms · peak %.0fMB · minAvail %.0fMB · %@",
            totalBrackets, setup.frameCount, totalFrames, totalSec, meanInterval, meanPause,
            peakFootprint, minAvail, thermals
        )
        Self.log.notice("burstProbe done: \(summary, privacy: .public)")
        return summary
    }

    private final class ThermalLogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String]

        init(initial: String) { entries = [initial] }

        func append(_ entry: String) {
            lock.withLock { entries.append(entry) }
        }

        func joined() -> String {
            lock.withLock { entries.joined(separator: "->") }
        }
    }

    private struct BracketProbeStats {
        let framesReceived: Int
        let frameIntervalsMs: [Double]
        let interBracketPauseMs: Double?
        let peakFootprintMB: Double
        let minAvailMB: Double
        let finishedAt: CFAbsoluteTime
    }

    private func runSingleBayerBracketProbe(
        bracketIndex: Int,
        bayerType: OSType,
        frameCount: Int,
        duration: CMTime,
        iso: Float,
        ois: Bool,
        prevBracketEnd: CFAbsoluteTime?
    ) async throws -> BracketProbeStats {
        try await withCheckedThrowingContinuation { c in
            queue.async {
                guard self.session.isRunning, self.photoOutput.connection(with: .video)?.isActive == true else {
                    c.resume(throwing: Failure(message: "camera session inactive"))
                    return
                }
                let bracketed = (0..<frameCount).map { _ in
                    AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                        exposureDuration: duration, iso: iso
                    )
                }
                let settings = AVCapturePhotoBracketSettings(
                    rawPixelFormatType: bayerType, processedFormat: nil, bracketedSettings: bracketed
                )
                settings.isLensStabilizationEnabled = ois
                let delegate = BurstProbeDelegate(bracketIndex: bracketIndex, prevBracketEnd: prevBracketEnd) { [weak self] result in
                    self?.queue.async { self?.activeBurstProbe = nil }
                    c.resume(with: result)
                }
                self.activeBurstProbe = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    private final class BurstProbeDelegate: NSObject, AVCapturePhotoCaptureDelegate {
        private let bracketIndex: Int
        private let prevBracketEnd: CFAbsoluteTime?
        private let startedAt = CFAbsoluteTimeGetCurrent()
        private var lastFrameAt: CFAbsoluteTime?
        private var firstCaptureAt: CFAbsoluteTime?
        private var framesReceived = 0
        private var frameIntervalsMs: [Double] = []
        private var peakFootprintMB: Double = CameraController.processFootprintMB()
        private var minAvailMB: Double = CameraController.procAvailableMemoryMB()
        private let done: (Result<BracketProbeStats, Error>) -> Void

        init(bracketIndex: Int, prevBracketEnd: CFAbsoluteTime?,
             done: @escaping (Result<BracketProbeStats, Error>) -> Void) {
            self.bracketIndex = bracketIndex
            self.prevBracketEnd = prevBracketEnd
            self.done = done
        }

        private func sampleMemory() -> (Double, Double) {
            let fp = CameraController.processFootprintMB()
            let av = CameraController.procAvailableMemoryMB()
            if fp > peakFootprintMB { peakFootprintMB = fp }
            if av >= 0 && (minAvailMB < 0 || av < minAvailMB) { minAvailMB = av }
            return (fp, av)
        }

        func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
            if firstCaptureAt == nil {
                firstCaptureAt = CFAbsoluteTimeGetCurrent()
                if let prev = prevBracketEnd {
                    let gapMs = (firstCaptureAt! - prev) * 1000
                    CameraController.log.notice("burstProbe bracket \(self.bracketIndex) inter-bracket pause: \(String(format: "%.1f", gapMs), privacy: .public) ms")
                }
            }
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
            let now = CFAbsoluteTimeGetCurrent()
            let (fp, av) = sampleMemory()
            if let error {
                CameraController.log.error("burstProbe b\(self.bracketIndex) f\(self.framesReceived) error: \(error.localizedDescription, privacy: .public)")
                return
            }
            let dtMs = lastFrameAt.map { (now - $0) * 1000 } ?? (now - startedAt) * 1000
            if lastFrameAt != nil { frameIntervalsMs.append(dtMs) }
            lastFrameAt = now
            var dims = "no-pb"
            if let pb = photo.pixelBuffer {
                dims = "\(CVPixelBufferGetWidth(pb))x\(CVPixelBufferGetHeight(pb)) \(DeviceReport.fourcc(CVPixelBufferGetPixelFormatType(pb)))"
            }
            let idx = framesReceived
            framesReceived += 1
            let frameMsg = String(
                format: "burstProbe b%d f%d: dt=%.1fms pb=%@ footprint=%.1fMB avail=%.1fMB thermal=%@",
                bracketIndex, idx, dtMs, dims, fp, av,
                DeviceReport.thermal(ProcessInfo.processInfo.thermalState)
            )
            CameraController.log.notice("\(frameMsg, privacy: .public)")
        }

        func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                         error: Error?) {
            let finishedAt = CFAbsoluteTimeGetCurrent()
            _ = sampleMemory()
            if let error {
                done(.failure(error))
                return
            }
            let pauseMs = prevBracketEnd.map { (firstCaptureAt ?? startedAt) - $0 }.map { $0 * 1000 }
            let elapsedMs = (finishedAt - startedAt) * 1000
            let doneMsg = String(
                format: "burstProbe b%d done: %d frames in %.1fms peak=%.1fMB minAvail=%.1fMB",
                bracketIndex, framesReceived, elapsedMs, peakFootprintMB, minAvailMB
            )
            CameraController.log.notice("\(doneMsg, privacy: .public)")
            done(.success(BracketProbeStats(
                framesReceived: framesReceived,
                frameIntervalsMs: frameIntervalsMs,
                interBracketPauseMs: pauseMs,
                peakFootprintMB: peakFootprintMB,
                minAvailMB: minAvailMB,
                finishedAt: finishedAt
            )))
        }
    }

    /** Current app physical memory footprint (`phys_footprint`) in MiB, or -1 if unavailable. */
    private static func processFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return -1 }
        return Double(info.phys_footprint) / 1_048_576.0
    }
    #endif

    /** Remaining app memory headroom (`os_proc_available_memory`) in MiB. */
    static func procAvailableMemoryMB() -> Double {
        Double(os_proc_available_memory()) / 1_048_576.0
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate,
    AVCaptureMetadataOutputObjectsDelegate, AVCaptureDepthDataOutputDelegate {
    func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime,
                         connection: AVCaptureConnection) {
        let metres = depthData.depthDataType == kCVPixelFormatType_DepthFloat32
            ? depthData : depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        onDepth?(metres.depthDataMap, timestamp)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            onAudio?(sampleBuffer)
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let context = stateLock.withLock {
            lastVideoFrame = ProcessInfo.processInfo.systemUptime
            return frameContext
        }
        if let device = context.device {
            // As-shot white for the live develop, from the camera's current white balance.
            let gains = device.deviceWhiteBalanceGains
            let max = device.maxWhiteBalanceGain
            let clamped = AVCaptureDevice.WhiteBalanceGains(
                redGain: min(Swift.max(gains.redGain, 1), max), greenGain: min(Swift.max(gains.greenGain, 1), max),
                blueGain: min(Swift.max(gains.blueGain, 1), max))
            let xy = device.chromaticityValues(for: clamped)
            let gray = device.grayWorldDeviceWhiteBalanceGains
            let grayLow = Swift.min(gray.redGain, gray.greenGain, gray.blueGain)
            let iso = device.iso
            let rawDur = device.exposureDuration.seconds
            let exposureSeconds: Float = rawDur.isFinite && rawDur > 0 ? Float(rawDur) : 0
            let focusing = device.isAdjustingFocus
            let format = device.activeFormat
            let isoRange = format.minISO...Swift.max(format.minISO, format.maxISO)
            let expMin = Int64((format.minExposureDuration.seconds * 1e9).rounded(.up))
            var expMax = Swift.max(expMin, Int64((format.maxExposureDuration.seconds * 1e9).rounded(.down)))
            // Video: the shutter fits in its frame.
            if videoFormat { expMax = Swift.max(expMin, Swift.min(expMax, 1_000_000_000 / Int64(Swift.max(1, videoFps)))) }
            stateLock.withLock {
                state.isoRange = isoRange
                state.exposureRangeNs = expMin...expMax
                state.whiteXY = [Double(xy.x), Double(xy.y)]
                state.gainCast = grayLow > 0 && grayLow.isFinite
                    ? [gains.redGain / gray.redGain, gains.greenGain / gray.greenGain, gains.blueGain / gray.blueGain] : nil
                state.iso = iso
                state.exposureSeconds = exposureSeconds
                state.focusing = focusing
                // This frame's own metadata, by its presentation time: the device reports the ISO and time of the
                // frame being delivered (checked against the frames' EXIF while ISO was stepped by hand, iPhone 15 Pro
                // Max), while the live develop analyses a copy of a frame a few frames back.
                var snapshot = state
                // A still's manual exposure: the compensation this frame itself carries (0 until the camera is there).
                if let metered = stillMeteredGain, snapshot.exposureSeconds > 0, snapshot.iso > 0 {
                    snapshot.compensationEv = ExposureProgram.capturedEv(
                        exposureNs: Int64((Double(snapshot.exposureSeconds) * 1e9).rounded()), iso: snapshot.iso,
                        meteredGain: metered)
                }
                history.append(CMSampleBufferGetPresentationTimeStamp(sampleBuffer), snapshot)
            }
        }
        if logNextFrame {
            logNextFrame = false
            let w = CVPixelBufferGetWidth(buffer)
            let h = CVPixelBufferGetHeight(buffer)
            let fourcc = DeviceReport.fourcc(CVPixelBufferGetPixelFormatType(buffer))
            // The buffer against the active format: if the buffer is the format's full size, the video output is not
            // delivering preview-sized buffers (deliversPreviewSizedOutputBuffers), and photo mode develops far more
            // pixels per frame than the viewfinder shows.
            var formatSize = "?"
            if let format = context.device?.activeFormat {
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                formatSize = "\(dims.width)x\(dims.height)"
            }
            let previewSized = videoOutput.deliversPreviewSizedOutputBuffers
            Self.log.notice("first frame \(w)x\(h) \(fourcc, privacy: .public), active format \(formatSize, privacy: .public), deliversPreviewSizedOutputBuffers \(previewSized)")
            if h > w {
                // Defensive safeguard: if the sensor delivers an upright portrait buffer at rotation 0 (iPhone 17
                // front) even if a connection was reused with angle 0, ensure portraitCaptureAngle stays 0.
                let deviceId = context.device?.uniqueID
                queue.async {
                    guard self.input?.device.uniqueID == deviceId, self.portraitCaptureAngle % 180 != 0 else { return }
                    self.portraitCaptureAngle = 0
                    Self.log.notice("corrected portraitCaptureAngle to 0 from portrait frame \(w)x\(h)")
                }
            }
        }
        onFrame?(buffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        let front = stateLock.withLock { frameContext.front }
        if let qr = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first {
            onQr?(qr)
        }
        // Bounds are in the sensor's frame (0..1). The video's stabilization (video mode) crops the viewfinder's frames
        // out of it: the video output moves them into its frames (the connection is unturned and unmirrored, so they stay
        // in the sensor's orientation), then they are turned upright as shown.
        let stabilized = videoOutput.connection(with: .video).flatMap { $0.activeVideoStabilizationMode != .off ? $0 : nil }
        let shown = stabilized.map { c in objects.map { videoOutput.transformedMetadataObject(for: $0, connection: c) ?? $0 } }
            ?? objects
        let detections = shown.compactMap { Self.detection($0, front: front) }
        onDetections?(detections)
        let faces = detections.filter { $0.kind == .face }.map(\.rect)
        // A callback may carry only bodies or a QR code: that alone doesn't mean the faces left.
        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock {
            guard !facesOff else { return }
            if !faces.isEmpty {
                state.faces = faces
                facesAt = now
            } else if objects.isEmpty || now - facesAt > 0.3 {
                state.faces = []
            }
        }
    }

    private static func detection(_ object: AVMetadataObject, front: Bool) -> SubjectPick.Detection? {
        guard let face = object as? AVMetadataFaceObject else { return nil }
        return SubjectPick.Detection(kind: .face, id: face.faceID,
                                     rect: SubjectPick.upright(face.bounds, front: front))
    }
}
