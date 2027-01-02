import Foundation
import RawBoyEngine

/** Which raw the camera records (both at 12 MP). */
enum RawFormat: String, CaseIterable {
    /** The sensor's own Bayer data: one exposure, like a camera's raw; noisy in low light on the small lenses. */
    case bayer
    /**
     * Apple ProRAW: several frames merged by the camera, demosaiced and linear. Much cleaner in low light (tested on
     * the iPhone 17 Pro Max), so the default. 12 MP like Bayer; 48 MP costs 4x the decode and memory for photos
     * saved at 3000 px by default.
     */
    case proRaw
}

enum FlashMode: String { case off, on }

#if DEBUG
/**
 * Debug A/B switch for ProRAW captures when `exposureEv != 0`:
 * - `customExposure`: production path (`setExposureModeCustom` + `.speed` prioritization).
 * - `targetBias`: leaves AE running with `setExposureTargetBias(ev)` and `.balanced` prioritization to test
 *   whether Apple ProRAW keeps multi-frame fusion under EV bias.
 */
enum ProRawExposureMode: String, CaseIterable, Sendable {
    case customExposure
    case targetBias

    var label: String {
        switch self {
        case .customExposure: "Custom exposure (.speed)"
        case .targetBias: "AE target bias (.balanced)"
        }
    }
}
#endif

/**
 * How the user changes focal length: continuous pinch zoom across lenses (default, utilising the bigger sensor and
 * high-res sensor crop where possible), or classic discrete lens switching (UW / W / T) with no digital crop.
 */
enum ZoomMode: String, CaseIterable {
    case zoom
    case lensSwitch

    var label: String {
        switch self {
        case .zoom: tr("Zoom")
        case .lensSwitch: tr("Lens switch")
        }
    }
}

/** Video recording quality (bitrate), as Android's VideoQuality: Low, Optimal (the default) or High. */
enum VideoQuality: String, CaseIterable {
    case low, optimal, high

    var label: String {
        switch self {
        case .low: tr("Low")
        case .optimal: tr("Optimal")
        case .high: tr("High")
        }
    }

    /** 10-bit HEVC bit rate at 1080p, bit/s (high enough for fine film grain to survive compression cleanly). */
    var bitrate: Int {
        switch self {
        case .low: 12_000_000
        case .optimal: 22_000_000
        case .high: 35_000_000
        }
    }
}

/** Embedded processed JPEG preview written into saved DNG files (Adobe DNG SDK). */
enum RawPreview: String, CaseIterable {
    /** 3000 px long-side processed JPEG at quality 85 (default). */
    case p3000
    /** 12 MP (4000 px long-side cap) processed JPEG at quality 85. */
    case mp12
    /** Pure RAW: no embedded processed preview; skips develop when CameraSettings.rawWithJpeg is off. */
    case none

    var label: String {
        switch self {
        case .p3000: "3000 px"
        case .mp12: "12 MP"
        case .none: tr("Pure RAW")
        }
    }

    var maxLongSide: Int? {
        switch self {
        case .p3000: 3000
        case .mp12: 4000
        case .none: nil
        }
    }
}

