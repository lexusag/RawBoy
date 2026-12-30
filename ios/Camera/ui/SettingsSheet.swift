import RawBoyEngine
import SwiftUI

/** The pages under the Settings root list. */
enum SettingsPage: Hashable { case photo, video, viewfinder, saving, raw, burst, range, inApp, general, howTo, about }

/**
 * Settings: a short root list (Photo, Video, Viewfinder, Saving, General; How to use, About) with one page each (design page
 * 16). Saving holds only what is kept and where (page 46): RAW has a page under it, burst merge and DR under Photo. Dialogs and sheets belong to the page that opens them: attached to the root they don't present from a pushed page.
 */
struct SettingsSheet: View {
    @ObservedObject var vm: CameraViewModel
    /** The gallery with the shots that are only in RawBoy, in place of the settings. */
    var onShowInApp: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SettingsPage] = []

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section {
                    link(.photo, tr("Photo"), tr("Look strength, grain, effects"))
                    link(.video, tr("Video"), tr("Frame rate, quality, stabilization"))
                    link(.viewfinder, tr("Viewfinder"), tr("Grid, level, histogram, zoom"))
                    link(.saving, tr("Saving"), tr("JPEG, HEIC, RAW, geotag"))
                    link(.general, tr("General"), tr("Language, shutter sound, camera memory"))
                }
                Section {
                    NavigationLink(value: SettingsPage.howTo) { Label(tr("How to use"), systemImage: "questionmark.circle") }
                    NavigationLink(value: SettingsPage.about) { Label(tr("About"), systemImage: "info.circle") }
                }
            }
            .navigationTitle(tr("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            // Sideways a sheet covers the screen and can't be swiped away.
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() }.accessibilityIdentifier("settings.done") }
            }
            .navigationDestination(for: SettingsPage.self) { page in
                switch page {
                case .photo: PhotoSettingsPage(vm: vm)
                case .video: VideoSettingsPage(vm: vm)
                case .viewfinder: ViewfinderSettingsPage(vm: vm)
                case .saving: SavingSettingsPage(vm: vm)
                case .raw: RawSettingsPage(vm: vm)
                case .burst: BurstSettingsPage(vm: vm)
                case .range: RangeSettingsPage(vm: vm)
                case .inApp: InAppSettingsPage(gallery: vm.gallery, onShow: onShowInApp)
                case .general: GeneralSettingsPage(vm: vm)
                case .howTo: HowToUsePage()
                case .about: AboutSettingsPage(vm: vm)
                }
            }
        }
    }

    private func link(_ page: SettingsPage, _ title: String, _ summary: String) -> some View {
        NavigationLink(value: page) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("settings.\(page)")
    }
}

/** A switch with a one-line hint. */
private func row(_ title: String, _ hint: String?, _ isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr(title))
            if let hint { Text(tr(hint)).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/** A control with a one-line explanation under it, the same grey caption `row` gives a switch. */
private func captioned<C: View>(_ caption: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) {
        content()
        Text(tr(caption)).font(.caption).foregroundStyle(.secondary)
    }
}

private func slider(_ title: String, value: Double, range: ClosedRange<Double>,
                    set: @escaping (Double) -> Void) -> some View {
    HStack {
        Text(tr(title))
        Slider(value: Binding(get: { value }, set: { set($0.rounded()) }), in: range, step: 1) { Text(tr(title)) }
        Text("\(Int(value))").foregroundStyle(Color.cameraAccent).monospacedDigit().frame(width: 36, alignment: .trailing)
    }
}

