import AVFoundation
import Combine
import CoreImage
import CoreMotion
import Foundation
import ImageIO
import os
import Photos
import RawBoyEngine
import SwiftUI
import UIKit

enum CameraStatus { case needsPermission, opening, ready, failed }

/**
 * The horizon level's tilt, in an object of its own: it changes up to 20 times a second, and published on the view
 * model it redrew the whole camera screen each time. Only the level overlay observes it.
 */
@MainActor
final class LevelState: ObservableObject {
    /** Clockwise degrees from upright portrait (continuous, unwrapped across 360°); nil while the level is off or the phone lies flat. */
    @Published fileprivate(set) var tilt: Double?
}

/**
 * The focus ring's point and the tracking frame, in an object of their own for the same reason as `LevelState`: a
 * followed subject moves them ~15 times a second. Only the ring's part of the screen observes it.
 */
@MainActor
final class FocusRingState: ObservableObject {
    /** CameraViewModel.focusPoint. */
    @Published fileprivate(set) var point: CGPoint?
    /** CameraViewModel.trackMark. */
    @Published fileprivate(set) var mark: SubjectPick.Mark?
}

/** RGB levels of the live develop, in an object of its own for the same reason as `LevelState`: ~3 updates a second. */
@MainActor
final class HistogramState: ObservableObject {
    @Published fileprivate(set) var histogram: Histogram?
}

/**
 * What CoreMotion's samples feed: the hold orientation (`DeviceOrientationTracker`) and the level's smoothed tilt. The
 * samples arrive on CoreMotion's own queue (15-20 a second must not wake the main thread), so this state sits behind a
 * lock; the main thread reads the orientation when a photo or video starts, and is told only when the tilt shown changes.
 */
private final class MotionFeed: @unchecked Sendable {
    /** What the level shows next: nothing new, no tilt (flat or off), or this angle. */
    enum TiltChange: Equatable, Sendable { case none, clear, set(Double) }

    private let lock = NSLock()
    private var tracker = DeviceOrientationTracker()
    private var showLevel = false
    private var smooth: (x: Double, y: Double)?
    private var last: Double = 0
    /** The tilt the screen shows now, to tell a change from a repeat. */
    private var shown: Double?

    /** Gravity when the phone last counted as moved. */
    private var rest: (x: Double, y: Double, z: Double)?

    /** True when the phone has turned since it last did (idle power saving). */
    func moved(x: Double, y: Double, z: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let from = rest else {
            rest = (x, y, z)
            return false
        }
        guard IdlePolicy.moved(from: from, to: (x, y, z)) else { return false }
        rest = (x, y, z)
        return true
    }

    func withTracker<T>(_ body: (inout DeviceOrientationTracker) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&tracker)
    }

    func setShowLevel(_ on: Bool) {
        lock.lock()
        defer { lock.unlock() }
        showLevel = on
        if !on { smooth = nil }
    }

    /** The level goes blank (turned off, or CoreMotion stopped): the next sample starts the smoothing afresh. */
    func clearTilt() {
        lock.lock()
        defer { lock.unlock() }
        smooth = nil
        shown = nil
    }

    /** A gravity sample (CoreMotion's device frame): updates the orientation and, with the level on, the tilt. */
    func gravity(x: Double, y: Double, z: Double) -> TiltChange {
        lock.lock()
        defer { lock.unlock() }
        tracker.update(ax: x, ay: y, az: z)
        guard showLevel else { return .none }
        // Gravity along the screen's axes: flat on a table (z dominates) there is no horizon to show.
        if abs(z) > 0.9 {
            smooth = nil
            guard shown != nil else { return .none }
            shown = nil
            return .clear
        }
        // Portrait upright: gravity is -y. Turned clockwise, it moves to +x.
        let r = atan2(x, -y)
        // Low-pass the angle as a unit vector (no jump across 360), alpha 0.2 at 20 Hz (about a 0.2 s time constant).
        let v = smooth.map { (x: $0.x + 0.2 * (sin(r) - $0.x), y: $0.y + 0.2 * (cos(r) - $0.y)) } ?? (x: sin(r), y: cos(r))
        smooth = v
        let degrees = atan2(v.x, v.y) * 180 / .pi
        let nearest = (degrees / 90).rounded() * 90
        // Deadband: a hair either side of straight reads as straight. Tenths of a degree: no redraw for noise.
        let snapped = abs(degrees - nearest) < 0.4 ? nearest : degrees
        var delta = (snapped - last).truncatingRemainder(dividingBy: 360)
        if delta > 180 { delta -= 360 } else if delta <= -180 { delta += 360 }
        let next = ((last + delta) * 10).rounded() / 10
        last = next
        guard shown != next else { return .none }
        shown = next
        return .set(next)
    }

    /** Real shaking, for the "Hold still" notice (`HoldStillHint`). */
    private var shake = ShakeDetector()

    /** True when a sustained shake is to be reported now. */
    func shakeSample(
        time: Double,
        rx: Double, ry: Double, rz: Double,
        ax: Double, ay: Double, az: Double
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return shake.update(time: time, rx: rx, ry: ry, rz: rz, ax: ax, ay: ay, az: az)
    }

    /** Sliding-window motion stability classifier (`StabilityAdvisor`), sharing the same CoreMotion stream. */
    private var stability = StabilityAdvisor()
    private var shownStability: StabilityState = .handheld

    /** Feeds gyro + userAcceleration samples; returns the new `StabilityState` only when it changes. */
    func stabilitySample(
        time: Double,
        rx: Double, ry: Double, rz: Double,
        ax: Double, ay: Double, az: Double
    ) -> StabilityState? {
        lock.lock()
        defer { lock.unlock() }
        let next = stability.update(time: time, rx: rx, ry: ry, rz: rz, ax: ax, ay: ay, az: az)
        guard next != shownStability else { return nil }
        shownStability = next
        return next
    }

    /** The gyroscope's recent samples, for the burst's motion metering and blur filter (`BurstMotion`). */
    private var motionLog = MotionLog()

    func logMotion(time: Double, rx: Double, ry: Double, rz: Double) {
        lock.lock()
        defer { lock.unlock() }
        motionLog.append(time: time, rx: rx, ry: ry, rz: rz)
    }

    /** What a burst needs of the gyroscope at the shutter; safe to call from any thread. */
    func burstMotionSource() -> BurstMotionSource {
        let rate = lock.withLock { motionLog.recentRms(seconds: 1.0) }
        return BurstMotionSource(recentRate: rate) { [self] start, exposure, focal in
            lock.withLock { motionLog.blurPx(start: start, exposureSeconds: exposure, focalPx: focal) }
        }
    }

    func resetStability() {
        lock.lock()
        defer { lock.unlock() }
        stability.reset()
        shownStability = .handheld
        shake.reset()
    }
}

/** Thread-safe one-way stop flag for multi-frame capture early stop (`T3.4`). */
private final class BurstStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var isStopped: Bool { lock.withLock { stopped } }
    func stop() { lock.withLock { stopped = true } }
}

/**
 * RawBoy Camera: a viewfinder developed live with the auto develop and the chosen look, and a
 * queue that develops each raw shot into a JPEG with the same engine as RawBoy Auto. Port of Android's
 * CameraViewModel.
 */
@MainActor
final class CameraViewModel: ObservableObject {
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCamera")
    private static let drLog = Logger(subsystem: "app.rawboy", category: "RawBoyDrAuto")
    static let jpegNaming = OutputNaming(folder: Edition.album, suffix: Edition.jpegSuffix)
    static let rawNaming = OutputNaming(folder: Edition.rawAlbum, suffix: "")

    let controller = CameraController()
    let renderer = ViewfinderRenderer()
    let gallery = GalleryStore()