/** The look controls, camera choice and output settings. */
struct CameraSettings: Equatable {
    var lookId = Edition.defaultLookId
    var strength: Float = LookApplier.defaultStrength
    /**
     * Exposure (EV, -3...+3 in thirds), as on a camera in P mode: AE meters at 0, the viewfinder adds this in the
     * develop, and a still at != 0 is exposed by hand along ExposureProgram (what reached the raw comes back as the
     * shot's compensationEv). Developed as the look's Brightness (EV / 3 x 100).
     */
    var exposureEv: Float = 0
    /**
     * Highlight Protection (`DR`: Off / +1 / +2 EV): underexposes RAW captures by 1 or 2 EV to preserve highlight
     * detail, then lifts developed JPEGs and DNG `BaselineExposure` back to normal brightness. Photo mode only;
     * auto-bypassed when flash is on, lens is JPEG-only, or manual ISO/shutter is held.
     */
    var highlightProtection = HighlightProtection.off
    /** The tone curve that goes with DR (`DrCurve`): softer highlights, shadows not lifted with the rest. On by default. */
    var drCurve = true
    /** Local tone (experimental, `LocalToneMap`): opens dark regions of a wide scene on DR shots. Off by default. */
    var localTone = true
    var warmth: Float = 0
    /**
     * B&W mode (Edition.monoLooks): the photo is black and white, on monoLookId's stock seen through
     * filter, whether Film is on or not (only black and white looks in B&W: owner's choice, 2026-10-31). Colour mode
     * keeps lookId and warmth, so switching back and forth keeps each mode's picks.
     */
    var mono = false
    var monoLookId = Edition.defaultMonoLookId
    /**
     * Film mode (the Film toggle, Edition.filmLooks): colour photos on filmLookId's film stock instead of
     * lookId's LUT look. Each mode keeps its own pick; Strength, Exposure and Warmth are shared. B&W mode wins over
     * it, but leaves it on, so leaving B&W comes back to it.
     * On by default (owner's choice, 2026-10-31).
     */
    var film = true
    var filmLookId = Edition.defaultFilmLookId
    /** B&W mode's colour filter; None by default, so the stock's own colour response sets how colours turn grey. */
    var filter = BwFilter.off
    /** JPEG quality, minQuality...100. */
    var jpegQuality = 95
    /** Save photos as HEIC instead of JPEG (Apple's HEVC encoder, about half the size); jpegQuality sets its quality. */
    var saveHeic = false
    /**
     * New shots and videos stay in RawBoy's own gallery and don't go into Photos (InAppLibrary). Taken from the settings at the
     * shutter; from there on the shot's folder says it (UnsavedStore.staysInApp).
     */
    var onlyInRawBoy = false
    /** Save the raw as DNG in Photos › RawBoy Camera RAW (RAW only by default unless rawWithJpeg is on). */
    var keepDng = false
    /** When keepDng is on, also save a standalone developed JPEG alongside the DNG. */
    var rawWithJpeg = false
    /** Embedded processed JPEG preview written into saved DNGs (3000 px @ Q85 by default, 12 MP @ Q85, or Pure RAW). */
    var rawPreview = RawPreview.p3000
    /** Save photos at smallLongSide px on the long side instead of full size. */
    var smallExport = true
    /**
     * List the cameras that give no raw (an iPhone 11 Pro's ultra-wide and selfie cameras) as well: they shoot the
     * phone's own JPEG, developed like a JPEG in Auto (lower quality than a raw). Off by default: those cameras stay
     * hidden. Port of Android's CameraSettings.nonRawLenses.
     */
    var nonRawLenses = false
    /** Continuous pinch zoom across lenses (`.zoom`, default) or classic discrete lens buttons (`.lensSwitch`). */
    var zoomMode = ZoomMode.zoom
    /**
     * Keep the camera (facing, lens), look and sliders between launches. Off: each launch starts on the back
     * W lens with the default look and sliders. Output settings and calibration are always kept.
     */
    var rememberLast = true
    /** The interface language: the phone's by default, or one picked in Settings. Kept when settings are reset. */
    var language = AppLanguage.system
    /** A live RGB histogram in a corner of the viewfinder. */
    var showHistogram = false
    /** A 3 x 3 grid over the viewfinder (rule of thirds). Off by default. */
    var showGrid = false
    /** The phone doesn't lock by itself while the camera is on screen (on by default, as camera apps do). */
    var keepScreenOn = true
    /** While charging the camera doesn't dim or sleep (unless the phone gets warm). */
    var noSavingOnCharger = true
    /** A level line over the viewfinder that turns yellow when the phone is straight. Off by default. */
    var showLevel = false
    /** Save where each photo was taken (GPS tags in the JPEG and DNG). Location access is asked for when turned on. */
    var geotag = false
    /** Frame / stamp option: Off by default, or Date stamp / Pentax 645 (mutually exclusive). */
    var photoFrame = PhotoFrame.none
    /** Last enabled frame / stamp option, restored when toggling frames back on from the top bar. */
    var lastPhotoFrame = PhotoFrame.pentax645
    /// The photo's shape: the developed JPEG is cropped to it (centred, after any digital zoom) and the viewfinder shades
    /// what falls outside; the DNG keeps the whole sensor. As Android's `frameAspect`.
    var frameAspect = FrameAspect.full
    /** Date order for PhotoFrame.dateStamp and Pentax645Field.date: DD MM 'YY by default. */
    var dateStampFormat = DateStampFormat.dmy
    /** Visual style for PhotoFrame.dateStamp: Classic (yellow-orange Digital-7) or Red LED. */
    var dateStampStyle = DateStampStyle.classic
    /** Time format for Pentax645Field.time: 24h by default. */
    var timeStampFormat = TimeStampFormat.h24
    /** Shoot-info items imprinted on the PhotoFrame.pentax645 rebate (all on by default). */
    var pentax645Fields: Set<Pentax645Field> = Pentax645Field.defaultSet
    /** Display order of shoot-info items on the PhotoFrame.pentax645 rebate. */
    var pentax645Order: [Pentax645Field] = Pentax645Field.defaultOrder
    /** Rotate the PhotoFrame.pentax645 / contax645 shoot-info LED text 180° upside down (like on real film). */
    var pentax645Flip = false
    /** LED imprint color for PhotoFrame.pentax645 and PhotoFrame.contax645 (Amber, Slide, or Red). */
    var frameColor = FilmFrameColor.amber
    /// Imprint in the complement (or matching) colour of the picture's dominant hue (`FrameColorPicker`); `frameColor` is the fallback.
    var frameColorAuto = false
    /// With `frameColorAuto`: the picture's own dominant hue (matching) instead of its complement.
    var frameColorMatch = false
    /** Play the camera shutter click on each shot. Where the law requires it, iOS plays it regardless. */
    var shutterSound = false
    /** Front camera photos and videos are saved mirrored, as the viewfinder shows them. Off (default): the true image, text reads correctly. */
    var mirrorFront = false
    /** Video recording quality (bitrate); fixed when a recording starts. */
    var videoQuality = VideoQuality.optimal
    /** Video frame rate: 24 fps (cinema cadence) or 30 fps (default). */
    var videoFrameRate = VideoFrameRate.fps30
    /** The camera's own video stabilization in video mode (it crops the picture a little and delays it slightly). */
    var videoStabilization = true
    #if DEBUG
    /** Debug override for the video capture tier (Auto / Apple Log / 10-bit HLG / SDR), for A/B testing on one phone. */
    var videoTierPreference = VideoTierPreference.auto
    /** Debug A/B mode for ProRAW captures at exposureEv != 0 (production always uses custom exposure). */
    var proRawExposureMode = ProRawExposureMode.customExposure
    #endif
    /** Effective video tier preference: always `.auto` in Release, user-selectable in Debug. */
    var effectiveVideoTier: VideoTierPreference {
        #if DEBUG
        return videoTierPreference
        #else
        return .auto
        #endif
    }
    /** Look for QR codes in the viewfinder and offer to open them, as the system camera does. */
    var scanQr = true
    /** Warn when the phone thinks the lens is smudged (iOS 26's lens smudge detection; no effect before it). */
    var lensSmudgeWarning = true
    /** The shutter never waits for the previous photo: responsive capture where the iPhone supports it. */
    var instantCapture = true
    /** Film grain on the viewfinder and the saved photos; off = a clean picture (no look's grain, Film's included). */
    var grain = true
    /** Add one random procedural film light leak (edge burn, blob, sprocket holes, rebate glow, flare, start of roll) to saved JPEGs. */
    var randomLightLeak = false
    /** Strong CineStill-style red-orange halation around bright lights on the viewfinder and photos (white in B&W); photo-only. */
    var extremeHalation = false
    /**
     * Store a photo's DNG as lossy JPEG XL (DNG 1.7), merged shots, long and double exposures included: Settings › Saving ›
     * RAW and the RAW button's menu. Off by default. Timelapse and 48 MP ProRAW are never compressed.
     */
    var compressRaw = false
    /** How many photos in each `lightLeakSequenceSize`-photo sequence get a leak (1...5; 5 = every shot), at shuffled positions. */
    var randomLightLeakRate = CameraSettings.lightLeakSequenceSize
    /** Also allow sprocket holes on the short edges (off: long edges only). */
    var shortSideSprockets = false
    /** The FX button (or chip, sideways) on the main screen: a quick panel for the light leak and the frame. Off = no button; the effects still apply from Settings. */
    var showEffectsButton = true
    /**
     * A double-tap on the picture follows the subject (CameraViewModel's tracker), another one lets it go; a single tap
     * never tracks. Off = the double-tap does nothing. On by default; the old "Track subject after tap" value is not carried over.
     */
    var doubleTapTracking = true
    /**
     * Per camera (lensKey): gain from the linearised preview to raw units (1.0 = sensor clip), learned
     * from each shot (raw key / viewfinder key), so the viewfinder's auto exposure matches the final.
     */
    var previewScales: [String: Float] = [:]
    /** Selfie camera instead of the back cameras. */
    var front = false
    /** Lens label within the current side: UW, W, T. */
    var lens = "W"
    var flash = FlashMode.off
    /** The RAW format the camera runs with: photo's own choice, or the timelapse series' while its mode is on. */
    var rawFormat: RawFormat {
        get { seriesFormat ?? photoRawFormat }
        set { photoRawFormat = newValue }
    }
    /** Photo's choice, the one that is stored. */
    private(set) var photoRawFormat = RawFormat.proRaw
    /** TIMELAPSE › Interval has a format of its own (`IntervalSettings`); nil outside it. Never stored with these settings. */
    var seriesFormat: RawFormat?
    /**
     * Multi-frame Bayer RAW burst merge mode (`Off` / `Auto` / `On`):
     * - `.off`: single-shot in the chosen base `rawFormat` (`ProRAW` or `Bayer RAW`).
     * - `.auto` (default): merges a Bayer RAW burst in low light (`LowLight`) and uses the base `rawFormat` in good light.
     * - `.on`: always merges a Bayer RAW burst (flash off).
     */
    var burstMode = BurstMode.auto
    /** Number of base Bayer frames to merge when `burstMode` merges (`4` or `8`). */
    var burstFrameCount = 8
    /**
     * Experimental Highlight Bracket (`T3.2`): appends two `-2 EV` tail frames to Bayer burst merge and extends
     * the merged 16-bit DNG's highlight headroom (`extraBaselineEv`). Off by default.
     */
    var burstHighlightBracket = false
    /**
     * Offers the Night capsule in PHOTO mode when the scene is dark (`LowLight`). It never turns Night on by itself; the
     * choice (`NightMode`) is not stored: every launch starts with Night off.
     */
    var nightHint = true
    /** Selected scene preset for unified Long Exposure mode (Wave 5 Bayer path; default `.water`). */
    var longExposurePreset = LongExposurePreset.water
    /** Target capture duration in seconds for Long Exposure mode (clamped to 2...60 s). */
    var longExposureDuration = LongExposurePreset.water.defaultDurationSeconds
    /** Append two `-2 EV` static highlight tail frames at the end of a Bayer Long Exposure (`T4.3`). Off by default. */
    var longExposureHighlightBracket = false
    /** How DOUBLE mode lays its two shots over each other: Mix (default), Lighten, Screen, or Darken. */
    var doubleExposureBlend = DoubleExposureBlend.mix