private extension View {
    func settingsPage(_ title: String) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

private struct PhotoSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section(tr("Film")) {
                captioned("How strongly the film look is applied") {
                    slider("Look strength", value: Double(vm.settings.strength), range: 0...100) { vm.setStrength(Float($0)) }
                }
                row("Grain", "Film grain on the viewfinder and photos",
                    Binding(get: { vm.settings.grain }, set: vm.setGrain))
            }
            Section(tr("Effects")) {
                row("Effects button on main screen", "Light leak, halation and frame switch next to the shutter",
                    Binding(get: { vm.settings.showEffectsButton }, set: vm.setShowEffectsButton))
                    .accessibilityIdentifier("settings.effectsButton")
                row("Extreme halation", "Strong red-orange glow around bright lights on the viewfinder and photos (white in B&W)",
                    Binding(get: { vm.settings.extremeHalation }, set: vm.setExtremeHalation))
                    .accessibilityIdentifier("settings.extremeHalation")
                row("Random light leak", "Adds a random film light leak to saved photos",
                    Binding(get: { vm.settings.randomLightLeak }, set: vm.setRandomLightLeak))
                if vm.settings.randomLightLeak {
                    captioned("How often a leak is added") {
                        Picker(tr("Frequency"), selection: Binding(get: { vm.settings.randomLightLeakRate }, set: vm.setRandomLightLeakRate)) {
                            ForEach(CameraSettings.lightLeakRates, id: \.self) { rate in
                                Text(rate == CameraSettings.lightLeakSequenceSize ? tr("Every shot")
                                     : tr("%s of every %s shots", rate, CameraSettings.lightLeakSequenceSize)).tag(rate)
                            }
                        }
                    }
                    row("Short-side sprockets", "Also on the short edges; off keeps them on the long edges",
                        Binding(get: { vm.settings.shortSideSprockets }, set: vm.setShortSideSprockets))
                }
                captioned("Crops the saved JPEG; the viewfinder shades what is cut off. The DNG keeps the whole sensor") {
                    Picker(tr("Photo shape"), selection: Binding(get: { vm.settings.frameAspect }, set: vm.setFrameAspect)) {
                        ForEach(FrameAspect.allCases, id: \.self) { a in
                            Text(tr(a.label)).tag(a)
                        }
                    }
                }
                NavigationLink {
                    FramesSettingsView(vm: vm)
                } label: {
                    captioned("A film frame around saved photos") {
                        HStack {
                            Text(tr("Frames"))
                            Spacer()
                            Text(tr(vm.settings.photoFrame.label)).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section(tr("Shooting")) {
                row("Instant capture", "Shoot again without waiting for the last photo",
                    Binding(get: { vm.settings.instantCapture }, set: vm.setInstantCapture))
                valueLink(.burst, "Burst merge", burstModeName(vm.settings.burstMode))
                valueLink(.range, "Range (DR)", rangeName)
                row("Night hint", nil, Binding(get: { vm.settings.nightHint }, set: vm.setNightHint))
            }
        }
        .settingsPage(tr("Photo"))
    }

    private var rangeName: String {
        switch (vm.settings.drCurve, vm.settings.localTone) {
        case (true, true): tr("Curve + local tone")
        case (true, false): tr("Curve")
        case (false, true): tr("Local tone")
        case (false, false): tr("Off")
        }
    }
}

private func burstModeName(_ mode: BurstMode) -> String {
    switch mode {
    case .off: tr("Off")
    case .auto: tr("Auto")
    case .on: tr("On")
    }
}

/** A row that opens a page, with what is chosen there. */
private func valueLink(_ page: SettingsPage, _ title: String, _ value: String) -> some View {
    NavigationLink(value: page) {
        HStack {
            Text(tr(title))
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
    .accessibilityIdentifier("settings.\(page)")
}

private struct VideoSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section {
                captioned("24 looks like film, 30 is smoother") {
                    Picker(tr("Frame rate"), selection: Binding(get: { vm.settings.videoFrameRate }, set: vm.setVideoFrameRate)) {
                        ForEach(VideoFrameRate.allCases, id: \.self) { rate in
                            Text(tr(rate.label)).tag(rate)
                        }
                    }
                }
                captioned("Higher quality makes a bigger file") {
                    Picker(tr("Video quality"), selection: Binding(get: { vm.settings.videoQuality }, set: vm.setVideoQuality)) {
                        ForEach(VideoQuality.allCases, id: \.self) { q in
                            Text("\(tr(q.label)) · \(q.bitrate / 1_000_000) " + tr("Mbit/s")).tag(q)
                        }
                    }
                }
                row("Video stabilization", "The camera's own: crops the picture a little, only in video mode",
                    Binding(get: { vm.settings.videoStabilization }, set: vm.setVideoStabilization))
            } footer: {
                VStack(alignment: .leading) {
                    // What a recording is: always 1080p, in the codec the recorder would pick now.
                    Text(tr("Active format: %s", "\(VideoRecorder.size.short)p · \(tr(vm.settings.videoFrameRate.label))"
                            + " · \(VideoRecorder.expectedCodecLabel)"))
                    #if DEBUG
                    if !vm.activeVideoSummary.isEmpty { Text(tr("Active: %s", vm.activeVideoSummary)) }
                    #endif
                }
            }
            #if DEBUG
            Section {
                Picker(tr("Capture tier (Debug)"), selection: Binding(get: { vm.settings.videoTierPreference }, set: vm.setVideoTierPreference)) {
                    ForEach(VideoTierPreference.allCases, id: \.self) { pref in
                        Text(tr(pref.label)).tag(pref)
                    }
                }
                // Debug builds only: try the heat reactions without heating the phone (ThermalMonitor.fakeLevel).
                Picker(selection: Binding(get: { vm.fakeThermal }, set: vm.setFakeThermal)) {
                    Text(verbatim: "Real").tag(ThermalLevel?.none)
                    Text(verbatim: "Fair").tag(ThermalLevel?.some(.fair))
                    Text(verbatim: "Serious").tag(ThermalLevel?.some(.serious))
                    Text(verbatim: "Critical").tag(ThermalLevel?.some(.critical))
                    Text(verbatim: "Shutdown").tag(ThermalLevel?.some(.shutdown))
                } label: {
                    Text(verbatim: "Fake heat (Debug)")
                }
            }
            #endif
        }
        .settingsPage(tr("Video"))
    }
}

private struct ViewfinderSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section(tr("On screen")) {
                row("Grid", "Thirds lines over the picture", Binding(get: { vm.settings.showGrid }, set: vm.setShowGrid))
                row("Level", "A line that shows when the phone is level", Binding(get: { vm.settings.showLevel }, set: vm.setShowLevel))
                row("Histogram", "Dark to bright tones as a graph; the right edge is the highlights", Binding(get: { vm.settings.showHistogram }, set: vm.setShowHistogram))
                if #available(iOS 26.0, *) {
                    row("Smudged lens warning", "Tells you when the phone thinks the lens needs wiping",
                        Binding(get: { vm.settings.lensSmudgeWarning }, set: vm.setLensSmudgeWarning))
                }
            }
            Section(tr("Controls")) {
                captioned("Pinch zooms through all lenses, or only switches between them") {
                    Picker(tr("Zoom mode"), selection: Binding(get: { vm.settings.zoomMode }, set: vm.setZoomMode)) {
                        Text(tr("Zoom: pinch across lenses")).tag(ZoomMode.zoom)
                        Text(tr("Lens switch: discrete lenses")).tag(ZoomMode.lensSwitch)
                    }
                }
                row("Double-tap tracking", "Double-tap a subject to follow it, again to let it go. A single tap only focuses",
                    Binding(get: { vm.settings.doubleTapTracking }, set: vm.setDoubleTapTracking))
                row("QR codes", "Tap to open a link or copy the text or Wi-Fi password",
                    Binding(get: { vm.settings.scanQr }, set: vm.setScanQr))
            }
            Section {
                row("Tripod", "No dimming or sleep, until you leave the camera",
                    Binding(get: { vm.tripod }, set: vm.setTripod))
            }
        }
        .settingsPage(tr("Viewfinder"))
    }
}