    @Published private(set) var settings = CameraSettingsStore.load()
    @Published private(set) var status = CameraStatus.needsPermission
    /**
     * Shots captured but not yet saved as JPEG. Meanwhile the viewfinder's GPU governor looks away: the photo's develop
     * shares the GPU, and on an iPhone 11 Pro every viewfinder frame waited for it, which read as a slow viewfinder.
     */
    @Published private(set) var pending = 0 {
        didSet { renderer.holdQuality = pending > 0 }
    }
    /**
     * A shot is on its way to its file, so the gallery button waits for it. Not counted: the frames still being taken, a
     * long exposure whose look isn't picked yet, and photos the heat holds back, which can take minutes.
     */
    var savingPhoto: Bool {
        guard !thermalCritical else { return false }
        var notYet = 0
        if stackProgress?.phase == .capturing { notYet += 1 }
        if longExposureResult?.isSaving == false { notYet += 1 }
        return pending > notYet
    }
    /** Stores finished RAW series' frames as lossy JPEG XL while nothing else is going on. */
    let compressor = SeriesCompressor()
    /** It is at a frame now: the gallery button shows it, and stays usable. */
    @Published private(set) var compressingSeries = false
    private var toldNoRoomToCompress = false
    /** Active multi-frame capture progress (Bayer burst merge); non-nil locks shutter/switches until the merged DNG is written. */
    @Published private(set) var stackProgress: StackProgress?
    /** True while a multi-frame capture or merge is in progress (`T3.1` / `T3.4`). */
    var isMerging: Bool { stackProgress != nil }
    /** Unified Long Exposure mode (Wave 5 Bayer + Wave 6 30 fps Video); starts off on launch so everyday shooting is untouched. */
    @Published private(set) var longExposureMode = false {
        didSet {
            guard oldValue != longExposureMode else { return }
            handheldHintChanged()
            sharpSubjectNoteChanged()
        }
    }
    /**
     DOUBLE mode (beside LONG): two shots laid over each other in one photo. The first press holds a Bayer raw and blends
     it into the viewfinder as the merge will (`refreshDoublePreview`), the second takes its own and saves both as one
     (`DoubleExposure`).
     Starts off on launch.
     */
    @Published private(set) var doubleExposureMode = false
    /** DOUBLE mode holds a first shot: the next shutter press takes the second. */
    @Published private(set) var doubleFirstHeld = false
    /** The held first shot as the viewfinder showed it (upright, 512 px), laid faintly over the picture; nil without one. */
    /**
     DOUBLE mode's first shot as the viewfinder saw it: its 512 px linear copy at the shutter (pass 1's units) and how it
     was framed; nil when none is held (or the viewfinder had no copy).
     */
    private var doubleHeld: (image: PreviewImage, id: Int, view: DoubleExposurePreview.View)?
    private var doubleHeldIds = 0
    /** What the viewfinder was last given to blend (`renderer.heldFrame`). */
    private var doublePreviewShown: ViewfinderRenderer.HeldFrame?
    /** DOUBLE mode's held first shot (its DNG and what the saved photo needs from it). */
    private var doubleFirst: DoubleExposureFirst?
    /** One of DOUBLE mode's two shots is being taken: the shutter waits for it, and the mode can't change meanwhile. */
    private var doubleBusy = false
    /** True when the active session runs the 30 fps video pipeline (Video mode or a 30 fps Long Exposure preset). */
    var usesVideoPipeline: Bool {
        videoMode || (longExposureMode && settings.longExposurePreset.usesVideoPipeline)
    }
    /** Post-capture Smooth / Trails / Hybrid look picker state for a finished 30 fps video long exposure (T5.3). */
    struct LongExposureResultState {
        let preset: LongExposurePreset
        let frameCount: Int
        let elapsedSeconds: Double
        let tier: VideoTier
        var selectedLook: LongExposureLook
        var previewImage: UIImage?
        var isRenderingPreview: Bool = false
        var isSaving: Bool = false
        /** The person is being looked for in the kept frames. */
        var isFindingSubject: Bool = false
        /** A person was found to keep sharp. */
        var hasSubject = false
        var sharpSubject = true
    }
    @Published private(set) var longExposureResult: LongExposureResultState?
    private struct PendingVideoLongExposure {
        let accumulator: LongExposureAccumulator
        let name: String
        let settings: CameraSettings
        let date: Date
        let frameNumber: Int
        let deviceDegrees: Int
        let isFront: Bool
        let lensLabel: String
        let lensModel: String
        let fNumber: Double
        let focalLength35mm: Double
        let iso: Float
        let gps: CLLocation?
        let meter: MeterArea
        let spotMetered: Bool
        let mayHaveFace: Bool
        let digitalZoom: Float
        let tier: VideoTier
        let asShot: DevelopParams
    }
    private var pendingVideoLongExposure: PendingVideoLongExposure?
    private var videoLongExposureTask: Task<Void, Never>?
    /** Frames kept for a sharp subject, only while a long exposure that started with one tracked is running. */
    private var leSnapshots: LongExposureSnapshots?
    /** A 30 fps video long exposure is running: exposure and white balance stay as metered at the shutter. */
    private var videoLeHold = false
    /** The person to keep sharp: the best kept frame's face and still parts, the whole person where those can't be told. */
    private var leMoment: LongExposureSubjectMoment?
    private var leSubjectTask: Task<Void, Never>?
    /** The kept frames still to be searched for the person, held until the search has run to its end. */
    private var leSearch: (snapshots: LongExposureSnapshots, accumulator: LongExposureAccumulator, orientation: Int)?
    private var lePreviewTask: Task<Void, Never>?
    private let leThumbRenderer = ThumbnailRenderer()
    /** The scene's light, by which `BurstMode.auto` picks 1, 4 or Burst frames (`LowLight`); follows the viewfinder exposure. */
    @Published private(set) var lightLevel = LowLight.Level.none
    /** The scene is dark enough for `BurstMode.auto` to merge Bayer frames. */
    var lowLight: Bool { lightLevel.isLowLight }
    /** The followed subject's box for a burst: the tracking frame's middle and size, else the locked point alone. */
    private var currentSubjectSeed: BurstSubject.Seed {
        BurstSubject.Seed(centre: trackMark?.centre ?? lockPoint, size: trackMark?.size)
    }
    /** The Night capsule's choice (PHOTO mode): off on every launch, never turned on by the app itself. */
    @Published private(set) var nightMode: NightMode = .off
    /** The photo shutter can run a Night burst at all: photo mode, a RAW lens with Bayer frames, no flash. */
    var nightAvailable: Bool {
        takesPhotos && !longExposureMode && !doubleExposureMode && !controller.shootsJpeg && !bayerMissing
            && (info?.hasFlash != true || settings.flash == .off)
    }
    /** The Night capsule is on screen: chosen, or offered because the scene is dark (and the hint is on). */
    var nightCapsuleVisible: Bool {
        nightAvailable && (nightMode.isOn || (settings.nightHint && lowLight))
    }
    /** The next photo shutter press shoots a Night burst. */
    var nightActive: Bool { nightAvailable && nightMode.isOn }
    /** True when the next photo shutter press will run Bayer burst merge (burstMode merges + flash off + RAW lens + photo mode). */
    var bayerBurstActive: Bool {
        takesPhotos && !longExposureMode && !doubleExposureMode && !controller.shootsJpeg && !bayerMissing
            && (settings.burstMode.merges(lowLight: lowLight) || nightMode.isOn)
            && (info?.hasFlash != true || settings.flash == .off)
    }
    /**
     * The next photo's DNG will be stored as lossy JPEG XL: the RAW button says "RAW JXL". The shot's own conditions
     * (developShot's `compress`), as far as they are known before the shutter.
     */
    var nextShotCompressesRaw: Bool {
        let s = settings
        // 48 MP ProRAW's zoomed sensor crop is over the size that is compressed (see useHiRes in shutter).
        let hiRes = !bayerBurstActive && !longExposureMode && !doubleExposureMode && s.zoomMode == .zoom && recording == .proRaw
            && (info?.maxPhotoPixels ?? 0) >= ZoomPolicy.hiResMinPixels && digitalZoom >= ZoomPolicy.hiResMinDigitalZoom
        // A timelapse's frames (takesPhotos is false there) are compressed after the series (`compressesSeries`).
        return s.compressRaw && s.keepDng && takesPhotos && !controller.shootsJpeg && !hiRes
    }
    /** A lens with ProRAW only (chosen: Bayer) has no Bayer frames to merge. */
    private var bayerMissing: Bool { recording == .proRaw && settings.rawFormat == .bayer }
    /** Classified holding stability from CoreMotion (`T3.3`); advisory only, never overrides manual exposure. */
    @Published private(set) var stabilityState: StabilityState = .handheld
    /** True while `CMDeviceMotion` is delivering gyro + userAcceleration samples (false on accelerometer fallback). */
    @Published private(set) var stabilityAvailable = false
    /** The shutter ring shows the merge: the next shot merges frames (amber ring), or frames are being captured. */
    var mergeArmed: Bool { stackProgress != nil || plannedBurstFrames != nil }
    /** Frames the next shot will merge, nil when it is a single photo: the merge button's note, the shutter's ring and "Hold still". */
    var plannedBurstFrames: Int? {
        #if DEBUG
        if probing, let frames = probeFrames { return frames }
        #endif
        guard status == .ready, bayerBurstActive else { return nil }
        // DR's tail frames count too.
        return max(1, burstBaseFrames) + (settings.burstHighlightBracket
            ? BurstCapturePlan.highlightBracketTailOffsets.count : plannedDr.tailOffsets.count)
    }
    /**
     * Said after a tap on the merge button: how many frames the next photo merges (Night's when Night is on, whatever
     * Burst merge says), or why it merges none. Nil when Off says it all.
     */
    var mergeNote: String? {
        if let frames = plannedBurstFrames {
            return nightActive ? tr("Night merges %s", trFrames(frames)) : trFrames(frames)
        }
        guard status == .ready, settings.burstMode != .off else { return nil }
        if controller.shootsJpeg || bayerMissing { return tr("no Bayer RAW on this lens") }
        if info?.hasFlash == true, settings.flash != .off { return tr("not with flash") }
        return settings.burstMode == .auto && !lowLight ? tr("enough light, one frame") : nil
    }
    /** How DR goes into the next burst: the same choice the shutter makes (see `DrBurstPlan`). */
    private var plannedDr: DrBurstPlan.Choice {
        DrBurstPlan.choose(drEv: activeDrEv, userBracket: settings.burstHighlightBracket, night: nightActive,
                           maxBracket: controller.maxBracketCount, baseFrames: burstBaseFrames,
                           availableMB: CameraController.procAvailableMemoryMB(),
                           hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
    }
    /** Base frames of the next burst: Night's (by the hold), else Burst merge's (by the light when Auto). */
    private var burstBaseFrames: Int {
        nightActive ? NightPlan.frameCount(mode: nightMode, state: stabilityState, baseFrames: settings.burstFrameCount)
            : settings.burstMode.frames(light: lightLevel, burstFrames: settings.burstFrameCount)
    }
    /**
     * How long the next merged shot's frames take, for the shutter's badge: the plan the capture builds,
     * from the live exposure. Nil for a single photo or before the first frame. Shaky hands make the frames shorter and
     * more (`BurstMotionMeter`) at the same total, so they don't change it.
     */
    func plannedBurstSeconds() -> Double? {
        #if DEBUG
        if probing, let frames = probeFrames { return Double(frames) / (frames == 4 ? 30 : 15) }
        #endif
        guard plannedBurstFrames != nil else { return nil }
        let frames = controller.frames
        guard frames.iso > 0, frames.exposureSeconds > 0, frames.isoRange.upperBound > 0,
              frames.exposureRangeNs.upperBound > 0 else { return nil }
        let limits = BurstExposureLimits(minIso: frames.isoRange.lowerBound, maxIso: frames.isoRange.upperBound,
                                         minDurationNs: frames.exposureRangeNs.lowerBound,
                                         maxDurationNs: frames.exposureRangeNs.upperBound)
        var durationNs = manualExposure?.exposureNs ?? Int64((Double(frames.exposureSeconds) * 1e9).rounded())
        var iso = manualExposure?.iso ?? frames.iso
        // As in `captureBayerBurst`: ISO and shutter by hand win over Night, and they and AE LOCK over Exposure and DR.
        if nightActive, manualExposure == nil,
           let night = NightPlan.make(mode: nightMode, state: stabilityState, meteredDurationNs: durationNs,
                                      meteredIso: iso, limits: limits, baseFrames: burstBaseFrames) {
            durationNs = night.frameDurationNs
            iso = night.iso
        }
        let dr = plannedDr
        return BurstCapturePlan.build(
            baseFrames: burstBaseFrames, maxBracketCount: controller.maxBracketCount,
            meteredDurationNs: durationNs, meteredIso: iso,
            baseEv: manualExposure != nil || aeLock.isShown ? 0
                : HighlightProtection.captureTargetEv(exposureEv: settings.exposureEv, drEv: dr.baseDrEv),
            tailEvOffsets: settings.burstHighlightBracket ? BurstCapturePlan.highlightBracketTailOffsets : dr.tailOffsets,
            limits: limits
        ).captureSeconds
    }
    private var holdStill = HoldStillHint()
    private static let holdStillKey = "holdStill"
    private var handheldHint = HandheldHint()
    private var handheldHintTask: Task<Void, Never>?
    private static let handheldKey = "handheld"
    private var sharpSubjectNote = SharpSubjectNote()
    private static let sharpSubjectKey = "sharpSubject"
    private var burstStopFlag: BurstStopFlag?
    private var burstStoppedByThermal = false
    private var burstStartedAt: Date?
    /** The "prop the phone" hint is said once a launch: a hand-held Night shot in the dark would repeat it every time. */
    private var propHintShown = false
    /** The tracked subject's place for a Bayer burst that merges around it; nil otherwise. */
    private var burstSubjectSeed: BurstSubjectSeedBox?
    private var burstTimer: Task<Void, Never>?
    /** Settings › Collect tuning data (TuningData): shots still to collect and shots collected. */
    @Published private(set) var tuning = TuningData.state()
    /** The newest saved photo or video thumbnail, for the button next to the shutter. */
    @Published private(set) var lastShot: UIImage? {
        didSet { lastShotTimelapse = nil }
    }
    /** The last thing shot is a timelapse: the gallery button then opens the grid, where it lies, not a photo. */
    private var lastShotTimelapse: String?
    var lastShotIsTimelapse: Bool { lastShotTimelapse != nil }
    /** The messages in the viewfinder's top stack (levels: `NoticeLevel`). */
    @Published var notices: [Notice] = []
    /** The newest message; setting one posts it as info, which goes by itself. */
    var message: String? {
        get { notices.message }
        set { notices.message = newValue }
    }

    /**
     * A yellow notice that stays while `about`'s state lasts (cleared by `clearNotice`) or until tapped away. It never
     * replaces a red notice about the same state: that one is worse news and stays until dismissed (or until its owner
     * clears it when the state is over).
     */
    func warn(_ text: String, about state: NoticeState) {
        if notices.contains(where: { $0.key == state.rawValue && $0.level == .critical }) { return }
        notices.post(Notice(text, level: .warning, icon: state.icon, key: state.rawValue))
    }

    /** A red notice with a haptic that stays until dismissed, with `action` when there is something to do. */
    func fail(_ text: String, about state: NoticeState? = nil, action: NoticeAction? = nil) {
        notices.post(Notice(text, level: .critical, icon: state?.icon, key: state?.rawValue, action: action))
    }

    /** `state` is over: its notice goes. */
    func clearNotice(_ state: NoticeState) { notices.clear(key: state.rawValue) }

    /**
     * A recording could not start because of [limit] (heat, space, battery): red, with the limit's icon, under a key of
     * its own per limit, so the limit's warnings don't replace it and it goes when a recording does start (or, for heat,
     * when the phone cools down).
     */
    private func failRecordingStart(_ text: String, because limit: NoticeState) {
        notices.post(Notice(text, level: .critical, icon: limit.icon, key: Self.refusalKey(limit)))
    }

    private static func refusalKey(_ limit: NoticeState) -> String { NoticeState.recordRefused.rawValue + "." + limit.rawValue }

    /** A recording started after all: the refusals before it no longer hold. */
    private func clearRecordingRefusals() {
        for limit in [NoticeState.thermal, .storage, .battery] { notices.clear(key: Self.refusalKey(limit)) }
    }
    /** The lens without RAW whose "lower quality" note was shown last (Settings › Show cameras without RAW). */
    private var notedJpegLens: String?
    /** Press and hold: show the auto develop without the look. */
    @Published private(set) var compare = false
    /** The current side's lenses (UW / W / T). */
    @Published private(set) var lenses: [CameraController.Info] = []
    /** Unified zoom factor relative to W (`1.0`), active in `ZoomMode.zoom` (reset on facing switch / lensSwitch). */
    @Published private(set) var displayZoom: Float = 1.0
    /** Per-lens digital crop factor (`displayZoom / activeLens.zoomFactor >= 1`), applied in ViewfinderRenderer and develop. */
    @Published private(set) var digitalZoom: Float = 1.0
    /** Preset pills for `ZoomMode.zoom` (`0.5`, `1`, `2`, `5`...). */
    @Published private(set) var zoomPresets: [ZoomPolicy.Preset] = []
    private var hasOpenedCamera = false
    /**
     * The camera session is interrupted (a call, Siri, another app): see sessionInterrupted. The screen pauses the
     * viewfinder meanwhile (`Viewfinder(paused:)`), so the GPU doesn't develop the frozen last frame four times a second.
     */
    @Published private(set) var interrupted = false {
        // However the interruption ends (resumed, restarted, left the app), its warning goes with it.
        didSet { if !interrupted && oldValue { clearNotice(.interrupted) } }
    }
    /** Automatic restarts after a session runtime error in a row (sessionFailed), and when the last one began. */
    private var sessionRestarts = 0
    private var lastSessionRestart: TimeInterval = 0
    private static let maxSessionRestarts = 2
    /** Waits for an overheated phone to cool, then starts the camera again (cameraOverheated). */
    private var heatRetry: Task<Void, Never>?
    /** A failure this long after the last restart counts as a new one: the cap is for a camera that fails at once, again and again. */
    private static let sessionRestartWindow: TimeInterval = 30
    /** Heat: how hot the phone is and what the camera does about it (ThermalPolicy). */
    private let thermal = ThermalMonitor()
    /** The thermometer next to the shutter: the phone is hot enough (serious or worse) for the camera to hold back. */
    @Published private(set) var thermalHot = false
    /** Critical or worse: the thermometer turns red, as its notice's bar (orange before). */
    @Published private(set) var thermalCritical = false
    #if DEBUG
    /** Debug builds only: the heat level forced by Settings › Debug (see ThermalMonitor.fakeLevel); nil = real readings. */
    @Published private(set) var fakeThermal: ThermalLevel? = ThermalMonitor.launchFakeLevel
    func setFakeThermal(_ level: ThermalLevel?) {
        fakeThermal = level
        thermal.fakeLevel = level
    }

    /** Debug Bayer burst probe state (Settings › Saving › Diagnostics). */
    @Published private(set) var burstProbeRunning = false
    @Published private(set) var burstProbeStatus = ""

    /** Debug A/B switch for ProRAW exposure mode when exposureEv != 0. */
    func setProRawExposureMode(_ mode: ProRawExposureMode) {
        guard mode != settings.proRawExposureMode else { return }
        change { $0.proRawExposureMode = mode }
        controller.setProRawExposureMode(mode)
    }

    /** Runs 3 back-to-back 8-frame Bayer brackets (or maxBracketedCapturePhotoCount) and logs timings/memory/thermals. */
    func runBayerBurstProbe() {
        guard !burstProbeRunning, !videoMode, status == .ready else { return }
        burstProbeRunning = true
        burstProbeStatus = "Starting…"
        Task {
            await controller.waitForCaptures()
            do {
                let summary = try await controller.probeBayerBurst { [weak self] progress in
                    Task { @MainActor in self?.burstProbeStatus = progress }
                }
                burstProbeStatus = summary
            } catch {
                burstProbeStatus = "Failed: \(error.localizedDescription)"
            }
            burstProbeRunning = false
        }
    }
    #endif
    /** The photo viewfinder leaves out grain, halation and bloom while the phone is hot (video keeps what it records). */
    private var thermalLight = false
    private var frameGeneration = 0
    /** The skin models are loaded once a face shows in the viewfinder (SkinSegmenter.prewarm). */
    private var skinWarmed = false
    private var pendingSwitchZoom: Float?
    /** True while a lens switch is reconfiguring the session: the picture stays up but capture and mode changes wait. */
    @Published private(set) var switchingLens = false
    /** The open lens can stabilize video: the viewfinder shows its button then. */
    @Published private(set) var stabilizationAvailable = false
    private var activeFormatStabilizes = false
    @Published private(set) var frontAvailable = false
    @Published private(set) var flashAvailable = false
    /** The shutter sound can't be turned off here (the law, or before iOS 18): it plays whatever the setting says. */
    @Published private(set) var shutterSoundRequired = false
    /**
     * Focus lock point (upright normalised, as shown), or nil for continuous autofocus. Kept in `ring`: a followed
     * subject moves it many times a second, and only the ring's part of the screen needs to be drawn again for that.
     */
    private(set) var focusPoint: CGPoint? {
        get { ring.point }
        set {
            ring.point = newValue
            if focusLocked != (newValue != nil) { focusLocked = newValue != nil }
        }
    }
    /** Whether a focus point is set (the lock chip); changes only when focusPoint comes or goes. */
    @Published private(set) var focusLocked = false
    /** The focus ring's quickly changing state (focusPoint, trackMark), observed by the ring alone. */
    let ring = FocusRingState()
    /** Photo / Video switch; not remembered between starts. */
    @Published private(set) var videoMode = false
    /**
     * Timelapse: the video pipeline without sound, into a package on the gallery's Timelapse page (never Photos); `videoMode`
     * is set with it. Not remembered between starts.
     */
    @Published private(set) var timelapseMode = false
    /** TIMELAPSE's Interval: a RAW frame every few seconds (`interval`), on the photo pipeline, so `videoMode` is off with it. */
    @Published private(set) var intervalMode = false
    let interval = IntervalRecorder()
    private var intervalChanges: [AnyCancellable] = []
    /** The camera is being held still for a series that is about to start. */
    @Published private var seriesTask: Task<Void, Never>?
    /** Between the shutter and the first frame, while focus and exposure come to a stand: nothing else may be touched. */
    var seriesStarting: Bool { seriesTask != nil }
    /** The look a series is shot with (LookPick.text). */
    private var lookOfSeries: String?
    /** How the phone was held when the series started (currentDeviceDegrees). */
    private var seriesDegrees = 0
    /**
     * What the series took over and gives back at its end: the Exposure setting, whether white balance was free, ISO and
     * shutter parked by a lens that couldn't take them, and the two locks.
     */
    private var seriesHeld: (exposureEv: Float?, white: Bool, parked: ManualExposure?, aeLock: AeLock?, focus: Bool)?
    /** TIMELAPSE's Interval is on screen. */
    var intervalOn: Bool { timelapseMode && intervalMode }
    /** A series is being shot, or about to be. */
    var seriesRunning: Bool { interval.run != nil || seriesTask != nil }
    /** Plain photos: what only a photo has (merge, flash, DR, effects) is offered. */
    var takesPhotos: Bool { !videoMode && !timelapseMode }
    /** A take that just ended: the camera screen opens its editor. */
    @Published var timelapseToEdit: TimelapseManifest?
    /** Active video capture tier (Apple Log, 10-bit HLG, or SDR) for the current lens in video mode. */
    @Published private(set) var activeVideoTier = VideoTier.sdr
    /** Human-readable active video format summary (tier, resolution, FourCC, fps). */
    @Published private(set) var activeVideoSummary = ""
    /** Elapsed recording time in whole seconds, nil when not recording. */
    @Published private(set) var recordingSeconds: Int?
    /** White balance lock (the lock by Warmth, WB LOCK at the top), photo and video modes, separate from the other locks. */
    @Published private(set) var whiteBalanceLocked = false
    /** The lens in use can't hold a locked white balance ([carryManualValues]). */
    @Published private var whiteBalanceUnsupported = false
    /** What the screen shows as locked. */
    var whiteBalanceShownLocked: Bool { whiteBalanceLocked && !whiteBalanceUnsupported }
    /** White balance set by hand on the WB scale (whiteBalanceLocked is then true too); nil = auto or WB LOCK. */
    @Published private(set) var manualWhite: ManualWhite?
    /** ISO and shutter speed set by hand (photo mode); nil = auto exposure (or AE LOCK). */
    @Published private(set) var manualExposure: ManualExposure?
    /** ISO and shutter set by hand, set aside where they can't apply (video, a lens without them, the flash). */
    private var parkedExposure: ManualExposure?
    /** Photo's and video's own ISO and shutter (key: video mode), for the one not on screen; nil there = auto. */
    private var modeExposure: [Bool: ManualExposure?] = [:]
    /** A WB LOCK carried over a camera restart: the white (CIE xy) it held, locked again on the new camera. */
    private var lockedWhite: [Double]?
    /** The exposure-only lock (AE LOCK: the Exposure slider off 0, a long press); white balance stays automatic. */
    @Published private(set) var aeLock = AeLock()
    /** Either lock holds the exposure. */
    private var exposureHeld: Bool { aeLock.isOn }
    /** Live auto-develop exposure (EV) held while the exposure is locked so recomposing does not re-meter it. */
    private var lockedExposureEv: Float?
    /** Where the focus ring is being dragged (upright normalised, as shown), or nil; it focuses there on release. */
    @Published private(set) var dragPoint: CGPoint?
    /** focusPoint follows the subject a double-tap picked (settings.doubleTapTracking); the lock ends by itself once it is lost. */
    @Published private(set) var tracking = false {
        didSet { if oldValue != tracking { sharpSubjectNoteChanged() } }
    }
    /** The tracked subject was lost and the whole frame is being searched for it (`tracking` stays on). */
    @Published private(set) var searching = false
    /**
     * The tracking frame's eased middle and size (shares of the unzoomed picture); size nil while only the tapped patch
     * is followed, and the frame keeps its own size. Nil before the first answer: the frame stands at the focus point.
     */
    private(set) var trackMark: SubjectPick.Mark? {
        get { ring.mark }
        set { ring.mark = newValue }
    }
    private let subject = SubjectTracker()
    /** Tracking was asked for by hand, so a spot it can't follow is said out loud. */
    private var trackRequested = false
    /** The tracker was started for this lock and hasn't answered `.started` yet. */
    private var trackStarting = false
    /** What is followed is called (English), and the same while it is shown under the brackets. */
    @Published private(set) var subjectName: String?
    @Published private(set) var subjectLabel: String?
    private var labelTask: Task<Void, Never>?
    private var nameCue = SubjectPick.NameCue()
    /** How long the name stays under the brackets (s). */
    private static let labelSeconds: TimeInterval = 2
    /** Smallest move of a followed subject that sets the camera's focus and exposure points again. */
    private static let minRefocusMove = 0.02
    /** The tracked subject is out of sight (held for a moment): metering goes to the centre meanwhile. */
    private var subjectHidden = false
    private var sentHidden = false
    /** The locked or tracked spot in the unzoomed sensor frame, as the viewfinder is turned. */
    private var lockPoint = CGPoint(x: 0.5, y: 0.5)
    /** Where the tracked subject was tapped, when continuous autofocus may take over, and whether it has. */
    private var tappedPoint = CGPoint.zero
    private var followFrom: TimeInterval = 0
    /**
     * The LiDAR camera stands in for W only while a subject is followed (LidarSwap): a swap is under way; when the
     * last subject stopped being followed; the next check (the hold after tracking, a refused swap's retry).
     */
    private var lidarSwapping = false
    private var lidarSwappedAt: TimeInterval?
    /** A run time error around a swap, waiting to see whether the session got over it. */
    private var lidarErrorCheck: Task<Void, Never>?
    private var trackingEndedAt: TimeInterval?
    private var lidarCheck: Task<Void, Never>?
    private var following = false
    /** Since when the tracked subject has been out of sight. */
    private var hiddenSince: TimeInterval?
    private var lastFocusMove: TimeInterval = 0
    /** The point the camera last focused on while tracking. */
    private var sentFocus: CGPoint?
    /** Counts captures: the UI's shutter feedback. */
    @Published private(set) var shutterCount = 0
    /** The raw format the current lens records (ProRAW when Bayer isn't available). */
    @Published private(set) var recording = RawFormat.bayer
    /** Upright raw size of the current lens: the viewfinder's aspect ratio. */
    @Published private(set) var aspect: CGFloat = 3.0 / 4.0
    /** RGB levels of the live develop (settings.showHistogram): nil when off or before the first one. Observed by the histogram view alone. */
    let histogramState = HistogramState()
    /**
     * How far the phone is turned clockwise from upright portrait (continuous degrees, unwrapped across 360°), for the
     * level line; nil while the level is off or the phone lies flat. Observed by the level overlay alone.
     */
    let levelState = LevelState()
    private let motion = CMMotionManager()
    /** CoreMotion's samples arrive here, off the main thread (see MotionFeed). */
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "RawBoy-motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    private let motionFeed = MotionFeed()
    /** The QR code in the viewfinder (settings.scanQr), or nil. */
    @Published private(set) var qrCode: QrPayload?
    private var qrTracker = QrTracker()
    /** When the "the lens looks smudged" warning shows and goes (iOS 26's smudge detection, see CameraController). */
    private var lensSmudge = LensSmudgePolicy()

    private var info: CameraController.Info?
    private var startTask: Task<Void, Never>?
    /** A start is under way (`startTask` itself stays set after it). */
    private var cameraStarting = false
    /** Stabilization was switched while the camera was restarting: checked once when it is up. */
    private var stabilizationUnchecked = false
    /** The frame size the renderer was last told. */
    private var frameSize = CGSize.zero
    /** A lens or mode switch waiting for the shots still being captured before it restarts the session (switchTo). */
    private var switchTask: Task<Void, Never>?
    /** The full-screen gallery is up (CameraScreen: galleryOpened / galleryClosed). */
    private var galleryOpen = false
    private var galleryOpenedAt: TimeInterval = 0

    /** Idle power saving (IdlePolicy): the stage the screen shows. */
    @Published private(set) var idleStage = IdleStage.awake
    /** The Tripod switch: no stages until it is off or the camera is left. */
    @Published private(set) var tripod = false
    private var idle = IdlePolicy(now: 0)
    private var idleTask: Task<Void, Never>?
    private var batteryObserver: NSObjectProtocol?
    private var wasCharging = false
    private var cameraAsleep = false
    /** The idle rules' "warm, saving power" warning is up: the next activity takes it away. */
    private var fingersDown = false
    private var settingsOpen = false
    private var panelOpen = false
    private var wokenByButton = false
    /** When the viewfinder last went back to its full rate (a recording waits a moment after it). */
    private var fullRateSince: TimeInterval = 0
    private var idleQr: QrPayload?
    /** Waits out the gallery's first seconds, then stops the camera under it. */
    private var gallerySuspendTask: Task<Void, Never>?
    /** The camera is stopped because the gallery covers it: closing the gallery starts it again. */
    private var suspendedForGallery = false
    /**
     * Long enough for the usual glance (shoot, tap the thumbnail, look, back) to keep the camera running with its locks
     * and focus point; a longer visit stops it. Stopping drops AE/WB LOCK, a long-press AE LOCK and the focus point, and
     * the camera takes a moment to come back.
     */
    fileprivate static let gallerySuspendDelayNs: UInt64 = 20_000_000_000
    private var recorder: VideoRecorder?
    private var recordingTask: Task<Void, Never>?
    /** The record button's start waiting for the camera's full frame rate (see shutter). */
    private var pendingVideoStart: Task<Void, Never>?
    /** Recordings stopped whose file is still being finished (`VideoRecorder.stop`): a new one waits for them. */
    private var finishingRecordings = 0
    private var audioGranted = false
    /** The microphone is in the capture session (video mode with access). */
    private var microphoneIn = false
    private var active = false
    /** The phone's position while geotagging is on and the app is in front. */
    private let location = LocationTracker()

    /** The latest analysed viewfinder frame (photo mode). */
    private struct Live {
        let base: PreviewImage
        let stats: SceneStats
        let defaults: DevelopParams
        let auto: DevelopParams
        /// The AE compensation `auto` took back out of the frame (see `easedExposure`).
        var captureEv: Float = 0
        /// The copy has DOUBLE mode's held first shot blended in (`refreshDoublePreview`): metered as the merge will be,
        /// but not the scene alone, so it calibrates nothing.
        var blended = false
    }
    private var live: Live?
    /** DR Auto's pick from the live frames (see `DrAuto`); reset with the live copy and when DR is not Auto. */
    private var drAuto = DrAuto() {
        didSet { if drAuto.level != drAutoLevel { drAutoLevel = drAuto.level } }
    }
    /** `drAuto.level`, published only when it changes (the quick DR switch shows it). */
    @Published private(set) var drAutoLevel = 0
    /** The held exposure's develop from before `dropLive`: the next frame takes its tone over. */
    private var heldTone: DevelopParams?
    /**
     The last analysed scene's key from before `dropLive`, for a shot taken before the next frame is analysed: a ProRAW
     through a manual exposure is matched to it, else it comes out darker. Never used to calibrate.
     */
    private var heldMatchKey: Float?
    /** Smoothed as-shot white balance and latest 512 px copy (for optional histogram) in video mode. */
    private var videoDefaults = DevelopParams()
    private var videoBase: PreviewImage?
    private var analysing = false
    private var luts: [String: LutData] = [:]
    private var films: [String: FilmData] = [:]
    /** Least recently used first; the caches keep `lookCacheLimit` entries (the current look and the swipe's neighbours). */
    private var lutOrder: [String] = []
    private var filmOrder: [String] = []
    private static let lookCacheLimit = 6
    nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    /** Developments under way, and the timer that drops the idle export GPU developer. */
    private var developsInFlight = 0
    private var gpuIdleTask: Task<Void, Never>?
    private static let gpuIdleSeconds: UInt64 = 20
    /** Loads under way, so that one file is read once. */
    private var lutLoads: [String: Task<LutData, Error>] = [:]
    private var filmLoads: [String: Task<FilmData, Error>] = [:]
    private var saveTask: Task<Void, Never>?
    /** Develops the viewfinder's base copy small for the histogram, one at a time. */
    private let histogramRenderer = ThumbnailRenderer()
    private var histogramBusy = false

    /** Takes each shot from the shutter to Photos (queue on disk, retries, background); the develop itself is `developShot`. */
    let saver: PhotoSaver
    /** Files Photos refused, kept on the phone: the status line offers to save them again. */
    @Published private(set) var unsaved = 0
    /** Shots develop one at a time (each needs a full-resolution decode) on one queue that keeps its GPU developer. */
    private let developQueue = DispatchQueue(label: "RawBoy-develop", qos: .userInitiated)
    private let exportGpu = ExportGpu()

    /**
     * A phone sensor is roughly as noisy as the camera raws the auto denoise was tuned on at ~4x its ISO (selfie
     * sensors, smaller still, 8x): NoiseSelfTuning's defaults. Bayer RAW on iPhones nobody here has tuned learns its own
     * per lens from the shots' measured noise.
     */
    private nonisolated static func noiseIsoScale(lensKey: String, front: Bool, proRaw: Bool) -> Float {
        NoiseSelfTuning.scale(lensKey: lensKey, front: front, model: DeviceReport.modelIdentifier, proRaw: proRaw)
    }
    /** Exposure is metered on the middle half of the frame's width and height (owner's choice), unless tapped. */
    private static let meterCentre = MeterArea.centre(0.5)
    /**
     * How the phone is held (0, 90, 180 or 270 degrees clockwise from upright portrait), driven continuously by
     * CoreMotion gravity (with hysteresis and flat-pose memory) and seeded from system orientation as fallback.
     * Shared by still capture, video recording and tap metering. The tracker lives in `motionFeed`.
     */
    private var orientationObserver: NSObjectProtocol?
    /**
     * The iPhone's video frames are more saturated than the raw: fitted on 30 ProRAW shots (viewfinder 512 px copy at
     * the shutter vs the raw's, all lenses; Documents/debug + DeviceDngTests), log-chroma slope 0.58 (chroma error
     * halved; white balance already matched). Their tone curve is undone too (toneCurve, Helpers.metal).
     */
    private static let frameSaturation: Float = 0.58

    /** Camera grain is twice as fine as the film-scaled default (owner's preference). */
    private nonisolated static let grainSizeScale: Float = 0.5
    /** The soft B&W stocks have finer grain. */
    private nonisolated static func grainSizeScale(_ s: CameraSettings) -> Float {
        let soft = s.monoMode && [Looks.trixSoft.id, Looks.doubleXSoft.id].contains(s.look.id)
        return soft ? grainSizeScale * 0.7 : grainSizeScale
    }

    init() {
        Perf.once("launch.vm")
        saver = PhotoSaver(gallery: gallery)
        gallery.editing.decodeQueue = developQueue
        observeMemoryWarnings()
        // The camera's screen watches this object alone; the viewfinder all but stops behind a series' black screen.
        intervalChanges = [
            interval.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() },
            // Another choice: what the last refusal said is missing no longer holds.
            interval.$settings.dropFirst().removeDuplicates().sink { [weak self] _ in self?.clearRecordingRefusals() },
            interval.$dark.dropFirst().sink { [weak self] dark in self?.renderer.idleFps = dark ? 1 : nil },
            // A long export keeps the screen on, in the editor or out of it.
            SeriesExports.shared.$job.map { $0 != nil }.combineLatest(SeriesExports.shared.$hot).removeDuplicates { $0 == $1 }
                .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateIdleTimer() },
            // Keeps the screen on while on the charger (`updateIdleTimer`).
            compressor.$running.removeDuplicates().sink { [weak self] on in
                self?.compressingSeries = on
                self?.updateIdleTimer()
            },
        ]
        compressor.enabled = settings.compressRaw
        compressor.allowed = { [weak self] in self?.roomToCompress ?? false }
        compressor.memory = Self.memoryToCompress
        compressor.onNoSpace = { [weak self] in self?.noRoomToCompress() }
        compressor.onRatio = { [weak self] ratio, format in self?.interval.settings.measured(ratio, format) }
        compressor.onSeries = { [weak self] in
            self?.toldNoRoomToCompress = false
            SeriesExports.shared.packageChanged()
        }
        // A package made at the moment a crash hit holds no take yet: its folder is dropped.
        TimelapseStore.removeUnfinished()
        #if DEBUG
        // Debug: RAWBOY_TIMELAPSE_DEMO=<video file> makes a package of it and opens its editor (the simulator has no camera).
        if let path = ProcessInfo.processInfo.environment["RAWBOY_TIMELAPSE_DEMO"] {
            Task { [weak self] in
                guard let self, let manifest = await self.keepTimelapse(URL(fileURLWithPath: path), moving: false) else { return }
                self.timelapseToEdit = manifest
            }
        }
        #endif
        #if DEBUG
        // Debug, for the simulator: RAWBOY_DEMO_QR=<a code's text> shows its bar, RAWBOY_DEMO_LONG=1 an unsaved long exposure's sheet.
        qrCode = ProcessInfo.processInfo.environment["RAWBOY_DEMO_QR"].map(QrPayload.parse)
        if ProcessInfo.processInfo.environment["RAWBOY_DEMO_LONG"] != nil {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                self?.longExposureResult = LongExposureResultState(
                    preset: LongExposurePreset.allCases[0], frameCount: 150, elapsedSeconds: 5, tier: .sdr, selectedLook: .smooth)
            }
        }
        #endif
        #if DEBUG
        // Debug: RAWBOY_TIMELAPSE_AUTOTEST=<seconds> records a timelapse of that length by itself, then the editor autotest runs.
        if let seconds = ProcessInfo.processInfo.environment["RAWBOY_TIMELAPSE_AUTOTEST"].flatMap(Double.init) {
            Task { [weak self] in
                for _ in 0..<120 where self?.status != .ready { try? await Task.sleep(nanoseconds: 500_000_000) }
                guard let self, self.status == .ready else { return }
                self.setTimelapseMode(true)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self.shutter()
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                self.stopRecording()
            }
        }
        #endif
        saver.developer = { [weak self] shot in
            guard let self else { throw CameraController.Failure(message: "camera closed") }
            return try await self.developShot(shot)
        }
        saver.onFinished = { [weak self] in
            Perf.mark("shot.done")
            self?.pending -= 1
        }
        saver.onThumbnail = { [weak self] in self?.setLastShotFromSave($0) }
        saver.onMessage = { [weak self] in self?.message = $0 }
        saver.onFailure = { [weak self] text in self?.fail(text) }
        saver.onUnsavedFailure = { [weak self] text in
            self?.fail(text, about: .unsaved, action: NoticeAction(tr("Retry")) { self?.retryUnsaved() })
        }
        saver.onNoAccess = { [weak self] in self?.failNoAccess() }
        saver.onUnsavedChanged = { [weak self] count in
            self?.unsaved = count
            if count == 0 { self?.clearNotice(.unsaved) }
        }
        thermal.onChange = { [weak self] actions, events in self?.thermalChanged(actions, events) }
        unsaved = saver.unsaved
        Strings.choose(settings.language)
        if saver.recovered > 0 { message = tr("Recovered %s unsaved shots from last time", saver.recovered) }
        motionFeed.setShowLevel(settings.showLevel)
        #if DEBUG
        controller.setProRawExposureMode(settings.proRawExposureMode)
        #endif
        // UIDevice's orientation notifications are switched on with the tracking (startOrientationTracking) and off
        // with it again; here the scene's orientation seeds the tracker until then.
        seedOrientationFromSystem()
        controller.onFrame = { [renderer, subject, motionFeed, weak controller] buffer, time in
            guard !renderer.isRenderingPaused else { return }
            renderer.enqueue(buffer, time: time)
            let frame = renderer.frame
            subject.feed(buffer, time: time, rotation: frame?.rotation ?? CameraController.viewfinderRotation,
                         mirror: frame?.mirror ?? false, zoom: renderer.zoom,
                         held: motionFeed.withTracker { $0.degrees } / 90,
                         faces: !(controller?.metadataFaces ?? true))
        }
        controller.onDetections = { [subject] found in subject.detections(found) }
        // LiDAR's depth, for the tracker: turned as the frames it follows.
        controller.onDepth = { [subject, renderer] buffer, time in
            let frame = renderer.frame
            subject.feedDepth(buffer, time: time, rotation: frame?.rotation ?? CameraController.viewfinderRotation,
                              mirror: frame?.mirror ?? false)
        }
        subject.onResult = { [weak self] generation, event in
            Task { @MainActor in self?.subjectTracked(generation, event) }
        }
        renderer.onBase = { [weak self] base, time, blended in
            Task { @MainActor in self?.onViewfinderBase(base, time: time, blended: blended) }
        }
        // An older iPhone's GPU can't draw the full develop at 30 fps: the viewfinder drops its colour denoise first.
        renderer.onQualityChange = { [weak self] _ in
            Task { @MainActor in self?.publish() }
        }
        controller.onQr = { [weak self] text in
            Task { @MainActor in self?.qrSeen(text) }
        }
        controller.onLensSmudge = { [weak self] lens, reading in
            Task { @MainActor in self?.lensSmudgeSeen(lens, reading) }
        }
        controller.onInterrupted = { [weak self] reason in
            Task { @MainActor in self?.sessionInterrupted(reason) }
        }
        controller.onInterruptionEnded = { [weak self] in
            Task { @MainActor in self?.sessionResumed() }
        }
        controller.onRuntimeError = { [weak self] error in
            Task { @MainActor in self?.sessionFailed(error) }
        }
        controller.setScanQr(settings.scanQr)
        controller.setInstantCapture(settings.instantCapture)
        updateLensSmudge()
        Task { [weak self] in
            guard let self, self.lastShot == nil else { return }
            if let thumb = await self.gallery.loadStartupThumbnail() {
                if self.lastShot == nil { self.lastShot = thumb }
            }
        }
    }

    /** The status line's Retry: saves again the files Photos refused. */
    func retryUnsaved() { saver.retryUnsaved() }

    /** Photos may not be used: the shot waits here, and with one tap it, and those after it, stay in RawBoy. */
    private func failNoAccess() {
        fail(tr("No access to Photos. The shot is in RawBoy for now."), about: .unsaved, action: NoticeAction(tr("Keep here")) { [weak self] in
            guard let self else { return }
            setOnlyInRawBoy(true)
            saver.keepWaitingInApp()
            clearNotice(.unsaved)
        })
    }

    /** When a save last set `lastShot` (seconds since 1970, as the gallery's dates), 0 = never in this run. */
    private var lastShotSavedAt: Double = 0
    /** Waits for the gallery's next list before syncing the thumbnail (see syncLastShotFromGallery). */
    private var gallerySyncTask: Task<Void, Never>?
    /** How long syncLastShotFromGallery waits for a scan still running before it trusts the list it has. */
    private static let gallerySyncWaitNs: UInt64 = 3_000_000_000

    /** A save made a thumbnail: it is the newest shot, whatever list the gallery holds. */
    private func setLastShotFromSave(_ image: UIImage) {
        lastShot = image
        lastShotSavedAt = Date().timeIntervalSince1970
        gallerySyncTask?.cancel()
        gallerySyncTask = nil
    }

    /**
     * Refreshes the shutter thumbnail after the user closes the internal gallery (e.g. after deleting the latest shot).
     * The gallery's list can be older than the last save (a scan still running when it closed, or a save while it was
     * hidden): a newest item older than that save is only trusted once the next list arrives, or none did for a moment
     * (then the shot was deleted). A save meanwhile wins.
     */
    func syncLastShotFromGallery() {
        gallerySyncTask?.cancel()
        gallerySyncTask = nil
        // The gallery's photo list holds no timelapses: one that is still there stays on the button.
        if let id = lastShotTimelapse, TimelapseStore.load(id) != nil { return }
        let savedAt = lastShotSavedAt
        // A couple of seconds of slack: Photos dates the file a moment after the thumbnail was made.
        if let newest = gallery.items.first, newest.dateAddedSeconds + 2 >= savedAt {
            applyGalleryThumbnail(newest, savedAt: savedAt)
            return
        }
        if gallery.items.isEmpty && savedAt == 0 {
            lastShot = nil
            return
        }
        gallerySyncTask = Task { [weak self] in
            guard let gallery = self?.gallery else { return }
            let wait = Self.gallerySyncWaitNs
            let fresh: [GalleryItemGroup]? = await withTaskGroup(of: [GalleryItemGroup]?.self) { group in
                group.addTask { @MainActor in
                    for await items in gallery.$items.dropFirst().values { return items }
                    return nil
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: wait)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            guard let self, !Task.isCancelled, self.lastShotSavedAt == savedAt else { return }
            self.gallerySyncTask = nil
            guard let newest = (fresh ?? self.gallery.items).first else {
                self.lastShot = nil
                return
            }
            self.applyGalleryThumbnail(newest, savedAt: savedAt)
        }
    }

    private func applyGalleryThumbnail(_ item: GalleryItemGroup, savedAt: Double) {
        gallery.requestThumbnail(for: item, targetSize: CGSize(width: 160, height: 160)) { [weak self] img in
            // A save after the sync asked for this thumbnail is newer: keep it.
            guard let self, let img, self.lastShotSavedAt == savedAt else { return }
            self.lastShot = img
        }
    }

    // MARK: - Lifecycle

    /** Asks for camera access (once) and starts the camera. */
    func activate() {
        active = true
        resumeLongExposureResult()
        startIdleWatch()
        updateIdleTimer()
        // A series that wasn't compressed to the end goes on.
        compressor.wake()
        // Back in front: develops wait for the GPU, which is ours again, and files Photos refused are offered once more.
        saver.setForeground(true)
        thermal.start()
        // Active again without having been in the background (Control Center, a system alert) while the gallery keeps
        // the camera stopped: it stays stopped, with motion, until the gallery closes (galleryClosed starts both).
        // Back from the background with the photo editor up: nobody is about to take a photo, so the camera is not
        // started for the 20 s the gallery would give it (galleryClosed starts it). Only a camera that is off: one that is
        // running or starting (the editor came back at launch) still has to be stopped.
        let editing = galleryOpen && gallery.editing.editorOpen
        if editing, !hasOpenedCamera, startTask == nil { suspendedForGallery = true }
        #if DEBUG
        if editing { logCameraUnderEditor() }
        #endif
        let resting = galleryOpen && suspendedForGallery
        if !resting { startOrientationTracking() }
        // Location access taken away in the Settings app: geotagging can't work, so it shows as off.
        if settings.geotag && !location.authorized && !location.undetermined {
            change { $0.geotag = false }
            warn(tr("Geotagging turned off: no location access"), about: .location)
        }
        updateLocation()
        sessionRestarts = 0
        if resting { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            startIfReady()
        case .notDetermined:
            Task {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                if granted { startIfReady() } else { status = .needsPermission }
            }
        default:
            status = .needsPermission
        }
        // Back to the app with the gallery still up: the camera starts as usual and is stopped again under it.
        if galleryOpen { scheduleGallerySuspend(after: editing ? 0 : Self.gallerySuspendDelayNs) }
    }

    deinit {
        if let o = memoryWarningObserver { NotificationCenter.default.removeObserver(o) }
    }

    func deactivate() {
        // A recording never carries on in the background: the file is finished and kept.
        cancelPendingVideoStart()
        stopRecording()
        // Nor does a series: no camera in the background. Its frames are kept.
        endSeries(.interrupted)
        // Nothing stays resident in the background: look caches and the idle GPU developer go (a develop under way finishes first).
        trimLookCaches(keepCurrent: false)
        releaseExportGpu()
        // Any multi-frame capture (video LE, Bayer burst, Bayer LE) stops cleanly and keeps its frames: a quick return to
        // the app must not start the next bracket chunk.
        if videoLongExposureTask != nil || stackProgress != nil { burstStopFlag?.stop() }
        pauseLongExposureResult()
        // No GPU in the background: the queue waits on disk until the app is back (a shot already developing may finish).
        saver.setForeground(false)
        thermal.stop()
        active = false
        compressor.left()
        stopIdleWatch()
        updateIdleTimer()
        stopOrientationTracking()
        updateLocation()
        if saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            CameraSettingsStore.save(settings)
        }
        startTask?.cancel()
        startTask = nil
        switchTask?.cancel()
        switchTask = nil
        // Activating again starts the camera whatever the gallery did; it suspends the camera again if it is still up.
        gallerySuspendTask?.cancel()
        gallerySuspendTask = nil
        suspendedForGallery = false
        switchingLens = false
        pendingSwitchZoom = nil
        hasOpenedCamera = false
        if interrupted { interrupted = false }
        controller.stop()
        // Back in front the scene may be another: the slider's AE LOCK locks again once AE has settled.
        releaseManualExposure()
        parkedExposure = nil
        modeExposure = [:]  // both modes: leaving ends ISO and shutter by hand
        aeLock.release()
        setWhiteBalanceLock(false)
        focusPoint = nil
        stopTracking()
        endDrag()
        heatRetry?.cancel()
        heatRetry = nil
        clearQr()
        resetLensSmudge()
        // After the locks are released: nothing of the frame is kept.
        dropLive()
        heldMatchKey = nil  // another scene by the time we are back
        if status == .ready { status = .opening }
    }

    // MARK: - Session interruptions

    /** The camera session stopped on its own (call, Siri, another app, heat): stop a recording and say why. */
    private func sessionInterrupted(_ reason: AVCaptureSession.InterruptionReason?) {
        // Leaving the screen is also an "interruption" (the camera isn't available in the background): deactivate has it.
        guard active else { return }
        interrupted = true
        let why: String
        switch reason {
        case .videoDeviceInUseByAnotherClient, .audioDeviceInUseByAnotherClient: why = tr("another app is using the camera")
        case .videoDeviceNotAvailableWithMultipleForegroundApps: why = tr("the camera is not available with several apps on screen")
        case .videoDeviceNotAvailableDueToSystemPressure: why = tr("the phone is too hot")
        default: why = tr("the system took the camera")
        }
        if seriesRunning {
            endSeries(reason == .videoDeviceNotAvailableDueToSystemPressure ? .heat : .interrupted)
        } else if recorder != nil {
            stopRecording(failure: tr("Recording stopped: %s", why))
        } else if reason == .videoDeviceNotAvailableDueToSystemPressure {
            // The system resumes the session itself once the pressure is gone.
            fail(tr(Self.overheatedText), about: .interrupted)
        } else {
            warn(tr("Camera paused: %s", why), about: .interrupted)
        }
        // The frozen picture must not read as ready: the spinner shows and the shutter waits.
        if status == .ready { status = .opening }
        dropLive()
    }

    // MARK: - Heat

    /**
     * serious: a 24 fps screen, a simpler photo viewfinder, the thermometer; critical: the shots on disk wait
     * (nothing is developed) and a warning shows; a recording is finished and saved when the camera is about to go.
     */
    private func thermalChanged(_ actions: ThermalActions, _ events: [ThermalEvent]) {
        let wasCritical = thermalCritical
        thermalHot = actions.indicator
        updateLensSmudge()
        thermalCritical = actions.pauseDevelop
        if actions.pauseDevelop, stackProgress?.canStopEarly == true {
            stopBurstEarly(thermal: true)
        }
        renderer.thermalLimited = actions.throttleFps24
        saver.setThermalHold(actions.pauseDevelop)
        SeriesExports.shared.setHot(actions.pauseDevelop)
        // A followed subject costs less: fewer tracked frames, no whole-frame search after a loss.
        subject.setHot(thermal.policy.level >= .serious)
        controller.setDepthHot(thermal.policy.level >= .serious)
        updateLidar()
        // From the level, not only from the events: a phone that cooled down in the background reports none.
        if !actions.pauseDevelop { notices.clear(key: Self.refusalKey(.thermal)) }
        if !actions.indicator { clearNotice(.thermal) }
        if thermalLight != actions.lightPreview {
            thermalLight = actions.lightPreview
            publish()
        }
        for event in events {
            switch event {
            case .raised(.critical): fail(tr("The phone is very hot: photos are not developed until it cools down"), about: .thermal)
            case .raised(.shutdown): fail(tr("The phone is too hot: the camera is about to stop"), about: .thermal)
            case .cooled(.serious):
                // Down from critical (or worse): photos are developed again, so the red cards go.
                clearNotice(.thermal)
                notices.clear(key: Self.refusalKey(.thermal))
            case .cooled(.critical):
                // Down from "about to stop": still too hot to develop.
                notices.clear(key: Self.refusalKey(.thermal))
                fail(tr("The phone is very hot: photos are not developed until it cools down"), about: .thermal)
            case .cooled(.nominal), .cooled(.fair):
                // A "Recording stopped" card has a key of its own and stays until dismissed.
                clearNotice(.thermal)
                notices.clear(key: Self.refusalKey(.thermal))
            case .stopRecording(let shutdown):
                endSeries(.heat)
                if recorder != nil {
                    stopRecording(failure: shutdown ? tr("Recording stopped: the phone is too hot, the camera is about to stop")
                                                    : tr("Recording stopped: the phone is too hot"), about: .thermal)
                }
            default: break
            }
        }
        // Said only after a red card: a merely warm phone never said anything.
        if wasCritical, !actions.pauseDevelop { message = tr("The phone has cooled down") }
    }

    /** The interruption is over; the session runs again by itself. */
    private func sessionResumed() {
        guard interrupted else { return }
        interrupted = false
        if active, hasOpenedCamera, status == .opening {
            status = .ready
            // A slider moved during the interruption (not ready then) locks once AE has settled, as after a start.
            aeLock.cameraStarted(now: ProcessInfo.processInfo.systemUptime)
            // The interruption may have left the device on auto exposure.
            if let manualExposure { controller.setManualExposure(manualExposure) }
            syncLocks()
            updateLidar()
        }
        // The session restarted by itself under a sleeping screen: back to sleep.
        if idleStage == .asleep {
            cameraAsleep = true
            controller.pause()
        }
    }

    /** The session failed at run time. A media services reset was already restarted by the controller. */
    private func sessionFailed(_ error: AVError?, rechecked: Bool = false) {
        // Stopped under the gallery by us: whatever the stopping raised, the restart on closing starts afresh.
        guard active, !suspendedForGallery else { return }
        let sinceSwap = lidarSwappedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        // Reopening the camera for a LiDAR swap raises an error the session gets over by itself: restarting at once
        // would drop the tracking just started.
        if !rechecked, error?.code != .mediaServicesWereReset,
           LidarSwap.defersError(swapping: lidarSwapping, sinceSwap: sinceSwap) {
            recheckSession(error)
            return
        }
        if recorder != nil { stopRecording(failure: tr("Recording stopped: the camera stopped")) }
        // Nor does a series go on: the restarted camera would meter every frame by itself, and the video would flicker.
        if seriesRunning { endSeries(Self.tooHotForCamera ? .heat : .interrupted) }
        if Self.tooHotForCamera {
            // Restarting at once would only fail again.
            releaseManualExposure()
            resetLensSmudge()
            interrupted = false
            cameraOverheated()
            return
        }
        // A restarted session is back on auto exposure.
        releaseManualExposure()
        resetLensSmudge()
        if error?.code == .mediaServicesWereReset {
            // The device is new: the WB lock (or kelvin) and AE LOCK are gone with the old one, and the screen says so.
            aeLock.release()
            setWhiteBalanceLock(false)
            releaseFocus()
            aeLock.cameraStarted(now: ProcessInfo.processInfo.systemUptime)
            message = tr("The camera restarted")
            return
        }
        if interrupted { interrupted = false }
        // The session is down for good until it is started again. startIfReady stays shut while the failed start's task
        // is held, so release it and try again, a couple of times, before the screen says the camera is unavailable.
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastSessionRestart > Self.sessionRestartWindow { sessionRestarts = 0 }
        if sessionRestarts < Self.maxSessionRestarts {
            sessionRestarts += 1
            lastSessionRestart = now
            Self.log.error("session failed (\(error?.localizedDescription ?? "unknown", privacy: .public)): restart \(self.sessionRestarts)")
            startTask?.cancel()
            startTask = nil
            hasOpenedCamera = false
            // The restarted session meters afresh: the slider's AE LOCK waits for it (aeLock.cameraStarted).
            aeLock.release()
            syncLocks()
            releaseFocus()
            startIfReady()
            return
        }
        startTask?.cancel()
        startTask = nil
        switchingLens = false
        pendingSwitchZoom = nil
        status = .failed
        fail(tr("Camera error: %s", error?.localizedDescription ?? ""), about: .camera)
    }

    private static let overheatedText = "The phone has overheated: the camera is unavailable until it cools down. It will come back by itself"

    private static var tooHotForCamera: Bool { ProcessInfo.processInfo.thermalState == .critical }

    /** The camera failed on an overheated phone: say so instead of an error code, and start it again once cooler. */
    private func cameraOverheated() {
        startTask?.cancel()
        startTask = nil
        switchingLens = false
        pendingSwitchZoom = nil
        hasOpenedCamera = false
        status = .failed
        fail(tr(Self.overheatedText), about: .camera)
        heatRetry?.cancel()
        heatRetry = Task { [weak self] in
            repeat {
                // At least this long between tries.
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { return }
            } while Self.tooHotForCamera
            guard let self, self.status == .failed else { return }
            Self.log.notice("cooled down: starting the camera again")
            self.sessionRestarts = 0
            self.aeLock.release()
            self.syncLocks()
            self.releaseFocus()
            self.startIfReady()
        }
    }

    /** A second after the swap is over, restart as for any error unless the session runs and frames come again. */
    private func recheckSession(_ error: AVError?) {
        guard lidarErrorCheck == nil else { return }
        let errorAt = ProcessInfo.processInfo.systemUptime
        Self.log.notice("session error around a lidar swap: \(error?.localizedDescription ?? "unknown", privacy: .public)")
        lidarErrorCheck = Task { [weak self] in
            repeat {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            } while self?.lidarSwapping == true
            guard let self else { return }
            let recovered = await controller.recovered(since: errorAt)
            lidarErrorCheck = nil
            ObjectFinder.record("lidar swap error: \(recovered ? "session recovered" : "restart")")
            // A start under way replaces the session anyway.
            if !recovered, !switchingLens, !cameraStarting { sessionFailed(error, rechecked: true) }
        }
    }

    func openSettingsApp() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    private func startIfReady() {
        guard active, startTask == nil, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        if !hasOpenedCamera { status = .opening }
        cameraStarting = true
        startTask = Task {
            do {
                let back = CameraController.lenses(front: false, nonRaw: settings.nonRawLenses)
                let front = CameraController.lenses(front: true, nonRaw: settings.nonRawLenses)
                frontAvailable = !front.isEmpty
                guard !back.isEmpty else { throw CameraController.Failure(message: "no back camera") }
                let useFront = settings.front && frontAvailable
                let all = useFront ? front : back
                lenses = all
                zoomPresets = ZoomPolicy.presets(for: Self.zoomLenses(from: all, rawFormat: settings.rawFormat))
                if useFront != settings.front { change { $0.front = useFront } }
                let lens = info ?? all.first { $0.label == settings.lens } ?? all.first { $0.label == "W" } ?? all[0]
                info = lens
                let targetDigitalZoom: Float
                if settings.zoomMode == .lensSwitch {
                    displayZoom = lens.zoomFactor
                    targetDigitalZoom = 1.0
                } else {
                    if displayZoom < lens.zoomFactor * 0.99 { displayZoom = lens.zoomFactor }
                    targetDigitalZoom = max(1.0, displayZoom / max(lens.zoomFactor, 0.01))
                }
                if !hasOpenedCamera {
                    digitalZoom = targetDigitalZoom
                    renderer.zoom = targetDigitalZoom
                }
                flashAvailable = lens.hasFlash
                if !hasOpenedCamera { prewarmLook() }
                controller.setJpegExposure(settings.exposureEv)
                let wantVideo = usesVideoPipeline
                let wantFps = longExposureMode ? 30 : settings.videoFrameRate.rawValue
                recording = try await controller.start(lens, format: settings.rawFormat, video: wantVideo,
                                                       videoFps: wantFps,
                                                       videoTier: settings.effectiveVideoTier,
                                                       nonRaw: settings.nonRawLenses)
                guard !Task.isCancelled else { return }
                Perf.once("launch.camera")
                if controller.shootsJpeg && !wantVideo {
                    // Remembered, so it is known without RAW if the setting goes off again (and then left out).
                    CameraController.markWithoutRaw(lens)
                    // Once per lens switch, not again on every return to the app.
                    if notedJpegLens != lens.deviceId {
                        notedJpegLens = lens.deviceId
                        message = tr("%s has no RAW: photos are developed from the phone's JPEG, lower quality than RAW", lens.label)
                    }
                } else {
                    notedJpegLens = nil
                }
                shutterSoundRequired = controller.shutterSoundRequired
                controller.setMirrorFront(settings.mirrorFront)
                thermal.attach(device: controller.activeDevice)
                let size = controller.rawSize
                frameSize = size
                aspect = size.width / size.height
                frameGeneration &+= 1
                let committedZoom = pendingSwitchZoom ?? targetDigitalZoom
                pendingSwitchZoom = nil
                digitalZoom = committedZoom
                switchingLens = false
                if wantVideo {
                    let tier = controller.activeVideoTier
                    activeVideoTier = tier
                    activeVideoSummary = controller.activeVideoSummary
                    (stabilizationAvailable, activeFormatStabilizes) = controller.videoStabilizationSupport
                    let transfer: ViewfinderRenderer.Frame.InputTransfer
                    let scale: Float
                    switch tier {
                    case .appleLog:
                        transfer = .appleLog
                        scale = Float(VideoTransferMath.rawUnitScale)
                    case .hlg:
                        transfer = .hlg
                        scale = Float(VideoTransferMath.hlgRawScale)
                    case .sdr:
                        transfer = .displayInverse
                        scale = 1
                    }
                    renderer.setFrame(ViewfinderRenderer.Frame(
                        fullWidth: Int(size.width), fullHeight: Int(size.height),
                        scale: scale,
                        rotation: CameraController.viewfinderRotation,
                        mirror: lens.isFront,
                        toneCurve: false,
                        saturation: 1,
                        displayP3: tier == .sdr && controller.framesDisplayP3,
                        transfer: transfer,
                        videoPipeline: true,
                        generation: frameGeneration), zoom: committedZoom)
                    videoDefaults = DevelopParams()
                    videoBase = nil
                } else {
                    activeVideoSummary = ""
                    renderer.setFrame(ViewfinderRenderer.Frame(
                        fullWidth: Int(size.width), fullHeight: Int(size.height),
                        scale: settings.previewScale,
                        rotation: CameraController.viewfinderRotation,
                        mirror: lens.isFront,
                        toneCurve: true,
                        saturation: Self.frameSaturation,
                        displayP3: controller.framesDisplayP3,
                        transfer: .srgb,
                        videoPipeline: false,
                        generation: frameGeneration), zoom: committedZoom)
                }
                hasOpenedCamera = true
                // The session was just started: whatever interruption paused the viewfinder is over.
                // ...unless the system interrupted it again already (heat): then the spinner stays until it resumes.
                if interrupted && !controller.isInterrupted { interrupted = false }
                status = controller.isInterrupted ? .opening : .ready
                // Tracking in use before: its models are ready before the first double-tap (else the first one loads them).
                if settings.doubleTapTracking && UserDefaults.standard.bool(forKey: Self.hasTrackedKey) { ObjectFinder.warmUp() }
                clearNotice(.camera)
                carryManualValues()
                aeLock.cameraStarted(now: ProcessInfo.processInfo.systemUptime)
                if lens.label != settings.lens { change { $0.lens = lens.label } }
                if wantVideo { publish() }
                scheduleNeighborPreload()
                cameraStarting = false
                if stabilizationUnchecked {
                    stabilizationUnchecked = false
                    if videoMode, settings.videoStabilization, stabilizationAvailable, !activeFormatStabilizes {
                        switchTo(lens)
                        return
                    }
                }
                updateLidar()
            } catch let failure as CameraController.Failure where failure.noRaw && info.map({ $0.isFront || $0.label != "W" }) == true {
                // A newer switch replaced this start: it owns info, switchingLens and startTask now.
                guard !Task.isCancelled else { return }
                // A lens without any raw format (an iPhone 11 Pro's ultra-wide or selfie camera): leave it out from now on and start
                // the side's wide camera (or the back's, for a selfie camera without raw) instead.
                if let lens = info {
                    Self.log.notice("camera start: \(lens.label, privacy: .public)\(lens.isFront ? " (front)" : "", privacy: .public) has no RAW, left out")
                    CameraController.markWithoutRaw(lens)
                }
                info = nil
                startTask = nil
                startIfReady()
            } catch is CancellationError {
                // A newer switch replaced this start: it owns switchingLens, pendingSwitchZoom and startTask now.
                return
            } catch {
                // Same: a cancelled start must not clear the state of the one that replaced it.
                guard !Task.isCancelled else { return }
                Self.log.error("camera start: \(error.localizedDescription, privacy: .public), thermalState \(ProcessInfo.processInfo.thermalState.rawValue, privacy: .public)")
                if Self.tooHotForCamera {
                    cameraOverheated()
                    return
                }
                fail(tr("Camera: %s", error.localizedDescription), about: .camera)
                switchingLens = false
                pendingSwitchZoom = nil
                status = .failed
                startTask = nil
            }
        }
    }

    /** A point of the zoomed viewfinder, as the unzoomed sensor frame has it. */
    private func unzoom(_ v: Double) -> Double {
        Double(ZoomPolicy.unzoom(Float(v), digitalZoom: digitalZoom))
    }

    /** A point of the unzoomed sensor frame, as the zoomed viewfinder shows it. */
    private func rezoom(_ v: Double) -> Double {
        0.5 + (v - 0.5) * Double(max(1.0, digitalZoom))
    }

    /**
     * A press and hold on the picture, as Apple Camera's AE/AF LOCK: focus and meter at the point, then lock the
     * exposure once it has settled there. With ISO and shutter set by hand only the focus moves.
     */
    func lockFocusAndExposure(_ x: Double, _ y: Double) {
        // Not during a multi-frame capture: a new point refocuses and re-meters between the frames.
        guard status == .ready, !switchingLens, !isMerging else { return }
        // The old lock must be off the camera before the new point reaches it.
        if manualExposure == nil { releaseExposure() }
        // Never tracks: the press locks where the finger is.
        focusAt(x, y)
        if manualExposure == nil { aeLock.meterThenLock(now: ProcessInfo.processInfo.systemUptime) }
    }

    /**
     * Focus lock at a point of the viewfinder (upright normalised, as shown). [track]: follow the subject there (a
     * double-tap, a drag of a followed subject); a plain tap, or a press and hold, only locks the focus.
     */
    func focusAt(_ x: Double, _ y: Double, track: Bool = false) {
        guard status == .ready, !switchingLens else { return }
        // As Apple Camera: a new point ends the lock a press and hold made (the lock button's stays).
        if aeLock.fromPress { releaseExposure() }
        focusPoint = CGPoint(x: x, y: y)
        let willTrack = track
        // A tap that lets a followed subject go is the first of a double-tap that turns tracking off: its second tap
        // must not start it again (`trackFocusPoint`).
        if !track, tracking || trackStarting { tapEndedTracking = Date() }
        stopTracking()
        let ux = unzoom(x), uy = unzoom(y)
        lockPoint = CGPoint(x: ux, y: uy)
        // Focus first scans at the tap as usual; the tracker takes over from the next frame.
        trackStarting = willTrack
        if trackStarting {
            controller.setDepthWanted(true)
            subject.begin(ux, uy)
        }
        trackRequested = track
        controller.focusAt(ux, uy)
    }

    /**
     * Follow the subject at the locked point, whatever the setting says: a second tap on the ring, VoiceOver. The
     * tap's focus scan is already running, so only the tracker starts.
     */
    func trackFocusPoint() {
        guard settings.doubleTapTracking else { return }
        if let t = tapEndedTracking {
            tapEndedTracking = nil
            if Date().timeIntervalSince(t) <= FocusTap.doubleSeconds { return }
        }
        guard status == .ready, !switchingLens, focusPoint != nil, dragPoint == nil, !tracking else { return }
        trackRequested = true
        UserDefaults.standard.set(true, forKey: Self.hasTrackedKey)
        // Already started and its answer is coming: starting again would throw away the object being looked for.
        if trackStarting { return }
        trackStarting = true
        controller.setDepthWanted(true)
        subject.begin(lockPoint.x, lockPoint.y)
    }

    /** When a plain tap ended a followed subject: a quick second tap (a double-tap) leaves it ended instead of tracking again. */
    private var tapEndedTracking: Date?

    func releaseFocus() {
        focusPoint = nil
        stopTracking()
        endDrag()
        controller.releaseFocus()
    }

    private func stopTracking() {
        if tracking { trackingEndedAt = ProcessInfo.processInfo.systemUptime }
        defer { updateLidar() }
        subject.end()
        burstSubjectSeed?.set(nil)
        controller.setDepthWanted(false)
        trackStarting = false
        tracking = false
        searching = false
        sentFocus = nil
        subjectHidden = false
        sentHidden = false
        hiddenSince = nil
        following = false
        trackRequested = false
        trackMark = nil
        subjectName = nil
        nameCue = SubjectPick.NameCue()
        leSnapshots?.setPoint(nil)
        hideLabel()
    }

    /**
     * Opens the LiDAR camera for W while a subject is followed, and the plain W again `LidarSwap.holdSeconds` after
     * (LidarSwap decides; the controller refuses while a still is in flight, and this tries again).
     */
    private func updateLidar() {
        lidarCheck?.cancel()
        lidarCheck = nil
        guard status == .ready, !switchingLens, !cameraStarting, !lidarSwapping, let lens = info else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var i = LidarSwap.Inputs()
        i.tracking = tracking
        i.eligible = controller.lidarPossible
        i.onLidar = controller.lidarInUse
        // A sharp-subject long exposure counts too: the swap back after a lost subject would move the frame under it.
        i.recording = recorder != nil || pendingVideoStart != nil || leSnapshots != nil
        i.held = manualExposure != nil || manualWhite != nil || whiteBalanceLocked || exposureHeld
        i.hot = thermal.policy.level >= .serious
        i.sinceTracking = tracking ? 0 : trackingEndedAt.map { now - $0 } ?? .infinity
        switch LidarSwap.decide(i) {
        case .stay:
            // On the LiDAR camera with nothing followed: back to the plain one once the hold is over (or whatever
            // holds it now has gone).
            if i.onLidar && !i.tracking {
                checkLidar(after: max(0.25, min(1, LidarSwap.holdSeconds - i.sinceTracking)))
            }
        case .toLidar, .toPlain:
            let on = !i.onLidar
            lidarSwapping = true
            Task {
                let result = await controller.setLidar(on, lensId: lens.deviceId)
                lidarSwapping = false
                lidarSwappedAt = ProcessInfo.processInfo.systemUptime
                // Neither camera opened: start again from scratch, which also says so if that fails.
                if result == .failed {
                    if !switchingLens, let info { switchTo(info) }
                    return
                }
                let done = result == .done
                lidarSwapped()
                // A still in flight refused it: tried again shortly. Otherwise what changed meanwhile.
                if done { updateLidar() } else if controller.lidarPossible || controller.lidarInUse { checkLidar(after: 0.5) }
            }
        }
    }

    private func checkLidar(after seconds: Double) {
        lidarCheck?.cancel()
        lidarCheck = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            self?.updateLidar()
        }
    }

    /**
     * The other camera is open (or the swap was undone): the heat is read from it, and what tracking had set on the
     * old one is set again. The viewfinder isn't told: the frames keep their size and calibration, and the last one
     * stays up meanwhile.
     */
    private func lidarSwapped() {
        thermal.attach(device: controller.activeDevice)
        if videoMode, !switchingLens, let info {
            (stabilizationAvailable, activeFormatStabilizes) = controller.videoStabilizationSupport
            // The renderer is told of a frame's size and transfer only at a start.
            if LidarSwap.needsRestart(sizeChanged: controller.rawSize != frameSize,
                                      tierChanged: controller.activeVideoTier != activeVideoTier,
                                      wantsStabilization: settings.videoStabilization,
                                      available: stabilizationAvailable, stabilizes: activeFormatStabilizes) {
                switchTo(info)
                return
            }
        }
        guard focusPoint != nil, dragPoint == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lastFocusMove = now
        sentFocus = focusPoint
        sentHidden = subjectHidden
        controller.focusAt(lockPoint.x, lockPoint.y, follow: tracking, meter: !subjectHidden)
    }

    private func showLabel() {
        guard let name = subjectName else { return hideLabel() }
        subjectLabel = name
        labelTask?.cancel()
        labelTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.labelSeconds * 1e9))
            guard !Task.isCancelled else { return }
            self?.subjectLabel = nil
        }
    }

    private func hideLabel() {
        labelTask?.cancel()
        labelTask = nil
        if subjectLabel != nil { subjectLabel = nil }
    }

    /** A ring position, kept inside the viewfinder (digital zoom can put the locked spot past its edge). */
    private static func onScreen(_ v: Double) -> Double { min(max(v, 0), 1) }

    /**
     * The tracker's answer for the lock of `generation`: the focus point (and the camera's focus and exposure points)
     * moves with the subject; a subject without enough detail keeps a plain lock; one lost for good releases focus.
     */
    private func subjectTracked(_ generation: Int, _ event: SubjectTracker.Event) {
        guard generation == subject.currentGeneration, let point = focusPoint else { return }
        // While the ring is dragged the finger says where focus goes; the drop focuses and follows from there.
        if dragPoint != nil {
            switch event {
            case .moved, .searching, .lost: return
            case .started, .named: break
            }
        }
        switch event {
        case .named(let name):
            guard name != subjectName else { return }
            subjectName = name
            showLabel()
        case .started(let ok):
            trackStarting = false
            tracking = ok
            defer { updateLidar() }
            if !ok {
                controller.setDepthWanted(false)
            }
            if ok {
                // The tap's one-shot scan finishes before continuous autofocus takes over (`followDelay`).
                sentFocus = point
                tappedPoint = point
                lastFocusMove = ProcessInfo.processInfo.systemUptime
                followFrom = lastFocusMove + Self.followDelay
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if trackRequested {
                // Asked for by hand: say why nothing follows. With the setting alone a plain lock is silent.
                message = tr("Not enough detail to track")
            }
            trackRequested = false
        case .moved(let x, let y, let found, _, _, let standIn, let mark):
            guard tracking else { return }
            if let mark, mark != trackMark { trackMark = mark }
            // Found again by the search: the ring and focus jump there at once.
            let relocked = found && searching
            if relocked { searching = false }
            lockPoint = CGPoint(x: x, y: y)
            defer { burstSubjectSeed?.set(subjectHidden ? nil : currentSubjectSeed) }
            let vx = Self.onScreen(rezoom(x)), vy = Self.onScreen(rezoom(y))
            if relocked || abs(vx - point.x) >= Self.minFocusMove || abs(vy - point.y) >= Self.minFocusMove {
                focusPoint = CGPoint(x: vx, y: vy)
            }
            // A brief miss keeps metering on the subject: jumping to the centre and back flickered the exposure.
            let now = ProcessInfo.processInfo.systemUptime
            hiddenSince = found ? nil : (hiddenSince ?? now)
            subjectHidden = searching || (hiddenSince.map { now - $0 >= Self.hiddenGrace } ?? false)
            leSnapshots?.setPoint(found ? CGPoint(x: x, y: y) : nil)
            // Back after being gone: say again what is followed.
            if nameCue.moved(found: found, hidden: subjectHidden, standIn: standIn) { showLabel() }
            // Each move reconfigures the device: a few a second keep the AF box on the subject, and the last one
            // still goes out once the subject stops. Hiding or reappearing goes out at once (metering follows it).
            guard let shown = focusPoint else { return }
            var takeOver = relocked
            if relocked {
                following = true
            } else if !following {
                // Sooner if the subject is already on its way.
                guard now >= followFrom
                        || (now >= followFrom - Self.followDelay + Self.scanStart && !controller.frames.focusing)
                        || hypot(shown.x - tappedPoint.x, shown.y - tappedPoint.y) >= Self.followEarlyMove else { return }
                following = true
                takeOver = true
            }
            let farEnough = sentFocus.map { hypot(shown.x - $0.x, shown.y - $0.y) >= Self.minRefocusMove } ?? true
            if takeOver || (farEnough && now - lastFocusMove >= Self.focusMoveInterval) || subjectHidden != sentHidden {
                lastFocusMove = now
                sentFocus = shown
                sentHidden = subjectHidden
                controller.focusAt(lockPoint.x, lockPoint.y, follow: true, meter: !subjectHidden)
            }
        case .searching:
            nameCue.searched()
            guard tracking, !searching else { return }
            searching = true
            subjectHidden = true
            burstSubjectSeed?.set(nil)
            leSnapshots?.setPoint(nil)
            // Once, if the short miss before didn't already: the lens is held and exposure meters the centre.
            if !sentHidden {
                sentHidden = true
                controller.focusAt(lockPoint.x, lockPoint.y, follow: true, meter: false)
            }
        case .lost:
            releaseFocus()
            message = tr("Subject lost: autofocus")
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }

    func setDoubleTapTracking(_ on: Bool) {
        change { $0.doubleTapTracking = on }
        // A subject being followed: a plain lock where it is now.
        if !on, tracking, let p = focusPoint { focusAt(p.x, p.y) }
    }

    /** How long the tap's one-shot focus scan gets at most before a tracked subject switches to continuous autofocus (s). */
    private static let followDelay: TimeInterval = 0.6
    /** It switches sooner once the scan has ended, but not before the camera has had this long to start it (s). */
    private static let scanStart: TimeInterval = 0.2
    /** Set once a double-tap has tracked: its models are then warmed with the camera. */
    private static let hasTrackedKey = "camera.hasTracked"
    /** A move from the tapped spot (share of the frame) that switches to continuous autofocus at once. */
    private static let followEarlyMove = 0.05
    /** How long a tracked subject may be out of sight before exposure meters the centre instead (s). */
    private static let hiddenGrace: TimeInterval = 0.25
    /** Smallest move of a tracked subject (share of the frame) that moves the focus point. */
    private static let minFocusMove = 0.004
    /** Most the live develop's exposure moves per update (~3 a second), EV. */
    private static let maxEvStep: Float = 0.3
    /**
     * After a start the exposure follows each metering at once: the first frames are dark (AE not there yet), and easing
     * down from their lift left the picture too bright for a second or two.
     */
    private static let exposureSettleSeconds: TimeInterval = 2
    private var liveSince: TimeInterval = 0
    /** Time constants (seconds) of the live as-shot white's ease: the phone's AWB swings faster than a picture should. */
    private static let photoWhiteTau: Float = 1.5
    private static let videoWhiteTau: Float = 3
    private var whiteEasedAt: TimeInterval = 0

    /**
     * The as-shot (temperature K, tint) eased from [last] towards [target] over [tau] seconds since [lastAt] (an
     * exponential approach, so any update rate gives the same pace). Temperature moves in mireds, which is how a colour
     * shift reads evenly. No [last] = the target at once.
     */
    nonisolated static func easedWhite(last: (Float, Float)?, target: (Float, Float), now: TimeInterval, lastAt: TimeInterval,
                           tau: Float) -> (Float, Float) {
        guard let last, lastAt > 0 else { return target }
        let k = 1 - expf(-Float(max(0, min(now - lastAt, 5))) / tau)
        let m0 = 1e6 / max(last.0, 1), m1 = 1e6 / max(target.0, 1)
        return (1e6 / (m0 + (m1 - m0) * k), last.1 + (target.1 - last.1) * k)
    }

    /// The viewfinder's live exposure: only the metering eases ([step] EV per update); a still's manual exposure
    /// ([captureEv], while the frames carry it) is taken out at once. Easing the whole exposure overshot a compensation
    /// change by over a stop and sank back over ~2 s. Port of Android's `LiveExposure.ease`.
    static func easedExposure(last: Float?, lastCaptureEv: Float, exposure: Float, captureEv: Float, step: Float) -> Float {
        guard let last else { return exposure }
        let lastMetered = last + lastCaptureEv
        let metered = exposure + captureEv
        return lastMetered + min(max(metered - lastMetered, -step), step) - captureEv
    }
    /** At most this often a tracked subject's move reconfigures the camera's focus. */
    private static let focusMoveInterval: TimeInterval = 0.1

    /** The focus ring follows a drag to (x, y), with `loupe` over the viewfinder; endDragFocus focuses there. */
    func dragFocus(_ x: Double, _ y: Double, loupe: ViewfinderRenderer.Loupe?) {
        guard focusPoint != nil else { return }
        dragPoint = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0), 1))
        renderer.loupe = loupe
    }

    func endDragFocus() {
        guard let p = dragPoint else { return }
        // A followed subject is followed again from where it was dragged to.
        let retrack = tracking
        endDrag()
        focusAt(p.x, p.y, track: retrack)
    }

    private func endDrag() {
        dragPoint = nil
        renderer.loupe = nil
    }

    /**
     * Where the auto develop meters exposure: around the tapped focus point while focus is locked (as the camera's
     * exposure point of interest does), else the centre box. Upright as the viewfinder shows it, like its 512 px copy.
     */
    private var meterArea: MeterArea {
        // A tracked subject out of sight: the centre, as the camera's exposure point meanwhile.
        guard let p = focusPoint, !(tracking && subjectHidden) else { return Self.meterCentre }
        return .spot(x: Float(p.x), y: Float(p.y))
    }

    /** The device's turn from portrait now (clockwise, 0/90/180/270), used by photo capture, video and tap metering. */
    private func currentDeviceDegrees() -> Int {
        if motion.isDeviceMotionActive, let g = motion.deviceMotion?.gravity {
            motionFeed.withTracker { $0.update(ax: g.x, ay: g.y, az: g.z) }
        } else if motion.isAccelerometerActive, let a = motion.accelerometerData?.acceleration {
            motionFeed.withTracker { $0.update(ax: a.x, ay: a.y, az: a.z) }
        }
        if !motionFeed.withTracker({ $0.hasGravityReading }) {
            seedOrientationFromSystem()
        }
        return motionFeed.withTracker { $0.degrees }
    }

    /** Maps UIDevice orientation (or active window scene interface orientation) to clockwise degrees from portrait. */
    private func systemDeviceDegrees() -> Int? {
        switch UIDevice.current.orientation {
        case .portrait: return 0
        case .landscapeRight: return 90  // home side on the left: phone turned 90° clockwise
        case .portraitUpsideDown: return 180
        case .landscapeLeft: return 270
        default: break
        }
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else {
            return nil
        }
        switch scene.effectiveGeometry.interfaceOrientation {
        case .portrait: return 0
        case .landscapeLeft: return 90  // UIInterfaceOrientation.landscapeLeft == UIDeviceOrientation.landscapeRight
        case .portraitUpsideDown: return 180
        case .landscapeRight: return 270
        default: return nil
        }
    }

    /** Builds pure `ZoomPolicy.Lens` entries for the current side's physical lenses. */
    private static func zoomLenses(from list: [CameraController.Info], rawFormat: RawFormat) -> [ZoomPolicy.Lens] {
        list.map { l in
            ZoomPolicy.Lens(
                id: l.label,
                factor: l.zoomFactor,
                fNumber: l.fNumber,
                maxPixels: l.maxPhotoPixels,
                supportsHiResCrop: rawFormat == .proRaw && l.maxPhotoPixels >= ZoomPolicy.hiResMinPixels
            )
        }
    }

    /** True in dim light where sticking to the lower-aperture (brighter) wide lens beats switching to a slower tele. */
    private var isLowLight: Bool {
        let f = controller.frames
        return f.iso >= 640 || (f.exposureSeconds >= 1.0 / 35.0 && f.iso >= 320)
    }

    /** Switches between continuous pinch Zoom mode (default) and classic discrete Lens switch mode. */
    func setZoomMode(_ mode: ZoomMode) {
        guard settings.zoomMode != mode else { return }
        change { $0.zoomMode = mode }
        if mode == .lensSwitch {
            let factor = info?.zoomFactor ?? 1.0
            displayZoom = factor
            digitalZoom = 1.0
            renderer.zoom = 1.0
            if focusPoint != nil { releaseFocus() }
        }
    }

    /**
     * Continuous pinch zoom to [target] (unified factor relative to W = 1.0).
     * While pinching (`commitLensSwitch = false`), updates the viewfinder shader immediately with zero session restart;
     * on pinch end (`commitLensSwitch = true`), switches physical lenses if `ZoomPolicy` picks a better one (respecting
     * bigger-sensor-first and low-light low-aperture rules). While recording video, stays on the active lens.
     */
    func setZoom(_ target: Float, commitLensSwitch: Bool) {
        // Not while frames are being stacked: they would be of different framings, and a focus point would be let go.
        guard settings.zoomMode == .zoom, status == .ready, !isMerging, let current = info else { return }
        let policyLenses = Self.zoomLenses(from: lenses, rawFormat: recording)
        let range = ZoomPolicy.zoomRange(for: policyLenses)
        let clamped = min(max(target, range.lowerBound), range.upperBound)

        if switchingLens && !commitLensSwitch {
            // Keep tracking the user's fingers while a lens switch is in flight so the new lens lands at their exact zoom.
            displayZoom = clamped
            pendingSwitchZoom = max(1.0, clamped / max(current.zoomFactor, 0.01))
            return
        }

        // Pinching out below the active lens's native factor would freeze the preview at 1.0x until finger lift;
        // switch down to the wider lens immediately once past the downward hysteresis threshold.
        let pinchNeedsWiderLens = !commitLensSwitch && recorder == nil && !isMerging && lenses.count > 1
            && clamped < current.zoomFactor * ZoomPolicy.downHysteresis
            && policyLenses.contains(where: { $0.factor < current.zoomFactor - 0.05 })

        if (commitLensSwitch || pinchNeedsWiderLens) && recorder == nil && !isMerging && lenses.count > 1 {
            let decision = ZoomPolicy.decide(targetZoom: clamped, lenses: policyLenses,
                                             currentLensId: current.label, lowLight: isLowLight)
            displayZoom = decision.displayZoom
            if decision.lensId != current.label, let next = lenses.first(where: { $0.label == decision.lensId }) {
                pendingSwitchZoom = decision.digitalZoom
                switchTo(next)
                change { $0.lens = next.label }
                return
            }
            if switchingLens {
                pendingSwitchZoom = decision.digitalZoom
                return
            }
            applyDigitalZoom(decision.digitalZoom)
        } else {
            // Smooth preview during pinch (or while recording): stay on the current physical lens; clamp >= lens.factor
            // for display so zooming below the current lens still records displayZoom ready for commit on finger lift.
            displayZoom = clamped
            let dz = max(1.0, clamped / max(current.zoomFactor, 0.01))
            applyDigitalZoom(dz)
        }
    }

    /** Taps a zoom preset pill (`0.5`, `1`, `2`, `5`...): always honours that preset's lens even in low light. */
    func selectZoomPreset(_ preset: ZoomPolicy.Preset) {
        guard status == .ready, !isMerging else { return }
        if recorder != nil {
            // Cannot switch physical lenses while recording; zoom digitally if within the active lens.
            if let current = info, preset.factor >= current.zoomFactor * 0.99 {
                displayZoom = preset.factor
                applyDigitalZoom(max(1.0, preset.factor / max(current.zoomFactor, 0.01)))
            }
            return
        }
        let policyLenses = Self.zoomLenses(from: lenses, rawFormat: recording)
        let decision = ZoomPolicy.decide(targetZoom: preset.factor, lenses: policyLenses,
                                         currentLensId: info?.label, lowLight: isLowLight,
                                         explicitLensId: preset.lensId)
        displayZoom = decision.displayZoom
        if let next = lenses.first(where: { $0.label == decision.lensId }), next != info {
            pendingSwitchZoom = decision.digitalZoom
            switchTo(next)
            change { $0.lens = next.label }
        } else {
            applyDigitalZoom(decision.digitalZoom)
        }
    }

    private func applyDigitalZoom(_ z: Float) {
        let clamped = max(1.0, z)
        if abs(clamped - digitalZoom) < 0.001 { return }
        digitalZoom = clamped
        renderer.zoom = clamped
        guard focusPoint != nil else { return }
        // A pinch during a take keeps the lock (the lens stays, so the spot on the sensor does too): only the ring moves.
        if recorder != nil {
            focusPoint = CGPoint(x: Self.onScreen(rezoom(lockPoint.x)), y: Self.onScreen(rezoom(lockPoint.y)))
        } else {
            releaseFocus()
        }
    }

    /** Switches to the lens labelled [label] (UW, W, T) on the current side (Lens switch mode). */
    func selectLens(_ label: String) {
        guard recorder == nil, !isMerging, let lens = lenses.first(where: { $0.label == label }), lens != info else { return }
        displayZoom = lens.zoomFactor
        pendingSwitchZoom = 1.0
        switchTo(lens)
        change { $0.lens = label }
    }

    /** Back cameras <-> selfie camera. */
    func switchFacing() {
        guard recorder == nil, !isMerging else { return }
        let front = !settings.front
        let all = CameraController.lenses(front: front, nonRaw: settings.nonRawLenses)
        guard let lens = all.first(where: { $0.label == "W" }) ?? all.first else { return }
        lenses = all
        displayZoom = lens.zoomFactor
        pendingSwitchZoom = 1.0
        switchTo(lens)
        change {
            $0.front = front
            $0.lens = lens.label
        }
    }

    func setRawFormat(_ format: RawFormat) {
        guard recorder == nil, !isMerging else { return }
        change { $0.rawFormat = format }
        if let info { switchTo(info) }
    }

    private func switchTo(_ lens: CameraController.Info) {
        let sameSide = info?.isFront == lens.isFront
        info = lens
        switchingLens = true
        // What the user set or locked stays over the restart: ISO and shutter and the white by hand are applied to the
        // new camera once it runs (carryManualValues); WB LOCK keeps the white it held; AE LOCK (and a slider off 0)
        // locks again once the new camera's AE has settled, its held EV metered afresh.
        if whiteBalanceLocked, manualWhite == nil, lockedWhite == nil { lockedWhite = controller.frames.whiteXY }
        aeLock.cameraRestarts()
        syncLocks()
        focusPoint = nil  // the restart ends any focus lock
        stopTracking()
        endDrag()
        // Keep the last graded ShaderParams on screen while the new lens opens so the viewfinder never flashes black;
        // clearing [live] makes the first frame's base readback publish fresh AutoTone params immediately.
        // The scene's light is kept: the shutter opens before the new lens's first frame. Not over a flip between front
        // and back, which look at different scenes.
        heldMatchKey = sameSide ? live.map { $0.stats.key * exp2f(-$0.captureEv) } ?? heldMatchKey : nil
        live = nil
        heldTone = nil
        videoBase = nil
        clearQr()
        resetLensSmudge()
        startTask?.cancel()
        startTask = nil
        // The restart takes the input (and in video mode the photo output) out of the session: a shot still being
        // captured would fail, so it is given a moment (waitForCaptures: 2 s at most) to be delivered first. The
        // flag above is already set, so the shutter waits meanwhile.
        switchTask?.cancel()
        switchTask = Task { [weak self] in
            await self?.controller.waitForCaptures()
            guard let self, !Task.isCancelled else { return }
            self.switchTask = nil
            self.startIfReady()
            // Nothing started (not in front, no camera access): don't leave the shutter waiting for it.
            if self.startTask == nil { self.switchingLens = false }
        }
    }

    // MARK: - Live develop

    /**
     * A small copy of the viewfinder frame presented at `time`: analyse it in photo mode; track WB / optional histogram
     * in video mode.
     */
    private func onViewfinderBase(_ base: PreviewImage, time: CMTime, blended: Bool = false) {
        // The QR detector reports only codes it sees: these few frames a second let a code that left the view go.
        qrSeen(nil)
        guard status == .ready else { return }
        Perf.once("launch.base")
        // A slider left off 0 over a camera restart locks here, once the new exposure has been metered.
        if aeLock.isWaiting, !switchingLens, usesVideoPipeline ? videoBase != nil : live != nil {
            aeLock.frame(adjusting: controller.activeDevice?.isAdjustingExposure ?? false,
                         now: ProcessInfo.processInfo.systemUptime)
            if aeLock.isOn { syncLocks() }
        }

        if usesVideoPipeline {
            // Video runs like a real camera: no per-frame AutoTone or SceneRecognition pumping. Keep as-shot white
            // gently synced for the Warmth dial and feed the optional histogram when enabled.
            let state = controller.frames
            var changed = renderer.params == nil
            // A white set by hand is followed at once: the frames already show it.
            // A lock carried into video has no white yet: the first frames give it.
            if !whiteBalanceLocked || manualWhite != nil || lockedWhite != nil || videoBase == nil, let xy = state.whiteXY {
                let tt = WhiteBalance.tempTintFromXY(xy[0], xy[1])
                let eased = Self.easedWhite(last: videoBase == nil || manualWhite != nil ? nil : (videoDefaults.temperature, videoDefaults.tint),
                                            target: (Float(tt[0]), Float(tt[1])), now: ProcessInfo.processInfo.systemUptime,
                                            lastAt: whiteEasedAt, tau: Self.videoWhiteTau)
                let nextTemp = eased.0
                let nextTint = eased.1
                if abs(nextTemp - videoDefaults.temperature) > 5 || abs(nextTint - videoDefaults.tint) > 0.2 {
                    videoDefaults.temperature = nextTemp
                    videoDefaults.tint = nextTint
                    whiteEasedAt = ProcessInfo.processInfo.systemUptime
                    changed = true
                }
            }
            if videoBase == nil { changed = true; whiteEasedAt = ProcessInfo.processInfo.systemUptime }
            videoBase = base
            if changed || settings.showHistogram { publish() }
            return
        }

        // While a lens switch reconfigures the session the copies are still the old lens's: they must not fill `live`.
        guard !analysing, !switchingLens else { return }
        // Photo mode: the frame's scale follows the lens's calibration.
        let scale = settings.previewScale
        // What the camera reported for this copy's own frame: the device's ISO and time now can already be the next
        // exposure's (an ISO change by hand or by AE), which read against this frame's light moved the develop.
        let state = controller.frame(at: time)
        let cast = Self.frameCast(manual: manualWhite, state: state)
        if var f = renderer.frame, f.scale != scale || f.cast != cast {
            f.scale = scale
            f.cast = cast
            renderer.frame = f
        }
        let meter = meterArea
        analysing = true
        // The as-shot white eases (see easedWhite): the phone's AWB can swing between two frames.
        let lastWhite = manualWhite != nil ? nil : live.map { ($0.defaults.temperature, $0.defaults.tint) }
        let lastWhiteAt = whiteEasedAt
        let photoTau = Self.photoWhiteTau
        let nowUptime = ProcessInfo.processInfo.systemUptime
        whiteEasedAt = nowUptime
        let generation = frameGeneration
        // ISO and shutter by hand: the frame's light over the takeover's metering, from the ISO and time the frame
        // itself carries (`frame(at:)`). The completion handler's compensation (state.compensationEv) is late, and during a drag
        // it stays at the value before it (only the last value's handler runs).
        let handAtStart = manualExposure
        let manualFrameEv = handAtStart?.frameEv(exposureSeconds: state.exposureSeconds, iso: state.iso)
        // A held exposure (by hand or AE LOCK): the photo skips SceneRecognition (developShot's lockedExposureEv), so
        // the viewfinder does too. Its sunlight guess reads ISO and time, which the hand moves.
        let heldAtStart = handAtStart != nil || exposureHeld
        if !state.faces.isEmpty && !skinWarmed {
            skinWarmed = true
            Task.detached(priority: .utility) { SkinSegmenter.prewarm() }
        }
        Task.detached(priority: .userInitiated) { [weak self] in
            var defaults = DevelopParams()
            if let xy = state.whiteXY {
                let tt = WhiteBalance.tempTintFromXY(xy[0], xy[1])
                let e = Self.easedWhite(last: lastWhite, target: (Float(tt[0]), Float(tt[1])), now: nowUptime,
                                        lastAt: lastWhiteAt, tau: photoTau)
                defaults.temperature = e.0
                defaults.tint = e.1
            }
            let skin = state.faces.isEmpty ? nil : Self.faceMask(state.faces, base)
            let stats = SceneAnalyzer.analyze(base, skin: skin, iso: state.iso, meter: meter)
            // The phone's auto exposure set the frame (and the shot's raw): keep it, lifted where it went dark, as the
            // shot does (see develop).
            let captureEv = manualFrameEv ?? state.compensationEv
            let sceneLight = SceneLight(exposureSeconds: state.exposureSeconds, postRawBoost: 1, captureEv: captureEv)
            let toned = AutoTone.develop(stats, asShot: defaults, phoneAe: true, captureEv: captureEv, splitLuma: false)
            let auto = heldAtStart ? toned : SceneRecognition.apply(toned, stats: stats, light: sceneLight)
            await MainActor.run {
                guard let self else { return }
                self.analysing = false
                // Photo mode ended while analysis was in flight: ignore stale result.
                guard !self.usesVideoPipeline else { return }
                // A lens switch started or finished meanwhile: this was the old lens's frame. Filling `live` with it
                // would calibrate the new lens's first shot against another camera's picture (previewScale, up to x16).
                guard !self.switchingLens, self.frameGeneration == generation else { return }
                // ISO and shutter were taken over or given back meanwhile: this was toned for the other state.
                guard (handAtStart == nil) == (self.manualExposure == nil) else { return }
                #if DEBUG
                // RAWBOY_FAKE_LOWLIGHT=1: the dark-scene offers (Night capsule) in a lit room, for UI tests.
                let fakeDark = ProcessInfo.processInfo.environment["RAWBOY_FAKE_LOWLIGHT"] == "1"
                #else
                let fakeDark = false
                #endif
                let nextLight = fakeDark ? .deep : LowLight.next(
                    previous: self.lightLevel,
                    iso: state.iso,
                    exposureSeconds: state.exposureSeconds
                )
                if nextLight != self.lightLevel { self.lightLevel = nextLight }
                // A new metering area (a tap, a release, a tracked subject hiding) can move the exposure by a stop at
                // once; the viewfinder eases there over a few updates instead of snapping. A manual exposure's EV isn't
                // eased (see easedExposure). While the exposure is locked, hold it without re-metering.
                var eased = auto
                if let manual = self.manualExposure {
                    // ISO and shutter by hand: no metering, the exposure the develop had when they were taken over.
                    eased.exposure = manual.liveEv
                    // Readable on a retest: a frame whose key (taken back to the metered exposure) drifts while ISO and
                    // time stay is the phone's video processing, not the develop.
                    let key = stats.key * exp2f(-captureEv)
                    Self.log.notice("manual live: hand ISO \(manual.iso, privacy: .public) \(manual.exposureNs, privacy: .public) ns raw \(manual.capturedEv, privacy: .public) EV, frame ISO \(state.iso, privacy: .public) \(state.exposureSeconds, privacy: .public) s \(captureEv, privacy: .public) EV, completion \(state.compensationEv, privacy: .public) EV, develop \(eased.exposure, privacy: .public) EV, key \(stats.key, privacy: .public) metered \(key, privacy: .public), shadows \(eased.shadows, privacy: .public) highlights \(eased.highlights, privacy: .public)")
                } else if self.exposureHeld {
                    // Held as if uncompensated: a manual still or a bias moved under the lock changes the frames' light.
                    let held = self.lockedExposureEv ?? (auto.exposure + captureEv)
                    if self.lockedExposureEv == nil { self.lockedExposureEv = held }
                    eased.exposure = held - captureEv
                } else {
                    let now = ProcessInfo.processInfo.systemUptime
                    if self.live == nil { self.liveSince = now }
                    let settling = now - self.liveSince < Self.exposureSettleSeconds
                    eased.exposure = Self.easedExposure(
                        last: settling ? nil : self.live?.auto.exposure, lastCaptureEv: self.live?.captureEv ?? 0,
                        exposure: eased.exposure, captureEv: captureEv,
                        step: Self.maxEvStep)
                }
                // A held exposure holds the tone with it: darkening by hand (or under AE LOCK) must not be answered
                // by lifted shadows and relaxed highlights.
                if self.manualExposure != nil || self.exposureHeld, let last = self.live?.auto ?? self.heldTone {
                    eased.shadows = last.shadows
                    eased.highlights = last.highlights
                    eased.contrast = last.contrast
                }
                self.live = Live(base: base, stats: stats, defaults: defaults, auto: eased, captureEv: captureEv,
                                 blended: blended)
                self.updateDrAuto(stats: stats, scale: scale, captureEv: captureEv, lowLight: nextLight.isLowLight)
                // Follows the phone's rotation and the lens while DOUBLE mode's first shot is held.
                self.refreshDoublePreview()
                self.publish()
            }
        }
    }

    /**
     * DR Auto reads the analysed frame: how much of it sits near the viewfinder's white and how wide it is. Skipped
     * while DR is not Auto and while the exposure is held (the frame is no longer AE's).
     */
    private func updateDrAuto(stats: SceneStats, scale: Float, captureEv: Float, lowLight: Bool) {
        guard settings.highlightProtection == .auto else { return }
        guard manualExposure == nil, !exposureHeld else { return }
        let threshold = DrAuto.brightThresholdLog2(scale: scale, captureEv: captureEv)
        let scene = DrAuto.Scene(
            brightShare: stats.fractionAbove(threshold),
            rangeEv: stats.dynamicRange, lowLight: lowLight,
            dimShare: 1 - stats.fractionAbove(threshold - DrAuto.dimEv))
        let before = drAuto.level
        drAuto.update(scene)
        if drAuto.level != before {
            Self.drLog.notice("DR auto \(before, privacy: .public) -> \(self.drAuto.level, privacy: .public): bright \(scene.brightShare, privacy: .public) dim \(scene.dimShare, privacy: .public) range \(scene.rangeEv, privacy: .public) EV low light \(scene.lowLight, privacy: .public)")
            #if DEBUG
            DebugSnapshots.log("DR auto \(before) -> \(drAuto.level): bright \(scene.brightShare) dim \(scene.dimShare) range \(scene.rangeEv) EV lowLight \(scene.lowLight)")
            #endif
        }
    }

    /**
     * The analysed frame is from before the camera stopped: nothing may meter, calibrate or take over from it. Frames
     * and analyses still on their way are dropped too (a new frame generation).
     */
    private func dropLive() {
        heldTone = manualExposure != nil || exposureHeld ? live?.auto ?? heldTone : nil
        heldMatchKey = live.map { $0.stats.key * exp2f(-$0.captureEv) } ?? heldMatchKey
        drAuto.reset()
        live = nil
        videoBase = nil
        frameGeneration &+= 1
        if var f = renderer.frame {
            f.generation = frameGeneration
            renderer.setFrame(f, zoom: renderer.zoom)
        }
    }

    private var publishTask: Task<Void, Never>?
    private var neighborPreloadTask: Task<Void, Never>?

    /** Viewfinder uniforms for the latest frame and the current controls. */
    private func publish() {
        guard let f = renderer.frame else { return }
        let s = settings

        if usesVideoPipeline {
            var asShot = videoDefaults
            asShot.displaySource = activeVideoTier == .sdr
            let isFilmLook = s.look.film != nil && !s.monoMode
            let base = VideoDevelopPolicy.baseParams(
                tier: activeVideoTier,
                asShot: asShot,
                isFilmLook: isFilmLook,
                appliedHardwareBiasEv: controller.frames.compensationEv)
            var p = compare ? base : s.develop(base, hasFace: false)
            if compare { p.exposure = 0 }
            p.denoise = 0
            p.colorDenoise = 0
            p.sharpening = 0
            p.localContrast = 0
            p.skinRetouch = 0
            p.extremeHalation = false
            let params = p
            let lutId = p.lut
            let filmId = p.film
            let grainStrength = VideoDevelopPolicy.grainStrength(tier: activeVideoTier, monoMode: s.monoMode, filmMono: s.filmMono)
            let histBase = videoBase
            publishTask?.cancel()
            publishTask = Task {
                let lut = await lutId.asyncMap { try? await loadLut($0) } ?? nil
                let film = await filmId.asyncMap { try? await loadFilm($0) } ?? nil
                guard !Task.isCancelled else { return }
                let lens = LensTransform(info: LensInfo.none(width: f.fullWidth, height: f.fullHeight), params: params)
                // Video keeps 1.0 (even for soft B&W stocks) to avoid sub-pixel grain aliasing at 1080p.
                let shader = ShaderParams.from(params, asShot: asShot, lut: lut, lens: lens, base: histBase,
                                               bloomSources: nil, skinMask: nil,
                                               grainSizeScale: VideoDevelopPolicy.grainSizeScale,
                                               grainStrength: grainStrength, film: film)
                renderer.params = shader
                if let histBase { updateHistogram(shader, histBase) }
            }
            return
        }

        guard let l = live else { return }
        var p = compare ? l.auto : s.develop(l.auto, hasFace: l.stats.hasFace)
        // The camera has already denoised and sharpened the preview stream.
        p.denoise = 0
        p.sharpening = 0
        p.localContrast = 0
        p.skinRetouch = 0
        // A RAW interval series is developed without it: don't show a glow the clip won't have.
        if intervalOn { p.extremeHalation = false }
        // Drop colour denoise when a GPU can't keep up (ViewfinderQuality, e.g. an iPhone 11): photos keep it.
        if renderer.quality.dropsColorDenoise { p.colorDenoise = 0 }
        // A hot phone: the heaviest viewfinder-only effects go (the photo is developed from the raw with all of them).
        if thermalLight {
            p.grain = 0
            p.filmGrain = 0
            p.bloom = 0
            p.halation = 0
            p.extremeHalation = false
        }
        // As the photo will be (developShot). Not in CameraSettings.develop: video goes through it too and stays sRGB.
        let params = p.marked(wide: true)
        let lutId = p.lut
        let filmId = p.film
        publishTask?.cancel()
        publishTask = Task {
            let lut = await lutId.asyncMap { try? await loadLut($0) } ?? nil
            let film = await filmId.asyncMap { try? await loadFilm($0) } ?? nil
            guard !Task.isCancelled else { return }
            let lens = LensTransform(info: LensInfo.none(width: f.fullWidth, height: f.fullHeight), params: params)
            let shader = ShaderParams.from(params, asShot: l.defaults, lut: lut, lens: lens, base: l.base,
                                           bloomSources: nil, skinMask: nil, grainSizeScale: Self.grainSizeScale(s),
                                           grainStrength: Self.grainStrength(s), film: film)
            renderer.params = shader
            Perf.once("launch.picture")
            updateHistogram(shader, l.base)
        }
    }

    /**
     * Warms the immediate next and previous stocks/looks around the active pick after a short settle delay so
     * swiping the viewfinder switches without disk/parse latency while never competing with the active load.
     */
    private func scheduleNeighborPreload() {
        neighborPreloadTask?.cancel()
        let neighbors = Looks.neighbors(settings.activeLooks, currentId: settings.look.id)
        guard !neighbors.isEmpty else { return }
        neighborPreloadTask = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            for look in neighbors {
                guard !Task.isCancelled else { return }
                if let filmId = look.film {
                    _ = try? await self.loadFilm(filmId)
                } else if let lutId = look.lutId {
                    _ = try? await self.loadLut(lutId)
                }
            }
        }
    }

    /** The live develop's histogram at 128 px; a frame is skipped while the last one is still rendering. */
    private func updateHistogram(_ shader: ShaderParams, _ base: PreviewImage) {
        guard settings.showHistogram else {
            // Assigning nil every time would publish on each viewfinder update, off or not.
            if histogramState.histogram != nil { histogramState.histogram = nil }
            return
        }
        // Dimmed, the histogram stands still.
        if histogramBusy || idleStage >= .dimmed { return }
        histogramBusy = true
        Task {
            let image = try? await histogramRenderer.render(shader, preview: base, maxDimension: 128)
            histogramBusy = false
            // Turned off meanwhile: stay off.
            guard settings.showHistogram else { return }
            if let image, let h = Histogram(image: image) { histogramState.histogram = h }
        }
    }

    /** How the camera's raws are decoded and rendered besides their params (developShot does just this). */
    nonisolated static func renderContext(proRaw: Bool, settings s: CameraSettings) -> RenderContext {
        var c = RenderContext()
        c.exactBlack = true
        c.blackPedestal = -1
        if !proRaw {
            c.shadowGreyLow = 0.5
            c.shadowGreyHigh = 8
        }
        c.grainSizeScale = grainSizeScale(s)
        c.grainStrength = grainStrength(s)
        return c
    }

    /**
     * Half-size grain partly averages out when the photo is saved at 3000 px (area downscale), so it's raised to look
     * as strong as at full size, where each pixel is a point sample. ProRAW is ×3 (owner's choice): its merged frames
     * have none of the sensor noise that gives a single raw (and the Pixel's) its texture, so the look's grain alone
     * measured under 1 level of 255 (std) on a Portra 160 photo. B&W mode has monoGrain times the grain, and
     * filmMonoGrain times that with Film on too.
     */
    private nonisolated static func grainStrength(_ s: CameraSettings) -> Float {
        (s.smallExport ? 1.34 : 1) * (s.rawFormat == .proRaw ? 3 : 1) * (s.monoMode ? monoGrain : 1)
            * (s.filmMono ? filmMonoGrain : 1)
    }

    /** B&W mode's grain on top of the mono stock's (owner's choice, 2026-10-31: the looks' own read too clean). */
    private nonisolated static let monoGrain: Float = 3
    /** Film + B&W: monoGrain times this (owner's choice, 2026-10-31: grainier than plain B&W). */
    private nonisolated static let filmMonoGrain: Float = 1.5

    // MARK: - Controls

    /** Picks id for the current mode: B&W mode's stock, Film mode's stock or the colour look. */
    func setLook(_ id: String) {
        neighborPreloadTask?.cancel()
        change {
            if $0.monoMode { $0.monoLookId = id } else if $0.filmMode { $0.filmLookId = id } else { $0.lookId = id }
        }
        scheduleNeighborPreload()
    }

    /** Steps delta positions (+1 next, -1 previous, wrapping) through the active mode's looks. Locked while recording. */
    @discardableResult
    func stepLook(_ delta: Int) -> Look? {
        guard recordingSeconds == nil else { return nil }
        guard let next = Looks.step(settings.activeLooks, currentId: settings.look.id, delta: delta, wrap: true) else {
            return nil
        }
        setLook(next.id)
        return next
    }

    func setMono(_ on: Bool) {
        neighborPreloadTask?.cancel()
        change { $0.mono = on }
        scheduleNeighborPreload()
    }
    /** The Film toggle: colour photos on the film stocks or on the LUT looks. */
    func setFilm(_ on: Bool) {
        neighborPreloadTask?.cancel()
        change { $0.film = on }
        scheduleNeighborPreload()
    }
    func setFilter(_ f: BwFilter) { change { $0.filter = f } }
    func setStrength(_ v: Float) { change { $0.strength = v } }
    /**
     * Exposure (EV, snapped to thirds): the viewfinder shows it at once in the develop; stills at != 0 are exposed by
     * hand (CameraController.captureDng, ExposureProgram).
     */
    func setExposure(_ ev: Float) {
        let snapped = ExposureProgram.snap(ev)
        // EV is off while ISO and shutter are set by hand (not in video, where it is digital).
        guard manualExposure == nil || videoMode, snapped != settings.exposureEv else { return }
        change { $0.exposureEv = snapped }
    }

    /** Highlight Protection (`DR`: Off / +1 / +2 EV) for photo mode. */
    func setHighlightProtection(_ dr: HighlightProtection) {
        guard dr != settings.highlightProtection else { return }
        // Auto starts from Off and decides on the next frames; leaving it forgets what it had picked.
        drAuto.reset()
        change { $0.highlightProtection = dr }
    }

    /** The mode the quick DR switch returns to when it is turned on again (Auto the first time). */
    private var drLastOn: HighlightProtection = .auto

    /** The viewfinder's quick DR switch: off, or back to what it was. */
    func toggleHighlightProtection() {
        let now = settings.highlightProtection
        if now == .off {
            setHighlightProtection(drLastOn)
        } else {
            drLastOn = now
            setHighlightProtection(.off)
        }
    }

    /** What DR Auto picked for the scene in front of the lens now (0, 1 or 2 EV); only read while DR is Auto. */
    var drAutoEv: Float { Float(drAutoLevel) }

    /** Whether the current lens shoots JPEG only (no RAW); DR is bypassed on such lenses. */
    var isJpegOnly: Bool { controller.shootsJpeg }

    /** Effective Highlight Protection EV for the next photo (0 when bypassed by video, flash, JPEG-only, or manual ISO/shutter). */
    var activeDrEv: Float {
        guard takesPhotos else { return 0 }
        return HighlightProtection.effectiveEv(settings.highlightProtection, flashOn: flashFires,
                                               jpegOnly: controller.shootsJpeg, manualExposure: manualExposure != nil,
                                               autoEv: drAutoEv)
    }

    /** The readout's shutter speed and ISO: a flash shot keeps the iPhone's own (flash) exposure, so it shows AE's. */
    struct ManualReadout {
        let exposure: ExposureProgram.Exposure?
        /** The camera's white balance as a colour temperature (K); nil before the first frame. */
        let kelvin: Double?
        /** The sensor's ISO and exposure time range (0...0 before the first frame). */
        let isoRange: ClosedRange<Float>
        let exposureRangeNs: ClosedRange<Int64>
    }

    /** Read a few times a second by the manual panel and the info readout (nothing here is published). */
    func manualReadout() -> ManualReadout {
        #if DEBUG
        if probing, probeFrames != nil, manualExposure == nil {
            return ManualReadout(exposure: .init(exposureNs: probeFrames == 4 ? 33_333_333 : 66_666_667,
                                                 iso: probeFrames == 4 ? 400 : 1600),
                                 kelvin: 4300, isoRange: 0...0, exposureRangeNs: 0...0)
        }
        #endif
        let frames = controller.frames
        let kelvin = manualWhite?.kelvin ?? frames.whiteXY.map { WhiteBalance.tempTintFromXY($0[0], $0[1])[0] }
        let exposure = manualExposure.map { m in
                ExposureProgram.Exposure(exposureNs: m.exposureNs, iso: Int((m.autoIso ? frames.iso : m.iso).rounded()))
            }
            ?? controller.stillExposure(ev: videoMode || flashFires ? 0
                : HighlightProtection.captureTargetEv(exposureEv: settings.exposureEv, drEv: activeDrEv))
        return ManualReadout(exposure: exposure, kelvin: kelvin, isoRange: frames.isoRange,
                             exposureRangeNs: frames.exposureRangeNs)
    }

    #if DEBUG
    /** The Simulator stands in for a camera (probe): the manual dials can be dragged there. */
    private var probing = false
    /** Probe: the frames the next shot would merge (RAWBOY_PROBE ring4 / ring8 / ringdr). */
    private var probeFrames: Int?
    /**
     * States for screenshots in the Simulator, which has no camera (RAWBOY_PROBE, CameraScreen.probe): the camera taken
     * as ready, the video frame's shape, EV off zero, ISO and shutter by hand. The grid marks the picture's edges.
     */
    func probe(_ what: Set<String>) {
        status = .ready
        probing = true
        notices = []
        videoMode = what.contains("video")
        stabilizationAvailable = true
        aspect = videoMode ? 9.0 / 16.0 : 3.0 / 4.0
        change {
            $0.showGrid = true
            $0.showHistogram = true
            $0.videoStabilization = !what.contains("nostab")
            $0.exposureEv = what.contains("ev") ? 2.0 / 3 : 0
            $0.highlightProtection = what.contains("dr2") ? .ev2 : what.contains("dr1") ? .ev1 : what.contains("drauto") ? .auto : .off
        }
        manualExposure = what.contains("manual")
            ? ManualExposure(shown: .init(exposureNs: 16_666_667, iso: 400), meteredGain: 4, autoEv: 0, exposureEv: 0,
                             isoRange: 25...3200, exposureRangeNs: 100_000...1_000_000_000) : nil
        manualWhite = what.contains("wb") ? ManualWhite(kelvin: 5600, tint: 0) : nil
        whiteBalanceLocked = manualWhite != nil
        // The top bar's status next to the flash.
        recordingSeconds = what.contains("rec") ? 754 : nil
        unsaved = what.contains("unsaved") ? 2 : 0
        pending = what.contains("saving") ? 2 : 0
        if let mode = BurstMode.allCases.first(where: { what.contains("merge" + $0.rawValue) }) { setBurstMode(mode) }
        probeFrames = what.contains("ring4") ? 4 : what.contains("ring8") ? 8 : what.contains("ringdr") ? 10 : nil
        if what.contains("merging") {
            var progress = StackProgress.start(total: 13, plannedSeconds: 13.0 / 30)
            progress.advance(captured: 13, elapsedSeconds: 0.5)
            progress.beginMerging(elapsedSeconds: 1)
            stackProgress = progress
        }
        if what.contains("capture") {
            var progress = StackProgress.start(total: 8, plannedSeconds: 8.0 / 15)
            progress.advance(captured: 3, elapsedSeconds: 1.2)
            stackProgress = progress
        }
        doubleExposureMode = what.contains("double") || what.contains("doubleheld")
        doubleFirstHeld = what.contains("doubleheld")
    }
    #endif

    // MARK: - ISO and shutter by hand

    /** The flash is set to fire on this lens. */
    var flashFires: Bool {
        // LONG and DOUBLE never fire it: there it blocks nothing (ISO and shutter by hand, DR).
        // Nor does a series.
        info?.hasFlash == true && settings.flash != .off && !longExposureMode && !doubleExposureMode && !timelapseMode
    }

    /** Back in PHOTO from LONG or DOUBLE with the flash on: it has its own exposure, as when it is switched on. */
    private func flashTakesOver() {
        if !videoMode, flashFires { releaseManualExposure() }
    }

    var videoFps: Int { settings.videoFrameRate.rawValue }

    /** Whether the ISO and shutter scales can be dragged now: video, or a RAW lens with the flash off. */
    var canSetExposure: Bool {
        #if DEBUG
        if probing { return true }
        #endif
        return status == .ready && !switchingLens && controller.canSetExposure
            && (videoMode ? videoBase != nil : live != nil && !flashFires && !controller.shootsJpeg)
    }

    func setManualIso(_ iso: Int) { setByHand { $0.setIso(Float(iso)) } }
    func setManualShutter(_ ns: Int64) { setByHand(autoIso: videoMode) { $0.setShutter(ns) } }
    func setShutterAngle(_ angle: Double) {
        let fps = videoFps
        setByHand(autoIso: true) { $0.setAngle(angle, fps: fps) }
    }
    /** Video: the ISO follows the metering again, the shutter stays. */
    func setAutoIso() {
        guard videoMode, var m = manualExposure, !m.autoIso else { return }
        m.autoIso = true
        hold(m)
    }

    /**
     * Either scale moved. The first move takes over both values as the readout shows them: the other one stays there, the
     * Exposure setting goes to 0 (photo) and AE LOCK ends; from then on nothing meters, except video's auto ISO
     * (`autoIso`: a video takeover by the shutter).
     */
    private func setByHand(autoIso: Bool = false, series: Bool = false, _ edit: (inout ManualExposure) -> Void) {
        // A series holds the exposure on a lens without RAW too: its frames are the phone's photos at exactly that. It
        // never fires the flash.
        guard canSetExposure || (series && status == .ready && !switchingLens && controller.canSetExposure && live != nil) else { return }
        if var m = manualExposure {
            edit(&m)
            if m != manualExposure { hold(m) }
            return
        }
        let frames = controller.frames
        let meteredGain = Double(frames.exposureSeconds) * Double(frames.iso) / pow(2, Double(frames.compensationEv))
        let ev = videoMode ? 0 : settings.exposureEv
        let autoEv = videoMode ? 0 : live.map { $0.auto.exposure + $0.captureEv } ?? 0
        guard let shown = controller.stillExposure(ev: ev),
              var m = ManualExposure(shown: shown, meteredGain: meteredGain, autoEv: autoEv,
                                     exposureEv: ev, isoRange: frames.isoRange,
                                     exposureRangeNs: frames.exposureRangeNs)
        else { return }
        m.autoIso = autoIso
        edit(&m)
        hold(m)
        aeLock.release()
        syncLocks()
        if !videoMode { change { $0.exposureEv = 0 } }
    }

    private func hold(_ m: ManualExposure) {
        parkedExposure = nil
        manualExposure = m
        controller.setManualExposure(m)
        // The viewfinder's develop at once; the next analysed frame confirms it.
        if let l = live {
            var auto = l.auto
            auto.exposure = m.liveEv
            live = Live(base: l.base, stats: l.stats, defaults: l.defaults, auto: auto, captureEv: l.captureEv,
                        blended: l.blended)
        }
        publish()
    }

    /** Sets ISO and shutter aside without forgetting them (see carryManualValues). */
    private func parkManualExposure() {
        guard let m = manualExposure else { return }
        parkedExposure = m
        manualExposure = nil
        controller.setManualExposure(nil)
        publish()
    }

    /**
     * The camera (re)started for another lens, format or mode: ISO and shutter by hand and the held white go onto it.
     * A value out of its range is held at the nearest one, the wanted one is kept for a camera that takes it, and a
     * notice says so.
     */
    private func carryManualValues() {
        syncLocks()
        // The value is kept for the next lens; this one must not claim to hold it.
        whiteBalanceUnsupported = !controller.canSetWhiteBalance
        if !whiteBalanceLocked { lockedWhite = nil }
        if let white = manualWhite?.xy ?? lockedWhite {
            if !controller.canSetWhiteBalance {
                note(tr("This camera can't hold your white balance"))
            } else if controller.clampsWhite(white) {
                note(tr("Your white balance is out of this camera's range: using the nearest"))
            }
        }
        guard var wanted = manualExposure ?? parkedExposure else { return }
        if videoMode, let angle = wanted.angle { wanted.setAngle(angle, fps: videoFps) }
        let ranges = controller.exposureRanges
        let blocked = !controller.canSetExposure || (!videoMode && (flashFires || controller.shootsJpeg))
        let fits = blocked ? nil
            : ranges.flatMap { wanted.moved(isoRange: $0.iso, exposureRangeNs: $0.ns) }
        guard let moved = fits else {
            parkManualExposure()
            note(tr("ISO and shutter are automatic here; yours come back where they can be set"))
            return
        }
        parkedExposure = nil
        // EV is off under ISO and shutter by hand (it may have been set meanwhile, in video).
        if !videoMode && settings.exposureEv != 0 { change { $0.exposureEv = 0 } }
        aeLock.release()
        syncLocks()
        manualExposure = moved
        controller.setManualExposure(moved)
        publish()
        if videoMode && moved.wantedExposureNs > ShutterAngle.ns(360, fps: videoFps) {
            note(tr("Video holds the shutter at 1/%s or faster", videoFps))
        } else if moved.isClamped {
            note(tr("Out of this camera's range: using %s",
                    "ISO \(Int(moved.iso.rounded())) · \(CameraScreen.formatShutter(moved.exposureNs))"))
        }
    }

    /** An info notice about carried values: the newest replaces the one before. */
    private func note(_ text: String) {
        notices.post(Notice(text, key: Self.carryKey))
    }

    private static let carryKey = "carry"

    /** ISO and shutter back to auto exposure: AUTO, the readout's yellow values, a name tapped again, the flash, leaving. */
    func releaseManualExposure() {
        parkedExposure = nil
        guard manualExposure != nil else { return }
        manualExposure = nil
        controller.setManualExposure(nil)
        publish()
    }
    func setWarmth(_ v: Float) { change { $0.warmth = v } }
    func setJpegQuality(_ q: Int) { change { $0.jpegQuality = min(max(q, CameraSettings.minQuality), 100) } }
    func setSaveHeic(_ on: Bool) { change { $0.saveHeic = on } }
    /** New shots and videos stay in RawBoy's own gallery, or go into Photos. */
    func setOnlyInRawBoy(_ on: Bool) {
        change { $0.onlyInRawBoy = on }
        if on { CameraSettingsStore.onlyInRawBoyExplained = true }
    }

    func setKeepDng(_ keep: Bool) { change { $0.keepDng = keep } }
    func setRawWithJpeg(_ on: Bool) { change { $0.rawWithJpeg = on } }
    func setRawPreview(_ preview: RawPreview) { change { $0.rawPreview = preview } }
    /** Settings › What to keep. Photo alone leaves "with JPEG" as it was, for the RAW button to come back to. */
    func setSavedFiles(_ files: SavedFiles) {
        change {
            $0.keepDng = files != .photo
            if files != .photo { $0.rawWithJpeg = files == .both }
        }
    }
    func setCompressRaw(_ on: Bool) {
        guard !isMerging, recordingSeconds == nil else { return }
        change { $0.compressRaw = on }
    }
    /** The RAW button's menu: how the next raws are kept, so RAW itself is on. */
    func keepRaw(compressed: Bool) {
        guard !isMerging, recordingSeconds == nil else { return }
        change {
            $0.keepDng = true
            $0.compressRaw = compressed
        }
    }
    func setBurstMode(_ mode: BurstMode) {
        guard !isMerging else { return }
        change { $0.burstMode = mode }
    }
    func setBurstFrameCount(_ count: Int) {
        guard !isMerging, CameraSettings.burstFrameCounts.contains(count) else { return }
        change { $0.burstFrameCount = count }
    }
    func setBurstHighlightBracket(_ on: Bool) {
        guard !isMerging else { return }
        change { $0.burstHighlightBracket = on }
    }
    func setDrCurve(_ on: Bool) { change { $0.drCurve = on } }
    func setLocalTone(_ on: Bool) { change { $0.localTone = on } }
    func setNightHint(_ on: Bool) { change { $0.nightHint = on } }
    /** The Night capsule's choice: a photo-mode setting that lasts until the app is closed, never stored. */
    func setNightMode(_ mode: NightMode) {
        guard !isMerging, mode != nightMode else { return }
        nightMode = mode
        // Night shoots Bayer RAW 12 MP: a ProRAW base is left for these shots, said once when Night is armed.
        if mode.isOn, recording == .proRaw {
            message = tr("Night: shooting Bayer RAW 12 MP")
        }
        UIAccessibility.post(notification: .announcement, argument: tr("Night") + ", " + tr(mode.shortLabel))
    }
    func setSmallExport(_ on: Bool) { change { $0.smallExport = on } }

    /**
     * Lists cameras without RAW too (or hides them again): they shoot the phone's JPEG, developed like a JPEG in Auto
     * (Settings warns before turning it on). The lenses are listed again and the camera restarts.
     */
    func setNonRawLenses(_ on: Bool) {
        guard recorder == nil, !isMerging, on != settings.nonRawLenses else { return }
        change { $0.nonRawLenses = on }
        relistLenses()
    }

    /** The current side's lenses again (Show cameras without RAW changed): the same lens if still listed, else W. */
    private func relistLenses() {
        let front = CameraController.lenses(front: true, nonRaw: settings.nonRawLenses)
        frontAvailable = !front.isEmpty
        let useFront = settings.front && frontAvailable
        let all = useFront ? front : CameraController.lenses(front: false, nonRaw: settings.nonRawLenses)
        guard let target = all.first(where: { $0.label == settings.lens }) ?? all.first(where: { $0.label == "W" }) ?? all.first
        else { return }
        lenses = all
        switchTo(target)
        change {
            $0.front = useFront
            $0.lens = target.label
        }
    }
    func setRememberLast(_ on: Bool) { change { $0.rememberLast = on } }
    func setShutterSound(_ on: Bool) { change { $0.shutterSound = on } }
    func setMirrorFront(_ on: Bool) {
        change { $0.mirrorFront = on }
        controller.setMirrorFront(on)
    }
    func setShowGrid(_ on: Bool) { change { $0.showGrid = on } }
    func setKeepScreenOn(_ on: Bool) {
        change { $0.keepScreenOn = on }
        updateIdleTimer()
    }

    func setNoSavingOnCharger(_ on: Bool) {
        change { $0.noSavingOnCharger = on }
        userActivity()
        updateIdleTimer()
    }

    /**
     A long exposure is being captured (video pipeline or Bayer frames). LONG mode alone, with nothing running, is idle
     like PHOTO: the screen may dim and the phone lock (a tripod standing in LONG mode kept it awake and hot for hours).
     */
    private var longExposureRunning: Bool { longExposureMode && (videoLongExposureTask != nil || stackProgress != nil) }

    /**
     The phone doesn't lock by itself while recording or saving, while a series is compressed on the charger, or while the
     viewfinder is on screen with Keep screen on or on the charger. iOS honours the flag only while the app is in front, so leaving the app gives the phone its own
     auto-lock back.
     */
    func updateIdleTimer() {
        let galleryLeft = galleryOpen && ProcessInfo.processInfo.systemUptime - galleryOpenedAt >= IdlePolicy.steps[2]
        let on = IdlePolicy.keepsScreenOn(
            recording: recorder != nil || finishingRecordings > 0 || longExposureRunning || isMerging || seriesRunning || SeriesExports.shared.busy,
            // Shots held back by heat don't count: the phone may lock and cool.
            saving: pending > 0 && !thermal.policy.actions.pauseDevelop,
            compressing: compressingSeries, active: active, viewfinder: !galleryLeft && status != .needsPermission, charging: charging,
            noSavingOnCharger: settings.noSavingOnCharger, keepScreenOn: settings.keepScreenOn)
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
    }

    // MARK: - Idle power saving

    /** The camera's clock for the idle rules; debug builds can run it faster (RAWBOY_IDLE_SPEED=10). */
    private var idleNow: TimeInterval {
        #if DEBUG
        let speed = ProcessInfo.processInfo.environment["RAWBOY_IDLE_SPEED"].flatMap(Double.init) ?? 1
        return ProcessInfo.processInfo.systemUptime * speed
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }

    /** On the charger (or full on it): a power bank too. */
    var charging: Bool {
        #if DEBUG
        // "1": as if on the charger; "0": as if not (a phone on a cable).
        if let fake = ProcessInfo.processInfo.environment["RAWBOY_FAKE_CHARGING"] { return fake == "1" }
        #endif
        return Self.isCharging
    }

    private func startIdleWatch() {
        // Charger detection, and the recording's battery guard.
        UIDevice.current.isBatteryMonitoringEnabled = true
        userActivity()
        #if DEBUG
        if ProcessInfo.processInfo.environment["RAWBOY_TRIPOD"] == "1" { tripod = true }
        // RAWBOY_DR=auto|0|1|2: DR set at launch for phone tests (launch arguments can't carry an Int setting).
        if let dr = ProcessInfo.processInfo.environment["RAWBOY_DR"] {
            let level: HighlightProtection? = dr == "auto" ? .auto : dr == "1" ? .ev1 : dr == "2" ? .ev2 : dr == "0" ? .off : nil
            if let level { setHighlightProtection(level) }
        }
        #endif
        guard idleTask == nil else { return }
        wasCharging = charging
        batteryObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.chargerChanged() }
        }
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.idleTick()
            }
        }
    }

    private func stopIdleWatch() {
        idleTask?.cancel()
        idleTask = nil
        if let batteryObserver { NotificationCenter.default.removeObserver(batteryObserver) }
        batteryObserver = nil
        // The camera is stopped next: nothing to resume.
        cameraAsleep = false
        userActivity()
        tripod = false
        fingersDown = false
        wokenByButton = false
        // The recording's file may still be finishing: it reads the battery no more.
        UIDevice.current.isBatteryMonitoringEnabled = false
    }

    private func chargerChanged() {
        let now = charging
        guard now != wasCharging else { return }
        wasCharging = now
        userActivity()
        updateIdleTimer()
    }

    private func idleTick() {
        // Control Center, a system question: the clock waits (coming back resets it).
        guard active, UIApplication.shared.applicationState == .active else { return }
        let scene = UIApplication.shared.connectedScenes.first { $0 is UIWindowScene } as? UIWindowScene
        var inputs = IdleInputs()
        inputs.busy = (status != .ready && !interrupted) || switchingLens || recorder != nil || finishingRecordings > 0 || seriesRunning
            || (pending > 0 && !thermal.policy.actions.pauseDevelop) || tracking || fingersDown || dragPoint != nil
            || galleryOpen || settingsOpen || panelOpen || tuning.remaining > 0 || longExposureResult != nil
            // Screen mirroring, AirPlay, a screen recording: somebody is watching.
            || scene?.screen.isCaptured == true
        inputs.tripod = tripod || longExposureRunning || isMerging
        inputs.charging = charging
        inputs.noSavingOnCharger = settings.noSavingOnCharger
        inputs.thermal = thermal.policy.level
        inputs.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        inputs.assistive = UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        #if DEBUG
        debugWake()
        #endif
        let stage = idle.evaluate(now: idleNow, inputs)
        setIdleStage(stage)
        updateIdleTimer()
    }

    #if DEBUG
    private var asleepTicks = 0
    /** RAWBOY_IDLE_CYCLE=1 wakes a sleeping camera after 5 s, to try the wake on a phone nobody is holding. */
    private func debugWake() {
        guard ProcessInfo.processInfo.environment["RAWBOY_IDLE_CYCLE"] == "1", idleStage == .asleep else {
            asleepTicks = 0
            return
        }
        asleepTicks += 1
        if asleepTicks >= 5 { userActivity() }
    }
    #endif

    /** A touch, a key, a move, a new QR code: the camera is in use. */
    func userActivity() {
        idle.activity(now: idleNow)
        // Posted while still at full rate, so no change of stage may follow to take it away.
        setIdleStage(.awake)
    }

    private func setIdleStage(_ stage: IdleStage) {
        guard stage != idleStage else { return }
        Self.log.notice("idle stage \(String(describing: stage), privacy: .public)")
        // Waking: the last analysed frame is from before the sleep.
        if idleStage == .asleep { dropLive() }
        if stage != .awake { cancelPendingVideoStart() }
        idleStage = stage
        renderer.idleFps = stage.fps
        // ISO and shutter by hand keep their frames: a long exposure wouldn't fit a pinned one.
        controller.setIdleFps(manualExposure == nil ? stage.fps : nil)
        controller.setIdleQuiet(stage >= .dimmed)
        if stage == .asleep {
            // An interrupted session is stopped already, and restarts by itself.
            if !interrupted {
                cameraAsleep = true
                controller.pause()
            }
        } else if cameraAsleep {
            cameraAsleep = false
            controller.resume()
        }
        updateLocation()
        updateMotionInterval()
        if stage == .awake {
            fullRateSince = ProcessInfo.processInfo.systemUptime
            // The warning the idle heat raised goes; a hotter phone's own stays.
            if thermal.policy.level < .serious { clearNotice(.thermal) }
        }
    }

    /** A finger on the screen or off it (every window touch, sheets too). */
    func touch(down: Bool) {
        interval.keepLight()
        // Dimmed or asleep, the screen's cover takes the tap and wakes when it lifts.
        guard idleStage < .dimmed else { return }
        fingersDown = down
        userActivity()
    }

    /** A volume button or the Camera Control went down: dimmed or asleep, the press only wakes. */
    func hardwareButtonDown() {
        wokenByButton = idleStage >= .dimmed
        userActivity()
    }

    func hardwareShutter() {
        if wokenByButton {
            wokenByButton = false
            return
        }
        userActivity()
        shutter()
    }

    func setTripod(_ on: Bool) {
        tripod = on
        userActivity()
    }

    /** The manual panel is on screen: its values are being watched, so no winding down. */
    func setPanelOpen(_ open: Bool) {
        panelOpen = open
        userActivity()
    }

    /** The Settings sheet is up (or gone): no stages under it. */
    func setSettingsOpen(_ open: Bool) {
        // No recording starting behind the sheet.
        if open { cancelPendingVideoStart() }
        settingsOpen = open
        userActivity()
    }
    func setLanguage(_ language: AppLanguage) { change { $0.language = language } }
    func setShowLevel(_ on: Bool) {
        change { $0.showLevel = on }
        if !on { clearTilt() }
        if active { updateMotionInterval() }
    }

    private func startOrientationTracking() {
        seedOrientationFromSystem()
        if orientationObserver == nil {
            // UIDevice.orientation and its notifications only work between these two calls; stopOrientationTracking pairs it.
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            orientationObserver = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onSystemOrientationChanged() }
            }
        }
        startMotion()
    }

    private func stopOrientationTracking() {
        if let observer = orientationObserver {
            NotificationCenter.default.removeObserver(observer)
            orientationObserver = nil
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
        stopMotion()
        motionFeed.withTracker { $0.invalidateGravity() }
    }

    private func seedOrientationFromSystem() {
        if let deg = systemDeviceDegrees() {
            motionFeed.withTracker { $0.seed(degrees: deg) }
        }
    }

    private func onSystemOrientationChanged() {
        if let deg = systemDeviceDegrees() {
            motionFeed.withTracker { $0.updateFromSystem(degrees: deg) }
        }
    }

    private var burstMotionBoost = false

    private var motionInterval: TimeInterval {
        // Asleep it only has to notice the phone being picked up.
        // A burst reads each frame's smear off the gyroscope: 100 Hz while it runs.
        burstMotionBoost ? 1.0 / 100 : idleStage == .asleep ? 1.0 / 5 : settings.showLevel ? 1.0 / 20 : 1.0 / 15
    }

    private func updateMotionInterval() {
        if motion.isDeviceMotionActive {
            motion.deviceMotionUpdateInterval = motionInterval
        } else if motion.isAccelerometerActive {
            motion.accelerometerUpdateInterval = motionInterval
        } else if active {
            startMotion()
        }
    }

    /**
     * Runs one CoreMotion gravity stream while active: prefers `CMDeviceMotion.gravity` (sensor-fused, immune to hand
     * acceleration when lifting the phone) and falls back to raw accelerometer if unavailable or if device motion
     * reports an error. Feeds both the orientation tracker (photo/video orientation) and the horizon level line when
     * `settings.showLevel` is on. The samples are handled on `motionQueue` (see `MotionFeed`); the main thread is
     * woken only when the level's tilt changes.
     */
    private func startMotion() {
        if motion.isDeviceMotionAvailable {
            stabilityAvailable = true
            guard !motion.isDeviceMotionActive else {
                motion.deviceMotionUpdateInterval = motionInterval
                return
            }
            motion.deviceMotionUpdateInterval = motionInterval
            let onError: @Sendable (Error) -> Void = { [weak self] error in
                guard let self else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.deviceMotionFailed(error) } }
            }
            motion.startDeviceMotionUpdates(to: motionQueue, withHandler: Self.deviceMotionHandler(
                feed: motionFeed, onTilt: tiltSink(), onMove: moveSink(), onStability: stabilitySink(),
                onShake: shakeSink(), onError: onError))
        } else {
            stabilityAvailable = false
            startAccelerometer()
        }
    }

    private func startAccelerometer() {
        stabilityAvailable = false
        guard active, motion.isAccelerometerAvailable else { return }
        guard !motion.isAccelerometerActive else {
            motion.accelerometerUpdateInterval = motionInterval
            return
        }
        motion.accelerometerUpdateInterval = motionInterval
        let onError: @Sendable (Error) -> Void = { [weak self] error in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.accelerometerFailed(error) } }
        }
        motion.startAccelerometerUpdates(to: motionQueue, withHandler: Self.accelerometerHandler(
            feed: motionFeed, onTilt: tiltSink(), onMove: moveSink(), onError: onError))
    }

    /** The handlers are built outside the main actor: they run on `motionQueue`. */
    private nonisolated static func deviceMotionHandler(
        feed: MotionFeed, onTilt: @escaping @Sendable (MotionFeed.TiltChange) -> Void,
        onMove: @escaping @Sendable () -> Void,
        onStability: @escaping @Sendable (StabilityState) -> Void,
        onShake: @escaping @Sendable () -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) -> CMDeviceMotionHandler {
        { data, error in
            if let error { onError(error); return }
            guard let data else { return }
            let g = data.gravity
            if feed.moved(x: g.x, y: g.y, z: g.z) { onMove() }
            let change = feed.gravity(x: g.x, y: g.y, z: g.z)
            if change != .none { onTilt(change) }
            let r = data.rotationRate
            let a = data.userAcceleration
            feed.logMotion(time: data.timestamp, rx: r.x, ry: r.y, rz: r.z)
            if let nextStability = feed.stabilitySample(
                time: data.timestamp,
                rx: r.x, ry: r.y, rz: r.z,
                ax: a.x, ay: a.y, az: a.z
            ) {
                onStability(nextStability)
            }
            if feed.shakeSample(time: data.timestamp, rx: r.x, ry: r.y, rz: r.z, ax: a.x, ay: a.y, az: a.z) { onShake() }
        }
    }

    private nonisolated static func accelerometerHandler(
        feed: MotionFeed, onTilt: @escaping @Sendable (MotionFeed.TiltChange) -> Void,
        onMove: @escaping @Sendable () -> Void, onError: @escaping @Sendable (Error) -> Void
    ) -> CMAccelerometerHandler {
        { data, error in
            if let error { onError(error); return }
            guard let a = data?.acceleration else { return }
            if feed.moved(x: a.x, y: a.y, z: a.z) { onMove() }
            let change = feed.gravity(x: a.x, y: a.y, z: a.z)
            if change != .none { onTilt(change) }
        }
    }

    /** The phone was moved (from `motionQueue` to the main thread). */
    private func moveSink() -> @Sendable () -> Void {
        { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.userActivity() } }
        }
    }

    /** Hands a classified stability change from `motionQueue` to the main thread. */
    private func stabilitySink() -> @Sendable (StabilityState) -> Void {
        { [weak self] next in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                if self.stabilityState != next {
                    self.stabilityState = next
                    self.handheldHintChanged()
                }
            } }
        }
    }

    /** A sustained shake (from `motionQueue` to the main thread). */
    private func shakeSink() -> @Sendable () -> Void {
        { [weak self] in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.offerHoldStill() } }
        }
    }

    /**
     * Posts "Hold still" if `HoldStillHint` lets it. It is a held info, so this takes it away itself; a tap on it
     * keeps the hint away until the next launch.
     */
    private func offerHoldStill() {
        let frames = plannedBurstFrames
        let conditions = HoldStillHint.Conditions(
            burstComing: frames != nil, capturing: stackProgress != nil, stabilityAvailable: stabilityAvailable,
            manualPanelOpen: panelOpen, screenAway: settingsOpen || idleStage != .awake, noticeUp: !notices.isEmpty)
        guard let frames, holdStill.offer(at: ProcessInfo.processInfo.systemUptime, conditions) else { return }
        let notice = Notice(tr("Hold still: merging %s", trFrames(frames)), key: Self.holdStillKey, held: true,
                            onTap: { [weak self] in self?.holdStill.dismiss() })
        notices.post(notice)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(HoldStillHint.showSeconds))
            guard let self, notices.contains(notice) else { return }
            Motion.animate { self.notices.clear(key: Self.holdStillKey) }
        }
    }

    /**
     * Long Exposure began, ended, or the hold changed: the hand-held note goes where it no longer holds, and is offered
     * once the phone has stayed in the hand for a moment (`HandheldHint`).
     */
    private func handheldHintChanged() {
        handheldHintTask?.cancel()
        guard longExposureMode, stabilityState == .handheld else {
            if notices.contains(where: { $0.key == Self.handheldKey }) { notices.clear(key: Self.handheldKey) }
            return
        }
        handheldHintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(HandheldHint.settleSeconds))
            guard !Task.isCancelled, let self else { return }
            let conditions = HandheldHint.Conditions(
                longExposure: longExposureMode, state: stabilityState, stabilityAvailable: stabilityAvailable,
                capturing: isMerging, manualPanelOpen: panelOpen,
                screenAway: settingsOpen || idleStage != .awake || longExposureResult != nil,
                noticeUp: !notices.isEmpty)
            guard handheldHint.offer(at: ProcessInfo.processInfo.systemUptime, conditions) else { return }
            let notice = Notice(tr("Handheld: rest the phone on something for a sharper picture"), key: Self.handheldKey,
                                held: true, onTap: { [weak self] in self?.handheldHint.dismiss() })
            notices.post(notice)
            try? await Task.sleep(for: .seconds(HandheldHint.showSeconds))
            // Also after a cancel: the note must not stay up for good.
            if notices.contains(notice) { Motion.animate { self.notices.clear(key: Self.handheldKey) } }
        }
    }

    /** A tracked subject in a Bayer preset gets no sharp subject: said on coming into that state (`SharpSubjectNote`). */
    private func sharpSubjectNoteChanged() {
        let applies = longExposureMode && tracking && !settings.longExposurePreset.usesVideoPipeline
        if sharpSubjectNote.update(applies: applies, at: ProcessInfo.processInfo.systemUptime) {
            notices.post(Notice(tr("Sharp subject works in Water and Trails"), key: Self.sharpSubjectKey))
        } else if !applies, notices.contains(where: { $0.key == Self.sharpSubjectKey }) {
            notices.clear(key: Self.sharpSubjectKey)
        }
    }

    /** Hands a tilt change from `motionQueue` to the main thread. */
    private func tiltSink() -> @Sendable (MotionFeed.TiltChange) -> Void {
        { [weak self] change in
            guard let self else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.applyTilt(change) } }
        }
    }

    private func applyTilt(_ change: MotionFeed.TiltChange) {
        switch change {
        case .none:
            break
        case .clear:
            if levelState.tilt != nil { levelState.tilt = nil }
        case .set(let tilt):
            // A sample handled just before the level was turned off or the stream stopped arrives late: drop it.
            guard settings.showLevel, motion.isDeviceMotionActive || motion.isAccelerometerActive else { return }
            if levelState.tilt != tilt { levelState.tilt = tilt }
        }
    }

    private func deviceMotionFailed(_ error: Error) {
        Self.log.error("device motion: \(error.localizedDescription); falling back to accelerometer")
        motion.stopDeviceMotionUpdates()
        // The stability reading came from device motion: without it the last value would stay stuck (e.g. tripod).
        motionFeed.resetStability()
        if stabilityState != .handheld { stabilityState = .handheld }
        startAccelerometer()
    }

    private func accelerometerFailed(_ error: Error) {
        Self.log.error("accelerometer: \(error.localizedDescription)")
        motion.stopAccelerometerUpdates()
    }

    private func stopMotion() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        if motion.isAccelerometerActive { motion.stopAccelerometerUpdates() }
        clearTilt()
        motionFeed.resetStability()
        if stabilityState != .handheld { stabilityState = .handheld }
        if stabilityAvailable { stabilityAvailable = false }
    }

    private func clearTilt() {
        motionFeed.clearTilt()
        if levelState.tilt != nil { levelState.tilt = nil }
    }

    func setShowHistogram(_ on: Bool) {
        change { $0.showHistogram = on }
        if !on, histogramState.histogram != nil { histogramState.histogram = nil }
    }
    func setPhotoFrame(_ frame: PhotoFrame) {
        change {
            $0.photoFrame = frame
            if frame != .none { $0.lastPhotoFrame = frame }
            // The date stamp has no "jan 26" layout (only the Pentax/Contax rebate does).
            if frame == .dateStamp && $0.dateStampFormat == .mmmYy { $0.dateStampFormat = .dmy }
        }
    }
    func setDateStampFormat(_ format: DateStampFormat) { change { $0.dateStampFormat = format } }
    func setDateStampStyle(_ style: DateStampStyle) { change { $0.dateStampStyle = style } }
    func setTimeStampFormat(_ format: TimeStampFormat) { change { $0.timeStampFormat = format } }
    func setFrameColor(_ color: FilmFrameColor) { change { $0.frameColor = color } }
    func setFrameColorAuto(_ on: Bool) { change { $0.frameColorAuto = on } }
    func setFrameColorMatch(_ on: Bool) { change { $0.frameColorMatch = on } }
    func setPentax645Flip(_ on: Bool) { change { $0.pentax645Flip = on } }
    func setPentax645Field(_ field: Pentax645Field, _ on: Bool) {
        change {
            if on { $0.pentax645Fields.insert(field) } else { $0.pentax645Fields.remove(field) }
        }
    }
    func movePentax645Fields(fromOffsets source: IndexSet, toOffset destination: Int) {
        change {
            $0.pentax645Order.move(fromOffsets: source, toOffset: destination)
        }
    }
    /** Turning it on asks for location access first (the system prompt the first time). */
    func setGeotag(_ on: Bool) {
        guard on else {
            change { $0.geotag = false }
            updateLocation()
            return
        }
        location.requestAccess { [weak self] granted in
            guard let self else { return }
            if granted {
                change { $0.geotag = true }
                clearNotice(.location)
            } else {
                warn(tr("No location access: allow it for RawBoy Camera in the Settings app"), about: .location)
            }
            updateLocation()
        }
    }

    /** Listens for the position only while it is used: geotagging on and the app in front. */
    private func updateLocation() {
        if settings.geotag && active && !suspendedForGallery && idleStage != .asleep { location.start() } else { location.stop() }
    }

    // MARK: - Gallery

    /**
     * The full-screen gallery went up. The camera behind it has nothing to show, yet its session, autofocus, face and QR
     * detection, motion updates and location keep running (and the green camera light stays on): after
     * `gallerySuspendDelayNs` it is stopped, and `galleryClosed` starts it again.
     */
    func galleryOpened() {
        cancelPendingVideoStart()
        galleryOpen = true
        galleryOpenedAt = ProcessInfo.processInfo.systemUptime
        userActivity()
        scheduleGallerySuspend()
    }

    /** The gallery was closed: the camera it stopped starts again (a lens restart, like a switch: `switchTo`). */
    func galleryClosed() {
        galleryOpen = false
        userActivity()
        updateIdleTimer()
        gallerySuspendTask?.cancel()
        gallerySuspendTask = nil
        guard suspendedForGallery else { return }
        suspendedForGallery = false
        guard active else { return }
        startOrientationTracking()
        updateLocation()
        if let info { switchTo(info) } else { startIfReady() }
    }

    /** The photo editor went up over the gallery: nobody is coming straight back, so the camera stops now. */
    func photoEditorOpened() {
        guard galleryOpen else { return }
        scheduleGallerySuspend(after: 0)
        #if DEBUG
        logCameraUnderEditor()
        #endif
    }

    #if DEBUG
    /** For a test on a phone: whether the camera was off within 5 s. */
    private func logCameraUnderEditor() {
        Task {
            for _ in 0..<20 where controller.session.isRunning { try? await Task.sleep(nanoseconds: 250_000_000) }
            DebugSnapshots.log("editor: camera \(controller.session.isRunning ? "still running after 5 s" : "stopped")")
        }
    }
    #endif

    private func scheduleGallerySuspend(after delay: UInt64 = CameraViewModel.gallerySuspendDelayNs) {
        gallerySuspendTask?.cancel()
        gallerySuspendTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            // Not while the camera is still opening, a lens is switching or a video is recording: look again every second
            // until it stops (or the gallery closes): giving up after a few tries left the camera running under the
            // gallery for good when it wasn't ready in time.
            while true {
                guard let self, !Task.isCancelled, self.galleryOpen, self.active, !self.suspendedForGallery else { return }
                // A multi-frame capture still running keeps the camera: stopping it under the gallery cut its frames.
                if self.recorder == nil, self.status == .ready, !self.switchingLens, !self.isMerging {
                    // A shot still being captured needs the session (waitForCaptures: 2 s at most).
                    await self.controller.waitForCaptures()
                    if !Task.isCancelled, self.galleryOpen, self.active, self.recorder == nil,
                       self.status == .ready, !self.switchingLens, !self.isMerging {
                        self.suspendForGallery()
                        return
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    /** Stops what the camera screen runs: the session, motion and location (deactivate's list, less the app's state). */
    private func suspendForGallery() {
        gallerySuspendTask = nil
        suspendedForGallery = true
        startTask?.cancel()
        startTask = nil
        pendingSwitchZoom = nil
        controller.stop()
        // The session's own locks are gone with it; the sliders' AE LOCK locks again once the camera is back
        // (aeLock.cameraStarted). The held exposure goes too: it was metered before the gallery, maybe on another scene.
        releaseManualExposure()
        parkedExposure = nil
        modeExposure = [:]  // both modes: leaving ends ISO and shutter by hand
        aeLock.release()
        setWhiteBalanceLock(false)
        focusPoint = nil
        stopTracking()
        endDrag()
        heatRetry?.cancel()
        heatRetry = nil
        clearQr()
        resetLensSmudge()
        dropLive()
        heldMatchKey = nil
        stopOrientationTracking()
        updateLocation()
        // The shutter waits for the camera: closing the gallery starts it again.
        status = .opening
    }

    func toggleFlash() { change { $0.flash = $0.flash == .off ? .on : .off } }

    // MARK: - QR codes

    func setGrain(_ on: Bool) {
        change { $0.grain = on }
    }

    func setRandomLightLeak(_ on: Bool) { change { $0.randomLightLeak = on } }
    func setExtremeHalation(_ on: Bool) { change { $0.extremeHalation = on } }

    func setRandomLightLeakRate(_ rate: Int) {
        change { $0.randomLightLeakRate = min(max(rate, 1), CameraSettings.lightLeakSequenceSize) }
    }

    func setShortSideSprockets(_ on: Bool) { change { $0.shortSideSprockets = on } }
    func setFrameAspect(_ aspect: FrameAspect) { change { $0.frameAspect = aspect } }
    func setShowEffectsButton(_ on: Bool) { change { $0.showEffectsButton = on } }
    /** The FX panel's frame chips: a tap selects that frame, a tap on the selected one turns the frame off. */
    func tapPhotoFrame(_ frame: PhotoFrame) { setPhotoFrame(settings.photoFrame == frame ? .none : frame) }

    func setInstantCapture(_ on: Bool) {
        change { $0.instantCapture = on }
        controller.setInstantCapture(on)
    }

    func setScanQr(_ on: Bool) {
        change { $0.scanQr = on }
        controller.setScanQr(on)
        if !on { clearQr() }
    }

    func setLensSmudgeWarning(_ on: Bool) {
        change { $0.lensSmudgeWarning = on }
        updateLensSmudge()
    }

    /** Resets all user-configurable settings to defaults while keeping learned camera calibration. */
    func resetSettings() {
        // A reset can restart the session (lens, format, frame rate): not under a recording or burst merge.
        guard recorder == nil, !isMerging else { return }
        cancelPendingVideoStart()
        let prev = settings
        let next = prev.resetToDefaults()
        // Before [change]: with the flash going off it would bring a parked ISO and shutter back, and report on it.
        releaseManualExposure()
        parkedExposure = nil
        modeExposure = [:]
        change { $0 = next }
        // What was set by hand on the viewfinder goes back to auto with the rest.
        setTripod(false)
        setWhiteBalanceLock(false)
        releaseExposure()
        if prev.instantCapture != next.instantCapture { controller.setInstantCapture(next.instantCapture) }
        if prev.mirrorFront != next.mirrorFront { controller.setMirrorFront(next.mirrorFront) }
        // Before any restart below, which configures with it. Photo mode hands it over with the mode switch.
        if videoMode, prev.videoStabilization != next.videoStabilization {
            controller.setVideoStabilization(next.videoStabilization)
        }
        if prev.front != next.front {
            let all = CameraController.lenses(front: next.front, nonRaw: next.nonRawLenses)
            if let target = all.first(where: { $0.label == next.lens }) ?? all.first {
                lenses = all
                switchTo(target)
                if target.label != next.lens { change { $0.lens = target.label } }
            }
        } else if prev.nonRawLenses != next.nonRawLenses {
            relistLenses()
        } else if prev.lens != next.lens || prev.rawFormat != next.rawFormat
            || (videoMode && (prev.videoFrameRate != next.videoFrameRate || prev.effectiveVideoTier != next.effectiveVideoTier)) {
            if let target = lenses.first(where: { $0.label == next.lens }) ?? lenses.first {
                let videoChanged = videoMode && (prev.videoFrameRate != next.videoFrameRate || prev.effectiveVideoTier != next.effectiveVideoTier)
                if target != info || prev.rawFormat != next.rawFormat || videoChanged { switchTo(target) }
                if target.label != next.lens { change { $0.lens = target.label } }
            }
        }
        if prev.showLevel && !next.showLevel {
            clearTilt()
            if active { updateMotionInterval() }
        }
        if prev.showHistogram && !next.showHistogram, histogramState.histogram != nil {
            histogramState.histogram = nil
        }
        if prev.geotag != next.geotag {
            updateLocation()
        }
        if prev.doubleTapTracking && !next.doubleTapTracking, tracking, let p = focusPoint {
            focusAt(p.x, p.y)
        }
        if prev.scanQr != next.scanQr {
            controller.setScanQr(next.scanQr)
            if !next.scanQr { clearQr() }
        }
        if prev.lensSmudgeWarning != next.lensSmudgeWarning { updateLensSmudge() }
        // Stabilization back on where the running format can't, as the switch does (nothing above restarted).
        if videoMode, !prev.videoStabilization, next.videoStabilization, stabilizationAvailable, !activeFormatStabilizes,
           !switchingLens, let info {
            switchTo(info)
        }
    }

    // MARK: - Smudged lens

    /** The warning can show: the setting is on and neither heat (serious or worse) nor video mode stops the check. */
    private var lensSmudgeEnabled: Bool { settings.lensSmudgeWarning && !thermalHot && !videoMode && recorder == nil }

    /**
     * The check runs (the camera's detection costs power) only while the warning can show; anything that stops it
     * (setting off, heat, video) also takes the warning away.
     */
    private func updateLensSmudge() {
        // Video mode is left to the controller: its restart for the mode switch turns the detection off anyway, and a
        // separate reconfiguration of the running photo session just before it would be wasted.
        controller.setLensSmudgeDetection(settings.lensSmudgeWarning && !thermalHot)
        if !lensSmudgeEnabled { resetLensSmudge() }
    }

    /** The lens changed, the camera restarted or the check stopped: the warning goes and the readings start again. */
    private func resetLensSmudge() {
        lensSmudgeAction(lensSmudge.reset(now: ProcessInfo.processInfo.systemUptime))
    }

    /** A reading of [lensId]'s smudge detection (readings of a lens we already left are dropped). */
    private func lensSmudgeSeen(_ lensId: String, _ reading: LensSmudgeReading) {
        guard active, lensId == info?.deviceId else { return }
        // Not ready (interrupted, restarting): no news, but a warning that has been up long enough still goes.
        lensSmudgeAction(lensSmudge.update(status == .ready ? reading : .unknown, lens: lensId,
                                           now: ProcessInfo.processInfo.systemUptime, enabled: lensSmudgeEnabled))
    }

    private func lensSmudgeAction(_ action: LensSmudgeAction) {
        switch action {
        case .none: break
        case .show: warn(tr("The lens looks smudged: wipe it"), about: .lensSmudge)
        case .hide: clearNotice(.lensSmudge)
        }
    }

    /** A sighting of a code (text) or a frame without one (nil). */
    private func qrSeen(_ text: String?) {
        guard settings.scanQr, status == .ready else { return }
        if qrTracker.update(text, now: ProcessInfo.processInfo.systemUptime) { qrCode = qrTracker.shown }
        // A new code counts as the camera in use, once.
        if let code = qrCode, code != idleQr {
            idleQr = code
            userActivity()
        }
    }

    /** The bar's ✕: hides the code until it has left the view. */
    func dismissQr() {
        qrTracker.dismiss(now: ProcessInfo.processInfo.systemUptime)
        qrCode = nil
    }

    private func clearQr() {
        qrTracker.clear()
        qrCode = nil
    }

    /**
     * A tap on the bar: opens the link (or mail, phone, messages, maps) in its app, or copies the text. Wi-Fi: the
     * password is copied (joining a network needs Apple's Hotspot Configuration entitlement).
     */
    func openQr(_ code: QrPayload) {
        switch code {
        case let .link(_, url, _):
            open(URL(string: url), orCopy: url)
        case let .action(text, uri, _, _, body):
            open(Self.appURL(uri, body: body), orCopy: text)
        case let .wifi(_, ssid, password, _, _):
            UIPasteboard.general.string = password ?? ssid
            message = password != nil ? tr("Password copied: choose %s in Settings › Wi-Fi", ssid) : tr("Choose %s in Settings › Wi-Fi", ssid)
        case let .text(text):
            UIPasteboard.general.string = text
            message = tr("Copied")
        }
    }

    private func open(_ url: URL?, orCopy text: String) {
        guard let url else {
            UIPasteboard.general.string = text
            message = tr("Copied")
            return
        }
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor in
                UIPasteboard.general.string = text
                self?.message = tr("No app opens it: copied")
            }
        }
    }

    /** Android-style QR addresses (smsto:, geo:) as iOS's apps take them: sms:…&body=, Apple Maps. */
    nonisolated static func appURL(_ uri: String, body: String?) -> URL? {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))
        if uri.hasPrefix("smsto:") {
            let number = String(uri.dropFirst(6)).filter { !$0.isWhitespace }
            let encoded = body?.addingPercentEncoding(withAllowedCharacters: allowed)
            return URL(string: "sms:\(number)" + (encoded.map { "&body=\($0)" } ?? ""))
        }
        if uri.hasPrefix("geo:") {
            // geo:lat,lon[,alt][;u=…][?q=…]
            let rest = uri.dropFirst(4)
            let point = rest.prefix { $0 != ";" && $0 != "?" }.split(separator: ",").prefix(2).joined(separator: ",")
            var url = "https://maps.apple.com/?ll=\(point)"
            if let q = rest.range(of: "q=").map({ String(rest[$0.upperBound...]) }), !q.isEmpty {
                url += "&q=" + ((q.removingPercentEncoding ?? q).addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
            }
            return URL(string: url)
        }
        if uri.hasPrefix("tel:") { return URL(string: "tel:" + uri.dropFirst(4).filter { !$0.isWhitespace }) }
        return URL(string: uri) ?? uri.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap(URL.init(string:))
    }

    private static let compareKey = "compare"
    private var compareStart = Date.distantPast

    func setCompare(_ on: Bool) {
        // Says what the picture now is in the notices' own place, clear of the lock pills beside the eye button.
        if on != compare {
            if on {
                compareStart = Date()
                notices.post(Notice(tr("Without look"), key: Self.compareKey, held: true))
            } else {
                notices.clear(key: Self.compareKey)
                // A tap isn't a comparison: say how the eye works.
                if Date().timeIntervalSince(compareStart) < 0.35 {
                    notices.post(Notice(tr("Hold the eye to see the picture without the look"), key: Self.compareKey))
                }
            }
        }
        compare = on
        publish()
    }

    private func change(_ edit: (inout CameraSettings) -> Void) {
        var s = settings
        edit(&s)
        // A lens without RAW takes Exposure as hardware AE target bias; video takes it in the develop, which also works
        // where AE is at its limit (a dark scene). It never locks AE: only a press and hold or the lock button does.
        if s.exposureEv != settings.exposureEv { controller.setJpegExposure(s.exposureEv) }
        let flashChanged = s.flash != settings.flash
        // The motion queue reads the level's switch off its own copy (MotionFeed).
        if s.showLevel != settings.showLevel { motionFeed.setShowLevel(s.showLevel) }
        settings = s
        compressor.enabled = s.compressRaw
        // The flash has its own exposure: switching it on puts ISO and shutter back to auto. A lens switch to where it
        // fires only sets them aside (carryManualValues), and switching it off there brings them back.
        if flashChanged && !videoMode {
            if flashFires {
                releaseManualExposure()
            } else if parkedExposure != nil && status == .ready && !switchingLens {
                carryManualValues()
            }
        }
        Strings.choose(s.language)
        // A slider drag changes settings every frame: save once it rests.
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            CameraSettingsStore.save(settings)
            saveTask = nil
        }
        publish()
    }

    // MARK: - Video

    func setVideoMode(_ on: Bool) {
        guard recorder == nil, !seriesRunning, !isMerging, longExposureResult == nil, status == .ready, !switchingLens, !doubleBusy else { return }
        // Interval runs on PHOTO's pipeline: leaving it for PHOTO only gives the camera its own RAW format back.
        if intervalOn {
            let format = settings.rawFormat
            leaveInterval()
            timelapseMode = false
            if !on {
                // The flash fires again in PHOTO, with an exposure of its own.
                flashTakesOver()
                if settings.rawFormat != format, let info { switchTo(info) }
                publish()
                return
            }
        }
        // VIDEO turns DOUBLE (a PHOTO switch) off and lets the held first shot go.
        if on && doubleExposureMode { leaveDoubleExposure() }
        // TIMELAPSE to VIDEO: the same pipeline, only the microphone comes back.
        if on && videoMode && timelapseMode {
            leaveTimelapse()
            return
        }
        if !on && longExposureMode {
            let wasVideo = usesVideoPipeline
            longExposureMode = false
            flashTakesOver()
            updateIdleTimer()
            idleTick()
            if wasVideo && !videoMode {
                reconfigureLongExposurePipeline(video: false)
                return
            }
        }
        guard on != videoMode else { return }
        if on { longExposureMode = false }
        cancelPendingVideoStart()
        // Photo and video keep their own ISO and shutter; the first visit to video starts from photo's. Never the
        // other way: a hand made in video has no photo develop exposure.
        let leaving = manualExposure ?? parkedExposure
        modeExposure.updateValue(leaving, forKey: videoMode)
        parkManualExposure()
        parkedExposure = modeExposure.keys.contains(on) ? modeExposure[on] ?? nil : on ? leaving : nil
        videoMode = on
        if !on { timelapseMode = false }
        // Set before anything is awaited: until the session has restarted, the shutter and the recording start must
        // not shoot or record on the old configuration (switchTo sets it again, and every start or failure clears it).
        switchingLens = true
        renderer.animateGrain = on
        let stabilization = settings.videoStabilization
        Task {
            // Not while a shot is still being captured: the session's outputs change below.
            await controller.waitForCaptures()
            // The microphone is asked for the first time video mode is switched on; refusing gives silent videos.
            // A timelapse has no sound: the microphone is neither asked for nor opened.
            if on, !timelapseMode, !audioGranted { audioGranted = await Self.requestMicrophone() }
            // Video mode uses an explicit 10-bit Apple Log / HLG / SDR format, so the camera restarts on mode switch.
            // When it restarts, the controller only notes the microphone and stabilization here and puts them into
            // that one restart's configuration (the session is configured once per switch, not twice).
            let restarts = active && info != nil
            microphoneIn = await controller.setVideoMode(on, audio: audioGranted && !timelapseMode, stabilization: stabilization, deferToRestart: restarts)
            if on && !microphoneIn && !timelapseMode { warn(tr("No microphone access: videos will have no sound"), about: .microphone) }
            // `switchingLens` stays set from the top of this function until the restart ends, so a second toggle (the
            // guard above), the shutter and a recording start can't interleave with it.
            if active, let info { switchTo(info) } else { switchingLens = false }
        }
        publish()
    }

    // MARK: - Timelapse

    /**
     * Turns timelapse mode on or off. On from PHOTO or LONG: the video pipeline starts (without a microphone); from
     * VIDEO only the microphone leaves. Off goes back to VIDEO's pipeline (`setVideoMode(false)` leaves it for PHOTO).
     */
    func setTimelapseMode(_ on: Bool) {
        guard recorder == nil, !seriesRunning, !isMerging, longExposureResult == nil, status == .ready, !switchingLens, !doubleBusy else { return }
        if on {
            guard !timelapseMode else { return }
            if interval.wanted { return enterInterval() }
            if videoMode {
                timelapseMode = true
                publish()
                Task { microphoneIn = await controller.setMicrophoneWanted(false) }
            } else {
                // Before the video pipeline starts: it skips the microphone for a timelapse.
                timelapseMode = true
                setVideoMode(true)
                if !videoMode { timelapseMode = false }
            }
        } else if timelapseMode {
            leaveTimelapse()
        }
    }

    /** TIMELAPSE's own switch: Quick (a video taken in one go) or Interval (a RAW series). */
    func setIntervalMode(_ on: Bool) {
        guard timelapseMode, on != intervalMode, recorder == nil, !seriesRunning, status == .ready, !switchingLens else { return }
        interval.wanted = on
        if on {
            enterInterval()
        } else {
            leaveInterval()
            setVideoMode(true)
        }
    }

    private func enterInterval() {
        if doubleExposureMode { leaveDoubleExposure() }
        if longExposureMode { setLongExposureMode(false) }
        let format = settings.rawFormat
        // Still outside Interval, or setVideoMode would take this for leaving it. Its restart reads the format set here.
        timelapseMode = false
        change { $0.seriesFormat = interval.settings.format.camera }
        if videoMode { setVideoMode(false) }
        guard !videoMode else { return change { $0.seriesFormat = nil } }
        intervalMode = true
        timelapseMode = true
        flashTakesOver()
        if !switchingLens, settings.rawFormat != format, let info { switchTo(info) }
        publish()
        Task { await interval.refreshFree() }
    }

    private func leaveInterval() {
        interval.smoothHint = false
        interval.settings.smooth = false
        intervalMode = false
        change { $0.seriesFormat = nil }
    }

    /** The series' format: the camera runs in it at once, so the viewfinder and the first frame match. */
    func setSeriesFormat(_ format: IntervalFormat) {
        guard intervalOn, !seriesRunning, format != interval.settings.format else { return }
        let same = format.camera == interval.settings.format.camera
        interval.settings.format = format
        guard !same else { return }
        change { $0.seriesFormat = format.camera }
        if let info { switchTo(info) }
    }

    /** Why this lens can't keep a series' frames in the chosen format; nil: it can. */
    var seriesFormatRefusal: String? {
        guard status == .ready, !switchingLens else { return nil }
        let format = interval.settings.format
        // A camera without RAW still takes HEIC and JPEG series.
        guard format.isRaw, controller.shootsJpeg || recording != format.camera else { return nil }
        return tr("This lens can't shoot %s", IntervalText.name(format))
    }

    /** ISO or shutter by hand: the exposure is the person's, so nothing follows the light. */
    var smoothAvailable: Bool { manualExposure == nil || seriesRunning }

    /** The shutter in Interval: starts a series, or asks before ending the one under way. */
    private func seriesShutter() {
        if interval.run != nil {
            // As a video: the press ends it and the frames are kept. Behind the black screen the first press only wakes.
            if interval.dark { return interval.keepLight() }
            return endSeries(.stopped)
        }
        // A second press while the series is getting ready calls it off.
        if seriesTask != nil {
            endSeries(.stopped)
            message = nil
            return
        }
        guard status == .ready, !switchingLens, recorder == nil else { return }
        if thermal.policy.actions.blocksRecording {
            return failRecordingStart(tr("The phone is too hot to record"), because: .thermal)
        }
        if RecordingGuard.refusal(freeBytes: .max, battery: UIDevice.current.batteryLevel, charging: Self.isCharging) != nil {
            return failRecordingStart(tr("The battery is too low to record"), because: .battery)
        }
        let wasOnDrive = interval.drive != nil
        interval.checkFree()
        // Unplugged since the screen showed it: the series doesn't go to the phone without a word.
        if wasOnDrive, interval.drive == nil {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            message = tr("The SSD is not connected. Press again to shoot to the iPhone")
            return
        }
        if interval.blocked {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return failRecordingStart(tr("Not enough space for this series: %s missing. Choose a lighter format, a shorter series or an SSD.",
                                         FreeSpaceWidget.size(interval.missing)), because: .storage)
        }
        // The exposure is held for the whole series: without that there is none.
        guard controller.canSetExposure else {
            message = tr("This camera can't shoot a series")
            return
        }
        guard !interval.settings.format.isRaw || (!controller.shootsJpeg && recording == interval.settings.format.camera) else {
            message = tr("This lens can't shoot this format: pick another one")
            return
        }
        let step = Double(interval.settings.step)
        if let m = manualExposure, Double(m.exposureNs) / 1e9 > step * 0.8 {
            message = tr("The shutter is as long as the interval: make one of them shorter or longer")
            return
        }
        clearRecordingRefusals()
        notices.removeAll { $0.key == "series" }
        if tracking { releaseFocus() }
        // Locks made before the series are there again after it (releaseSeries).
        let lock = aeLock.isOn || aeLock.isWaiting ? aeLock : nil
        let focusWasLocked = focusPoint != nil
        let parked = parkedExposure
        // The exposure the readout shows, held as ISO and shutter by hand are: the picture doesn't change.
        let byHand = manualExposure != nil
        let exposureEv = settings.exposureEv
        if !byHand { setByHand(series: true) { _ in } }
        guard manualExposure != nil else {
            message = tr("The camera is still measuring the light: try again")
            return
        }
        let freeWhite = !whiteBalanceLocked
        if freeWhite { setWhiteBalanceLock(true) }
        seriesHeld = (byHand ? nil : exposureEv, freeWhite, parked, lock, focusWasLocked)
        interval.smoothHint = false
        // Smooth exposure is for a camera that metered; by hand it stays where it was put.
        let smooth = interval.settings.smooth
        thermal.recording = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let onDrive = interval.drive != nil
        seriesTask = Task {
            // Focus finishes its move first, then everything stands; the held exposure needs a few frames to arrive.
            for _ in 0..<15 where controller.isSettling { try? await Task.sleep(for: .milliseconds(100)) }
            // Ended meanwhile: the focus is free again and has to stay so.
            guard !Task.isCancelled else { return }
            controller.holdFocus(true)
            try? await Task.sleep(for: .milliseconds(400))
            if let photo = interval.settings.format.photo, !Task.isCancelled {
                // The phone's processing settles over its first photos: they came out up to 15% brighter than the rest.
                message = tr("The series is about to start. Press again to cancel")
                for _ in 0..<3 where !Task.isCancelled {
                    _ = try? await controller.captureHeld(deviceDegrees: 0, photo: photo)
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            guard !Task.isCancelled else { return }
            seriesTask = nil
            beginSeries(smooth: smooth && !byHand, onDrive: onDrive)
        }
        updateIdleTimer()
    }

    private func beginSeries(smooth: Bool, onDrive: Bool) {
        guard let held = manualExposure, status == .ready else {
            // Nothing has begun yet, so there is no series to end: only what was held for it.
            releaseSeries()
            message = tr("The series did not start: try again")
            return
        }
        // Unplugged while the series was getting ready: it doesn't go to the phone instead.
        interval.findDrive()
        if onDrive, interval.drive == nil {
            releaseSeries()
            message = tr("The SSD is not connected. Press again to shoot to the iPhone")
            return
        }
        let range = controller.exposureRanges
        let start = ExposureRamp.Exposure(seconds: Double(held.exposureNs) / 1e9, iso: Double(held.iso))
        let photo = interval.settings.format.photo
        let camera = IntervalCamera(
            capture: { [weak self] in
                guard let self else { throw CancellationError() }
                let r = try await controller.captureHeld(deviceDegrees: seriesDegrees, photo: photo)
                return .init(file: r.dng, exposure: .init(seconds: Double(r.exposureSeconds), iso: Double(r.iso)))
            },
            offset: { [weak self] in self?.controller.meteredOffset },
            expose: { [weak self] e in
                guard let self, var m = manualExposure else { return }
                m.setShutter(Int64((e.seconds * 1e9).rounded()))
                m.setIso(Float(e.iso))
                hold(m)
            },
            start: start,
            isoRange: range.map { Double($0.iso.lowerBound)...Double($0.iso.upperBound) } ?? start.iso...start.iso,
            secondsRange: range.map { Double($0.ns.lowerBound) / 1e9...Double($0.ns.upperBound) / 1e9 } ?? start.seconds...start.seconds)
        // One way up for the whole series, however the tripod is touched.
        seriesDegrees = currentDeviceDegrees()
        let s = settings
        let first = SeriesFirst(settings: s, developEv: held.developEv, captureEv: held.capturedEv, meter: meterArea.turned(seriesDegrees),
                                matchKey: live.map { $0.stats.key * exp2f(-$0.captureEv) },
                                digitalZoom: s.zoomMode == .zoom ? digitalZoom : 1)
        lookOfSeries = LookPick(kind: s.monoMode ? .mono : s.filmMode ? .film : .lut, id: s.look.id, strength: s.strength).text
        interval.onFirstFrame = { [weak self] file, id in self?.describeSeries(id, file, first) }
        interval.onEnd = { [weak self] manifest, end in self?.seriesEnded(manifest, end) }
        do {
            try interval.start(camera, smooth: smooth, compress: compressesSeries(interval.settings.format))
        } catch {
            fail(tr("Could not start the series: %s", error.localizedDescription))
            releaseSeries()
        }
        updateIdleTimer()
        // Last: it can end the series at once, which must find everything wired.
        thermal.update()
    }

    /** Ends the series, whatever stage it is at; nothing without one. */
    func endSeries(_ end: IntervalEnd) {
        if let seriesTask {
            seriesTask.cancel()
            self.seriesTask = nil
            releaseSeries()
            // Not one frame yet, so no series to report: only that it never began.
            if end != .stopped { notices.post(Notice(tr("The series did not start: try again"), level: .warning, key: "series")) }
        }
        interval.stop(end)
    }

    /** The gallery button shows the timelapse just kept, by its cover when that is there. */
    private func showAsLastShot(_ manifest: TimelapseManifest) {
        if let cover = UIImage(contentsOfFile: TimelapseStore.coverURL(manifest.id).path) { setLastShotFromSave(cover) }
        lastShotTimelapse = manifest.id
    }

    private func seriesEnded(_ manifest: TimelapseManifest?, _ end: IntervalEnd) {
        releaseSeries()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard let manifest else {
            return fail(tr("Not one frame was taken: the series is not kept"))
        }
        showAsLastShot(manifest)
        let frames = trFrames(manifest.frameCount)
        // Red cards stay until they are dismissed: the person may come back hours later.
        switch end {
        case .done, .stopped:
            let clip = IntervalForecast.clock(IntervalForecast.clipSeconds(frames: manifest.frameCount))
            notices.post(Notice(tr("Series done: %s, a clip of %s. It is in the RawBoy gallery.", frames, clip), key: "series", held: true))
        case .space:
            notices.post(Notice(tr("Almost no space left. The series has ended, %s kept.", frames), level: .warning, icon: NoticeState.storage.icon, key: "series"))
        case .disk:
            notices.post(Notice(tr("The SSD was disconnected and the series stopped, %s taken. Connect it to open the series.", frames), level: .warning, icon: NoticeState.storage.icon, key: "series"))
        case .heat:
            notices.post(Notice(tr("The iPhone got too hot. The series has ended, %s kept.", frames), level: .warning, icon: NoticeState.thermal.icon, key: "series"))
        case .battery:
            notices.post(Notice(tr("Battery at 5%%. The series has ended, %s kept.", frames), level: .warning, icon: NoticeState.battery.icon, key: "series"))
        case .interrupted:
            notices.post(Notice(tr("The series was interrupted. %s kept: a clip can be made of them.", frames), level: .warning, key: "series"))
        }
        guard manifest.series?.compress == true else { return }
        toldNoRoomToCompress = false
        // Without room the compressor says so itself; switched off meanwhile, or short of battery, it only waits.
        if compressor.enabled, powerToCompress, (interval.free ?? .max) >= SeriesCompressor.room { notices.post(Notice(tr("Compressing RAW. You can keep shooting."), key: "compress")) }
        compressor.wake()
    }

    /** Whether a series kept in `format`, where the next one goes, is stored as lossy JPEG XL once it is over. */
    func compressesSeries(_ format: IntervalFormat) -> Bool {
        settings.compressRaw && RawImage.hasDngSdk && IntervalSettings.compresses(format, onDrive: interval.drive != nil, front: info?.isFront == true)
    }

    /**
     * Compressing a series' frame takes a core and a few hundred MB for a second or two: not while anything is being shot,
     * recorded, developed, edited or exported, and not on a hot phone or one short of battery.
     */
    private var roomToCompress: Bool {
        guard active, recorder == nil, recordingSeconds == nil, !seriesRunning, !isMerging, pending == 0, !doubleBusy else { return false }
        guard longExposureResult == nil, !longExposureRunning, SeriesExports.shared.job == nil else { return false }
        guard !TimelapseStore.editorOpen, !TimelapseEditorModel.exporting, !gallery.editing.editorOpen, !gallery.exports.atWork else { return false }
        guard !thermalCritical, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return false }
        return powerToCompress
    }

    private var powerToCompress: Bool {
        SeriesCompressor.powered(battery: UIDevice.current.batteryLevel, charging: charging, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private nonisolated static func memoryToCompress(_ format: IntervalFormat) -> Bool {
        // 0 where the system doesn't say (the simulator).
        let memory = os_proc_available_memory()
        // A ProRAW frame's compression peaked at 310 MB on the Mac, and its check at 390 MB.
        return memory == 0 || memory > (format == .proRaw ? 1_000_000_000 : 500_000_000)
    }

    private func noRoomToCompress() {
        guard !toldNoRoomToCompress else { return }
        toldNoRoomToCompress = true
        notices.post(Notice(tr("Not enough space to compress. The RAW files are as they were."), level: .warning, icon: NoticeState.storage.icon,
                            key: "compress"))
    }

    /** The camera meters, focuses and balances white by itself again, as it did before the series. */
    private func releaseSeries() {
        thermal.recording = false
        // A focus lock made before the series stays: the lens never moved off it.
        let keepFocus = seriesHeld?.focus == true && focusPoint != nil && status == .ready
        if !keepFocus { controller.holdFocus(false) }
        if let held = seriesHeld {
            if let ev = held.exposureEv {
                releaseManualExposure()
                parkedExposure = held.parked
                setExposure(ev)
            }
            if held.white { setWhiteBalanceLock(false) }
            // AE LOCK meters again and locks, as after a lens switch: the light may have changed over the series.
            if var lock = held.aeLock {
                lock.cameraRestarts()
                if status == .ready { lock.cameraStarted(now: ProcessInfo.processInfo.systemUptime) }
                aeLock = lock
                syncLocks()
            }
        }
        seriesHeld = nil
        if !keepFocus { focusPoint = nil }
        updateIdleTimer()
    }

    /** The develop, size and cover of a series from its first frame, on the develop queue. */
    private func describeSeries(_ id: String, _ file: URL, _ first: SeriesFirst) {
        let look = lookOfSeries
        developQueue.async { [weak self] in
            do {
                let found = try Self.developSeriesStart(file, first)
                DispatchQueue.main.async {
                    self?.interval.describe(id) {
                        $0.series?.shot = found.shot
                        $0.series?.context = found.context
                        $0.series?.look = look
                        $0.width = found.width
                        $0.height = found.height
                    }
                    Task { await self?.coverSeries(id, first.settings) }
                }
            } catch {
                Self.log.error("series start: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func coverSeries(_ id: String, _ s: CameraSettings) async {
        guard let manifest = interval.manifest(id) ?? TimelapseStore.load(id), let source = SeriesSource(manifest),
              let jpeg = await source.cover() else { return }
        try? jpeg.write(to: TimelapseStore.coverURL(id), options: .atomic)
    }

    /** TIMELAPSE to VIDEO: the microphone comes back (asked for if it never was). */
    private func leaveTimelapse() {
        timelapseMode = false
        publish()
        Task {
            if !audioGranted { audioGranted = await Self.requestMicrophone() }
            microphoneIn = await controller.setMicrophoneWanted(audioGranted)
            if !microphoneIn { warn(tr("No microphone access: videos will have no sound"), about: .microphone) }
        }
    }

    /**
     * Moves a finished take's file into a new package (source, manifest, cover). Nil only when nothing was kept: the
     * file then stays where it was, and what a crash leaves there is saved to Photos at the next start. Once the file
     * is in the package it is never deleted here: an unreadable or unsaveable one is kept as a `.ready` package with
     * zeros (or, if even that manifest can't be written, a `recording` one that `removeUnfinished` leaves alone).
     */
    private func keepTimelapse(_ file: URL, moving: Bool = true) async -> TimelapseManifest? {
        TimelapseStore.removeUnfinished()
        guard var manifest = try? TimelapseStore.create() else { return nil }
        let source = TimelapseStore.sourceURL(manifest.id)
        do {
            if moving { try FileManager.default.moveItem(at: file, to: source) } else { try FileManager.default.copyItem(at: file, to: source) }
        } catch {
            Self.log.error("timelapse: could not move the take: \(error.localizedDescription, privacy: .public)")
            TimelapseStore.delete(manifest.id)  // the file never reached the package: nothing to lose
            return nil
        }
        if let probe = await TimelapseRender.probe(source) {
            manifest.duration = probe.duration
            manifest.width = probe.width
            manifest.height = probe.height
            manifest.fps = probe.fps
            manifest.frameCount = probe.frames
        } else {
            // Unreadable for now: keep the file anyway, the user decides (the tile shows zeros).
            Self.log.error("timelapse: probe failed, keeping the take unprobed")
        }
        manifest.bytes = Int64((try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        _ = await TimelapseRender.writeCover(source: source, to: TimelapseStore.coverURL(manifest.id))
        manifest.state = .ready
        guard (try? TimelapseStore.save(manifest)) != nil else {
            // The source stays in its `recording` package; it is listed again once a later save works.
            Self.log.error("timelapse: could not write the manifest, source kept in \(manifest.id, privacy: .public)")
            return nil
        }
        return manifest
    }

    /** The editor's "Save to Photos": the rendered video, kept for Retry if Photos refuses it. Nil when Photos has it. */
    func saveTimelapseVideo(_ file: URL) async -> Error? {
        let thumb = await Self.videoThumbnail(for: file)
        let error = await saver.saveVideo(file, thumbnail: thumb)
        if error == nil, let thumb { setLastShotFromSave(thumb) }
        return error
    }

    // MARK: - Long Exposure (Wave 5 Bayer + Wave 6 30 fps Video)

    func setLongExposureMode(_ on: Bool) {
        guard recorder == nil, !seriesRunning, !isMerging, longExposureResult == nil, status == .ready, !switchingLens, !doubleBusy else { return }
        if on && doubleExposureMode { leaveDoubleExposure() }
        let format = settings.rawFormat
        if on && intervalOn {
            leaveInterval()
            timelapseMode = false
        }
        let wasVideo = usesVideoPipeline
        let wasVideoMode = videoMode
        if on && videoMode {
            cancelPendingVideoStart()
            // As setVideoMode does: video's ISO and shutter stay video's, and photo's own come back (never video's,
            // which have no photo develop exposure).
            modeExposure.updateValue(manualExposure ?? parkedExposure, forKey: true)
            parkManualExposure()
            parkedExposure = modeExposure[false] ?? nil
            videoMode = false
            timelapseMode = false
            renderer.animateGrain = false
        }
        guard on != longExposureMode || wasVideoMode else { return }
        longExposureMode = on
        flashTakesOver()
        updateIdleTimer()
        idleTick()
        let nowVideo = usesVideoPipeline
        if wasVideo != nowVideo || wasVideoMode {
            reconfigureLongExposurePipeline(video: nowVideo)
        } else if settings.rawFormat != format, let info {
            // From Interval: the camera is still in the series' format.
            switchTo(info)
        }
    }

    // MARK: - Double exposure (DOUBLE)

    /** DOUBLE on (from PHOTO, LONG or VIDEO) or off (back to PHOTO, letting go of a held first shot). */
    func setDoubleExposureMode(_ on: Bool) {
        guard recorder == nil, !seriesRunning, !isMerging, longExposureResult == nil, status == .ready, !switchingLens, !doubleBusy else { return }
        guard on else {
            leaveDoubleExposure()
            return
        }
        guard !doubleExposureMode else { return }
        if longExposureMode { setLongExposureMode(false) }
        if videoMode || intervalOn { setVideoMode(false) }
        doubleExposureMode = true
        updateIdleTimer()
        idleTick()
    }

    private func leaveDoubleExposure() {
        doubleExposureMode = false
        flashTakesOver()
        discardDoubleExposure()
    }

    /** Lets go of the held first shot (the capsule's ✕): the next press takes a new first shot. */
    func discardDoubleExposure() {
        doubleFirst = nil
        doubleFirstHeld = false
        doubleHeld = nil
        refreshDoublePreview()
    }

    /**
     Brings the viewfinder's DOUBLE preview up to date: while a first shot is held it is blended into the live picture as the
     merge will lay it (Mix, Lighten, Screen, or Darken), turned and placed for the phone's rotation and lens now
     (`DoubleExposurePreview`), so the viewfinder shows the photo to come. Called when any of that may have changed.
     */
    private func refreshDoublePreview() {
        guard let held = doubleHeld, doubleExposureMode, doubleFirstHeld, let f = renderer.frame else {
            if doublePreviewShown != nil {
                doublePreviewShown = nil
                renderer.heldFrame = nil
            }
            return
        }
        let now = DoubleExposurePreview.View(width: f.fullWidth, height: f.fullHeight, deviceDegrees: currentDeviceDegrees(),
                                             flip: f.mirror && !settings.mirrorFront)
        let map = DoubleExposurePreview.uvMap(first: held.view, now: now)
        let blend = settings.doubleExposureBlend.heldBlend
        if let last = doublePreviewShown, last.imageId == held.id, last.blend == blend, last.uvMap == map { return }
        let frame = ViewfinderRenderer.HeldFrame(image: held.image, imageId: held.id, blend: blend, uvMap: map)
        doublePreviewShown = frame
        renderer.heldFrame = frame
    }

    /** Double exposure chip: off (nil), or on with this blend (Mix, Lighten, Screen, or Darken). */
    func setDoubleExposure(_ blend: DoubleExposureBlend?) {
        guard let blend else {
            setDoubleExposureMode(false)
            return
        }
        settings.doubleExposureBlend = blend
        CameraSettingsStore.save(settings)
        setDoubleExposureMode(true)
        refreshDoublePreview()
    }

    /**
     DOUBLE mode's shutter: the first press takes a Bayer raw and holds it (nothing is saved), the second takes another
     with the phone's rotation now (from whichever lens) and saves the two laid over each other as one photo.
     */
    private func shootDouble(_ s: CameraSettings, degrees: Int, gps: [String: Any]?, name: String, meter: MeterArea,
                             mayHaveFace: Bool, frameNumber: Int, spotMetered: Bool, shotZoom: Float,
                             lockedEv: Float?, setKelvin: Double?, tuning: Int?, tuningNote: String) {
        guard !doubleBusy else { return }
        if controller.shootsJpeg {
            message = tr("Double exposure needs a lens with RAW")
            return
        }
        // The second shot may come from another lens: DoubleExposure.merge lays it onto the first's raw as composed.
        let lens = DoubleExposure.lensId(front: s.front, lens: s.lens)
        let manual = manualExposure
        doubleBusy = true
        guard let first = doubleFirst else {
            // The first shot: the viewfinder's linear copy now is what the preview blends in (not one that still has the
            // last pair's first shot in it).
            let frame = renderer.frame
            let ghost = live.flatMap { l -> (image: PreviewImage, id: Int, view: DoubleExposurePreview.View)? in
                guard !l.blended else { return nil }
                doubleHeldIds += 1
                return (l.base, doubleHeldIds, DoubleExposurePreview.View(
                    width: l.base.fullWidth, height: l.base.fullHeight, deviceDegrees: degrees,
                    flip: (frame?.mirror ?? false) && !s.mirrorFront))
            }
            Task {
                defer { doubleBusy = false }
                do {
                    let r = try await controller.captureBayerFrame(
                        shutterSound: s.shutterSound, deviceDegrees: degrees, gps: gps, exposureEv: s.exposureEv,
                        onShutter: { [weak self] in Task { @MainActor in self?.shutterCount += 1 } })
                    // Left DOUBLE meanwhile: nothing to hold.
                    guard doubleExposureMode else { return }
                    doubleFirst = DoubleExposureFirst(
                        dng: r.dng, lens: lens, deviceDegrees: degrees, iso: r.iso,
                        exposureSeconds: r.exposureSeconds, compensationEv: r.compensationEv)
                    doubleHeld = ghost
                    doubleFirstHeld = true
                    refreshDoublePreview()
                    UIAccessibility.post(notification: .announcement, argument: tr("First shot taken: frame the second"))
                } catch {
                    Self.log.error("double exposure first shot: \(error.localizedDescription, privacy: .public)")
                    fail(tr("Capture failed: %s", error.localizedDescription))
                }
            }
            return
        }
        let blend = s.doubleExposureBlend
        let vfBase = live?.base
        let vfExp = live?.auto.exposure ?? 0
        Perf.mark("shot.press")
        pending += 1
        saver.reserve()
        let grace = BackgroundGrace("RawBoy double exposure")
        Task {
            defer {
                doubleBusy = false
                grace.end()
            }
            do {
                let second = try await controller.captureBayerFrame(
                    shutterSound: s.shutterSound, deviceDegrees: degrees, gps: gps, exposureEv: s.exposureEv,
                    onShutter: { [weak self] in Task { @MainActor in self?.shutterCount += 1 } })
                let firstDng = first.dng
                let secondDng = second.dng
                let file = try await Task.detached(priority: .userInitiated) {
                    let merged = try DoubleExposure.merge(first: firstDng, second: secondDng, blend: blend)
                    return try UnsavedStore.store(merged, name: name, inApp: s.onlyInRawBoy)
                }.value
                discardDoubleExposure()
                saver.release()
                Perf.mark("shot.captured")
                Self.log.notice("double exposure \(name, privacy: .public): \(blend.rawValue, privacy: .public)")
                // Both raws are each a photo's exposure: the develop takes out what they got on average.
                let compensation = (first.compensationEv + second.compensationEv) / 2
                saver.enqueue(CapturedShot(
                    file: file, name: name, settings: s, viewfinderKey: nil,
                    iso: first.iso, exposureSeconds: first.exposureSeconds,
                    compensationEv: compensation, drEv: 0,
                    mayHaveFace: mayHaveFace, viewfinder: vfBase, viewfinderExposure: vfExp,
                    meter: meter, date: Date(), frameNumber: frameNumber, spotMetered: spotMetered,
                    lockedExposureEv: manual?.lockedEv(compensationEv: compensation) ?? lockedEv,
                    rawFormat: .bayer, tuning: tuning, tuningNote: tuningNote,
                    digitalZoom: shotZoom, setKelvin: setKelvin, byHand: manual != nil, matchKey: nil,
                    effectiveFrames: blend.effectiveFrames, burstExtraBaselineEv: 0
                ))
            } catch {
                // The first shot stays: it was a good one, and the second can be taken again.
                saver.release()
                Self.log.error("double exposure: \(error.localizedDescription, privacy: .public)")
                fail(tr("Capture failed: %s", error.localizedDescription))
                pending -= 1
            }
        }
    }

    func setLongExposurePreset(_ preset: LongExposurePreset) {
        guard !isMerging, !switchingLens, longExposureResult == nil,
              LongExposurePreset.availablePresets.contains(preset) else { return }
        let wasVideo = usesVideoPipeline
        settings.longExposurePreset = preset
        settings.longExposureDuration = preset.defaultDurationSeconds
        CameraSettingsStore.save(settings)
        sharpSubjectNoteChanged()
        let nowVideo = usesVideoPipeline
        if longExposureMode && wasVideo != nowVideo {
            reconfigureLongExposurePipeline(video: nowVideo)
        }
    }

    private func reconfigureLongExposurePipeline(video: Bool) {
        switchingLens = true
        renderer.animateGrain = false
        Task {
            await controller.waitForCaptures()
            let restarts = active && info != nil
            microphoneIn = await controller.setVideoMode(video, audio: false, stabilization: false, deferToRestart: restarts)
            if active, let info { switchTo(info) } else { switchingLens = false }
        }
        publish()
    }

    func setLongExposureDuration(_ seconds: Int) {
        guard !isMerging else { return }
        settings.longExposureDuration = min(max(seconds, LongExposurePreset.minDurationSeconds), LongExposurePreset.maxDurationSeconds)
        CameraSettingsStore.save(settings)
    }

    func setLongExposureHighlightBracket(_ on: Bool) {
        guard !isMerging else { return }
        settings.longExposureHighlightBracket = on
        CameraSettingsStore.save(settings)
    }

    private static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }

    /**
     * The white balance lock (LOCK under WB), and the release, which also ends a kelvin set by
     * hand: AUTO, a lens switch, leaving the app.
     */
    func setWhiteBalanceLock(_ locked: Bool) {
        whiteBalanceUnsupported = false
        manualWhite = nil
        lockedWhite = nil
        whiteBalanceLocked = locked
        syncLocks()
    }

    /** Whether the WB scale can be dragged now. */
    var canSetWhiteBalance: Bool { status == .ready && !switchingLens && controller.canSetWhiteBalance }

    /**
     * White balance by hand (the WB scale): the camera locks the gains for `kelvin`, with the tint the automatic white
     * balance had when the hand took over. The frames and the raw carry them, so the develop follows by itself.
     */
    func setWhiteBalanceKelvin(_ kelvin: Double) {
        guard canSetWhiteBalance else { return }
        let tint = manualWhite?.tint
            ?? controller.frames.whiteXY.map { WhiteBalance.tempTintFromXY($0[0], $0[1])[1] } ?? 0
        let white = ManualWhite(kelvin: kelvin, tint: tint)
        guard white != manualWhite else { return }
        manualWhite = white
        lockedWhite = nil
        whiteBalanceUnsupported = false
        whiteBalanceLocked = true
        syncLocks()
    }

    /** A long press on the viewfinder: AE LOCK at the exposure as it is. */
    func lockExposure() {
        // Nothing to lock while ISO and shutter are set by hand.
        guard manualExposure == nil else { return }
        aeLock.longPress(buttonLocked: false, ready: status == .ready && !switchingLens)
        syncLocks()
    }

    /** A tap on the readout's yellow values: ISO, shutter, EV and white balance back to auto. Focus is the chip's. */
    func releaseHeldValues() {
        releaseManualExposure()
        setExposure(0)
        releaseExposure()
        setWhiteBalanceLock(false)
    }

    /** A tap on the lock chip: what it names, and no more. */
    func release(_ chip: InfoReadout.Chip) {
        switch chip {
        case .tracking, .afLock: releaseFocus()
        case .aeAfLock:
            // Exposure first: releasing focus leaves a locked exposure's point where it is.
            releaseExposure()
            releaseFocus()
        }
    }

    /** AE LOCK off. */
    func releaseExposure() {
        aeLock.release()
        syncLocks()
        publish()
    }

    /** Brings the camera and the held develop exposure in line with the two locks. */
    private func syncLocks() {
        if !exposureHeld {
            lockedExposureEv = nil
        } else if lockedExposureEv == nil {
            lockedExposureEv = live.map { $0.auto.exposure + $0.captureEv }
        }
        // A sharp-subject long exposure holds both too, so nothing the user releases meanwhile moves them: the frozen
        // person's edge would show.
        let shotHold = leSnapshots != nil || videoLeHold
        controller.setLocks(exposure: exposureHeld || shotHold, whiteBalance: whiteBalanceLocked || shotHold,
                            white: whiteBalanceLocked ? manualWhite?.xy ?? lockedWhite : nil)
    }

    /** Not in the middle of a recording: the file's bitrate is fixed when it starts. */
    func setVideoQuality(_ quality: VideoQuality) {
        if recorder == nil { change { $0.videoQuality = quality } }
    }

    /** 24 fps or 30 fps; restarts the video format when changed in video mode. */
    func setVideoFrameRate(_ rate: VideoFrameRate) {
        guard recorder == nil, rate != settings.videoFrameRate else { return }
        change { $0.videoFrameRate = rate }
        if videoMode, let info { switchTo(info) }
    }

    #if DEBUG
    /** Debug A/B switch between Auto, Apple Log, 10-bit HLG, and SDR capture tiers on one phone. */
    func setVideoTierPreference(_ pref: VideoTierPreference) {
        guard recorder == nil, pref != settings.videoTierPreference else { return }
        change { $0.videoTierPreference = pref }
        if videoMode, let info { switchTo(info) }
    }
    #endif

    func setVideoStabilization(_ on: Bool) {
        change { $0.videoStabilization = on }
        // Changing it moves the viewfinder's framing: not in the middle of a recording.
        guard recorder == nil, videoMode else { return }
        if status != .ready || switchingLens || cameraStarting { stabilizationUnchecked = true }
        controller.setVideoStabilization(on) { [weak self] in
            // Whether the LiDAR camera may stand in changed with it.
            Task { @MainActor in self?.updateLidar() }
        }
        // The running format was chosen with it off and can't: a restart picks one that can.
        if on, stabilizationAvailable, !activeFormatStabilizes, status == .ready, !switchingLens, let info {
            switchTo(info)
        }
    }

    /** Seconds between two free space and battery readings during a recording. */
    private static let guardInterval: TimeInterval = 5

    /** Plugged in (charging or full): the battery level no longer limits a recording. */
    private static var isCharging: Bool {
        let state = UIDevice.current.batteryState
        return state == .charging || state == .full
    }

    private func startRecording() {
        guard status == .ready, !switchingLens, recorder == nil else { return }
        // The last recording's file is still being finished: a new writer started now would compete with it for the
        // disk and the encoder (and, before names were unique, took over its very file). It takes a moment.
        if finishingRecordings > 0 {
            message = tr("Still finishing the last video, wait a moment")
            return
        }
        if thermal.policy.actions.blocksRecording {
            failRecordingStart(tr("The phone is too hot to record"), because: .thermal)
            return
        }
        if timelapseMode, UnsavedStore.freeBytes() < TimelapseLimits.freeFloor {
            failRecordingStart(tr("Not enough free space to record"), because: .storage)
            return
        }
        if let limit = RecordingGuard.refusal(freeBytes: UnsavedStore.freeBytes(), battery: UIDevice.current.batteryLevel,
                                              charging: Self.isCharging) {
            if limit == .storage {
                failRecordingStart(tr("Not enough free space to record"), because: .storage)
            } else {
                failRecordingStart(tr("The battery is too low to record"), because: .battery)
            }
            return
        }
        let s = settings
        // As photos do: how the phone is held, so a phone held sideways records a landscape file.
        let degrees = currentDeviceDegrees()
        // Unique as the photos' names are: timestamps are to the second, and the writer deletes a file of its name.
        // A timelapse's take has a name of its own: one a crash leaves is kept as a timelapse, not saved as a video.
        let name = UnsavedStore.uniqueName((timelapseMode ? TimelapseStore.recordingPrefix : "VID_") + Self.timestamp() + "-" + Edition.jpegSuffix)
        // A timelapse has no sound, whatever the microphone does.
        let audio = microphoneIn && !timelapseMode ? controller.audioSettings() : nil
        let fps = controller.activeVideoFps
        do {
            renderer.resetVideoStats()
            let r = try VideoRecorder(name: name, inApp: s.onlyInRawBoy, bitrate: s.videoQuality.bitrate, fps: fps,
                                      degrees: degrees, preferTenBit: true, audioSettings: audio,
                                      mirror: (info?.isFront ?? false) && s.mirrorFront == false)
            controller.onAudio = { [weak r] sample in r?.appendAudio(sample) }
            recorder = r
            clearRecordingRefusals()
            thermal.recording = true
            renderer.videoSink = r.sink
            recordingSeconds = 0
            updateIdleTimer()
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            recordingTask = Task { [weak self, weak r] in
                let start = Date()
                var guardRules = RecordingGuard()
                // Free space and battery are read every few seconds, not every tick.
                var nextGuardCheck = Self.guardInterval
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard let self, let r, self.recorder === r else { return }
                    let elapsed = Date().timeIntervalSince(start)
                    // Polled four times a second, shown once: a repeated value would still redraw the whole screen.
                    if self.recordingSeconds != Int(elapsed) { self.recordingSeconds = Int(elapsed) }
                    // A quick timelapse ends at its limit; the take is kept as it is.
                    if self.timelapseMode, Int(elapsed) >= TimelapseLimits.maxSeconds {
                        self.stopRecording()
                        return
                    }
                    // A writer that failed stops the recording at once and keeps what was written; one that got no
                    // frame at all (no params yet, a stalled camera) says so instead of timing on.
                    if let why = r.failure {
                        self.stopRecording(failure: tr("Recording stopped: %s", why))
                        return
                    }
                    if elapsed > 3, r.sink.framesSent == 0 {
                        self.stopRecording(failure: tr("Recording stopped: no picture from the camera"))
                        return
                    }
                    if elapsed >= nextGuardCheck {
                        nextGuardCheck = elapsed + Self.guardInterval
                        // The file-system read stays off the main thread; the battery is read here (UIKit).
                        let free = await Task.detached(priority: .utility) { UnsavedStore.freeBytes() }.value
                        guard self.recorder === r, !Task.isCancelled else { return }
                        switch guardRules.evaluate(freeBytes: free, battery: UIDevice.current.batteryLevel, charging: Self.isCharging) {
                        case .none: break
                        case .warn(let limit):
                            // A state that lasts: a warning until the recording ends (stopRecording clears it).
                            if limit == .storage {
                                self.warn(tr("Storage is almost full: the recording will stop soon"), about: .storage)
                            } else {
                                self.warn(tr("The battery is low: the recording will stop soon"), about: .battery)
                            }
                        case .stop(let limit):
                            self.stopRecording(failure: limit == .storage ? tr("Recording stopped: not enough free space")
                                : tr("Recording stopped: the battery is low"))
                            return
                        }
                    }
                }
            }
            // Last: it can stop the recording at once, which must find everything wired.
            thermal.update()
        } catch {
            Self.log.error("recording did not start: \(error.localizedDescription)")
            fail(tr("Could not start recording: %s", error.localizedDescription))
        }
    }

    /**
     * Ends the recording and saves the file to Photos. [failure]: why it stopped on its own, shown with the usual
     * message. The file is finished in the background even when the app has left the screen.
     */
    /** `about`: the state that stopped it (heat), whose icon the failure notice repeats. */
    func stopRecording(failure: String? = nil, about state: NoticeState? = nil) {
        guard let r = recorder else { return }
        recorder = nil
        let timelapse = timelapseMode
        thermal.recording = false
        // A subject followed through the take may have the LiDAR camera now.
        defer { updateLidar() }
        recordingTask?.cancel()
        recordingTask = nil
        let gpuDropped = renderer.videoGpuDropped
        let meanGpuMs = renderer.meanVideoGpuMs
        renderer.videoSink = nil
        controller.onAudio = nil
        // A stabilization switch flipped during the recording waited for its end.
        if videoMode { controller.setVideoStabilization(settings.videoStabilization) }
        recordingSeconds = nil
        clearNotice(.storage)
        clearNotice(.battery)
        updateIdleTimer()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        pending += 1
        finishingRecordings += 1
        var task = UIBackgroundTaskIdentifier.invalid
        // Ended once: when time runs out, or when the save is done, whichever comes first (ending it twice logs a warning).
        task = UIApplication.shared.beginBackgroundTask(withName: "RawBoy video") {
            if task != .invalid {
                UIApplication.shared.endBackgroundTask(task)
                task = .invalid
            }
        }
        Task {
            var saved = false
            var refused = false
            var inApp = false
            let finished = await r.stop(gpuDropped: gpuDropped, meanGpuMs: meanGpuMs)
            finishingRecordings -= 1
            if let url = finished, timelapse {
                // Into the app's own timelapse package, not Photos; it lies in the gallery.
                if let manifest = await keepTimelapse(url) {
                    saved = true
                    showAsLastShot(manifest)
                } else {
                    refused = true
                    fail(UnsavedStore.staysInApp(url) ? tr("Could not keep the timelapse. The recording is kept: it is in the gallery at the next start.")
                             : tr("Could not keep the timelapse. The recording is kept: it is saved to Photos at the next start."),
                         about: .unsaved)
                }
            } else if let url = finished {
                let videoName = url.lastPathComponent
                inApp = UnsavedStore.staysInApp(url)
                let thumb = await Self.videoThumbnail(for: url)
                // A file Photos refuses stays on the phone (Retry) instead of being deleted with the temporary folder.
                if let error = await saver.saveVideo(url, thumbnail: thumb) {
                    Self.log.error("video save \(videoName, privacy: .public): \(error.localizedDescription)")
                    refused = true
                    if inApp {
                        fail(tr("Could not keep %s: %s", videoName, error.localizedDescription))
                    } else if error is PhotoLibraryOutput.Failure {
                        failNoAccess()
                    } else {
                        fail(tr("Could not save the video: %s. It is kept: tap Retry.", error.localizedDescription), about: .unsaved,
                             action: NoticeAction(tr("Retry")) { [weak self] in self?.retryUnsaved() })
                    }
                } else {
                    saved = true
                    if let thumb { setLastShotFromSave(thumb) }
                }
            }
            pending -= 1
            if task != .invalid {
                UIApplication.shared.endBackgroundTask(task)
                task = .invalid
            }
            if saved && timelapse {
                if let failure { failRecordingStopped(tr("%s. Timelapse kept in the gallery", failure), about: state) }
                else { notices.post(Notice(tr("The timelapse is in the RawBoy gallery."), key: "series")) }
            } else if saved {
                if let failure {
                    failRecordingStopped(inApp ? tr("%s. Video saved in RawBoy", failure)
                                             : tr("%s. Video saved to Photos › %s", failure, Edition.album), about: state)
                } else {
                    message = inApp ? tr("Video saved in RawBoy") : tr("Video saved to Photos › %s", Edition.album)
                }
            } else if !refused {
                if let failure { failRecordingStopped(failure, about: state) } else { message = tr("Nothing was recorded") }
            }
        }
    }

    /**
     * Why a recording stopped on its own: red, until dismissed, with `state`'s icon (heat) but under the key of its own
     * (`recordingStopped`), so a heat warning can't replace it and cooling down can't take it away.
     */
    private func failRecordingStopped(_ text: String, about state: NoticeState?) {
        notices.post(Notice(text, level: .critical, icon: state?.icon ?? NoticeState.recordingStopped.icon,
                            key: NoticeState.recordingStopped.rawValue))
    }

    /** Extracts a 160 px first-frame thumbnail from a recorded video before it is moved into Photos. */
    private nonisolated static func videoThumbnail(for url: URL) async -> UIImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 160, height: 160)
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: - Tuning data

    func startTuning() {
        TuningData.start()
        tuning = TuningData.state()
    }

    func stopTuning() {
        TuningData.stop()
        tuning = TuningData.state()
    }

    func clearTuning() {
        TuningData.clear()
        tuning = TuningData.state()
    }

    /**
     * Settings › Share tuning data: the collected shots, the log and the device report, zipped into a temporary file
     * for the share sheet; nil (with a message) when it can't be made.
     */
    func makeTuningBundle() async -> URL? {
        let output = await controller.outputReport()
        let learned = DeviceReport.Learned(previewScales: settings.previewScales, noiseScales: NoiseSelfTuning.load(),
                                           viewfinderQuality: "\(renderer.quality)", viewfinderGpuMs: renderer.meanGpuMs,
                                           output: output)
        let report = DeviceReport.render(learned)
        let model = DeviceReport.modelIdentifier
        do {
            return try await Task.detached(priority: .userInitiated) {
                try TuningData.writeBundle(report: report, model: model)
            }.value
        } catch {
            Self.log.error("tuning data: \(error.localizedDescription, privacy: .public)")
            // Shown under the Settings sheet: red, so it is still there (until dismissed) when the sheet closes.
            fail(tr("Could not make the tuning data file"))
            return nil
        }
    }

    // MARK: - Capture

    /** Share of the look's grain a phone JPEG gets (owner's choice, 2026-12-01; Android ShotDevelop.DISPLAY_SOURCE_GRAIN). */
    nonisolated static let displaySourceGrain: Float = 0.5

    /** Takes a raw now; it is developed into a JPEG in the background. */
    func shutter() {
        guard !switchingLens, longExposureResult == nil else { return }
        if intervalOn { return seriesShutter() }
        if videoMode {
            // The shutter, the volume buttons and the Camera Control record in video mode.
            if recorder != nil {
                stopRecording()
                return
            }
            // Pressed again before the delayed start: that press takes it back.
            if pendingVideoStart != nil {
                cancelPendingVideoStart()
                return
            }
            // Just woken from a slowed viewfinder: the recording starts with the camera back at its full rate.
            let wait = 0.3 - (ProcessInfo.processInfo.systemUptime - fullRateSince)
            if wait > 0 {
                pendingVideoStart = Task {
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    pendingVideoStart = nil
                    if videoMode, recorder == nil { startRecording() }
                }
            } else {
                startRecording()
            }
            return
        }
        guard status == .ready else { return }
        if let progress = stackProgress {
            // Tapping shutter again during a multi-frame capture stops cleanly and keeps frames captured so far;
            // while stopping or merging, the shutter stays locked to avoid back-to-back OOM kills.
            if progress.canStopByTap(sinceStart: burstStartedAt.map { Date().timeIntervalSince($0) } ?? 0) {
                stopBurstEarly(thermal: false)
            }
            return
        }
        if let refusal = saver.refusal() {
            if let state = refusal.state { warn(refusal.text, about: state) } else { message = refusal.text }
            return
        }
        // A lens without RAW (Settings › Show cameras without RAW): the phone's JPEG; there is no raw to keep, so a JPEG is
        // always saved, and it doesn't calibrate the viewfinder (it is the phone's render, not a raw).
        let jpegLens = controller.shootsJpeg
        let s: CameraSettings = {
            var v = settings
            if jpegLens { v.keepDng = false }
            return v
        }()
        let flash = info?.hasFlash == true ? s.flash : .off
        // A flash shot's raw is lit by the flash, the viewfinder wasn't: no calibration from it. Nor from a shot exposed
        // by hand (Exposure != 0, DR != Off, manual ISO/shutter): its raw isn't at the viewfinder's metering.
        let manual = manualExposure
        let effectiveDrEv = HighlightProtection.effectiveEv(s.highlightProtection, flashOn: flash != .off,
                                                            jpegOnly: jpegLens, manualExposure: manual != nil,
                                                            autoEv: drAutoEv)
        let viewfinderKey = flash == .off && s.exposureEv == 0 && effectiveDrEv == 0 && manual == nil && !jpegLens
            && live?.blended != true ? live?.stats.key : nil
        // ProRAW through a manual exposure (Exposure != 0, ISO and shutter by hand, AE LOCK) is taken at .speed: its raw
        // isn't at the balanced captures' brightness previewScale knows, so it is matched to the viewfinder per shot.
        let matchKey: Float? = recording == .proRaw && flash == .off && !jpegLens
            && (s.exposureEv != 0 || effectiveDrEv > 0 || manual != nil || exposureHeld)
            ? live.map { $0.stats.key * exp2f(-$0.captureEv) } ?? heldMatchKey : nil
        let mayHaveFace = !controller.frames.faces.isEmpty
        // The photo is level with the horizon; the tap was on the (portrait) viewfinder.
        let degrees = currentDeviceDegrees()
        let shotZoom = settings.zoomMode == .zoom ? digitalZoom : 1.0
        let meter = meterArea.turned(degrees).zoomed(by: shotZoom)
        let spotMetered = focusPoint != nil && !(tracking && subjectHidden)
        let frameNumber = CameraSettingsStore.nextFrameNumber()
        // Timestamps are to the second and shots overlap: a repeated name would overwrite the file of the shot before.
        let name = UnsavedStore.uniqueName("IMG_" + Self.timestamp())
        let gps = s.geotag ? location.current.map(LocationTracker.gpsMetadata) : nil
        let lockedEv = (exposureHeld && flash == .off) ? lockedExposureEv : nil
        let rawFormat = recording
        let setKelvin = manualWhite?.kelvin
        let liveFrames = controller.frames
        let lightNow = LowLight.next(
            previous: lightLevel,
            iso: liveFrames.iso,
            exposureSeconds: liveFrames.exposureSeconds
        )
        if lightNow != lightLevel { lightLevel = lightNow }
        // Night (the capsule beside the film's name) shoots a burst whatever Burst merge says: it is the user's choice.
        let nightOn = nightActive && flash == .off && !jpegLens
        let nightState = stabilityState
        let useBayerBurst = !jpegLens && !bayerMissing && (s.burstMode.merges(lowLight: lightNow.isLowLight) || nightOn)
            && flash == .off
        ObjectFinder.record("shot merge=\(useBayerBurst ? 1 : 0) mode=\(s.burstMode.rawValue) light=\(lightNow.rawValue) tracked=\(tracking && !subjectHidden ? 1 : 0) frames=\(s.burstFrameCount) base=\(rawFormat.rawValue)")
        // Automatic 48 MP ProRAW sensor crop when digitally zoomed on a 48 MP sensor (>= 1.4x).
        let useHiRes = !useBayerBurst && s.zoomMode == .zoom && rawFormat == .proRaw && !jpegLens
            && (info?.maxPhotoPixels ?? 0) >= ZoomPolicy.hiResMinPixels
            && shotZoom >= ZoomPolicy.hiResMinDigitalZoom
        // Tuning data: numbered at the shutter (the count is of shutters), with what the viewfinder showed then.
        let tuningNumber = s.pureRaw ? nil : TuningData.claim()
        var tuningNote = ""
        if tuningNumber != nil {
            let f = controller.frames
            tuningNote = "lens \(CameraSettings.lensKey(s.front, s.lens, rawFormat)) scale \(s.previewScale) key \(live?.stats.key ?? 0) "
                + "colour null ccm iso \(f.iso) exposure \(f.exposureSeconds) live exposure \(live?.auto.exposure ?? 0) "
                + "gpu \(String(format: "%.1f", renderer.meanGpuMs)) quality \(renderer.quality)"
            tuning = TuningData.state()
        }
        if doubleExposureMode {
            shootDouble(s, degrees: degrees, gps: gps, name: name, meter: meter, mayHaveFace: mayHaveFace,
                        frameNumber: frameNumber, spotMetered: spotMetered, shotZoom: shotZoom, lockedEv: lockedEv,
                        setKelvin: setKelvin, tuning: tuningNumber, tuningNote: tuningNote)
            return
        }
        Perf.mark("shot.press")
        pending += 1
        saver.reserve()

        if longExposureMode {
            let preset = s.longExposurePreset
            let duration = s.longExposureDuration
            if preset.usesVideoPipeline {
                do {
                    let accumulator = try LongExposureAccumulator()
                    // Handheld: line the frames up so what holds still stays sharp. Not on a tripod (nothing to follow), nor
                    // when the phone is already hot.
                    accumulator.aligns = stabilityState != .tripod
                        && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
                    let plannedTotal = max(2, duration * 30)
                    let stopFlag = BurstStopFlag()
                    let started = Date()
                    burstStopFlag = stopFlag
                    burstStoppedByThermal = false
                    burstStartedAt = started
                    stackProgress = StackProgress.start(total: plannedTotal)
                    startBurstTimer(started: started)
                    // A subject being tracked at the shutter stays sharp: keep a few frames to cut it from.
                    if tracking, let snapshots = LongExposureSnapshots(
                        duration: Double(duration), availableMB: CameraController.procAvailableMemoryMB()) {
                        snapshots.setPoint(subjectHidden ? nil : lockPoint)
                        accumulator.snapshots = snapshots
                        leSnapshots = snapshots
                    }
                    // Exposure and white stay put for the whole exposure (syncLocks): a bright mover entering the frame
                    // (headlights) would otherwise make the camera darken everything, and the mean would pump.
                    videoLeHold = true
                    syncLocks()
                    // Not over ISO and shutter set by hand, or an exposure the user locked.
                    if manualExposure == nil, !exposureHeld {
                        controller.lengthenShutterForLongExposure()
                    }
                    let tier = activeVideoTier
                    let startMsg = String(
                        format: "longExpVideo %@ start: preset=%@ dur=%ds tier=%@ avail=%.0fMB",
                        name, preset.rawValue, duration, tier.rawValue, CameraController.procAvailableMemoryMB()
                    )
                    Self.log.notice("\(startMsg, privacy: .public)")
                    UIAccessibility.post(notification: .announcement, argument: tr("Starting %s long exposure", tr(preset.titleKey)))

                    renderer.holdQuality = true
                    renderer.startLongExposure(accumulator, previewLook: preset.defaultLook) { [weak self] count in
                        Task { @MainActor in
                            guard let self else { return }
                            self.stackProgress?.advance(
                                captured: count,
                                total: plannedTotal,
                                elapsedSeconds: Date().timeIntervalSince(started)
                            )
                        }
                    }

                    let lensLabel = info?.label ?? s.lens
                    let lensModel = controller.activeDevice?.localizedName ?? lensLabel
                    let fNum = Double(info?.fNumber ?? 0)
                    let focal35 = info?.equivalentFocal ?? 0
                    let isFront = info?.isFront ?? s.front
                    let shotIso = liveFrames.iso
                    let capturedAsShot = videoDefaults
                    let videoGps = s.geotag ? location.current : nil
                    let shotDate = Date()

                    videoLongExposureTask?.cancel()
                    videoLongExposureTask = Task { [weak self] in
                        var lastFrames = 0
                        var lastAdvance = started
                        while !Task.isCancelled {
                            let now = Date()
                            let current = accumulator.frameCount
                            if current > lastFrames {
                                lastFrames = current
                                lastAdvance = now
                            }
                            let stalled = current > 0 && now.timeIntervalSince(lastAdvance) >= 1.5
                            if stopFlag.isStopped || stalled || now.timeIntervalSince(started) >= Double(duration) {
                                break
                            }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        guard let self else {
                            accumulator.release()
                            return
                        }
                        self.renderer.stopLongExposure()
                        self.renderer.holdQuality = false
                        let snapshots = self.leSnapshots
                        self.leSnapshots = nil
                        if self.videoLeHold {
                            self.videoLeHold = false
                            self.syncLocks()
                        }
                        if snapshots != nil {
                            // A subject lost meanwhile couldn't move the held metering point back to the centre.
                            if self.focusPoint == nil { self.controller.releaseFocus() }
                            self.updateLidar()
                        }
                        let frames = accumulator.frameCount
                        let elapsed = max(0.1, Date().timeIntervalSince(started))
                        self.finishBurstUI()
                        self.videoLongExposureTask = nil
                        if frames < 1 {
                            accumulator.release()
                            self.saver.release()
                            self.pending -= 1
                            self.fail(tr("Capture failed: %s", tr("no frames captured")))
                            return
                        }
                        let logMsg = String(
                            format: "longExpVideo %@ captured: preset=%@ frames=%d elapsed=%.1fs tier=%@ avail=%.0fMB",
                            name, preset.rawValue, frames, elapsed, tier.rawValue, CameraController.procAvailableMemoryMB()
                        )
                        Self.log.notice("\(logMsg, privacy: .public)")
                        self.pendingVideoLongExposure = PendingVideoLongExposure(
                            accumulator: accumulator,
                            name: name,
                            settings: s,
                            date: shotDate,
                            frameNumber: frameNumber,
                            deviceDegrees: degrees,
                            isFront: isFront,
                            lensLabel: lensLabel,
                            lensModel: lensModel,
                            fNumber: fNum,
                            focalLength35mm: focal35,
                            iso: shotIso,
                            gps: videoGps,
                            meter: meter,
                            spotMetered: spotMetered,
                            mayHaveFace: mayHaveFace,
                            digitalZoom: shotZoom,
                            tier: tier,
                            asShot: capturedAsShot
                        )
                        self.longExposureResult = LongExposureResultState(
                            preset: preset,
                            frameCount: frames,
                            elapsedSeconds: elapsed,
                            tier: tier,
                            selectedLook: preset.defaultLook,
                            previewImage: nil,
                            isRenderingPreview: true,
                            isSaving: false
                        )
                        if let snapshots {
                            self.leSearch = (snapshots, accumulator, LinearDngOrientation.exif(
                                deviceDegrees: degrees, isFront: isFront, mirrorSelfie: s.mirrorFront))
                            self.longExposureResult?.isFindingSubject = true
                        }
                        self.resumeLongExposureResult()
                    }
                } catch {
                    saver.release()
                    pending -= 1
                    Self.log.error("longExpVideo init: \(error.localizedDescription)")
                    fail(tr("Capture failed: %s", error.localizedDescription))
                }
                return
            }

            if jpegLens {
                saver.release()
                pending -= 1
                fail(tr("Long exposure requires a RAW lens"))
                return
            }
            let hlBracket = s.longExposureHighlightBracket
            let leDrEv: Float = hlBracket ? 0 : effectiveDrEv
            let estTotal = max(2, Int((Double(duration) / max(Double(liveFrames.exposureSeconds), LongExposurePlan.minFrameCadenceSeconds)).rounded(.down)))
                + (hlBracket ? BurstCapturePlan.highlightBracketTailOffsets.count : 0)
            let plannedTotal = min(estTotal, LongExposurePlan.maxPlannedFrames + 2)
            let stopFlag = BurstStopFlag()
            let started = Date()
            burstStopFlag = stopFlag
            burstStoppedByThermal = false
            burstStartedAt = started
            stackProgress = StackProgress.start(total: plannedTotal)
            startBurstTimer(started: started)
            let startMsg = String(
                format: "longExp %@ start: preset=%@ dur=%ds hl=%d drEv=%.1f avail=%.0fMB",
                name, preset.rawValue, duration, hlBracket ? 1 : 0, leDrEv, CameraController.procAvailableMemoryMB()
            )
            Self.log.notice("\(startMsg, privacy: .public)")
            UIAccessibility.post(notification: .announcement, argument: tr("Starting %s long exposure", tr(preset.titleKey)))
            let vfBase = live?.base
            let vfExp = live?.auto.exposure ?? 0
            // The frames taken so far are merged and written if the phone locks or the app is left meanwhile.
            let grace = BackgroundGrace("RawBoy long exposure")
            Task {
                defer { grace.end() }
                do {
                    let result = try await controller.captureBayerLongExposure(
                        preset: preset,
                        durationSeconds: duration,
                        alignMicroShake: preset.supportsMicroShakeAlign,
                        highlightBracket: hlBracket,
                        shutterSound: s.shutterSound,
                        deviceDegrees: degrees,
                        gps: gps,
                        exposureEv: s.exposureEv,
                        drEv: leDrEv,
                        shouldStop: { stopFlag.isStopped },
                        onShutter: { [weak self] in
                            Task { @MainActor in self?.shutterCount += 1 }
                        },
                        onProgress: { [weak self] received, total in
                            Task { @MainActor in
                                guard let self else { return }
                                self.stackProgress?.advance(
                                    captured: received,
                                    total: total,
                                    elapsedSeconds: Date().timeIntervalSince(started)
                                )
                            }
                        },
                        onMerging: { [weak self] in
                            Task { @MainActor in
                                self?.stackProgress?.beginMerging(elapsedSeconds: Date().timeIntervalSince(started))
                            }
                        }
                    )
                    let totalMs = Int(Date().timeIntervalSince(started) * 1000)
                    let logMsg = String(
                        format: "longExp %@: preset=%@ %d+%d/%d frames drEv=%.2f extraEv=%.2f time=%dms avail=%.0fMB cancelled=%@",
                        name, result.preset.rawValue, result.framesCaptured, result.highlightFramesCaptured,
                        result.requestedFrames, result.drEv, result.extraBaselineEv, totalMs,
                        CameraController.procAvailableMemoryMB(), result.wasCancelledEarly ? "true" : "false"
                    )
                    Self.log.notice("\(logMsg, privacy: .public)")
                    let data = result.dng
                    let file = try await Task.detached(priority: .userInitiated) { try UnsavedStore.store(data, name: name, inApp: s.onlyInRawBoy) }.value
                    let stoppedByThermal = burstStoppedByThermal
                    finishBurstUI()
                    saver.release()
                    Perf.mark("shot.captured")
                    if result.wasFallbackSingleShot {
                        let note = tr("Saved single frame (could not stack)")
                        if !stoppedByThermal { message = note }
                        UIAccessibility.post(notification: .announcement, argument: note)
                    } else if result.wasCancelledEarly {
                        let note = tr("Saved %s of %s frames", result.framesCaptured, result.requestedFrames)
                        if !stoppedByThermal { message = note }
                        UIAccessibility.post(notification: .announcement, argument: note)
                    }
                    // TODO: For SigmaClip, pixels with movers accept fewer frames than `framesCaptured`; consider
                    // exporting mean accepted frame count from `LongExposure` if moving regions look under-denoised.
                    saver.enqueue(CapturedShot(
                        file: file, name: name, settings: s, viewfinderKey: nil,
                        iso: result.iso, exposureSeconds: result.exposureSeconds,
                        compensationEv: result.compensationEv, drEv: result.drEv,
                        mayHaveFace: mayHaveFace, viewfinder: vfBase, viewfinderExposure: vfExp,
                        meter: meter, date: Date(), frameNumber: frameNumber, spotMetered: spotMetered,
                        lockedExposureEv: manual?.lockedEv(compensationEv: result.compensationEv) ?? lockedEv,
                        rawFormat: .bayer, tuning: tuningNumber, tuningNote: tuningNote,
                        digitalZoom: shotZoom, setKelvin: setKelvin, byHand: manual != nil, matchKey: nil,
                        effectiveFrames: Float(max(1, result.framesCaptured)), burstExtraBaselineEv: result.extraBaselineEv
                    ))
                } catch {
                    finishBurstUI()
                    saver.release()
                    Self.log.error("longExp capture: \(error.localizedDescription)")
                    fail(tr("Capture failed: %s", error.localizedDescription))
                    pending -= 1
                }
            }
            return
        }

        if useBayerBurst {
            let burstFrames = nightOn ? NightPlan.frameCount(mode: nightMode, state: nightState, baseFrames: s.burstFrameCount)
                : s.burstMode.frames(light: lightNow, burstFrames: s.burstFrameCount)
            // DR in a burst: two tail frames at -DR EV over normal base frames when the phone can afford them (the
            // highlight bracket's merge), else every frame under. The user's own Highlight bracket already protects
            // highlights with -2 EV tail frames and takes no extra DR underexposure.
            let drPlan = DrBurstPlan.choose(
                drEv: effectiveDrEv, userBracket: s.burstHighlightBracket, night: nightOn, maxBracket: controller.maxBracketCount,
                baseFrames: burstFrames, availableMB: CameraController.procAvailableMemoryMB(),
                hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue)
            let extendHighlights = s.burstHighlightBracket || drPlan.tailCarriesDr
            let tailOffsets = s.burstHighlightBracket ? BurstCapturePlan.highlightBracketTailOffsets : drPlan.tailOffsets
            let burstDrEv: Float = drPlan.baseDrEv
            let drTail = drPlan.tailCarriesDr
            let nightRequest: NightRequest? = nightOn ? NightRequest(mode: nightMode, state: nightState) : nil
            let plannedTotal = max(1, burstFrames) + tailOffsets.count
            let stopFlag = BurstStopFlag()
            let started = Date()
            burstStopFlag = stopFlag
            burstStoppedByThermal = false
            burstStartedAt = started
            burstMotionBoost = true
            updateMotionInterval()
            stackProgress = StackProgress.start(total: plannedTotal, plannedSeconds: plannedBurstSeconds())
            startBurstTimer(started: started)
            let startMsg = String(
                format: "burst %@ start: mode=%@ light=%@ base=%@ frames=%d tail=%d drEv=%.1f avail=%.0fMB",
                name, s.burstMode.rawValue, lightNow.rawValue, rawFormat.rawValue,
                burstFrames, tailOffsets.count, burstDrEv, CameraController.procAvailableMemoryMB()
            )
            Self.log.notice("\(startMsg, privacy: .public)")
            #if DEBUG
            DebugSnapshots.log(startMsg)
            #endif
            UIAccessibility.post(notification: .announcement, argument: tr("Capturing %s frames", plannedTotal))
            // On a tripod the shot is longer: said at the shutter, once, so the wait is no surprise.
            if nightOn, nightState == .tripod, nightMode == .auto {
                message = tr("Tripod: %s long frames", burstFrames)
            } else if nightOn, !propHintShown,
                      NightPlan.shouldSuggestProp(state: nightState, iso: liveFrames.iso,
                                                  exposureSeconds: Float(liveFrames.exposureSeconds),
                                                  isoCeiling: controller.currentMaxIso) {
                propHintShown = true
                let hint = tr("Dark: prop the phone")
                message = hint
                UIAccessibility.post(notification: .announcement, argument: hint)
            }
            let vfBase = live?.base
            let vfExp = live?.auto.exposure ?? 0
            // A subject followed at the shutter: the merge takes its sharpest early frame as the reference and keeps
            // it over movers. Not tracking: the plain merge, nothing extra runs.
            let trackedSubject: BurstSubjectSeedBox? = tracking && !subjectHidden
                ? BurstSubjectSeedBox(currentSubjectSeed) : nil
            burstSubjectSeed = trackedSubject
            // The burst and its merge go on a few seconds if the phone locks or the app is left meanwhile.
            let grace = BackgroundGrace("RawBoy burst")
            // The gyroscope at the shutter: the plan shortens frames for shaky hands, and each frame's smear is read.
            let burstMotion = motionFeed.burstMotionSource()
            Task {
                defer { grace.end() }
                do {
                    let result = try await controller.captureBayerBurst(
                        baseFrames: burstFrames,
                        night: nightRequest,
                        tailEvOffsets: tailOffsets,
                        extendHighlights: extendHighlights,
                        shutterSound: s.shutterSound,
                        deviceDegrees: degrees,
                        gps: gps,
                        exposureEv: s.exposureEv,
                        drEv: burstDrEv,
                        trackedSubject: trackedSubject,
                        motion: burstMotion,
                        shouldStop: { stopFlag.isStopped },
                        onShutter: { [weak self] in
                            Task { @MainActor in self?.shutterCount += 1 }
                        },
                        onProgress: { [weak self] received, total in
                            Task { @MainActor in
                                guard let self else { return }
                                self.stackProgress?.advance(
                                    captured: received,
                                    total: total,
                                    elapsedSeconds: Date().timeIntervalSince(started)
                                )
                            }
                        },
                        onMerging: { [weak self] in
                            Task { @MainActor in
                                self?.stackProgress?.beginMerging(elapsedSeconds: Date().timeIntervalSince(started))
                            }
                        }
                    )
                    let totalMs = Int(Date().timeIntervalSince(started) * 1000)
                    let weightStr = result.frameWeights.map { String(format: "%.2f", $0) }.joined(separator: ",")
                    let logMsg = String(
                        format: "burst %@: %d/%d frames eff=%.2f drEv=%.2f extraEv=%.2f weights=[%@] time=%dms avail=%.0fMB cancelled=%@ fallback=%@",
                        name, result.framesCaptured, result.requestedFrames, result.effectiveFrames,
                        result.drEv, result.extraBaselineEv, weightStr, totalMs, CameraController.procAvailableMemoryMB(),
                        result.wasCancelledEarly ? "true" : "false", result.wasFallbackSingleShot ? "true" : "false"
                    )
                    Self.log.notice("\(logMsg, privacy: .public)")
                    #if DEBUG
                    DebugSnapshots.log(logMsg)
                    #endif
                    #if DEBUG
                    DebugSnapshots.log("\(name) burst night=\(nightOn) frames=\(result.framesCaptured)/\(result.requestedFrames) eff=\(String(format: "%.2f", result.effectiveFrames)) iso=\(result.iso) exposure=\(result.exposureSeconds)s time=\(totalMs)ms cancelled=\(result.wasCancelledEarly) fallback=\(result.wasFallbackSingleShot) front=\(s.front) mirrorFront=\(s.mirrorFront)")
                    #endif
                    let data = result.dng
                    let file = try await Task.detached(priority: .userInitiated) { try UnsavedStore.store(data, name: name, inApp: s.onlyInRawBoy) }.value
                    let stoppedByThermal = burstStoppedByThermal
                    finishBurstUI()
                    saver.release()
                    Perf.mark("shot.captured")
                    if result.wasCancelledEarly {
                        let note = tr("Saved %s of %s frames", result.framesCaptured, result.requestedFrames)
                        // Keep the critical thermal notice unobstructed when heat stopped the capture.
                        if !stoppedByThermal { message = note }
                        UIAccessibility.post(notification: .announcement, argument: note)
                    } else if nightOn {
                        let note = tr("Night saved · %s frames merged", result.framesCaptured)
                        message = note
                        UIAccessibility.post(notification: .announcement, argument: note)
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    // When merging from a ProRAW base, the saved shot is intentionally `.bayer` while the viewfinder
                    // was running in ProRAW (`PW`), so skip viewfinder scale calibration unless the viewfinder itself
                    // was already in Bayer mode.
                    let calKey = (rawFormat != .bayer || result.lidar || result.extraBaselineEv > 0 || result.drEv > 0 || result.wasCancelledEarly) ? nil : viewfinderKey
                    saver.enqueue(CapturedShot(
                        file: file, name: name, settings: s, viewfinderKey: calKey,
                        iso: result.iso, exposureSeconds: result.exposureSeconds,
                        compensationEv: result.compensationEv, drEv: result.drEv,
                        mayHaveFace: mayHaveFace, viewfinder: vfBase, viewfinderExposure: vfExp,
                        meter: meter, date: Date(), frameNumber: frameNumber, spotMetered: spotMetered,
                        lockedExposureEv: manual?.lockedEv(compensationEv: result.compensationEv) ?? lockedEv,
                        rawFormat: .bayer, tuning: tuningNumber, tuningNote: tuningNote,
                        digitalZoom: shotZoom, setKelvin: setKelvin, byHand: manual != nil, matchKey: nil,
                        effectiveFrames: result.effectiveFrames, burstExtraBaselineEv: result.extraBaselineEv,
                        drCurveEv: DrBurstPlan.curveEv(tailCarriesDr: drTail, requested: effectiveDrEv,
                                                       appliedDrEv: result.drEv, recoveredEv: result.recoveredEv)
                    ))
                } catch {
                    finishBurstUI()
                    saver.release()
                    Self.log.error("burst capture: \(error.localizedDescription)")
                    fail(tr("Capture failed: %s", error.localizedDescription))
                    pending -= 1
                }
            }
            return
        }

        // The shot is written to disk if the phone locks or the app is left right after the shutter.
        let grace = BackgroundGrace("RawBoy shot")
        Task {
            defer { grace.end() }
            do {
                let result = try await controller.captureDng(flash: flash, shutterSound: s.shutterSound,
                                                             deviceDegrees: degrees, gps: gps,
                                                             exposureEv: s.exposureEv, drEv: effectiveDrEv,
                                                             hiRes: useHiRes) { [weak self] in
                    Task { @MainActor in self?.shutterCount += 1 }
                }
                // On disk at once (off the main thread: 25-100 MB): from here on a kill, a crash or a long queue
                // can't take the shot, and the queue holds a file name instead of the raw's bytes.
                #if DEBUG
                DebugSnapshots.log("\(name) single iso=\(result.iso) exposure=\(result.exposureSeconds)s front=\(s.front) mirrorFront=\(s.mirrorFront) raw=\(rawFormat.rawValue)")
                #endif
                let data = result.dng
                let file = try await Task.detached(priority: .userInitiated) { try UnsavedStore.store(data, name: name, inApp: s.onlyInRawBoy) }.value
                saver.release()
                Perf.mark("shot.captured")
                let effectiveMatchKey = result.usedSpeedPrioritization ? matchKey : nil
                // The LiDAR camera's frames don't calibrate W's viewfinder: its scale is learned on W's own.
                saver.enqueue(CapturedShot(file: file, name: name, settings: s, viewfinderKey: result.lidar ? nil : viewfinderKey,
                                           iso: result.iso, exposureSeconds: result.exposureSeconds, compensationEv: result.compensationEv, drEv: result.drEv, mayHaveFace: mayHaveFace, viewfinder: live?.base, viewfinderExposure: live?.auto.exposure ?? 0, meter: meter, date: Date(), frameNumber: frameNumber, spotMetered: spotMetered, lockedExposureEv: manual?.lockedEv(compensationEv: result.compensationEv) ?? lockedEv,
                                           rawFormat: rawFormat, tuning: tuningNumber, tuningNote: tuningNote, digitalZoom: shotZoom,
                                           setKelvin: setKelvin, byHand: manual != nil, matchKey: effectiveMatchKey))
            } catch {
                saver.release()
                Self.log.error("capture: \(error.localizedDescription)")
                fail(tr("Capture failed: %s", error.localizedDescription))
                pending -= 1
            }
        }
    }

    /** Stops an active multi-frame burst capture cleanly, keeping all frames captured so far (`T3.4`). */
    private func stopBurstEarly(thermal: Bool) {
        guard stackProgress?.canStopEarly == true else { return }
        if thermal { burstStoppedByThermal = true }
        burstStopFlag?.stop()
        stackProgress?.requestStop()
        let captured = stackProgress?.captured ?? 0
        if thermal {
            let note = tr("Capture stopped: the phone is too hot")
            fail(note, about: .thermal)
            UIAccessibility.post(notification: .announcement, argument: note)
        } else {
            let note = tr("Stopping capture, keeping %s frames", captured)
            UIAccessibility.post(notification: .announcement, argument: note)
        }
    }

    private func startBurstTimer(started: Date) {
        burstTimer?.cancel()
        burstTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled, self.stackProgress != nil else { break }
                // Only the whole seconds are shown: assigning the published state five times a second re-rendered the
                // whole screen for nothing while the phone was busy merging.
                let elapsed = Date().timeIntervalSince(started)
                if let shown = self.stackProgress?.elapsedSeconds, Int(shown) == Int(elapsed) { continue }
                self.stackProgress?.tick(elapsedSeconds: elapsed)
            }
        }
    }

    private func finishBurstUI() {
        burstTimer?.cancel()
        burstTimer = nil
        burstStopFlag = nil
        burstStoppedByThermal = false
        burstStartedAt = nil
        burstSubjectSeed = nil
        stackProgress = nil
        if burstMotionBoost {
            burstMotionBoost = false
            updateMotionInterval()
        }
    }

    // MARK: - 30 fps Video Long Exposure Post-Capture Look Picker (T5.3)

    /**
     * The result sheet's GPU and Vision work, only with the app in front: an exposure cut short by leaving the app gets
     * its preview and person once it is back.
     */
    private func resumeLongExposureResult() {
        guard active, let state = longExposureResult, !state.isSaving else { return }
        if state.previewImage == nil || state.isRenderingPreview { selectLongExposureLook(state.selectedLook) }
        if leSubjectTask == nil, leSearch != nil { findSubject() }
    }

    /** Stops that work on the way to the background; the kept frames stay for [resumeLongExposureResult]. */
    private func pauseLongExposureResult() {
        lePreviewTask?.cancel()
        leSubjectTask?.cancel()
        leSubjectTask = nil
    }

    /** Looks for the tracked person in the kept frames; what it finds goes to the result sheet. */
    private func findSubject() {
        guard let (snapshots, accumulator, orientation) = leSearch else { return }
        leSubjectTask = Task { [weak self] in
            let search = Task.detached(priority: .userInitiated) {
                Task.isCancelled ? [] : LongExposurePersonMask.moments(snapshots.snapshots(), orientation: orientation)
            }
            let moments = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard let self, !Task.isCancelled, self.pendingVideoLongExposure?.accumulator === accumulator else { return }
            // The frames without a person aren't needed any more, the others are held by their moments.
            snapshots.release()
            self.leSearch = nil
            self.leSubjectTask = nil
            self.longExposureResult?.isFindingSubject = false
            guard let best = LongExposureSubjectImage.best(moments.map { ($0.sharpness, $0.faceVisible) }) else {
                self.notices.post(Notice(tr("No person found to keep sharp")))
                return
            }
            self.leMoment = moments[best].keeping(stillParts: true)
            self.longExposureResult?.hasSubject = true
            if let look = self.longExposureResult?.selectedLook { self.selectLongExposureLook(look) }
        }
    }

    /** The moment the sheet asks to keep sharp, if any. */
    private var chosenMoment: LongExposureSubjectMoment? {
        longExposureResult?.sharpSubject == true ? leMoment : nil
    }

    private func dropSubject() {
        leSubjectTask?.cancel()
        leSubjectTask = nil
        leSearch = nil
        leMoment = nil
    }

    func setLongExposureSharpSubject(_ on: Bool) {
        guard let state = longExposureResult, !state.isSaving, state.sharpSubject != on else { return }
        longExposureResult?.sharpSubject = on
        selectLongExposureLook(state.selectedLook)
    }

    func selectLongExposureLook(_ look: LongExposureLook) {
        guard let pending = pendingVideoLongExposure, longExposureResult?.isSaving != true else { return }
        longExposureResult?.selectedLook = look
        longExposureResult?.isRenderingPreview = true
        lePreviewTask?.cancel()
        guard active else { return }

        let s = pending.settings
        let tier = pending.tier
        var asShot = pending.asShot
        asShot.displaySource = tier == .sdr
        let isFilmLook = s.look.film != nil && !s.monoMode
        let base = VideoDevelopPolicy.baseParams(tier: tier, asShot: asShot, isFilmLook: isFilmLook, appliedHardwareBiasEv: 0)
        var devParams = s.develop(base, hasFace: false)
        devParams.denoise = 0
        devParams.colorDenoise = 0
        devParams.sharpening = 0
        devParams.localContrast = 0
        devParams.skinRetouch = 0
        let lutId = devParams.lut
        let filmId = devParams.film
        let grainStrength = VideoDevelopPolicy.grainStrength(tier: tier, monoMode: s.monoMode, filmMono: s.filmMono)
        let accumulator = pending.accumulator
        let thumbRenderer = leThumbRenderer
        let moment = chosenMoment

        lePreviewTask = Task { [weak self] in
            let lut = await lutId.asyncMap { [weak self] id in try? await self?.loadLut(id) } ?? nil
            let film = await filmId.asyncMap { [weak self] id in try? await self?.loadFilm(id) } ?? nil
            guard !Task.isCancelled else { return }
            do {
                let preview = try await Task.detached(priority: .userInitiated) {
                    try accumulator.makePreviewImage(look: look, subject: moment)
                }.value
                guard !Task.isCancelled else { return }
                let lens = LensTransform(info: LensInfo.none(width: preview.width, height: preview.height), params: devParams)
                let shader = ShaderParams.from(
                    devParams, asShot: asShot, lut: lut, lens: lens, base: preview,
                    bloomSources: nil, skinMask: nil,
                    grainSizeScale: VideoDevelopPolicy.grainSizeScale,
                    grainStrength: grainStrength, film: film
                )
                if devParams.extremeHalation || devParams.filmHalo > 0 {
                    shader.haloSource = PhotoSession.haloSourceOf(preview, clip: asShot.clipLevel, display: asShot.displaySource)
                }
                let cg = try await thumbRenderer.render(shader, preview: preview, maxDimension: 1080)
                guard let self, !Task.isCancelled else { return }
                self.longExposureResult?.previewImage = UIImage(cgImage: cg)
                self.longExposureResult?.isRenderingPreview = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                Self.log.error("longExpVideo preview: \(error.localizedDescription)")
                self.longExposureResult?.isRenderingPreview = false
            }
        }
    }

    func saveLongExposureResult() {
        guard let resultState = longExposureResult, !resultState.isSaving,
              let pendingItem = pendingVideoLongExposure else { return }
        let moment = chosenMoment
        // Saved while the person is still being looked for: without the sharp subject, and the search ends.
        dropSubject()
        longExposureResult?.isFindingSubject = false
        longExposureResult?.isSaving = true
        lePreviewTask?.cancel()
        lePreviewTask = nil

        let chosenLook = resultState.selectedLook
        let elapsed = resultState.elapsedSeconds
        let frames = resultState.frameCount
        let deviceModel = DeviceReport.modelIdentifier
        // The file is written a moment after the app was left or the phone locked.
        let grace = BackgroundGrace("RawBoy long exposure")

        Task { [weak self] in
            defer { grace.end() }
            do {
                let dng: Data = try await Task.detached(priority: .userInitiated) {
                    let linear16 = try pendingItem.accumulator.readbackLinear16(look: chosenLook, subject: moment)

                    var meta = LinearDngWriter.Metadata()
                    meta.make = "Apple"
                    meta.model = deviceModel
                    meta.lensModel = pendingItem.lensModel
                    meta.exposureTime = elapsed
                    if pendingItem.fNumber > 0 { meta.fNumber = pendingItem.fNumber }
                    if pendingItem.focalLength35mm > 0 { meta.focalLength35mm = pendingItem.focalLength35mm }
                    meta.iso = pendingItem.iso
                    let df = DateFormatter()
                    df.locale = Locale(identifier: "en_US_POSIX")
                    df.dateFormat = "yyyy:MM:dd HH:mm:ss"
                    meta.dateTimeOriginal = df.string(from: pendingItem.date)
                    if let loc = pendingItem.gps {
                        meta.setGps(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude, date: loc.timestamp)
                    }

                    let orient = LinearDngOrientation.exif(
                        deviceDegrees: pendingItem.deviceDegrees,
                        isFront: pendingItem.isFront,
                        mirrorSelfie: pendingItem.settings.mirrorFront
                    )
                    return try LinearDngWriter.write(
                        pixels: linear16.pixels,
                        width: linear16.width,
                        height: linear16.height,
                        baselineExposure: linear16.baselineExposure,
                        orientation: orient,
                        metadata: meta
                    )
                }.value

                let file = try await Task.detached(priority: .userInitiated) {
                    try UnsavedStore.store(dng, name: pendingItem.name, inApp: pendingItem.settings.onlyInRawBoy)
                }.value

                // Only now: until the file is on disk the frames added up are the only copy of the exposure.
                pendingItem.accumulator.release()
                guard let self else { return }
                self.pendingVideoLongExposure = nil
                self.longExposureResult = nil
                self.dropSubject()
                self.saver.release()
                Perf.mark("shot.captured")
                let logMsg = String(
                    format: "longExpVideo %@ saved: look=%d frames=%d dng=%dKB avail=%.0fMB",
                    pendingItem.name, chosenLook.rawValue, frames, dng.count / 1024, CameraController.procAvailableMemoryMB()
                )
                Self.log.notice("\(logMsg, privacy: .public)")

                // Note: `.proRaw` stands in for linear RGB DNG develop until a dedicated linear-video format is tuned on device.
                self.saver.enqueue(CapturedShot(
                    file: file, name: pendingItem.name, settings: pendingItem.settings, viewfinderKey: nil,
                    iso: pendingItem.iso, exposureSeconds: Float(elapsed),
                    compensationEv: 0, drEv: 0,
                    mayHaveFace: pendingItem.mayHaveFace, viewfinder: nil, viewfinderExposure: 0,
                    meter: pendingItem.meter, date: pendingItem.date, frameNumber: pendingItem.frameNumber,
                    spotMetered: pendingItem.spotMetered, lockedExposureEv: nil,
                    rawFormat: .proRaw, tuning: nil, tuningNote: "",
                    // The frames were zoomed as they were added up (ViewfinderRenderer's pass 1): not once more in the develop.
                    digitalZoom: 1, setKelvin: nil, byHand: false, matchKey: nil,
                    effectiveFrames: Float(max(1, frames)), burstExtraBaselineEv: 0
                ))
            } catch {
                guard let self else { return pendingItem.accumulator.release() }
                // The exposure is still there (no space, most often): Save can be tried again, or it is discarded by hand.
                self.longExposureResult?.isSaving = false
                Self.log.error("longExpVideo save: \(error.localizedDescription, privacy: .public)")
                self.fail(tr("Could not keep %s: %s", pendingItem.name, error.localizedDescription))
            }
        }
    }

    func discardLongExposureResult() {
        guard let pendingItem = pendingVideoLongExposure else {
            longExposureResult = nil
            return
        }
        lePreviewTask?.cancel()
        lePreviewTask = nil
        pendingItem.accumulator.release()
        pendingVideoLongExposure = nil
        longExposureResult = nil
        dropSubject()
        saver.release()
        pending -= 1
    }

    private func cancelPendingVideoStart() {
        pendingVideoStart?.cancel()
        pendingVideoStart = nil
    }

    private static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return f.string(from: Date())
    }

    /** What the first frame of a series is developed with, fixed at the start. */
    struct SeriesFirst: Sendable {
        let settings: CameraSettings
        /** The develop's exposure the camera held (ManualExposure.developEv) and what the frame carries over AE's metering. */
        let developEv: Float
        let captureEv: Float
        let meter: MeterArea
        /**
         * The viewfinder's key: the series has to come out as bright as it was framed. ProRAW as in developShot; Bayer too, as a lens
         * whose viewfinder isn't calibrated yet (previewScale) was up to 2 EV off.
         */
        let matchKey: Float?
        let digitalZoom: Float
    }

    /**
     * The develop of a whole series, worked out once from its first frame as developShot does for a photo and then fixed: an
     * auto develop of every frame would make the clip flicker. No leak, imprint or face retouch, which belong to one photo.
     */
    private nonisolated static func developSeriesStart(_ file: URL, _ first: SeriesFirst) throws
        -> (shot: String, context: String, width: Int, height: Int) {
        let s = first.settings
        let proRaw = s.rawFormat == .proRaw
        let context = renderContext(proRaw: proRaw, settings: s)
        let img = try context.open(file)
        defer { img.close() }
        let noiseScale = noiseIsoScale(lensKey: CameraSettings.lensKey(s.front, s.lens, s.rawFormat), front: s.front, proRaw: proRaw)
        var captureEv = first.captureEv
        var a = AutoAnalysis.analyze(img, label: "series", noiseIsoScale: noiseScale, fallbackIso: img.iso, detectSkin: false,
                                     meter: first.meter, phoneAe: true, captureEv: captureEv, splitLuma: false, skinFeatures: false)
        if let m = first.matchKey, m > 0, a.stats.key > 0 {
            // The raw isn't at the viewfinder's brightness: read as extra compensation, as for a ProRAW photo.
            let offset = min(max(log2f(m * exp2f(captureEv) / a.stats.key), -3), 3)
            if abs(offset) > 0.05 {
                captureEv -= offset
                a = AutoAnalysis.redevelop(a, label: "series", noiseIsoScale: noiseScale, meter: first.meter, captureEv: captureEv, splitLuma: false)
            }
        }
        var base = a.autoBase
        base.exposure = first.developEv + first.captureEv - captureEv
        var params = s.develop(base, hasFace: false)
        params.skinRetouch = 0
        params.extremeHalation = false
        if img.displayReferred {
            // The phone has cleaned and sharpened it already.
            params.denoise = 0
            params.colorDenoise = nil
        } else {
            params.denoise = max(params.denoise, highIsoDenoise(a.stats.iso * noiseScale))
            params.colorDenoise = max(measuredColorDenoise(img.measureNoise(), exposure: params.exposure, denoise: params.denoise) ?? params.denoise,
                                      params.colorDenoise ?? 0)
        }
        let crop = FrameAspect.cropRect(s.frameAspect, width: img.width, height: img.height, digitalZoom: first.digitalZoom)
        (params.cropLeft, params.cropTop, params.cropRight, params.cropBottom) = (crop.left, crop.top, crop.right, crop.bottom)
        let shot = try JSONSerialization.data(withJSONObject: Edits.encodeFull(params.marked(wide: false)))
        return (String(decoding: shot, as: UTF8.self), String(decoding: try JSONEncoder().encode(context), as: UTF8.self), img.width, img.height)
    }

    /**
     * Raw -> auto develop + look -> a JPEG file and, with Keep RAW, the DNG with the developed preview embedded.
     * Everything heavy runs on the develop queue, reading the raw from its file; PhotoSaver does the rest (thumbnails,
     * Photos, what to do when this throws).
     */
    private func developShot(_ shot: CapturedShot) async throws -> ShotOutcome {
        Perf.mark("shot.develop")
        let s = shot.settings
        let look = s.look
        // LUT first, on the main actor (it's cached there).
        let preliminary = LookApplier.apply(DevelopParams(), look: look, strength: s.strength, adjust: .none, hasFace: false)
        let lut = try await preliminary.lut.asyncMap { try await loadLut($0) }
        let film = try await preliminary.film.asyncMap { try await loadFilm($0) }
        developsInFlight += 1
        gpuIdleTask?.cancel()
        gpuIdleTask = nil
        defer {
            developsInFlight -= 1
            armGpuIdleRelease()
        }
        let gpu = exportGpu
        let editing = gallery.editing
        let outcome = try await withCheckedThrowingContinuation { (c: CheckedContinuation<(jpeg: URL?, preview: Data?, dng: URL?, rawKey: Float, orientation: Int), Error>) in
            developQueue.async {
                do {
                    let decodeStart = Date()
                    // Read from the shot's file on disk, mapped: a 48 MP ProRAW is ~75 MB and the decoder copies what it needs.
                    let raw = try Data(contentsOf: shot.file, options: .mappedIfSafe)
                    // Bayer shots: the file's exact per-site black and the noise below it kept (pedestal sized from the file),
                    // not clipped at zero: clipped noise lifts and tints the deepest shadows once the white balance scales it.
                    let img = try RawImage.open(data: raw, exactBlack: true, blackPedestal: -1)
                    defer { img.close() }
                    // Bayer only: ProRAW (linear, already merged) and display-referred files have no shadow colour noise to fade.
                    // Still before the analysis measures noise, as before; the fade only touches chroma.
                    if shot.rawFormat != .proRaw, !img.displayReferred {
                        img.desaturateShadows(low: 0.5, high: 8)  // colour fades to grey within ~8 sigma of the dark-area noise
                    }
                    let decodeMs = Int(Date().timeIntervalSince(decodeStart) * 1000)
                    let durSec = img.metadata.exposureTime.isFinite ? img.metadata.exposureTime : Double(shot.exposureSeconds)
                    let effFrames = max(Float(1), shot.effectiveFrames)
                    let decodeMsg = String(
                        format: "decode %@: format=%@ iso=%.0f dur=%.5fs compEv=%.2f drEv=%.2f eff=%.2f extraEv=%.2f baselineExposure=%.3fEV",
                        shot.name, shot.rawFormat.rawValue, img.iso, durSec, shot.compensationEv, shot.drEv,
                        effFrames, shot.burstExtraBaselineEv, img.baselineExposure
                    )
                    Self.log.notice("\(decodeMsg, privacy: .public)")
                    #if DEBUG
                    DebugSnapshots.log(decodeMsg)
                    #endif
                    let proRaw = shot.rawFormat == .proRaw
                    let noiseKey = CameraSettings.lensKey(s.front, s.lens, shot.rawFormat)
                    let noiseScale = Self.noiseIsoScale(lensKey: noiseKey, front: s.front, proRaw: proRaw)
                    // Luma follows the shot's measured noise on lenses nobody fitted (see followsMeasuredLuma).
                    let model = DeviceReport.modelIdentifier
                    let measuredLuma = NoiseSelfTuning.followsMeasuredLuma(lensKey: noiseKey, model: model, proRaw: proRaw)
                    let lumaScale = (measuredLuma ? NoiseSelfTuning.defaultScale(front: s.front) : noiseScale) / effFrames
                    // The phone's auto exposure already metered the raw (ProRAW's or Bayer's BaselineExposure carries
                    // its boost): keep it, but lift it where the AE protected a highlight and took the scene down
                    // (AutoTone.phoneKey). Re-metering it to Auto's camera-raw target put ordinary rooms 1-2 EV under
                    // the phone's camera. Flash shots too: unlike the Pixel's manual flash, the iPhone's flash is
                    // exposed by its own AE.
                    let analysisStart = Date()
                    // The face landmarks (eyes and lips out of the mask) are only for skin retouch.
                    let retouches = s.develop(DevelopParams(), hasFace: true).skinRetouch > 0
                    var captureEv = shot.compensationEv
                    var a = AutoAnalysis.analyze(img, label: shot.name, noiseIsoScale: lumaScale, fallbackIso: shot.iso,
                                                 detectSkin: shot.mayHaveFace, meter: shot.meter, phoneAe: true,
                                                 captureEv: captureEv, splitLuma: false, skinFeatures: retouches)
                    // ProRAW at .speed (a manual exposure): the raw's brightness over AE's metering isn't what previewScale
                    // learned from balanced captures (iPhone 15 Pro Max, ISO 3200 1/15 s: raw key 0.015 against the
                    // viewfinder's 0.040, -1.4 EV). The difference is read as extra compensation, so the photo develops as
                    // the viewfinder showed it.
                    if let m = shot.matchKey, m > 0, a.stats.key > 0 {
                        let offset = min(max(log2f(m * exp2f(shot.compensationEv) / a.stats.key), -3), 3)
                        Self.log.notice("\(shot.name, privacy: .public): matched to the viewfinder by \(offset) EV")
                        if abs(offset) > 0.05 {
                            captureEv -= offset
                            a = AutoAnalysis.redevelop(a, label: shot.name, noiseIsoScale: lumaScale, meter: shot.meter,
                                                       captureEv: captureEv, splitLuma: false)
                        }
                    }
                    let analysisMs = Int(Date().timeIntervalSince(analysisStart) * 1000)
                    // The develop stays at the raw's as-shot white; with WB set by hand the two must agree (the DNG
                    // carries the locked gains).
                    if let set = shot.setKelvin {
                        Self.log.notice("\(shot.name, privacy: .public): WB set \(Int(set)) K, raw as shot \(Int(a.defaults.temperature)) K")
                    }
                    let exifExp = img.shotInfo.exposureTime
                    let exposureSeconds: Float = shot.exposureSeconds > 0
                        ? shot.exposureSeconds
                        : (exifExp.isFinite && exifExp > 0 ? Float(exifExp) : 0)
                    let sceneLight = SceneLight(exposureSeconds: exposureSeconds, postRawBoost: 1, captureEv: captureEv)
                    // A lens without RAW: the phone's JPEG taken back to light, already exposed, toned, denoised and
                    // sharpened by the phone (as Android's ShotDevelop.lookedDisplaySource).
                    let displaySource = img.displayReferred
                    let autoBase: DevelopParams
                    if displaySource {
                        autoBase = a.autoBase
                    } else if let lockedEv = shot.lockedExposureEv {
                        var fixed = a.autoBase
                        // The held exposure is for the metered raw; a manual exposure (Exposure) put more or less light in.
                        fixed.exposure = lockedEv - captureEv
                        autoBase = fixed
                    } else {
                        autoBase = SceneRecognition.apply(a.autoBase, stats: a.stats, light: sceneLight)
                    }
                    let noise = img.measureNoise()
                    var lumaBase = autoBase
                    if !displaySource && measuredLuma && noise.measured {
                        // Replaces the ISO table's luma; the look's own floor (LUT looks) still applies in develop.
                        lumaBase.denoise = NoiseSelfTuning.lumaDenoise(table: 0, noise: noise, exposure: autoBase.exposure, measured: true)
                    }
                    var params = s.develop(lumaBase, hasFace: a.stats.hasFace)
                    var learned: NoiseSelfTuning.Entry?
                    if displaySource {
                        // The look alone: no LUT noise floors, no high-ISO or measured denoise on the phone's JPEG.
                        params.denoise = autoBase.denoise
                        params.colorDenoise = autoBase.colorDenoise
                        params.sharpening = autoBase.sharpening
                        // The phone already exposed it at the Exposure (AE bias): not added twice.
                        params.exposure = min(max(params.exposure - shot.compensationEv, -5), 5)
                        // The ISP's denoise left texture of its own under the grain.
                        params.grain *= Self.displaySourceGrain
                        params.filmGrain *= Self.displaySourceGrain
                    } else {
                        // High ISO: more denoise than the auto develop's table, up to the coarse stage (denoise > 65).
                        if !(measuredLuma && noise.measured) {
                            params.denoise = max(params.denoise, Self.highIsoDenoise(a.stats.iso * lumaScale))
                        }
                        params.colorDenoise = max(Self.measuredColorDenoise(noise, exposure: params.exposure, denoise: params.denoise) ?? params.denoise,
                                                  params.colorDenoise ?? 0)
                        // Single-frame shots teach the lens's scale; merged bursts are already cleaner and must not skew it.
                        if effFrames <= 1.01 {
                            learned = NoiseSelfTuning.learn(lensKey: noiseKey, front: s.front, model: DeviceReport.modelIdentifier,
                                                            proRaw: proRaw, noise: noise, iso: a.stats.iso)
                        }
                    }
                    let noiseLine = "noise luma \(noise.luma) chroma \(noise.chroma) iso \(a.stats.iso) scale \(noiseScale) luma scale \(lumaScale) -> "
                        + "\(learned.map { "\($0.scale) (\($0.shots) shots)" } ?? "unchanged"), denoise \(params.denoise) colour \(params.colorDenoise ?? -1)"
                    Self.log.notice("\(shot.name, privacy: .public) \(noiseKey, privacy: .public): \(noiseLine, privacy: .public)")
                    // Not for ISO and shutter by hand: a frame made dark on purpose stays dark.
                    if !displaySource && !shot.byHand { params.shadows = max(params.shadows, Self.backlightShadows(a.stats)) }
                    // DR: the tone curve that goes with the level the camera really applied (not the one asked for).
                    if !displaySource && s.drCurve { params = DrCurve.apply(params, drEv: max(shot.drEv, shot.drCurveEv)) }
                    // The JPEG's crop: digital zoom's centre crop, then the chosen photo shape inside it (the DNG stays whole).
                    let crop = FrameAspect.cropRect(s.frameAspect, width: img.width, height: img.height, digitalZoom: shot.digitalZoom)
                    if crop.left > 0 || crop.top > 0 || crop.right < 1 || crop.bottom < 1 {
                        params.cropLeft = crop.left
                        params.cropTop = crop.top
                        params.cropRight = crop.right
                        params.cropBottom = crop.bottom
                    }
                    // Random light leak: one generated leak on saved JPEGs/previews, as on Android (the DNG raw stays clean).
                    if s.randomLightLeak, CameraSettingsStore.nextLightLeak(rate: s.randomLightLeakRate) {
                        params.filmLeaks = [FilmLeaks.shot(seed: FilmLeaks.newSeed(), width: img.width, height: img.height, crop: params.crop,
                                                           shortSideSprockets: s.shortSideSprockets)]
                    }
                    // The film frame or date stamp: kept with the photo, so the editor can take it off or change it.
                    let info = img.shotInfo
                    var facts = ImprintFacts(date: shot.date, exposureTime: info.exposureTime, fNumber: info.fNumber,
                                             focalLength: info.focalLength35mm.isFinite && info.focalLength35mm > 0 ? info.focalLength35mm : info.focalLength,
                                             iso: info.iso.isFinite && info.iso > 0 ? info.iso : Double(shot.iso))
                    facts.add(shot)
                    params = params.marked(wide: true)
                    let shader = ShaderParams.from(params, asShot: a.defaults, lut: lut,
                                                   lens: LensTransform(info: img.lens, params: params), base: a.base,
                                                   bloomSources: a.bloom, skinMask: a.skin,
                                                   grainSizeScale: Self.grainSizeScale(s), grainStrength: Self.grainStrength(s),
                                                   film: film)
                    if params.extremeHalation || params.filmHalo > 0 {
                        shader.haloSource = PhotoSession.haloSourceOf(img, clip: a.defaults.clipLevel, display: a.defaults.displaySource)
                    }
                    var context = Self.renderContext(proRaw: proRaw, settings: s)
                    // Local tone (experimental): only on a DR shot of a wide scene, and not on a hot or tight phone.
                    let toneEv = max(shot.drEv, shot.drCurveEv)
                    if s.localTone, !displaySource, toneEv > 0,
                       LocalToneMap.allowed(hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue,
                                            availableMB: CameraController.procAvailableMemoryMB()) {
                        let strength = LocalToneMap.strength(drEv: toneEv, rangeEv: a.stats.dynamicRange, spot: LocalToneMap.spotFactor(a.stats))
                        shader.localTone = LocalToneMap.build(base: a.base, strength: strength)
                        context.localTone = strength
                        Self.log.notice("\(shot.name, privacy: .public) local tone: strength \(strength, privacy: .public) map \(shader.localTone == nil ? "none" : "on", privacy: .public)")
                        #if DEBUG
                        DebugSnapshots.log("\(shot.name) local tone: strength \(strength) range \(a.stats.dynamicRange) map \(shader.localTone == nil ? "none" : "on") drEv \(shot.drEv) curveEv \(shot.drCurveEv)")
                        #endif
                    }
                    if let imprint = s.imprintStyle.imprint(s.photoFrame, facts) {
                        params.imprint = Exporter().settled(imprint, img, shader, gpu: gpu)
                        shader.imprint = params.imprint
                    }
                    var export = ExportSettings(format: s.photoFormat, jpegQuality: s.jpegQuality, jpegEncoder: .jpegli,
                                                maxLongSide: s.maxLongSide,
                                                downscaleSharpen: CameraSettings.smallSharpen)
                    export.comment = BakedEffect.comment(BakedEffect.of(params))
                    // One shader and one set of photo settings for every RAW / JPEG choice: a RAW+JPEG pair's photo is
                    // the JPEG-only photo, look included (ShotFiles).
                    let files = ShotFiles.plan(export: export, keepDng: s.keepDng, rawWithJpeg: s.rawWithJpeg,
                                               previewOn: s.rawPreview != .none, previewMaxLongSide: s.rawPreview.maxLongSide,
                                               previewQuality: CameraSettings.rawPreviewQuality)

                    let exportStart = Date()
                    var jpegURL: URL?
                    var previewData: Data?
                    let dngOrientation = img.lens.orientation
                    if let photoSettings = files.photo {
                        jpegURL = try Exporter().export(img, sourceName: shot.name, params: shader, settings: photoSettings,
                                                        naming: Self.jpegNaming, gpu: gpu)
                    }
                    if let previewSettings = files.previewSettings {
                        switch files.preview {
                        case .fromPhoto:
                            if let jpegURL {
                                previewData = Self.makePreviewJpeg(from: jpegURL, maxLongSide: previewSettings.maxLongSide,
                                                                   quality: previewSettings.jpegQuality, dngOrientation: dngOrientation)
                            }
                        case .ownRender:
                            previewData = try Exporter().exportJpegData(img, params: shader, settings: previewSettings, gpu: gpu, dngOrientation: dngOrientation)
                        case .none:
                            break
                        }
                    }
                    let developMs = Int(Date().timeIntervalSince(exportStart) * 1000)
                    Self.log.notice("\(shot.name, privacy: .public): decode \(decodeMs) ms, analysis \(analysisMs) ms, develop + JPEG \(developMs) ms")
                    if let n = shot.tuning {
                        if let vf = shot.viewfinder { TuningData.writeCopy("\(n)-vf", vf, note: shot.tuningNote) }
                        TuningData.writeCopy("\(n)-raw", a.base, note: "lens \(noiseKey) key \(a.stats.key) iso \(a.stats.iso) frames 1 "
                                             + "make \(img.make) exposure \(a.autoBase.exposure)")
                        TuningData.writeCrop(n, img)
                        TuningData.writeText("\(n)-shot.txt", [
                            "lens \(noiseKey) format \(shot.rawFormat.rawValue) size \(img.width)x\(img.height) make \(img.make)",
                            "iso \(a.stats.iso) exposure \(exposureSeconds) s compensation \(shot.compensationEv) EV baseline \(img.baselineExposure) clip \(img.clipLevel)",
                            "key \(a.stats.key) p5 \(a.stats.p5) p98 \(a.stats.p98) range \(a.stats.dynamicRange) face \(a.stats.hasFace)",
                            "noise luma \(noise.luma) chroma \(noise.chroma) noiseScale \(noiseScale) learned \(learned.map { "\($0.scale)/\($0.shots)" } ?? "-")",
                            "develop exposure \(params.exposure) denoise \(params.denoise) colorDenoise \(params.colorDenoise ?? -1) sharpening \(params.sharpening) look \(s.look.id)",
                            "timing decode \(decodeMs) ms analysis \(analysisMs) ms develop+jpeg \(developMs) ms thermal \(ProcessInfo.processInfo.thermalState.rawValue)",
                        ].joined(separator: "\n") + "\n")
                    }

                    // The DNG kept: the editor opens the photo from this copy, without decoding it again. Not on a hot
                    // phone or in Low Power Mode, where the editor decodes it when it is opened.
                    var keepsWorkingCopy = true
                    #if DEBUG
                    // Debug: the editor then has to decode the saved DNG, as it does for an old photo.
                    keepsWorkingCopy = ProcessInfo.processInfo.environment["RAWBOY_NO_WORKING_COPY"] != "1"
                    #endif
                    if s.keepDng, !displaySource {
                        context.addedBaselineEv = shot.drEv
                        if keepsWorkingCopy, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
                           !ProcessInfo.processInfo.isLowPowerModeEnabled {
                            editing.keep(WorkingCopy(img, base: a.base, bloom: a.bloom, noise: noise, context: context, skin: a.skin),
                                         id: PhotoEditStore.copyId(rawFile: shot.name + ".dng"))
                        }
                    }

                    // Lossy JPEG XL (Settings › Saving › RAW): not a 48 MP ProRAW, whose memory and time are unmeasured.
                    let compress = s.compressRaw && s.keepDng && !displaySource
                        && img.width * img.height <= Self.compressRawMaxPixels
                    let frameSize = "\(img.width)x\(img.height)"
                    let pixels = img.width * img.height

                    // The full frame (~73 MB at 12 MP) isn't needed past here: freed before the DNG is assembled.
                    img.close()

                    // The DNG with the developed preview embedded and/or DR BaselineExposure delta patched in one pass,
                    // beside the folder Photos saves from (PhotoSaver moves it in: written straight into `ready`, Retry
                    // could save and delete it before the shot's own save). Without a rewrite (no preview/DR or failure)
                    // the original raw goes in as it was captured.
                    var dngFile: URL?
                    let needsRewrite = previewData != nil || shot.drEv > 0
                    if s.keepDng, needsRewrite || compress {
                        // Writes beside the original, which stays unless the new file was written whole (a compressed one: and opens).
                        func rewriteTo(compress: Bool) -> Bool {
                            let embedStart = Date()
                            let kind = compress ? "lossy JPEG XL " + shot.rawFormat.rawValue + " " + frameSize : "DNG"
                            do {
                                let (result, peakMB) = try Self.peakFootprint(sample: compress) {
                                    try DngPreview.rewrite(dng: raw, previewJpeg: previewData,
                                                           baselineExposureDelta: shot.drEv, compress: compress)
                                }
                                guard let rewritten = result else { return false }
                                if compress {
                                    dngFile = try UnsavedStore.storeCompressed(rewritten, name: shot.name, pixels: pixels)
                                } else {
                                    let target = UnsavedStore.developedURL(name: shot.name, ext: "dng")
                                    try rewritten.write(to: target, options: .atomic)
                                    dngFile = target
                                }
                                var rewriteMsg = String(
                                    format: "%@: rewrote %@ (preview %d KB, baseline +%.2f EV) %d -> %d bytes in %d ms",
                                    shot.name, kind, (previewData?.count ?? 0) / 1024, shot.drEv, raw.count, rewritten.count,
                                    Int(Date().timeIntervalSince(embedStart) * 1000)
                                )
                                if let peakMB { rewriteMsg += String(format: ", footprint %.0f MB before, %.0f MB peak", peakMB.before, peakMB.peak) }
                                Self.log.notice("\(rewriteMsg, privacy: .public)")
                                #if DEBUG
                                DebugSnapshots.log(rewriteMsg)
                                #endif
                                return true
                            } catch {
                                let failure = "\(shot.name): \(kind) rewrite failed: \(error.localizedDescription)"
                                Self.log.error("\(failure, privacy: .public)")
                                #if DEBUG
                                DebugSnapshots.log(failure)
                                #endif
                                return false
                            }
                        }
                        // A compression that fails must not lose the preview or the DR shift.
                        if !(compress && rewriteTo(compress: true)), needsRewrite {
                            _ = rewriteTo(compress: false)
                        }
                    }
                    if s.keepDng, !displaySource {
                        // How the photo was shot, for "as shot" in the editor: before Photos has the DNG, under its name.
                        if dngFile == nil { context.addedBaselineEv = 0 }
                        let recipe = CaptureRecipe(date: shot.date, pick: s.capturePick, context: context,
                                                   exposure: .init(captureEv: captureEv, drEv: max(shot.drEv, shot.drCurveEv),
                                                                    lockedEv: shot.lockedExposureEv, byHand: shot.byHand),
                                                   state: Edits.encodeFull(params.withoutRetouchMap), facts: facts)
                        do { try editing.store.saveRecipe(recipe, rawFile: shot.name + ".dng") } catch {
                            Self.log.error("\(shot.name, privacy: .public): capture record: \(error.localizedDescription, privacy: .public)")
                        }
                        recipe.put(into: dngFile ?? shot.file)
                    }
                    #if DEBUG
                    if let jpegURL { DebugSnapshots.save(shot.name, jpeg: jpegURL, viewfinder: shot.viewfinder, dng: (try? Data(contentsOf: dngFile ?? shot.file, options: .mappedIfSafe)) ?? raw) }
                    #endif
                    c.resume(returning: (jpegURL, previewData, dngFile, a.stats.key, dngOrientation))
                } catch {
                    c.resume(throwing: error)
                }
            }
        }
        if shot.tuning != nil {
            // Reading the log takes seconds (10-20 s on an iPhone 11 Pro): in the background, never holding up the next
            // shot's develop or the shutter.
            TuningData.appendLogLater()
            tuning = TuningData.state()
        }
        if let key = shot.viewfinderKey { calibrate(rawKey: outcome.rawKey, viewfinderKey: key, lens: s.lensKey, scaleAtShutter: s.previewScale) }
        return ShotOutcome(jpeg: outcome.jpeg, dng: outcome.dng, preview: outcome.preview, orientation: outcome.orientation)
    }

    /** The largest frame that is compressed as lossy JPEG XL: 12 MP with some slack. */
    nonisolated static let compressRawMaxPixels = 13_000_000

    /**
     * Runs [work] and, with [sample], reads the app's memory footprint every 10 ms meanwhile: what it was before and the
     * highest seen, in MiB.
     */
    private nonisolated static func peakFootprint<T>(sample: Bool, _ work: () throws -> T) rethrows
        -> (T, (before: Double, peak: Double)?) {
        guard sample else { return (try work(), nil) }
        let before = CameraController.processFootprintMB()
        var peak = before
        let queue = DispatchQueue(label: "rawboy.footprint")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.setEventHandler { peak = max(peak, CameraController.processFootprintMB()) }
        timer.resume()
        defer { timer.cancel() }
        let result = try work()
        return (result, (before, queue.sync { peak }))
    }

    /**
     * Downscales (if needed), inverse-orients into the DNG's sensor orientation ([dngOrientation]), and re-encodes the
     * saved upright JPEG at [quality] for embedding as a DNG preview.
     */
    private nonisolated static func makePreviewJpeg(from jpegURL: URL, maxLongSide: Int?, quality: Int, dngOrientation: Int) -> Data? {
        guard let src = CGImageSourceCreateWithURL(jpegURL as CFURL, nil) else { return nil }
        let decoded: CGImage?
        if let maxLongSide {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxLongSide,
            ]
            decoded = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        } else {
            decoded = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        guard var cgImage = decoded else { return nil }
        let inv = PreviewOrientation.inverse(dngOrientation)
        // A DNG's preview is declared sRGB: a Display P3 photo is converted.
        if inv != 1 || cgImage.colorSpace?.name == CGColorSpace.displayP3 {
            let oriented = CIImage(cgImage: cgImage).oriented(forExifOrientation: Int32(inv))
            guard let rendered = CIContext(options: [.useSoftwareRenderer: false])
                .createCGImage(oriented, from: oriented.extent, format: .RGBA8, colorSpace: ColorProfiles.srgb) else { return nil }
            cgImage = rendered
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /**
     * The cast white set by hand bakes into the viewfinder frames (Frame.cast): the locked gains over the ones the
     * automatic white balance would pick (gray world), luminance 1. (1, 1, 1) under automatic or locked white, so those
     * frames are linearised exactly as before. iPhone 15 Pro Max (2026-12-12, ProRAW and Bayer): without it the
     * saturation undo (frameSaturation) pulled the cast towards grey; viewfinder against photo, relative to AUTO, at
     * 7000 K R -9% / B +18% before, R +10% / B -4% after; 3000 K B -9% before, -7% after. A Bradford cast from the
     * gray-world white was tried too: B overshot (-15% at 7000 K).
     */
    nonisolated static func frameCast(manual: ManualWhite?, state: CameraController.FrameState) -> SIMD3<Float> {
        guard manual != nil, let g = state.gainCast, g.count == 3 else { return SIMD3(1, 1, 1) }
        var c = SIMD3<Float>(g[0], g[1], g[2])
        let y = c.x * 0.2627 + c.y * 0.6780 + c.z * 0.0593
        guard y > 0, y.isFinite, c.min() > 0 else { return SIMD3(1, 1, 1) }
        c /= y
        return c
    }

    /**
     * Learns the viewfinder's preview gain for a lens from a shot: the raw's scene key over the viewfinder's.
     * A lens's first shot takes the full correction; later shots move halfway (in stops), which smooths out
     * scene-to-scene noise.
     */
    private func calibrate(rawKey: Float, viewfinderKey: Float, lens: String, scaleAtShutter: Float) {
        guard rawKey > 0, viewfinderKey > 0 else { return }
        let estimate = scaleAtShutter * min(max(rawKey / viewfinderKey, 1.0 / 16), 16)
        let known = settings.previewScales[lens]
        let scale = known.map { $0 * (estimate / $0).squareRoot() } ?? estimate  // halfway in stops
        let clamped = min(max(scale, CameraSettings.minScale), CameraSettings.maxScale)
        Self.log.notice("calibrate \(lens, privacy: .public): raw key \(rawKey), viewfinder key \(viewfinderKey) -> preview scale \(clamped)")
        change { $0.previewScales[lens] = clamped }
    }

    private func loadLut(_ id: String) async throws -> LutData {
        if let l = luts[id] { return l }
        // One load however many ask while it runs (the launch prewarm and the first publish).
        let load = lutLoads[id] ?? Task.detached(priority: .userInitiated) { try LutLoader.load(id) }
        lutLoads[id] = load
        defer { lutLoads[id] = nil }
        let data = try await load.value
        luts[id] = data
        touch(&lutOrder, id)
        evict(&luts, &lutOrder, keeping: currentLookIds().lut)
        return data
    }

    private func touch(_ order: inout [String], _ id: String) {
        order.removeAll { $0 == id }
        order.append(id)
    }

    /** Drops the least recently used entries above the cap; the current look's id is never dropped. */
    private func evict<T>(_ cache: inout [String: T], _ order: inout [String], keeping: String?) {
        while cache.count > Self.lookCacheLimit, let victim = order.first(where: { $0 != keeping }) {
            cache[victim] = nil
            order.removeAll { $0 == victim }
        }
    }

    private func currentLookIds() -> (lut: String?, film: String?) {
        let s = settings
        let p = LookApplier.apply(DevelopParams(), look: s.look, strength: s.strength, adjust: .none, hasFace: false)
        return (p.lut, p.film)
    }

    /** Memory warning or leaving the app: forget every LUT and film stock but (optionally) the current look's. */
    private func trimLookCaches(keepCurrent: Bool) {
        let cur = keepCurrent ? currentLookIds() : (lut: nil, film: nil)
        luts = luts.filter { $0.key == cur.lut }
        films = films.filter { $0.key == cur.film }
        lutOrder = lutOrder.filter { luts[$0] != nil }
        filmOrder = filmOrder.filter { films[$0] != nil }
    }

    /** Drops the export GPU developer now, on the develop queue (so never under a running develop); not while one is under way. */
    private func releaseExportGpu() {
        gpuIdleTask?.cancel()
        gpuIdleTask = nil
        guard developsInFlight == 0, stackProgress == nil, videoLongExposureTask == nil else { return }
        let gpu = exportGpu
        developQueue.async { gpu.release() }
    }

    /** One cancellable timer, re-armed after each shot: no polling. */
    private func armGpuIdleRelease() {
        gpuIdleTask?.cancel()
        gpuIdleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.gpuIdleSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.gpuIdleTask = nil
            self.releaseExportGpu()
        }
    }

    private func observeMemoryWarnings() {
        guard memoryWarningObserver == nil else { return }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.trimLookCaches(keepCurrent: true)
                self?.releaseExportGpu()
            }
        }
    }

    /** A film stock's two LUTs, loaded once (Film mode). */
    private func loadFilm(_ id: String) async throws -> FilmData {
        if let f = films[id] { return f }
        let load = filmLoads[id] ?? Task.detached(priority: .userInitiated) {
            guard let stock = try FilmStocks.byId(id) else { throw LutError(message: "Unknown film stock \(id)") }
            return try FilmStocks.load(stock).withPrintP3()
        }
        filmLoads[id] = load
        defer { filmLoads[id] = nil }
        let data = try await load.value
        films[id] = data
        touch(&filmOrder, id)
        evict(&films, &filmOrder, keeping: currentLookIds().film)
        return data
    }

    /** The current look's LUT or film stock, loaded while the camera starts: the first developed picture needn't wait. */
    private func prewarmLook() {
        let s = settings
        let p = LookApplier.apply(DevelopParams(), look: s.look, strength: s.strength, adjust: .none, hasFace: false)
        Task {
            if let id = p.lut { _ = try? await loadLut(id) }
            if let id = p.film { _ = try? await loadFilm(id) }
        }
    }

    /**
     * Backlit scenes (a window, a lamp in frame): the phone's own preview lifts the dark parts locally, and the plain
     * raw develop left them near black (owner preferred the preview). Shadows rise with the scene's range, p98 - p5:
     * ordinary scenes span 3-5 stops (no change), a room against a window 7 (75, which matched the iPhone's
     * viewfinder on that shot). Fades out from ISO 800 to 3200, where lifting would mostly lift noise. Shots only:
     * the viewfinder's frames come already lifted.
     */
    nonisolated static func backlightShadows(_ s: SceneStats) -> Float {
        let lift = min(max((s.p98 - s.p5 - 5) * 37.5, 0), 80)
        let t = min(max((s.iso - 800) / 2400, 0), 1)
        return (lift * (1 - t * t * (3 - 2 * t))).rounded()
    }

    /**
     * Denoise for a phone shot at high ISO, by "equivalent" ISO (shot ISO x noise scale): unchanged up to 3200,
     * then 6400 -> 60, 12800 -> 80, 25600 and up -> 100, interpolated in stops. Above 65 the shader adds its coarse
     * stage.
     */
    /**
     * Colour denoise from the shot's measured colour noise (Auto's calibration, AutoTone.measuredNoiseSettings at the
     * develop's [exposure]), at least the luma [denoise] it used to follow; nil (follows denoise) when the raw can't be
     * measured. See ShotSaver.measuredColorDenoise (Android): the ISO table gave low-ISO night shots no colour denoise.
     * Luma stays on the ISO table. The shader scales this towards the corners by the lens shading gain.
     */
    nonisolated static func measuredColorDenoise(_ noise: NoiseLevel, exposure: Float, denoise: Float) -> Float? {
        guard noise.measured else { return nil }
        return max(AutoTone.measuredNoiseSettings(noise, exposure: exposure).1, denoise)
    }

    /**
     * Colour-denoise floor for scenes near black. The white balance scales each Bayer channel's noise by its own multiplier
     * (a blue ×2.5 against green ×1 on a dark night frame: blue noise ~1.6× green's after the scaling), so in the deepest
     * shadows the leftover chroma noise reads as a blue cast. The floor rises as the raw key (1.0 = clip) falls under
     * [fullKey] and eases off with merged frames, whose noise is already lower. Develop-level only: per-channel strength
     * would need a shader change.
     */
    nonisolated static func highIsoDenoise(_ equivalentIso: Float) -> Float {
        if equivalentIso <= 3200 { return 0 }
        let stops = log2f(equivalentIso / 3200)
        let v: Float = stops <= 1 ? 60 * stops : stops <= 2 ? 60 + 20 * (stops - 1) : stops <= 3 ? 80 + 20 * (stops - 2) : 100
        return v.rounded()
    }

    /**
     * Camera face rectangles as a coarse skin mask for metering (SceneAnalyzer meters skin and
     * sizes faces from it): an ellipse in the middle of each face box.
     */
    private nonisolated static func faceMask(_ faces: [CGRect], _ base: PreviewImage) -> SkinMask {
        let w = 64
        let h = max(1, Int(64 * Float(base.height) / Float(base.width)))
        var data = [Float](repeating: 0, count: w * h)
        var diameter: Float = 0
        for face in faces {
            diameter = max(diameter, Float(face.width) * Float(base.fullWidth))
            let cx = Float(face.midX) * Float(w)
            let cy = Float(face.midY) * Float(h)
            let rx = Float(face.width) * Float(w) * 0.35
            let ry = Float(face.height) * Float(h) * 0.35
            if rx <= 0 || ry <= 0 { continue }
            for y in 0..<h {
                for x in 0..<w {
                    let dx = (Float(x) + 0.5 - cx) / rx
                    let dy = (Float(y) + 0.5 - cy) / ry
                    if dx * dx + dy * dy <= 1 { data[y * w + x] = 1 }
                }
            }
        }
        return SkinMask(width: w, height: h, data: data, sigmaPx: 3, hasSkin: diameter > 0, faceDiameterPx: diameter)
    }
}

/**
 A state a notice is about: a newer notice about it replaces the older one, and its end takes the notice away. Its
 icon shows on the notice, and on the indicator where the state has one (the thermometer on the shutter's badge).
 */
enum NoticeState: String {
    case thermal, unsaved, interrupted, storage, battery, microphone, location, lensSmudge
    /**
     * A recording stopped on its own: a key of its own, so that the heat (or space, battery) warnings and their end
     * neither replace nor take away the red card, which stays until dismissed.
     */
    case recordingStopped
    /** A recording refused at the start (heat, space, battery); see `failRecordingStart`. */
    case recordRefused
    /** The camera didn't start, or died. */
    case camera

    /** The state's SF Symbol. */
    var icon: String {
        switch self {
        case .thermal: return "thermometer.medium"
        case .unsaved: return "arrow.clockwise"
        case .interrupted: return "video.slash.fill"
        case .storage: return "externaldrive.fill"
        case .battery: return "battery.25percent"
        case .microphone: return "mic.slash.fill"
        case .location: return "location.slash.fill"
        case .lensSmudge: return "sparkles"
        case .recordingStopped: return "video.slash.fill"
        case .recordRefused: return "video.slash.fill"
        case .camera: return "video.slash.fill"
        }
    }
}