    /** The lens's key for per-lens values: the label, prefixed with "F" on the front side, "P" for ProRAW. */
    var lensKey: String { Self.lensKey(front, lens, rawFormat) }
    var previewScale: Float { previewScales[lensKey] ?? Self.defaultScale }
    /** B&W mode is on and this edition has one. */
    var monoMode: Bool { mono && !Edition.monoLooks.isEmpty }
    /** Film mode is on (and B&W mode isn't) and this edition has one. */
    var filmMode: Bool { film && !monoMode }
    /** B&W with Film on too: the black and white looks with filmMonoContrast and more grain (see grainStrength). */
    var filmMono: Bool { monoMode && film }
    /** The look in effect: B&W mode's stock, Film mode's stock or the colour look. */
    var look: Look {
        if monoMode { return Edition.monoLook(monoLookId) }
        if filmMode { return Edition.filmLook(filmLookId) }
        return Edition.look(lookId)
    }
    /** The active mode's selectable looks or film stocks. */
    var activeLooks: [Look] { Edition.looksFor(monoMode: monoMode, filmMode: filmMode) }

    /**
     * base (the auto develop) with the look and the sliders, as the viewfinder shows it and the shot is saved. B&W mode:
     * with filter None (.off), the stock sees the picture in colour so its own response sets how colours turn grey,
     * `monoFx` greys the result, and colour denoise gets `lutColorDenoise`; with a filter, the scene is made grey
     * (Saturation -100) before the stock. Warmth isn't shown there and doesn't apply. With Film on too (filmMono) it
     * has filmMonoContrast more contrast.
     * Mirrors Android's CameraSettings.develop.
     */
    func develop(_ base: DevelopParams, hasFace: Bool) -> DevelopParams {
        var p = developLook(base, hasFace: hasFace)
        // B&W: the leaks and effects go grey with the picture (monoFx).
        p.monoFx = monoMode
        if !grain {
            p.grain = 0
            p.filmGrain = 0
        }
        p.extremeHalation = extremeHalation
        return p
    }