private struct SavingSettingsPage: View {
    @ObservedObject var vm: CameraViewModel
    /** Only in RawBoy asks once before it turns on: what is lost with the app. */
    @State private var confirmInApp = false
    @State private var use = GalleryStore.InAppUse()

    var body: some View {
        Form {
            Section {
                place("In Photos", on: !vm.settings.onlyInRawBoy, id: "photos") { vm.setOnlyInRawBoy(false) }
                place("Only in RawBoy", on: vm.settings.onlyInRawBoy, id: "inApp") {
                    if vm.settings.onlyInRawBoy { return }
                    if CameraSettingsStore.onlyInRawBoyExplained { vm.setOnlyInRawBoy(true) } else { confirmInApp = true }
                }
                if !use.isEmpty {
                    NavigationLink(value: SettingsPage.inApp) {
                        HStack {
                            Text(tr("In RawBoy now"))
                            Spacer()
                            Text(PhotoExporter.text(bytes: Int(use.photos.bytes + use.videos.bytes))).foregroundStyle(.secondary)
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("settings.inAppNow")
                }
            } header: {
                Text(tr("Save to"))
            } footer: {
                Text(tr("For new photos and videos."))
            }
            Section(tr("Files")) {
                Picker(tr("What to keep"), selection: Binding(get: { vm.settings.savedFiles }, set: vm.setSavedFiles)) {
                    Text(tr("Photo")).tag(SavedFiles.photo)
                    Text(tr("RAW")).tag(SavedFiles.raw)
                    Text(tr("Photo + RAW")).tag(SavedFiles.both)
                }
                .tint(Color.cameraAccent)
                .accessibilityIdentifier("settings.whatToKeep")
                // Open with RAW off too: the format and compression are chosen there.
                valueLink(.raw, "RAW", vm.settings.rawFormat == .proRaw ? "ProRAW" : "RAW")
            }
            Section {
                row("HEIC instead of JPEG", nil, Binding(get: { vm.settings.saveHeic }, set: vm.setSaveHeic))
                slider("Quality", value: Double(vm.settings.jpegQuality), range: Double(CameraSettings.minQuality)...100) {
                    vm.setJpegQuality(Int($0))
                }
                row("Smaller photos", nil, Binding(get: { vm.settings.smallExport }, set: vm.setSmallExport))
            } header: {
                Text(tr("Photo"))
            } footer: {
                Text(tr("Smaller photos: %s px on the long side.", CameraSettings.smallLongSide))
            }
            Section {
                row("Geotag", nil, Binding(get: { vm.settings.geotag }, set: vm.setGeotag))
            }
        }
        .settingsPage(tr("Saving"))
        .task { use = await vm.gallery.inAppUse() }
        .alert(tr("Save only in RawBoy?"), isPresented: $confirmInApp) {
            Button(tr("Turn on")) { vm.setOnlyInRawBoy(true) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("New photos and videos will be only in RawBoy's gallery. They won't be in Photos or iCloud Photos. If you delete RawBoy, they go with it."))
        }
    }

    /** One of the two places, with a check mark when it is the one. */
    private func place(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(tr(title)).foregroundStyle(Color.primary)
                Spacer()
                if on { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.cameraAccent) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("settings.saveTo.\(id)")
    }
}

/** Settings › Saving › RAW. */
private struct RawSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        let busy = vm.recordingSeconds != nil || vm.isMerging
        Form {
            Section {
                Picker(tr("Format"), selection: Binding(get: { vm.settings.rawFormat }, set: vm.setRawFormat)) {
                    Text(verbatim: "ProRAW").tag(RawFormat.proRaw)
                    Text(verbatim: "RAW").tag(RawFormat.bayer)
                }
                .tint(Color.cameraAccent)
                .disabled(busy)
            } footer: {
                Text(tr("ProRAW is cleaner in low light."))
            }
            Section {
                row("Compress (JPEG XL)", nil, Binding(get: { vm.settings.compressRaw }, set: vm.setCompressRaw))
                    .disabled(busy)
                    .accessibilityIdentifier("settings.compressRaw")
            } footer: {
                Text(tr("Smaller DNG with slight loss. Some apps can't open them. A RAW or ProRAW timelapse is compressed after the series. Not yet: 48 MP ProRAW, SSD timelapses and RAW timelapses of the front camera."))
            }
            Section {
                Picker(tr("Embedded preview"), selection: Binding(get: { vm.settings.rawPreview }, set: vm.setRawPreview)) {
                    Text(tr("3000 px")).tag(RawPreview.p3000)
                    Text(tr("12 MP")).tag(RawPreview.mp12)
                    Text(tr("Pure RAW (off)")).tag(RawPreview.none)
                }
                .tint(Color.cameraAccent)
            } footer: {
                Text(tr("Photos and Files show it."))
            }
            #if DEBUG
            Section {
                Picker(selection: Binding(get: { vm.settings.proRawExposureMode }, set: vm.setProRawExposureMode)) {
                    ForEach(ProRawExposureMode.allCases, id: \.self) { mode in
                        Text(verbatim: mode.label).tag(mode)
                    }
                } label: {
                    Text(verbatim: "ProRAW EV mode (Debug)")
                }
                Button {
                    vm.runBayerBurstProbe()
                } label: {
                    HStack {
                        Text(verbatim: "Probe Bayer burst (3×max)")
                        if vm.burstProbeRunning { Spacer(); ProgressView() }
                    }
                }
                .disabled(vm.burstProbeRunning || vm.videoMode)
                if !vm.burstProbeStatus.isEmpty {
                    Text(verbatim: vm.burstProbeStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(verbatim: "Diagnostics (Debug)")
            }
            #endif
        }
        .settingsPage("RAW")
    }
}

/** Settings › Photo › Burst merge: the same choice as the button on the camera. */
private struct BurstSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section {
                Picker(tr("Burst merge"), selection: Binding(get: { vm.settings.burstMode }, set: vm.setBurstMode)) {
                    Text(trSwitched(false)).tag(BurstMode.off)
                    Text(tr("Auto")).tag(BurstMode.auto)
                    Text(trSwitched(true)).tag(BurstMode.on)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .tint(Color.cameraAccent)
                .disabled(vm.isMerging)
            } footer: {
                Text(tr("Auto: 4 frames in dim light, more in the dark."))
            }
            if vm.settings.burstMode != .off {
                Section {
                    Picker(tr("Burst frames"), selection: Binding(get: { vm.settings.burstFrameCount }, set: vm.setBurstFrameCount)) {
                        ForEach(CameraSettings.burstFrameCounts, id: \.self) { count in
                            Text(verbatim: "\(count)").tag(count)
                        }
                    }
                    .tint(Color.cameraAccent)
                    .disabled(vm.isMerging)
                } footer: {
                    Text(tr("More frames: cleaner shadows, a longer wait."))
                }
                Section {
                    row("Highlight bracket", nil,
                        Binding(get: { vm.settings.burstHighlightBracket }, set: vm.setBurstHighlightBracket))
                        .disabled(vm.isMerging)
                } footer: {
                    Text(tr("Experimental: two −2 EV frames save bright areas."))
                }
            }
        }
        .settingsPage(tr("Burst merge"))
    }
}