    private func developLook(_ base: DevelopParams, hasFace: Bool) -> DevelopParams {
        let adjust = Adjustments(brightness: exposureEv / LookApplier.brightnessEv * 100, warmth: monoMode ? 0 : warmth,
                                 contrast: filmMono ? Self.filmMonoContrast : 0)
        var p = LookApplier.apply(base, look: look, strength: strength, adjust: adjust, hasFace: hasFace)
        if monoMode {
            p.bwFilter = filter
            if filter == .off {
                // The stock sees the colour, so its own response (Tri-X, Double-X) sets how colours turn grey; monoFx
                // greys the result. The colour's noise would print as grain: clean it as for the LUT looks.
                p.colorDenoise = max(p.colorDenoise ?? p.denoise, Self.lutColorDenoise)
            } else {
                // A filter alone sets the response: grey before the stock (with colour it also darkened the picture).
                p.saturation = -100
            }
            return p
        }
        if look.film != nil { return p }
        // LUT and neutral looks have no film grain and scatter to hide shadow noise, and a LUT steepens the shadows
        // (Redscale ~4x): clean the shadows more than the ISO table does. Mirrors Android CameraSettings.develop.
        let luma = look.experimental ? Self.lutLumaDenoiseExperimental : Self.lutLumaDenoise
        let color = look.experimental ? Self.lutColorDenoiseExperimental : Self.lutColorDenoise
        p.denoise = max(p.denoise, luma)
        p.colorDenoise = max(p.colorDenoise ?? p.denoise, color)
        // Neutral and plain LUT looks start a little punchier than Auto's base; see Android CameraSettings.LOOK_*.
        // Clean has its contrast and saturation in the look itself.
        if !look.experimental && !look.noCameraPunch {
            p.contrast = min(100, p.contrast + Self.lookContrast)
            p.saturation = min(100, p.saturation + Self.lookSaturation)
        }
        return p
    }

    /// Denoise floors for non-Film colour looks (2026-11-07); see Android CameraSettings.LUT_*.
    static let lutLumaDenoise: Float = 12
    static let lutColorDenoise: Float = 70
    static let lutLumaDenoiseExperimental: Float = 22
    static let lutColorDenoiseExperimental: Float = 70
    static let lookContrast: Float = 6
    static let lookSaturation: Float = 8


    /** The long side to save at, or nil for full size. */
    var maxLongSide: Int? { smallExport ? Self.smallLongSide : nil }

    /** Which files a photo leaves: keepDng and rawWithJpeg as one choice. */
    var savedFiles: SavedFiles { !keepDng ? .photo : rawWithJpeg ? .both : .raw }

    /** The developed photo's format: HEIC or JPEG (saveHeic). */
    var photoFormat: ExportFormat { saveHeic ? .heic : .jpeg }

    /** Pure RAW: save only the DNG with no embedded processed preview, bypassing develop entirely. */
    var pureRaw: Bool { keepDng && !rawWithJpeg && rawPreview == .none }

    /** Resets all user settings to their defaults while keeping learned lens calibration. */
    func resetToDefaults() -> CameraSettings {
        var s = CameraSettings()
        s.previewScales = previewScales
        s.language = language
        // Where the photos go is not a matter of taste: a reset must not send the next one to Photos unasked.
        s.onlyInRawBoy = onlyInRawBoy
        return s
    }

    /** Allowed base frame counts for Bayer RAW burst merge (`4` or `8`). */
    static let burstFrameCounts = [4, 8]
    /** Length of a random light leak sequence (photos per cycle). */
    static let lightLeakSequenceSize = 5
    static let lightLeakRates = [1, 2, 3, 4, 5]
    static let minQuality = 70
    /** JPEG quality for the processed preview embedded inside saved DNGs. */
    static let rawPreviewQuality = 85
    static let smallLongSide = 3000
    /** Film + B&W: added to the Contrast slider's value (owner's choice, 2026-10-31: punchier than plain B&W). */
    static let filmMonoContrast: Float = 20
    /** Light sharpening after the downscale to smallLongSide (luma unsharp mask, `band_ops.h`); full size gets none. */
    static let smallSharpen: Float = 0.5
    /** First guess before a lens's first shot: an sRGB preview's middle grey (0.18) at a camera raw's key (~0.06). */
    static let defaultScale: Float = 0.35
    static let minScale: Float = 1.0 / 32
    static let maxScale: Float = 32

    static func lensKey(_ front: Bool, _ lens: String, _ format: RawFormat) -> String {
        (format == .proRaw ? "P" : "") + (front ? "F" : "") + lens
    }
}

/** Settings › Saving › What to keep. */
enum SavedFiles: CaseIterable { case photo, raw, both }

enum CameraSettingsStore {
    private static let d = UserDefaults.standard
    /** Set once W's preview scales learned with the LiDAR camera have been looked at (LidarChoice.scalesWithoutLidarLearning). */
    private static let lidarScalesResetKey = "camera.previewScalesLidarReset"

    /** What Only in RawBoy means was confirmed: not asked again. */
    static var onlyInRawBoyExplained: Bool {
        get { d.bool(forKey: "camera.onlyInRawBoyExplained") }
        set { d.set(newValue, forKey: "camera.onlyInRawBoyExplained") }
    }

    static func load() -> CameraSettings {
        #if DEBUG
        if let test = testSettings { return test }
        #endif
        return stored()
    }

    #if DEBUG
    /**
     * Phone tests: RAWBOY_TEST_SETTINGS (JSON) sets these over the stored settings for this run, and nothing is saved, so the
     * copy's own settings are as they were afterwards.
     */
    private static let testSettings: CameraSettings? = {
        guard let json = ProcessInfo.processInfo.environment["RAWBOY_TEST_SETTINGS"],
              let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        var s = stored()
        s.front = false
        s.flash = .off
        s.exposureEv = 0
        s.randomLightLeak = o["leak"] as? Bool ?? false
        s.randomLightLeakRate = CameraSettings.lightLeakSequenceSize
        s.extremeHalation = o["halation"] as? Bool ?? false
        s.photoFrame = (o["frame"] as? String).flatMap(PhotoFrame.init(rawValue:)) ?? .none
        s.burstMode = .off
        s.keepDng = o["raw"] as? Bool ?? true
        s.rawPreview = o["pure"] as? Bool == true ? .none : .p3000
        s.rawWithJpeg = o["jpeg"] as? Bool ?? false
        s.compressRaw = o["jxl"] as? Bool ?? false
        if let f = (o["format"] as? String).flatMap(RawFormat.init(rawValue:)) { s.rawFormat = f }
        s.onlyInRawBoy = o["inApp"] as? Bool ?? false
        s.highlightProtection = HighlightProtection(rawValue: o["dr"] as? Int ?? 0) ?? .off
        s.strength = (o["strength"] as? NSNumber)?.floatValue ?? 100
        s.film = o["film"] != nil
        s.mono = o["mono"] != nil
        if let id = o["film"] as? String { s.filmLookId = id }
        if let id = o["mono"] as? String { s.monoLookId = id }
        if let id = o["look"] as? String { s.lookId = id }
        return s
    }()
    #endif