/** Settings › Photo › Range (DR). */
private struct RangeSettingsPage: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section {
                row("DR curve", nil, Binding(get: { vm.settings.drCurve }, set: vm.setDrCurve))
            } footer: {
                Text(tr("Softer highlights for DR +1 and +2. Auto turns DR on only when bright areas are about to clip."))
            }
            Section {
                row("Local tone", nil, Binding(get: { vm.settings.localTone }, set: vm.setLocalTone))
            } footer: {
                Text(tr("Experimental: opens dark areas on DR shots. Skipped when the phone is hot."))
            }
        }
        .settingsPage(tr("Range (DR)"))
    }
}

/** What the app keeps for itself, how much space it takes, and the way of all of it into Photos. */
private struct InAppSettingsPage: View {
    @ObservedObject var gallery: GalleryStore
    let onShow: () -> Void
    @State private var use = GalleryStore.InAppUse()
    @State private var notices: [Notice] = []

    var body: some View {
        Form {
            Section {
                part("Photos", use.photos)
                part("Videos", use.videos)
                if use.timelapses.count > 0 { part("Timelapses", use.timelapses) }
            }
            if use.withoutCopy > 0 {
                Section {
                    Button(action: onShow) { Text(tr("Show in the gallery")).frame(minHeight: 44) }
                        .accessibilityIdentifier("settings.inApp.show")
                    if let batch = gallery.toPhotos {
                        HStack {
                            ProgressView()
                            Text(tr("Saving to Photos: %s of %s", "\(min(batch.done + 1, batch.total))", "\(batch.total)")).monospacedDigit()
                            Spacer()
                            Button(tr("Stop")) { gallery.toPhotosTask?.cancel() }.buttonStyle(.borderless)
                        }
                        .frame(minHeight: 44)
                    } else {
                        Button {
                            Task {
                                let report = await gallery.saveToPhotos(gallery.items)
                                if let notice = report.notice() { notices.post(notice) }
                            }
                        } label: { Text(tr("Save photos and videos to Photos")).frame(minHeight: 44) }
                            .accessibilityIdentifier("settings.inApp.toPhotos")
                    }
                }
            }
            Section {} footer: {
                Text(tr("The files are in Files › On My iPhone › RawBoy Camera, and in the phone's backup. Timelapses are not in the backup."))
            }
        }
        .settingsPage(tr("In RawBoy now"))
        .overlay(alignment: .top) { NoticeStack(notices: $notices, maxWidth: 328, dismissLabel: tr("Dismiss")).padding(.top, 8).padding(.horizontal, 16) }
        .onAppear { gallery.refresh() }
        .task(id: gallery.items) { use = await gallery.inAppUse() }
    }