    private static func stored() -> CameraSettings {
        let def = CameraSettings()
        var s = CameraSettings()
        s.jpegQuality = min(max(d.object(forKey: "camera.jpegQuality") as? Int ?? def.jpegQuality, CameraSettings.minQuality), 100)
        s.saveHeic = d.object(forKey: "camera.saveHeic") as? Bool ?? def.saveHeic
        s.onlyInRawBoy = d.object(forKey: "camera.onlyInRawBoy") as? Bool ?? def.onlyInRawBoy
        s.keepDng = d.object(forKey: "camera.keepDng") as? Bool ?? def.keepDng
        s.rawWithJpeg = d.object(forKey: "camera.rawWithJpeg") as? Bool ?? def.rawWithJpeg
        #if DEBUG
        // UI tests: a JPEG next to the DNG, so Documents/debug keeps the developed picture of a shot.
        if ProcessInfo.processInfo.environment["RAWBOY_RAW_WITH_JPEG"] == "1" { s.rawWithJpeg = true }
        #endif
        s.rawPreview = d.string(forKey: "camera.rawPreview").flatMap(RawPreview.init(rawValue:)) ?? def.rawPreview
        s.smallExport = d.object(forKey: "camera.smallExport") as? Bool ?? def.smallExport
        s.nonRawLenses = d.object(forKey: "camera.nonRawLenses") as? Bool ?? def.nonRawLenses
        s.zoomMode = d.string(forKey: "camera.zoomMode").flatMap(ZoomMode.init(rawValue:)) ?? def.zoomMode
        s.language = AppLanguage.of(d.string(forKey: "camera.language"))
        // On by default (before 2026-12-13 the default was off).
        s.rememberLast = d.object(forKey: "camera.rememberLast") as? Bool ?? def.rememberLast
        // save() wrote the old default (off) for everyone, so a saved false is rarely a choice: turn it on once.
        if !d.bool(forKey: "camera.rememberLastOnMigrated") {
            d.set(true, forKey: "camera.rememberLastOnMigrated")
            s.rememberLast = true
        }
        s.showHistogram = d.object(forKey: "camera.showHistogram") as? Bool ?? def.showHistogram
        s.showGrid = d.object(forKey: "camera.showGrid") as? Bool ?? def.showGrid
        s.keepScreenOn = d.object(forKey: "camera.keepScreenOn") as? Bool ?? def.keepScreenOn
        s.noSavingOnCharger = d.object(forKey: "camera.noSavingOnCharger") as? Bool ?? def.noSavingOnCharger
        s.showLevel = d.object(forKey: "camera.showLevel") as? Bool ?? def.showLevel
        s.geotag = d.object(forKey: "camera.geotag") as? Bool ?? def.geotag
        // The frame in force comes back only with rememberLast (below); the last one used always does.
        let savedFrame = d.string(forKey: "camera.photoFrame").flatMap(PhotoFrame.init(rawValue:))
            ?? ((d.object(forKey: "camera.dateStamp") as? Bool ?? false) ? .dateStamp : def.photoFrame)
        let savedLastFrame = d.string(forKey: "camera.lastPhotoFrame").flatMap(PhotoFrame.init(rawValue:))
        s.lastPhotoFrame = (savedLastFrame != nil && savedLastFrame != .none) ? savedLastFrame!
            : (savedFrame != .none ? savedFrame : def.lastPhotoFrame)
        s.dateStampFormat = d.string(forKey: "camera.dateStampFormat").flatMap(DateStampFormat.init(rawValue:)) ?? def.dateStampFormat
        s.dateStampStyle = d.string(forKey: "camera.dateStampStyle").flatMap(DateStampStyle.init(rawValue:)) ?? def.dateStampStyle
        s.timeStampFormat = d.string(forKey: "camera.timeStampFormat").flatMap(TimeStampFormat.init(rawValue:)) ?? def.timeStampFormat
        s.pentax645Fields = Pentax645Field.parseSet(d.string(forKey: "camera.pentax645Fields"))
        s.pentax645Order = Pentax645Field.parseOrder(d.string(forKey: "camera.pentax645Order"))
        s.pentax645Flip = d.object(forKey: "camera.pentax645Flip") as? Bool ?? def.pentax645Flip
        s.frameColor = d.string(forKey: "camera.frameColor").flatMap(FilmFrameColor.init(rawValue:)) ?? def.frameColor
        s.frameColorAuto = d.object(forKey: "camera.frameColorAuto") as? Bool ?? def.frameColorAuto
        s.frameColorMatch = d.object(forKey: "camera.frameColorMatch") as? Bool ?? def.frameColorMatch
        s.shutterSound = d.object(forKey: "camera.shutterSound") as? Bool ?? def.shutterSound
        s.mirrorFront = d.object(forKey: "camera.mirrorFront") as? Bool ?? def.mirrorFront
        #if DEBUG
        // UI tests (launch arguments reach UserDefaults as strings, not Bools).
        if let v = ProcessInfo.processInfo.environment["RAWBOY_MIRROR_FRONT"] { s.mirrorFront = v == "1" }
        #endif
        s.scanQr = d.object(forKey: "camera.scanQr") as? Bool ?? def.scanQr
        s.lensSmudgeWarning = d.object(forKey: "camera.lensSmudgeWarning") as? Bool ?? def.lensSmudgeWarning
        s.instantCapture = d.object(forKey: "camera.instantCapture") as? Bool ?? def.instantCapture
        s.videoQuality = d.string(forKey: "camera.videoQuality").flatMap(VideoQuality.init(rawValue:)) ?? def.videoQuality
        if let fps = d.object(forKey: "camera.videoFrameRate") as? Int, let rate = VideoFrameRate(rawValue: fps) {
            s.videoFrameRate = rate
        }
        s.videoStabilization = d.object(forKey: "camera.videoStabilization") as? Bool ?? def.videoStabilization
        #if DEBUG
        s.videoTierPreference = d.string(forKey: "camera.videoTierPreference")
            .flatMap(VideoTierPreference.init(rawValue:)) ?? def.videoTierPreference
        s.proRawExposureMode = d.string(forKey: "camera.proRawExposureMode")
            .flatMap(ProRawExposureMode.init(rawValue:)) ?? def.proRawExposureMode
        #endif
        s.grain = d.object(forKey: "camera.grain") as? Bool ?? def.grain
        // bool(forKey:), not object(forKey:) as? Bool: a launch argument arrives as a string.
        s.compressRaw = d.bool(forKey: "camera.compressRaw")
        s.doubleTapTracking = d.object(forKey: "camera.doubleTapTracking") as? Bool ?? def.doubleTapTracking
        let savedRate = d.object(forKey: "camera.randomLightLeakRate") as? Int ?? def.randomLightLeakRate
        s.randomLightLeakRate = CameraSettings.lightLeakRates.contains(savedRate) ? savedRate : def.randomLightLeakRate
        s.shortSideSprockets = d.object(forKey: "camera.shortSideSprockets") as? Bool ?? def.shortSideSprockets
        s.showEffectsButton = d.object(forKey: "camera.showEffectsButton") as? Bool ?? def.showEffectsButton
        s.previewScales = parseScales(d.string(forKey: "camera.previewScales"))
        // Development builds opened W as the LiDAR camera all the time for a while, and learned W's scale on its frames:
        // dropped once, so W learns it again on its own frames.
        if !d.bool(forKey: lidarScalesResetKey) {
            d.set(true, forKey: lidarScalesResetKey)
            if let cleaned = LidarChoice.scalesWithoutLidarLearning(s.previewScales,
                                                                    bundleId: Bundle.main.bundleIdentifier) {
                let dropped = LidarChoice.wideScaleKeys.compactMap { k in s.previewScales[k].map { "\(k)=\($0)" } }
                NSLog("camera: preview scales learned with the LiDAR camera dropped: %@", dropped.joined(separator: ", "))
                s.previewScales = cleaned
                d.set(cleaned.map { "\($0.key)=\($0.value)" }.joined(separator: ";"), forKey: "camera.previewScales")
            }
        }
        s.flash = d.string(forKey: "camera.flash").flatMap(FlashMode.init(rawValue:)) ?? def.flash
        s.rawFormat = d.string(forKey: "camera.rawFormat").flatMap(RawFormat.init(rawValue:)) ?? def.rawFormat
        let storedBurstMode = d.string(forKey: "camera.burstMode")
        let legacyMergeBurst = d.object(forKey: "camera.mergeBurst") as? Bool
        s.burstMode = BurstMode.migrate(
            storedRawValue: storedBurstMode,
            legacyMergeBurst: legacyMergeBurst,
            baseIsBayer: s.rawFormat == .bayer
        )
        if storedBurstMode == nil && legacyMergeBurst != nil {
            d.set(s.burstMode.rawValue, forKey: "camera.burstMode")
            d.removeObject(forKey: "camera.mergeBurst")
        }
        let savedBurstFrames = d.object(forKey: "camera.burstFrameCount") as? Int ?? def.burstFrameCount
        s.burstFrameCount = CameraSettings.burstFrameCounts.contains(savedBurstFrames) ? savedBurstFrames : def.burstFrameCount
        s.burstHighlightBracket = d.object(forKey: "camera.burstHighlightBracket") as? Bool ?? def.burstHighlightBracket
        s.nightHint = d.object(forKey: "camera.nightHint") as? Bool ?? def.nightHint
        if let leRaw = d.string(forKey: "camera.longExposurePreset"),
           let lePreset = LongExposurePreset(rawValue: leRaw),
           LongExposurePreset.availablePresets.contains(lePreset) {
            s.longExposurePreset = lePreset
        }
        let savedLeDur = d.object(forKey: "camera.longExposureDuration") as? Int ?? s.longExposurePreset.defaultDurationSeconds
        s.longExposureDuration = min(max(savedLeDur, LongExposurePreset.minDurationSeconds), LongExposurePreset.maxDurationSeconds)
        s.longExposureHighlightBracket = d.object(forKey: "camera.longExposureHighlightBracket") as? Bool ?? def.longExposureHighlightBracket
        // Whether B&W, its stock and filter, the light leak, the frame and the double exposure blend come back only
        // with rememberLast, like the film; the leak's frequency, sprockets and the effects button always do.
        if !s.rememberLast { return s }
        s.doubleExposureBlend = DoubleExposureBlend.load(from: d, rememberLast: s.rememberLast)
        s.mono = d.bool(forKey: "camera.mono")
        s.monoLookId = d.string(forKey: "camera.monoLook") ?? def.monoLookId
        s.filter = BwFilter.fromKey(d.string(forKey: "camera.filter")) ?? def.filter
        s.randomLightLeak = d.object(forKey: "camera.randomLightLeak") as? Bool ?? def.randomLightLeak
        s.extremeHalation = d.object(forKey: "camera.extremeHalation") as? Bool ?? def.extremeHalation
        s.photoFrame = savedFrame
        s.frameAspect = d.string(forKey: "camera.frameAspect").flatMap(FrameAspect.init(rawValue:)) ?? def.frameAspect
        s.lookId = d.string(forKey: "camera.look") ?? def.lookId
        s.strength = min(max(d.object(forKey: "camera.strength") as? Float ?? def.strength, 0), 100)
        // Exposure replaced Brightness (-100...100 = -3...+3 EV) on 2026-11-28.
        if let ev = d.object(forKey: "camera.exposureEv") as? Float {
            s.exposureEv = ExposureProgram.snap(ev)
        } else if let brightness = d.object(forKey: "camera.brightness") as? Float {
            s.exposureEv = ExposureProgram.snap(brightness / 100 * LookApplier.brightnessEv)
        }
        if let drRaw = d.object(forKey: "camera.highlightProtection") as? Int,
           let dr = HighlightProtection(rawValue: drRaw) {
            s.highlightProtection = dr
        }
        s.drCurve = d.object(forKey: "camera.drCurve") as? Bool ?? def.drCurve
        s.localTone = d.object(forKey: "camera.localTone") as? Bool ?? def.localTone
        s.warmth = min(max(d.object(forKey: "camera.warmth") as? Float ?? 0, -100), 100)
        s.film = d.object(forKey: "camera.film") as? Bool ?? def.film
        s.filmLookId = d.string(forKey: "camera.filmLook") ?? def.filmLookId
        s.front = d.bool(forKey: "camera.front")
        s.lens = d.string(forKey: "camera.lens") ?? def.lens
        // A black and white look picked before RawBoy Camera had B&W mode now opens that mode on it.
        if Edition.monoLooks.contains(where: { $0.id == s.lookId }) {
            s.mono = true
            s.monoLookId = s.lookId
            s.lookId = def.lookId
        }
        return s
    }

    /** Saves everything, so switching rememberLast on later starts from the current state. */
    static func save(_ s: CameraSettings) {
        #if DEBUG
        if testSettings != nil { return }
        #endif
        d.set(s.lookId, forKey: "camera.look")
        d.set(s.strength, forKey: "camera.strength")
        d.set(s.exposureEv, forKey: "camera.exposureEv")
        d.set(s.highlightProtection.rawValue, forKey: "camera.highlightProtection")
        d.set(s.drCurve, forKey: "camera.drCurve")
        d.set(s.localTone, forKey: "camera.localTone")
        d.set(s.warmth, forKey: "camera.warmth")
        d.set(s.mono, forKey: "camera.mono")
        d.set(s.monoLookId, forKey: "camera.monoLook")
        d.set(s.film, forKey: "camera.film")
        d.set(s.filmLookId, forKey: "camera.filmLook")
        d.set(s.filter.key, forKey: "camera.filter")
        d.set(s.jpegQuality, forKey: "camera.jpegQuality")
        d.set(s.saveHeic, forKey: "camera.saveHeic")
        d.set(s.language.rawValue, forKey: "camera.language")
        d.set(s.onlyInRawBoy, forKey: "camera.onlyInRawBoy")
        d.set(s.keepDng, forKey: "camera.keepDng")
        d.set(s.rawWithJpeg, forKey: "camera.rawWithJpeg")
        d.set(s.compressRaw, forKey: "camera.compressRaw")
        d.set(s.rawPreview.rawValue, forKey: "camera.rawPreview")
        d.set(s.smallExport, forKey: "camera.smallExport")
        d.set(s.nonRawLenses, forKey: "camera.nonRawLenses")
        d.set(s.zoomMode.rawValue, forKey: "camera.zoomMode")
        d.set(s.rememberLast, forKey: "camera.rememberLast")
        d.set(s.showHistogram, forKey: "camera.showHistogram")
        d.set(s.showGrid, forKey: "camera.showGrid")
        d.set(s.keepScreenOn, forKey: "camera.keepScreenOn")
        d.set(s.noSavingOnCharger, forKey: "camera.noSavingOnCharger")
        d.set(s.showLevel, forKey: "camera.showLevel")
        d.set(s.geotag, forKey: "camera.geotag")
        d.set(s.photoFrame.rawValue, forKey: "camera.photoFrame")
        d.set(s.frameAspect.rawValue, forKey: "camera.frameAspect")
        d.set((s.photoFrame != .none ? s.photoFrame : s.lastPhotoFrame).rawValue, forKey: "camera.lastPhotoFrame")
        d.set(s.photoFrame == .dateStamp, forKey: "camera.dateStamp")
        d.set(s.dateStampFormat.rawValue, forKey: "camera.dateStampFormat")
        d.set(s.dateStampStyle.rawValue, forKey: "camera.dateStampStyle")
        d.set(s.timeStampFormat.rawValue, forKey: "camera.timeStampFormat")
        d.set(Pentax645Field.serialize(s.pentax645Fields), forKey: "camera.pentax645Fields")
        d.set(Pentax645Field.serializeOrder(s.pentax645Order), forKey: "camera.pentax645Order")
        d.set(s.pentax645Flip, forKey: "camera.pentax645Flip")
        d.set(s.frameColor.rawValue, forKey: "camera.frameColor")
        d.set(s.frameColorAuto, forKey: "camera.frameColorAuto")
        d.set(s.frameColorMatch, forKey: "camera.frameColorMatch")
        d.set(s.shutterSound, forKey: "camera.shutterSound")
        d.set(s.mirrorFront, forKey: "camera.mirrorFront")
        d.set(s.scanQr, forKey: "camera.scanQr")
        d.set(s.lensSmudgeWarning, forKey: "camera.lensSmudgeWarning")
        d.set(s.instantCapture, forKey: "camera.instantCapture")
        d.set(s.videoQuality.rawValue, forKey: "camera.videoQuality")
        d.set(s.videoFrameRate.rawValue, forKey: "camera.videoFrameRate")
        d.set(s.videoStabilization, forKey: "camera.videoStabilization")
        #if DEBUG
        d.set(s.videoTierPreference.rawValue, forKey: "camera.videoTierPreference")
        d.set(s.proRawExposureMode.rawValue, forKey: "camera.proRawExposureMode")
        #endif
        d.set(s.grain, forKey: "camera.grain")
        d.set(s.doubleTapTracking, forKey: "camera.doubleTapTracking")
        d.removeObject(forKey: "camera.trackFocus")
        d.set(s.randomLightLeak, forKey: "camera.randomLightLeak")
        d.set(s.randomLightLeakRate, forKey: "camera.randomLightLeakRate")
        d.set(s.extremeHalation, forKey: "camera.extremeHalation")
        d.set(s.shortSideSprockets, forKey: "camera.shortSideSprockets")
        d.set(s.showEffectsButton, forKey: "camera.showEffectsButton")
        d.set(s.front, forKey: "camera.front")
        d.set(s.lens, forKey: "camera.lens")
        d.set(s.flash.rawValue, forKey: "camera.flash")
        d.set(s.photoRawFormat.rawValue, forKey: "camera.rawFormat")
        d.set(s.burstMode.rawValue, forKey: "camera.burstMode")
        d.removeObject(forKey: "camera.mergeBurst")
        d.set(s.burstFrameCount, forKey: "camera.burstFrameCount")
        d.set(s.burstHighlightBracket, forKey: "camera.burstHighlightBracket")
        d.set(s.nightHint, forKey: "camera.nightHint")
        d.set(s.longExposurePreset.rawValue, forKey: "camera.longExposurePreset")
        d.set(s.longExposureDuration, forKey: "camera.longExposureDuration")
        d.set(s.longExposureHighlightBracket, forKey: "camera.longExposureHighlightBracket")
        s.doubleExposureBlend.save(to: d)
        d.set(s.previewScales.map { "\($0.key)=\($0.value)" }.joined(separator: ";"), forKey: "camera.previewScales")
    }