    private func part(_ title: String, _ part: GalleryStore.InAppUse.Part) -> some View {
        HStack {
            Text(tr(title))
            Spacer()
            Text(part.count == 0 ? "0" : "\(part.count) · " + PhotoExporter.text(bytes: Int(part.bytes))).foregroundStyle(.secondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GeneralSettingsPage: View {
    @ObservedObject var vm: CameraViewModel
    @State private var confirmReset = false
    /** Cameras without RAW asks before it turns on (what their photos lose). */
    @State private var confirmNonRaw = false

    var body: some View {
        Form {
            Section {
                captioned("Follows the phone unless you pick a language") {
                    Picker(tr("Interface language"), selection: Binding(get: { vm.settings.language }, set: vm.setLanguage)) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                // Where the law requires the click, iOS plays it anyway: shown on and locked.
                row("Shutter sound", vm.shutterSoundRequired ? "Required on this iPhone" : nil,
                    Binding(get: { vm.settings.shutterSound || vm.shutterSoundRequired }, set: vm.setShutterSound))
                    .disabled(vm.shutterSoundRequired)
                row("Mirror front camera", "Off: photos and videos from the front camera show the true image, text reads correctly. On: as the viewfinder shows them",
                    Binding(get: { vm.settings.mirrorFront }, set: vm.setMirrorFront))
                    .accessibilityIdentifier("settings.mirrorFront")
                row("Keep screen on", "The phone doesn't lock by itself while the camera is open",
                    Binding(get: { vm.settings.keepScreenOn }, set: vm.setKeepScreenOn))
                row("Stay awake on the charger", "The camera doesn't sleep while charging",
                    Binding(get: { vm.settings.noSavingOnCharger }, set: vm.setNoSavingOnCharger))
                row("Remember camera & settings", "Off: each start uses W, Yellow Portrait 400, default B&W stock and filter, no B&W, light leak or frame, default sliders",
                    Binding(get: { vm.settings.rememberLast }, set: vm.setRememberLast))
                    .accessibilityIdentifier("settings.remember")
                row("Show cameras without RAW",
                    vm.settings.nonRawLenses ? "Shown; photos from them are lower quality" : "Hidden; only cameras with RAW are listed",
                    Binding(get: { vm.settings.nonRawLenses }, set: { on in
                        if on { confirmNonRaw = true } else { vm.setNonRawLenses(false) }
                    }))
            }
            Section {
                Button(tr("Reset settings to defaults"), role: .destructive) { confirmReset = true }
                    .disabled(vm.recordingSeconds != nil || vm.isMerging)
                    .confirmationDialog(tr("Reset settings to defaults?"), isPresented: $confirmReset, titleVisibility: .visible) {
                        Button(tr("Reset"), role: .destructive) { vm.resetSettings() }
                        Button(tr("Cancel"), role: .cancel) {}
                    } message: {
                        Text(tr("Photo, capture, viewfinder and look settings return to their defaults. Learned camera calibration is kept."))
                    }
            }
        }
        .settingsPage(tr("General"))
        .alert(tr("Show cameras without RAW?"), isPresented: $confirmNonRaw) {
            Button(tr("Show them")) { vm.setNonRawLenses(true) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed JPEG. "
                + "RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights and shadows, "
                + "and the phone's noise reduction and sharpening already baked in. No DNG is kept for them."))
        }
    }
}

/** Credits, licences and the tuning data. */
private struct AboutSettingsPage: View {
    @ObservedObject var vm: CameraViewModel
    @State private var sharedFile: SharedFile?
    @State private var preparingShare = false

    var body: some View {
        Form {
            // The version first, where it is seen as soon as About opens; support under the credits.
            Section {
                Text(AppVersion.line).font(.headline)
                    .textSelection(.enabled)
                    .accessibilityLabel(tr("Version: %s", AppVersion.line))
            }
            Section {
                ForEach(Edition.credits, id: \.self) { line in
                    Text(tr(line)).font(.caption).foregroundStyle(.secondary)
                }
                NavigationLink(tr("Open-source licences")) { LicensesView() }
                Link(destination: URL(string: "https://ko-fi.com/U7U011XOE")!) {
                    Text(tr("Support me on Ko-fi")).frame(minHeight: 44)
                }
            }
            tuningSection
        }
        .settingsPage(tr("About"))
        .sheet(item: $sharedFile) { ActivityView(items: [$0.url]) }
    }

    /**
     * Collect tuning data (TuningData): copies and numbers from the next shots plus a device report, zipped for the
     * share sheet, so someone with an iPhone nobody here has (TestFlight) can send what tuning the camera to it needs.
     */
    @ViewBuilder var tuningSection: some View {
        Section {
            if vm.tuning.remaining > 0 {
                Text(tr("Collecting tuning data: %s more shots.", vm.tuning.remaining))
                Button(tr("Stop collecting")) { vm.stopTuning() }
            } else {
                Button(tr("Collect tuning data")) { vm.startTuning() }
            }
            if vm.tuning.shots > 0 {
                Button {
                    preparingShare = true
                    Task {
                        let url = await vm.makeTuningBundle()
                        preparingShare = false
                        if let url { sharedFile = SharedFile(url: url) }
                    }
                } label: {
                    HStack {
                        Text(tr("Share tuning data (%s)", vm.tuning.shots))
                        if preparingShare { Spacer(); ProgressView() }
                    }
                }
                .disabled(preparingShare)
                Button(tr("Delete tuning data"), role: .destructive) { vm.clearTuning() }
            }
        } header: {
            Text(tr("Tuning"))
        } footer: {
            Text(tr("This iPhone: %s. Collect tuning data keeps a small copy of the viewfinder and of "
                    + "the photo for the next %s shots, with the camera's log and timings. Take a few "
                    + "ordinary scenes on each lens, two with a finger over the lens and two of a plain, evenly lit wall. "
                    + "Share tuning data sends them with a report on the phone's cameras as one file; it goes only where you send it.",
                    DeviceReport.modelIdentifier, TuningData.shotCount))
        }
    }
}

/** A file handed to the share sheet. */
private struct SharedFile: Identifiable {
    let id = UUID()
    let url: URL
}

/** The system share sheet. */
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct FramesSettingsView: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        Form {
            Section {
                Picker(tr("Frame"), selection: Binding(get: { vm.settings.photoFrame }, set: vm.setPhotoFrame)) {
                    ForEach(PhotoFrame.allCases, id: \.self) { frame in
                        Text(tr(frame.label)).tag(frame)
                    }
                }
                .pickerStyle(.inline)
            } footer: {
                switch vm.settings.photoFrame {
                case .none:
                    Text(tr("Choose either a film frame or a date stamp."))
                case .dateStamp:
                    Text(tr("Imprints today's date in the bottom-right corner."))
                case .pentax645:
                    Text(tr("Adds a black film rebate with today's frame #, mode (FILM / LOOK / BW), shutter speed, aperture, EV, metering, and focal length."))
                case .contax645:
                    Text(tr("Adds a black film rebate with shoot info along the top edge and the frame number below."))
                }
            }
            if vm.settings.photoFrame == .dateStamp {
                Section {
                    Picker(tr("Style"), selection: Binding(get: { vm.settings.dateStampStyle }, set: vm.setDateStampStyle)) {
                        ForEach(DateStampStyle.allCases, id: \.self) { style in
                            Text(tr(style.label)).tag(style)
                        }
                    }
                    Picker(tr("Date format"), selection: Binding(
                        get: { vm.settings.dateStampFormat == .mmmYy ? .dmy : vm.settings.dateStampFormat },
                        set: vm.setDateStampFormat
                    )) {
                        ForEach([DateStampFormat.dmy, .ymd, .mdy], id: \.self) { fmt in
                            Text(tr(fmt.label)).tag(fmt)
                        }
                    }
                }
            }
            if vm.settings.photoFrame == .pentax645 || vm.settings.photoFrame == .contax645 {
                Section {
                    Picker(tr("Colour"), selection: Binding(get: { vm.settings.frameColor }, set: vm.setFrameColor)) {
                        ForEach(FilmFrameColor.allCases, id: \.self) { color in
                            Text(tr(color.label)).tag(color)
                        }
                    }
                    Toggle(isOn: Binding(get: { vm.settings.frameColorAuto }, set: vm.setFrameColorAuto)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("Auto colour"))
                            Text(tr("Colour each photo's imprint from its main colour; Colour above is the fallback")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if vm.settings.frameColorAuto {
                        Picker(tr("Auto colour is"), selection: Binding(get: { vm.settings.frameColorMatch }, set: vm.setFrameColorMatch)) {
                            Text(tr("Complementary")).tag(false)
                            Text(tr("Matching")).tag(true)
                        }
                        .pickerStyle(.segmented)
                    }
                    Toggle(isOn: Binding(get: { vm.settings.pentax645Flip }, set: vm.setPentax645Flip)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("Flip info upside down"))
                            Text(tr("Rotate shoot info 180° like on real film")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tint(Color.cameraAccent)
                    if vm.settings.pentax645Fields.contains(.date) {
                        Picker(tr("Date format"), selection: Binding(get: { vm.settings.dateStampFormat }, set: vm.setDateStampFormat)) {
                            ForEach(DateStampFormat.allCases, id: \.self) { fmt in
                                Text(tr(fmt.label)).tag(fmt)
                            }
                        }
                    }
                    if vm.settings.pentax645Fields.contains(.time) {
                        Picker(tr("Time format"), selection: Binding(get: { vm.settings.timeStampFormat }, set: vm.setTimeStampFormat)) {
                            ForEach(TimeStampFormat.allCases, id: \.self) { fmt in
                                Text(tr(fmt.label)).tag(fmt)
                            }
                        }
                    }
                }
                Section(tr("Shoot info (drag to reorder)")) {
                    ForEach(vm.settings.pentax645Order, id: \.self) { field in
                        Toggle(tr(field.label), isOn: Binding(
                            get: { vm.settings.pentax645Fields.contains(field) },
                            set: { vm.setPentax645Field(field, $0) }
                        ))
                        .tint(Color.cameraAccent)
                    }
                    .onMove { source, destination in
                        vm.movePentax645Fields(fromOffsets: source, toOffset: destination)
                    }
                }
                .environment(\.editMode, .constant(.active))
            }
        }
        .navigationTitle(tr("Frames"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