    /** Whether the next shot gets a random light leak under `rate` (1...5 of 5 photos); the rest of the shuffled sequence is kept across launches. */
    static func nextLightLeak(rate: Int) -> Bool {
        let (leak, next) = LightLeakSequence.next(state: d.string(forKey: "camera.randomLightLeakSeq"), rate: rate)
        d.set(next, forKey: "camera.randomLightLeakSeq")
        return leak
    }

    /** Increments and returns today's 1-based frame counter (resetting to 1 at the start of each local calendar day). */
    static func nextFrameNumber(date: Date = Date()) -> Int {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: date)
        let d = UserDefaults.standard
        let storedDay = d.string(forKey: "camera.frameCountDay")
        let next = storedDay == day ? d.integer(forKey: "camera.frameCount") + 1 : 1
        d.set(day, forKey: "camera.frameCountDay")
        d.set(next, forKey: "camera.frameCount")
        return next
    }

    /** "W=0.4;T=0.5;FW=0.3" -> map; malformed entries are skipped. */
    private static func parseScales(_ text: String?) -> [String: Float] {
        var out: [String: Float] = [:]
        for entry in (text ?? "").split(separator: ";") {
            let parts = entry.split(separator: "=")
            guard parts.count == 2, let v = Float(parts[1]), v > 0 else { continue }
            out[String(parts[0])] = min(max(v, CameraSettings.minScale), CameraSettings.maxScale)
        }
        return out
    }
}

/**
 * Random light leak decisions in shuffled sequences of `CameraSettings.lightLeakSequenceSize` (5) photos: each sequence has
 * exactly `rate` leaks at random positions, so the next one can't be predicted (port of Android's `LightLeakSequence`).
 * State is `"<rate>:<remainingBits>"`, e.g. `"2:0101"`.
 */
enum LightLeakSequence {
    static func next(state: String?, rate: Int, sequenceSize: Int = CameraSettings.lightLeakSequenceSize)
        -> (leak: Bool, state: String)
    {
        var rng = SystemRandomNumberGenerator()
        return next(state: state, rate: rate, sequenceSize: sequenceSize, using: &rng)
    }

    static func next<G: RandomNumberGenerator>(state: String?, rate: Int, sequenceSize: Int = CameraSettings.lightLeakSequenceSize,
                                               using rng: inout G) -> (leak: Bool, state: String) {
        let k = min(max(rate, 1), sequenceSize)
        if k >= sequenceSize { return (true, "") }
        var queue = parseRemaining(state, k, sequenceSize) ?? []
        if queue.isEmpty { queue = deal(k, sequenceSize, &rng) }
        let decision = queue[0] == "1"
        let rest = String(queue.dropFirst())
        return (decision, rest.isEmpty ? "" : "\(k):\(rest)")
    }

    private static func parseRemaining(_ state: String?, _ rate: Int, _ size: Int) -> [Character]? {
        guard let state, let sep = state.firstIndex(of: ":"), sep != state.startIndex else { return nil }
        guard let stored = Int(state[..<sep]), stored == rate else { return nil }
        let bits = Array(state[state.index(after: sep)...])
        guard !bits.isEmpty, bits.count <= size, bits.allSatisfy({ $0 == "0" || $0 == "1" }) else { return nil }
        return bits
    }

    private static func deal<G: RandomNumberGenerator>(_ rate: Int, _ size: Int, _ rng: inout G) -> [Character] {
        var slots: [Character] = (0..<size).map { $0 < rate ? "1" : "0" }
        slots.shuffle(using: &rng)
        return slots
    }
}
