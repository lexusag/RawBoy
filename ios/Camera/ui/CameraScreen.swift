import AVKit
import RawBoyEngine
import SwiftUI

/** The smallest hit area of a control (Apple's HIG: 44 × 44 pt); the camera's slider rows are as tall. */
private let cameraHitSize: CGFloat = 44

private extension View {
    /** A bar button's glyph in its 44 pt box; put on the label, so the whole box takes the tap. */
    func barHitArea() -> some View {
        frame(width: cameraHitSize, height: cameraHitSize).contentShape(Rectangle())
    }

    /**
     A swipe down on a panel puts it away (the manual panel's rule for every panel over the picture): clearly more
     down than sideways, at least 40 pt, so a horizontal scroll or a slider inside keeps its own drag. Not for panels
     that scroll vertically.
     */
    func swipeDownToClose(_ close: @escaping () -> Void) -> some View {
        simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { drag in
            let t = drag.translation
            if t.height > 40, t.height > abs(t.width) * 1.5 { close() }
        })
    }

    /** Gone from the screen, touch and VoiceOver, its place kept. */
    func hidden(when gone: Bool) -> some View {
        opacity(gone ? 0 : 1).allowsHitTesting(!gone).accessibilityHidden(gone)
    }
}

/** `swipeDownToClose`, switched off where the panel scrolls vertically. */
private struct FxSwipe: ViewModifier {
    let on: Bool
    let close: () -> Void

    func body(content: Content) -> some View {
        if on { content.swipeDownToClose(close) } else { content }
    }
}

extension Color {
    /** The one surface behind the controls on the picture: the lens buttons. */
    static let cameraSurface = Color.black.opacity(0.6)
}

/** Viewfinder with the stock name, shutter and the last photo; the manual panel and the stock tray open over it. */
struct CameraScreen: View {
    @ObservedObject var vm: CameraViewModel
    @State private var showSettings = false
    @State private var showGallery = false
    /** Settings sends to the gallery's shots that are only here: once its sheet is down. */
    @State private var showInApp = false
    @State private var galleryFilter: GalleryFilter?
    /** The photo that was in the editor when the system ended the app. */
    @State private var restoreEdit: EditSession?
    @State private var stockTrayOpen = false
    /** The FX panel (the FX button, or its chip sideways): it takes the stock tray's place, so one of the two is open. */
    @State private var fxOpen = false
    /** The Long Exposure choices, opened from their capsule; nil = collapsed. */
    @State private var longMenu: LongExposureStep?
    /** The Night capsule's choices are open (upright, in the place of the film's name). */
    @State private var nightMenu = false
    /** The note over the viewfinder's top after the light leak or Burst merge setting changed, and the task that takes it away. */
    @State private var hint: String?
    /** The gallery button shows a save that has taken a while (see showSaving). */
    @State private var savingShown = false
    @State private var hintTask: Task<Void, Never>?
    /** The manual panel (the adjust button), and which of its values the scale stands under. */
    @State private var panelOpen = false
    @State private var manual = ManualControl.ev
    @State private var stockHudVisible = false
    @State private var stockHudTask: Task<Void, Never>?
    /** What the stabilization button's pill says for a moment after a tap (on or off), nil without one. */
    @State private var stabilizationPill: Bool?
    @State private var stabilizationPillTask: Task<Void, Never>?
    /** Which way the film's name slides in: 1 for one further down the list, -1 for one back, 0 for a plain fade. */
    @State private var stockSlide = 0
    /** The name the last change replaced, how far the new one has come in (1 = there), and the count that starts it. */
    @State private var oldStockName: String?
    @State private var nameProgress: CGFloat = 1
    @State private var stockChanges = 0
    @State private var captionWanted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /** The viewfinder drag in progress, and the ruler its vertical direction shows (until a second after). */
    @State private var swipe: SwipeDrag?
    /** The shutter time as the drag found it, for a cancelled one: a time taken over from AE needn't be a stop. */
    @State private var swipeStartShutterNs: Int64?
    @State private var ruler: SwipeValue?
    @State private var rulerTask: Task<Void, Never>?
    /** True while a finger drags the viewfinder: it falls back to false even when the system cancels the drag. */
    @GestureState private var dragging = false
    @State private var blink = 0.0
    @State private var shutterScale = 1.0
    /** The focus point when the ring's drag began. */
    @State private var dragStart: CGPoint?
    /** The finger on the focus ring, nil when none is; `ringHeld` falls back also when the system cancels it. */
    @State private var ringTouch: RingTouch?
    @GestureState private var ringHeld = false
    /** When a tap last placed the focus point: a second one on the ring right after it starts tracking. */
    @State private var lastFocusTap = Date.distantPast
    /** Where it was, normalised in the viewfinder. */
    @State private var lastFocusPoint = CGPoint.zero
    /** The followed thing's name label as last measured (unturned), to keep it inside the picture. */
    @State private var labelSize = CGSize(width: 88, height: 18)
    private static let doubleTapSeconds = FocusTap.doubleSeconds
    /** Unified zoom factor at the start of a two-finger pinch gesture, nil when not pinching. */
    /**
     * Where the current touch on the picture went down (nil again once it ends), a press and hold that fired before that
     * was known, and the lock square it left.
     */
    @GestureState private var pressAt: CGPoint?
    @State private var pressPending: Date?
    @State private var lockPulse: LockPulse?
    @State private var pinchBaseZoom: Float?
    /** When a pinch last moved or ended: the swipe that two fingers leaving the glass can end must not step the stock. */
    @State private var lastPinch = Date.distantPast
    private static let pinchSwipeGap: TimeInterval = 0.4
    @StateObject private var orientation = InterfaceOrientation()

    private static let viewfinderSpace = "viewfinder"
    /** Grab area around the focus ring (the ring is 72 pt). */
    private static let focusHandleSize: CGFloat = 96
    /** A finger that rested this long on the ring drags it (well under AE LOCK's 0.5 s); one that left sooner swipes. */
    private static let ringHoldSeconds: TimeInterval = 0.25
    /** Travel at which the ring decides which of the two it is: past a resting finger's jitter, short of a swipe's lock. */
    private static let ringMoveDistance: CGFloat = 10
    /** Focus loupe: its side, its distance from the point (clear of the finger) and its magnification. */
    private static let loupeSize: CGFloat = 128
    private static let loupeGap: CGFloat = 64
    private static let loupeZoom: Float = 3
    private static let stockSwipeThreshold: Double = 44
    private static let stockHudDurationNs: UInt64 = 1_350_000_000
    /** How long the swipe's ruler stays after the finger lifts. */
    private static let rulerLingerNs: UInt64 = 1_000_000_000
    private static let hintNs: UInt64 = 2_000_000_000
    /**
     * The viewfinder zone's upright width over height (design page 18): the photo frame's, whatever the frame is now, so
     * nothing over the viewfinder moves between photo and video. The picture letterboxes inside.
     */
    private static let zoneAspect: CGFloat = 3.0 / 4.0

    private func flashStockHud(for duration: UInt64 = stockHudDurationNs) {
        stockHudTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { stockHudVisible = true }
        stockHudTask = Task {
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { stockHudVisible = false }
            stockSlide = 0
        }
    }

    /** The next or previous film: the swipe and VoiceOver. */
    private func stepStock(_ delta: Int) {
        changeStock(slide: delta) { vm.stepLook(delta) != nil }
    }

    /** A film picked in the tray: its name slides in from the side of the list it lies on, as a swipe to it would. */
    private func pickStock(_ look: Look) {
        let slide = Looks.direction(vm.settings.activeLooks, from: vm.settings.look.id, to: look.id)
        guard slide != 0 else { return }
        changeStock(slide: slide) {
            vm.setLook(look.id)
            return true
        }
    }

    /**
     * Every change of film by hand: the name slides and its description shows for a moment. `change` loads the film
     * and says whether it did. Sideways under the open tray the tray's own note line is the description.
     */
    private func changeStock(slide: Int, _ change: () -> Bool) {
        let old = vm.settings.look.name
        guard change() else { return }
        startNameChange(from: old, slide: slide)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    /** The Film and B&W toggles swap the list: the name crossfades, with no description. */
    private func changeList(_ change: () -> Void) {
        let old = vm.settings.look.name
        change()
        if vm.settings.look.name != old { startNameChange(from: old, slide: 0, caption: false) }
    }

    /**
     * Sets the names up as they stand before the move; `runNameChange` animates them once that has been drawn. Not a
     * SwiftUI `.transition`: its first one after launch crossfaded the two names over each other instead of sliding.
     */
    private func startNameChange(from old: String, slide: Int, caption: Bool = true) {
        stockSlide = slide
        oldStockName = old
        nameProgress = 0
        captionWanted = caption
        stockChanges += 1
    }

    /** The note over the viewfinder's top for two seconds. */
    private func showHint(_ text: String) {
        hintTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { hint = text }
        hintTask = Task {
            try? await Task.sleep(nanoseconds: Self.hintNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { hint = nil }
        }
    }

    private func runNameChange() {
        let change = stockChanges
        withAnimation(.easeOut(duration: 0.25)) { nameProgress = 1 } completion: {
            if change == stockChanges { oldStockName = nil }
        }
        if captionWanted { flashStockHud() }
    }

    // MARK: - The viewfinder's drag (design page 17)

    private var swipeBlocked: Bool {
        stockTrayOpen || fxShown || longMenuOpen || vm.compare || vm.recordingSeconds != nil || vm.dragPoint != nil || pinchBaseZoom != nil
            || Date().timeIntervalSince(lastPinch) <= Self.pinchSwipeGap
    }

    /** `translation` in the upright picture's coordinates: the direction is judged as the user sees it on the screen. */
    private func swipeChanged(_ translation: CGSize, turns: Int) {
        let t = CameraOrientation.screenTranslation(dx: translation.width, dy: translation.height, turns: turns)
        if swipeBlocked {
            // A drag on the picture puts the Long Exposure choices away, and does no more.
            closeLongMenu()
            cancelSwipe()
            return
        }
        if swipe == nil {
            guard let axis = ViewfinderSwipe.axis(dx: t.dx, dy: t.dy) else { return }
            let value = axis == .vertical ? swipeValue() : nil
            swipe = SwipeDrag(axis: axis, value: value, travelAtLock: t.dy, startIndex: value?.index ?? 0)
            swipeStartShutterNs = vm.manualExposure?.exposureNs
            if let value { showRuler(value) }
        }
        guard let drag = swipe, drag.axis == .vertical, var value = drag.value else { return }
        // The ticks move with the finger, so a point of travel is a point of the ruler.
        let position = DialMath.position(from: Double(drag.startIndex), travel: -(t.dy - drag.travelAtLock),
                                         spacing: ViewfinderSwipe.pointsPerStep, range: value.range)
        ruler?.position = position
        let index = DialMath.snap(position, range: value.range)
        guard index != value.index else { return }
        let old = value.index
        guard apply(value.kind, index) else { return }
        switch ViewfinderSwipe.tick(from: old, to: index, detent: value.kind == .ev ? 0 : nil) {
        case .none: break
        case .light: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .strong: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        }
        value.index = index
        swipe?.value = value
        value.position = position
        ruler = value
    }

    /** The end of the drag, or its cancellation by the system: a sideways one steps the film. */
    private func swipeEnded(_ translation: CGSize, turns: Int) {
        guard let drag = swipe, drag.axis == .horizontal, !swipeBlocked else { return }
        let delta = CameraOrientation.swipeStockDelta(dx: translation.width, dy: translation.height, turns: turns,
                                                      threshold: Self.stockSwipeThreshold)
        if delta != 0 { stepStock(delta) }
    }

    private func finishSwipe() {
        swipe = nil
        guard ruler != nil else { return }
        // The ticks settle on the value the finger left.
        ruler?.position = nil
        rulerTask?.cancel()
        rulerTask = Task {
            try? await Task.sleep(nanoseconds: Self.rulerLingerNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { ruler = nil }
        }
    }

    /** Gives the drag up, putting back what it changed: a second finger made it a pinch, or a recording started. */
    private func cancelSwipe() {
        if let drag = swipe, let value = drag.value, putBack(value, from: drag) {
            ruler?.index = drag.startIndex
            ruler?.position = nil
        }
        swipe = SwipeDrag()
    }

    /** Sets the value from before the drag again; false where nothing changed. */
    private func putBack(_ value: SwipeValue, from drag: SwipeDrag) -> Bool {
        guard value.kind == .shutter else { return value.index != drag.startIndex && apply(value.kind, drag.startIndex) }
        // The time itself, not its nearest stop.
        guard let before = vm.manualExposure, let ns = swipeStartShutterNs else { return false }
        vm.setManualShutter(ns)
        return vm.manualExposure != before
    }

    /**
     * What a vertical drag moves now: in photo the shutter while ISO and shutter are set by hand (ISO stays), else EV.
     * In video always EV: a shutter set there stays where it was put. nil where neither can change.
     */
    private func swipeValue() -> SwipeValue? {
        if !vm.videoMode, let manual = vm.manualExposure {
            guard vm.canSetExposure else { return nil }
            let stops = ManualExposure.shutterStopsNs
            let reach = vm.manualReadout().exposureRangeNs
            let range = reach.upperBound > 0 ? ManualExposure.indices(of: stops, in: reach) : 0...(stops.count - 1)
            return SwipeValue(kind: .shutter, index: ViewfinderSwipe.nearestStop(manual.exposureNs, in: stops),
                              range: range)
        }
        guard vm.status == .ready else { return nil }
        let thirds = Int(ExposureProgram.rangeEv * ExposureProgram.stepsPerEv)
        return SwipeValue(kind: .ev, index: Int((vm.settings.exposureEv * ExposureProgram.stepsPerEv).rounded()),
                          range: -thirds...thirds)
    }

    /** Sets the swiped value; false where the camera didn't take it. */
    private func apply(_ kind: SwipeValue.Kind, _ index: Int) -> Bool {
        switch kind {
        case .ev:
            let before = vm.settings.exposureEv
            vm.setExposure(Float(index) / ExposureProgram.stepsPerEv)
            return vm.settings.exposureEv != before
        case .shutter:
            let before = vm.manualExposure
            vm.setManualShutter(ManualExposure.shutterStopsNs[index])
            return vm.manualExposure != before
        }
    }

    private func showRuler(_ value: SwipeValue) {
        rulerTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { ruler = value }
    }

    #if DEBUG
    /**
     * RAWBOY_PROBE=video,ev,manual,ruler,film,tray,panel,fx,frame,iso,shutter,wb,rec,unsaved,saving,merging,ring4,ring8,capture,mergeon,mergeauto,mergeoff,nostab,pill,notice: the Simulator's screenshots of states a camera
     * would make. `panel` opens the manual panel, on the value named (EV without one).
     */
    private func probe() async {
        guard let text = ProcessInfo.processInfo.environment["RAWBOY_PROBE"] else { return }
        let what = Set(text.split(separator: ",").map(String.init))
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        vm.probe(what)
        if what.contains("notice") {
            vm.warn("The phone is warm. Shots may take longer.", about: .thermal)
            vm.warn("Low storage: about 300 MB left.", about: .storage)
        }
        stockTrayOpen = what.contains("tray")
        panelOpen = what.contains("panel")
        fxOpen = what.contains("fx")
        if what.contains("frame") {
            vm.setPhotoFrame(.pentax645)
            vm.setRandomLightLeak(true)
        }
        manual = what.contains("iso") ? .iso : what.contains("shutter") ? .shutter : what.contains("wb") ? .wb : what.contains("dr") ? .dr : .ev
        if what.contains("ruler") {
            ruler = what.contains("manual")
                ? SwipeValue(kind: .shutter, index: ViewfinderSwipe.nearestStop(16_666_667, in: ManualExposure.shutterStopsNs),
                             range: 0...(ManualExposure.shutterStopsNs.count - 1))
                : SwipeValue(kind: .ev, index: 2, range: -9...9)
        }
        if what.contains("film") { flashStockHud(for: 3_600_000_000_000) }
        if what.contains("pill") { stabilizationPill = vm.settings.videoStabilization }
    }
    #endif

    private var screen: some View {
        // Portrait: the bar, the full-width viewfinder (video's 9:16 runs on under the buttons), the stock name and the
        // two button rows. Landscape (the phone turned sideways): the picture over the screen's whole height between two
        // narrow columns, the shutter's away from the Dynamic Island. One layout, so the Metal view stays on a turn.
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let turns = viewfinderTurns(orientation.value)
            let safe = geo.safeAreaInsets
            // The island (or notch) on the right: the columns change sides.
            let mirrored = orientation.value == .landscapeLeft && max(safe.leading, safe.trailing) > 20
            let tall = !landscape && vm.aspect < Self.zoneAspect - 0.01
            let width = geo.size.width + (landscape ? safe.leading + safe.trailing : 0)
            let height = geo.size.height + (landscape ? safe.top + safe.bottom : 0)
            // Home-button iPhones: the tall picture starts above the bar's foot, so the bar lies over it.
            let underBar = tall && CameraGeometry.tallPicture(size: geo.size, barHeight: 44, aspect: vm.aspect,
                                                              safeTop: safe.top, safeBottom: safe.bottom).minY < 44
            // iPhone SE: a smaller readout and histogram.
            let narrow = width < (landscape ? Self.narrowLandscapeWidth : Self.narrowWidth)
            CameraLayout(landscape: landscape, mirrored: mirrored, zoneAspect: Self.zoneAspect, aspect: vm.aspect,
                         safeArea: safe, panel: panelShown) {
                // First, so it lies under everything. A series keeps its exposure and focus: no tap or swipe changes them.
                picture(turns: turns, tall: tall).allowsHitTesting(series == nil)
                ZStack {
                    if landscape {
                        sideColumn()
                    } else {
                        topBar(narrow: narrow, width: geo.size.width, onPicture: underBar)
                            // On a short screen the tall picture reaches under the bar.
                            .shadow(color: .black.opacity(tall ? 0.8 : 0), radius: 2)
                    }
                }
                .opacity(1 - vm.idleStage.dim)
                overlays(landscape: landscape, mirrored: mirrored, narrow: narrow,
                         bottomInset: landscape ? safe.bottom : 0)
                ZStack {
                    if landscape {
                        Color.clear.allowsHitTesting(false)
                    } else {
                        // On the tall picture (video) the name steps aside for the manual panel.
                        nameSlot(tall: tall).frame(maxHeight: .infinity)
                            .hidden(when: tall && panelShown || series != nil)
                    }
                }
                .opacity(1 - vm.idleStage.dim)
                ZStack {
                    if landscape {
                        shutterColumn(height: height)
                    } else {
                        bottomControls
                    }
                }
                .opacity(1 - vm.idleStage.dim)
            }
            .overlayPreferenceValue(LongCapsuleAnchor.self) { anchor in
                if landscape, longMenuOpen, let anchor { longCard(beside: anchor, mirrored: mirrored) }
            }
            // Before `ignoresSafeArea`: the capture event's modifier hosts its content in a UIKit view, and no touch
            // reaches what lies outside that view. Around the whole screen it was as big as the safe area, and
            // landscape's columns, which lie beside it, couldn't be tapped.
            .modifier(HardwareShutter(enabled: !showSettings && !showGallery && vm.timelapseToEdit == nil && vm.longExposureResult == nil, down: vm.hardwareButtonDown,
                                      action: vm.hardwareShutter))
            .ignoresSafeArea(.container, edges: landscape ? .all : [])
            // The Night capsule is portrait only: turned sideways, Night goes off rather than stay armed unseen.
            .onChange(of: landscape) { _, sideways in if sideways { vm.setNightMode(.off) } }
        }
        .onAppear { orientation.start() }
        .onChange(of: stockChanges) { _, _ in runNameChange() }
        // The Long Exposure choices give way to whatever else is opened, and to any other control.
        .onChange(of: longMenuCovered) { _, covered in if covered { longMenu = nil; nightMenu = false } }
        .onChange(of: vm.nightCapsuleVisible) { _, visible in if !visible { nightMenu = false } }
        .onChange(of: longMenuContext) { _, _ in longMenu = nil }
        .onChange(of: fxAvailable) { _, available in if !available { fxOpen = false } }
        // 0 = off; a rate change while off says nothing (its chips are dimmed then). Not for the Settings sheet's own changes.
        .onChange(of: vm.settings.randomLightLeak ? vm.settings.randomLightLeakRate : 0) { _, value in
            guard !showSettings else { return }
            showHint(FxText.leakHint(on: value != 0, rate: value))
        }
        .onChange(of: vm.settings.extremeHalation) { _, on in
            guard !showSettings else { return }
            showHint(FxText.halationHint(on: on))
        }
        #if DEBUG
        .task { await probe() }
        #endif
        .background(Color.black)
        .foregroundStyle(.white)
    }

    /** The screen with its sheets and full-screen covers. */
    private var presented: some View {
        screen
            // Messages (heat, errors, saving) show in the viewfinder's bottom stack, above the lenses, never over the controls.
            .sheet(isPresented: $showSettings, onDismiss: settingsClosed) {
                SettingsSheet(vm: vm, onShowInApp: {
                    showInApp = true
                    showSettings = false
                })
            }
            .sheet(
                isPresented: Binding(
                    get: { vm.longExposureResult != nil },
                    set: { if !$0 { vm.discardLongExposureResult() } }
                )
            ) {
                LongExposureResultSheet(vm: vm)
                    .presentationDetents([.large])
                    .presentationBackground(.black)
            }
            .onChange(of: showSettings) { _, open in vm.setSettingsOpen(open) }
            .onChange(of: panelShown, initial: true) { _, shown in vm.setPanelOpen(shown) }
            .background(TouchWatcher(onTouch: vm.touch).allowsHitTesting(false))
            // Dimmed or asleep, the first touch only wakes: nothing under it hears of it.
            .overlay {
                if vm.idleStage >= .dimmed {
                    Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                        .gesture(DragGesture(minimumDistance: 0).onEnded { _ in vm.userActivity() })
                }
            }
            .fullScreenCover(isPresented: $showGallery, onDismiss: galleryDismissed) {
                GalleryView(store: vm.gallery, onDismiss: { showGallery = false },
                            saveTimelapse: { await vm.saveTimelapseVideo($0) }, restore: restoreEdit, onEditor: vm.photoEditorOpened,
                            savesInApp: vm.settings.onlyInRawBoy, openFilter: galleryFilter)
            }
            // A timelapse take that just ended opens its editor; the camera behind it is stopped like behind the gallery.
            .fullScreenCover(item: $vm.timelapseToEdit) { manifest in
                TimelapseEditor(manifest: manifest, saveToPhotos: { await vm.saveTimelapseVideo($0) },
                                onClose: { vm.timelapseToEdit = nil })
            }
    }

    /** `presented` with the RAW button's menu over it. */
    private var withRawMenu: some View {
        presented
            // The menu gives way to whatever else takes the screen, to a turn of the phone and to a shot.
            .onChange(of: longMenuCovered || !vm.takesPhotos) { _, covered in if covered { rawMenu = false } }
            .onChange(of: vm.shutterCount) { _, _ in rawMenu = false }
            .onChange(of: orientation.value) { _, _ in rawMenu = false }
            .overlayPreferenceValue(RawButtonPlace.self) { place in
                if rawMenu, let place { rawMenuLayer(place) }
            }
    }

    // The body is split in four: as one chain of modifiers, CI's Xcode 26 gives up type-checking it.
    var body: some View {
        withRawMenu
            // While a series starts nothing answers a touch but the shutter, which calls it off.
            .overlayPreferenceValue(ShutterPlace.self) { place in
                if vm.seriesStarting {
                    GeometryReader { area in
                        // Only a view with a gesture of its own is sure to keep touches from what lies under it.
                        Color.clear.contentShape(AllBut(hole: place.map { area[$0] } ?? .zero), eoFill: true)
                            .gesture(DragGesture(minimumDistance: 0))
                    }
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                }
            }
            .overlay {
                if vm.interval.dark, let series { SeriesDarkScreen(run: series, wake: vm.interval.keepLight) }
            }
            .fileImporter(isPresented: $drivePicker, allowedContentTypes: [.folder]) { result in
                guard case .success(let folder) = result else { return }
                if vm.interval.setDrive(folder) {
                    vm.notices.post(Notice(tr("The series is written to the SSD. Don't disconnect it while shooting."), key: "series"))
                } else {
                    vm.notices.post(Notice(tr("This folder can't be used: pick another one."), level: .warning, key: "series"))
                }
            }
            .statusBarHidden(vm.interval.dark)
            .persistentSystemOverlays(vm.interval.dark ? .hidden : .automatic)
            .onChange(of: vm.intervalOn) { _, _ in formatMenu = false }
            .onChange(of: series != nil) { _, running in
                guard running else { return }
                formatMenu = false
                stockTrayOpen = false
                fxOpen = false
                panelOpen = false
            }
            .onChange(of: vm.timelapseToEdit == nil) { _, closed in
                if closed { if !showGallery { vm.galleryClosed() } } else { vm.galleryOpened() }
            }
            .onChange(of: vm.recordingSeconds != nil) { _, recording in
                if recording { stockTrayOpen = false }
            }
            // The camera behind a gallery that stays open is stopped (battery) and started again when it closes.
            .onChange(of: showGallery) { _, open in
                if open { vm.galleryOpened() } else { vm.galleryClosed() }
            }
            // The system ended the app while a photo was being edited, moments ago: back to it. Later the camera comes first.
            .onAppear(perform: restoreEditor)
        #if DEBUG
            // Debug: RAWBOY_OPEN_GALLERY=1 opens the gallery at launch (the simulator has no shots to tap).
            .onAppear { if ProcessInfo.processInfo.environment["RAWBOY_OPEN_GALLERY"] != nil { showGallery = true } }
            // Debug: RAWBOY_SEED_GALLERY=a.RAF:b.jpg copies these files of the Mac into the gallery's albums (JPEGs into the
            // photos', the rest into the raws').
            .task { await seedGallery() }
        #endif
            .onChange(of: vm.shutterCount) { _, _ in shutterFeedback() }
    }

    /** The viewfinder blinks dark, the shutter button dips, and a haptic tick. */
    private func shutterFeedback() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        shutterScale = 0.85
        withAnimation(.easeOut(duration: 0.22)) { shutterScale = 1 }
        blink = 0.85
        withAnimation(.easeOut(duration: 0.2)) { blink = 0 }
    }

    /** After Settings: its line about the shots that are only here opens the gallery on them. */
    private func settingsClosed() {
        guard showInApp else { return }
        showInApp = false
        galleryFilter = .onlyInRawBoy
        showGallery = true
    }

    private func galleryDismissed() {
        restoreEdit = nil
        galleryFilter = nil
        vm.syncLastShotFromGallery()
    }

    /** Back to the photo that was being edited when the system ended the app moments ago. Later the camera comes first. */
    private func restoreEditor() {
        guard let session = vm.gallery.editing.store.session else { return }
        if session.isFresh(Date()) {
            restoreEdit = session
            vm.gallery.refresh()
            showGallery = true
        } else {
            vm.gallery.editing.store.session = nil
        }
    }

    #if DEBUG
    /**
     * RAWBOY_SEED_GALLERY's files go into the gallery's albums (JPEGs into the photos', the rest into the raws'),
     * RAWBOY_SEED_IN_APP's stay in the app; there "a.jpg+a.dng" is one shot.
     */
    private func seedGallery() async {
        func listed(_ name: String) -> [String] {
            guard let value: String = ProcessInfo.processInfo.environment[name] else { return [] }
            return value.components(separatedBy: ":").filter { !$0.isEmpty }
        }
        let dir: URL = FileManager.default.temporaryDirectory
        for path in listed("RAWBOY_SEED_GALLERY") {
            let from = URL(fileURLWithPath: path)
            let file = dir.appendingPathComponent(from.lastPathComponent)
            try? FileManager.default.copyItem(at: from, to: file)
            let photo = from.pathExtension.lowercased() == "jpg"
            _ = try? await PhotoLibraryOutput.save(file, naming: photo ? CameraViewModel.jpegNaming : CameraViewModel.rawNaming)
        }
        for shot in listed("RAWBOY_SEED_IN_APP") {
            var files: [URL] = []
            for path in shot.components(separatedBy: "+") where !path.isEmpty {
                if let copy = try? InAppLibrary.copy(of: URL(fileURLWithPath: path), into: dir) { files.append(copy) }
            }
            _ = try? InAppLibrary.shared.add(files)
        }
        vm.gallery.refresh()
    }
    #endif

    // MARK: - The Long Exposure choices

    private var longMenuOpen: Bool { longMenu != nil && vm.longExposureMode }

    /** Something else is over the screen or under way. */
    private var longMenuCovered: Bool {
        stockTrayOpen || fxShown || panelOpen || showSettings || showGallery || vm.isMerging || vm.idleStage == .asleep
    }

    /** What the other controls change: any of it means one of them was used. */
    private var longMenuContext: [String] {
        let s = vm.settings
        return [s.look.id, "\(s.monoMode)", "\(s.front)", s.lens, "\(s.flash)", "\(s.keepDng)", "\(vm.compare)",
                "\(vm.longExposureMode)"]
    }

    /** The RAW button's menu: RAW or RAW · JXL. */
    @State private var rawMenu = false
    /** The menu of a series' formats, opened by the RAW button. */
    @State private var formatMenu = false
    /** IntervalSetup's, which the menu of formats stands on. */
    @State private var setupHeight: CGFloat = 0
    @State private var drivePicker = false

    private func closeLongMenu() {
        guard longMenu != nil else { return }
        withAnimation(.easeOut(duration: 0.16)) { longMenu = nil }
    }

    /** The capsule's tap: opens the choices, in the place of any panel or tray, or closes them. */
    private func toggleLongMenu() {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.easeOut(duration: 0.16)) {
            if longMenuOpen {
                longMenu = nil
            } else {
                stockTrayOpen = false
                fxOpen = false
                panelOpen = false
                longMenu = .presets
            }
        }
    }

    /**
     Upright, under the picture: the film's name; in Long Exposure the name and the exposure's capsule side by side, or
     the presets, then the durations, in their place. Always as high as the name alone, so the picture doesn't move.
     */
    @ViewBuilder private func nameSlot(tall: Bool) -> some View {
        if vm.doubleExposureMode {
            // DOUBLE: the name, and once the first shot is held its "Mix · 1/2" capsule with a ✕ beside it.
            let fill = tall ? Color.cameraSurface : Color(white: 0.16)
            HStack(spacing: 8) {
                if vm.doubleFirstHeld {
                    stockName(pill: tall, paired: fill)
                    DoubleExposurePill(vm: vm, fill: fill)
                } else {
                    stockName(pill: tall)
                }
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) { stockAbout.offset(y: 8).allowsHitTesting(false) }
            .padding(.horizontal, 8)
            .frame(height: cameraHitSize)
        } else if !vm.longExposureMode {
            if vm.nightCapsuleVisible {
                // Over the tall picture the capsules need a darker backing.
                let fill = tall ? Color.cameraSurface : Color(white: 0.16)
                Group {
                    if nightMenu {
                        NightChoiceRow(vm: vm, fill: fill) {
                            withAnimation(.easeOut(duration: 0.16)) { nightMenu = false }
                        }
                    } else {
                        HStack(spacing: 8) {
                            stockName(pill: tall, paired: fill)
                            NightPill(vm: vm, fill: fill) {
                                UISelectionFeedbackGenerator().selectionChanged()
                                stockTrayOpen = false
                                withAnimation(.easeOut(duration: 0.16)) { nightMenu = true }
                            }
                        }
                        .frame(maxWidth: .infinity)
                        // What the stock is, for a moment after a change: under the row, taking no room.
                        .overlay(alignment: .bottom) { stockAbout.offset(y: 8).allowsHitTesting(false) }
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: cameraHitSize)
                .swipeDownToClose { if nightMenu { withAnimation(.easeOut(duration: 0.16)) { nightMenu = false } } }
                .accessibilityAction(.escape) { nightMenu = false }
            } else {
                stockName(pill: tall)
            }
        } else {
            // Over the tall picture the capsules need a darker backing.
            let fill = tall ? Color.cameraSurface : Color(white: 0.16)
            let locked = vm.isMerging || vm.switchingLens
            Group {
                switch longMenu {
                case nil:
                    HStack(spacing: 8) {
                        stockName(pill: tall, paired: fill)
                        LongExposurePill(vm: vm, fill: fill, open: toggleLongMenu)
                    }
                    .frame(maxWidth: .infinity)
                    // What the stock is, for a moment after a change: under the row, taking no room.
                    .overlay(alignment: .bottom) { stockAbout.offset(y: 8).allowsHitTesting(false) }
                case .presets:
                    LongExposurePresetRow(vm: vm, fill: fill) {
                        withAnimation(.easeOut(duration: 0.16)) { longMenu = .durations }
                    }
                    .disabled(locked)
                    .opacity(locked ? 0.5 : 1)
                case .durations:
                    LongExposureDurationRow(vm: vm, fill: fill, back: {
                        withAnimation(.easeOut(duration: 0.16)) { longMenu = .presets }
                    }, picked: closeLongMenu)
                    .disabled(locked)
                    .opacity(locked ? 0.5 : 1)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: cameraHitSize)
            .swipeDownToClose(closeLongMenu)
            .accessibilityAction(.escape, closeLongMenu)
        }
    }

    /** Sideways: the card left of the LONG capsule (right of it when the columns have changed sides). */
    private func longCard(beside anchor: Anchor<CGRect>, mirrored: Bool) -> some View {
        GeometryReader { geo in
            let capsule = geo[anchor]
            let size = LongExposureCard.size
            let x = mirrored ? capsule.maxX + 8 + size.width / 2 : capsule.minX - 8 - size.width / 2
            let y = min(max(capsule.midY, size.height / 2 + 8), geo.size.height - size.height / 2 - 8)
            LongExposureCard(vm: vm, close: closeLongMenu)
                .swipeDownToClose(closeLongMenu)
                .position(x: x, y: y)
        }
        .opacity(1 - vm.idleStage.dim)
        .transition(.opacity)
    }

    /** Flash and Burst merge (or the status in its place) at the left; RAW and Settings at the right; the info readout at the centre. */
    private func topBar(narrow: Bool, width: CGFloat, onPicture: Bool) -> some View {
        ZStack {
            HStack(spacing: 0) {
                if let series {
                    SeriesTimer(run: series).padding(.leading, 8)
                    Spacer(minLength: 0)
                } else {
                    flashButton
                    mergeSlot(onPicture: onPicture)
                    Spacer(minLength: 0)
                    rawButton(inBar: true)
                    settingsButton
                }
            }
            .font(.title3)
            // Two buttons on each side, so the text stays centred and clear of them. Three values and the ✕ fit between
            // them in 44 pt targets; a held EV is one more, which on all but the widest phones needs tighter ones.
            readout(infoState, narrow: narrow,
                    tight: width < Self.centredHeldWidth && (infoState.evHeld || vm.recordingSeconds != nil)
                        || rawMarkRoom > 0 && infoState.held)
                .padding(.leading, width < Self.centredHeldWidth && infoState.held && !mergeSlotUsed
                    ? cameraHitSize : 2 * cameraHitSize + stackCountRoom + (infoState.held ? 0 : rawMarkRoom))
                .padding(.trailing, 2 * cameraHitSize + stackCountRoom + rawMarkRoom)
        }
        // The buttons' 44 pt boxes already stand clear of the edges.
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    /** The readout and chip rules for what is on screen now. */
    private var infoState: InfoReadout {
        // Everything is held during a series, and nothing can be let go: no yellow, no ✕, no chips.
        if vm.seriesRunning {
            return InfoReadout(focusLocked: false, tracking: false, aeLocked: false, manualExposure: false, whiteBalanceHeld: false, exposureEv: 0)
        }
        return InfoReadout(
            focusLocked: vm.focusLocked, tracking: vm.tracking, aeLocked: vm.aeLock.isShown,
            manualExposure: vm.manualExposure != nil, whiteBalanceHeld: vm.whiteBalanceShownLocked,
            exposureEv: vm.settings.exposureEv)
    }

    /** The RAW series under way: only its own controls are on screen then. */
    private var series: IntervalRecorder.Run? { vm.interval.run }

    /** The place beside the flash holds something: the merge button or a status. */
    private var mergeSlotUsed: Bool {
        mergeOffered || vm.recordingSeconds != nil || vm.stackProgress != nil || (vm.unsaved > 0 && vm.pending == 0)
    }

    /**
     * Shutter speed, ISO and white balance of the next photo, one line: in the top bar, or over the picture in
     * landscape. A tap on a value opens the manual panel at it. Held values are yellow, with a ✕ that goes back to auto.
     * It is always on screen, photo and video. `tight`: a narrow bar with more than usual in it, so the targets give up
     * their minimum width and the text shrinks. While frames stack it gives way to the count: the three values alone,
     * without the EV and the ✕, and tight.
     */
    private func readout(_ info: InfoReadout, narrow: Bool, tight: Bool = false) -> some View {
        // The camera's exposure and white balance aren't published: read a few times a second, as the panel does.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let values = vm.manualReadout()
            // Video's shutter is an angle, as in the panel.
            let shutter = values.exposure.map { exposure in
                vm.videoMode ? ShutterAngle.label(vm.manualExposure?.angle
                    ?? ShutterAngle.angle(ns: exposure.exposureNs, fps: vm.videoFps))
                    : Self.formatShutter(exposure.exposureNs)
            } ?? "—"
            let iso = values.exposure.map { "ISO \($0.iso)" } ?? "ISO —"
            let kelvin = values.kelvin.map(InfoReadout.kelvinText) ?? "—"
            let stacking = vm.stackProgress != nil
            // Video always says its EV: it is what a swipe on the picture changes there.
            let ev = !stacking && (info.evHeld || vm.videoMode) ? evLabel : nil
            let exposureColor = info.exposureHeld ? NoticeColors.lock : Color.white
            // Video's auto ISO under a held shutter is not held.
            let autoIso = vm.manualExposure?.autoIso == true
            let isoColor = autoIso ? Color.white : exposureColor
            let wbColor = info.whiteBalanceHeld ? NoticeColors.lock : Color.white
            let font = Font.system(size: narrow ? 11 : 12).monospacedDigit()
            let shutterSpoken = "\(tr("Shutter speed")) \(shutter)"
            let exposureState = info.exposureHeld ? tr("Locked") : tr("Auto")
            let wbState = info.whiteBalanceHeld ? tr("Locked") : tr("Auto")
            let width = tight || stacking ? nil : Optional(cameraHitSize)
            HStack(spacing: 0) {
                if let ev {
                    readoutValue(ev + " ·", info.evHeld ? NoticeColors.lock : .white, font, "\(tr("Exposure")) \(ev)",
                                 info.evHeld ? tr("Set by hand") : tr("Auto"), width) {
                        openPanel(.ev)
                    }
                }
                readoutValue(shutter + " ·", exposureColor, font, shutterSpoken, exposureState, width) { openPanel(.shutter) }
                readoutValue(iso + " ·", isoColor, font, iso, autoIso ? tr("Auto") : exposureState, width) { openPanel(.iso) }
                readoutValue(kelvin, wbColor, font, "\(tr("White balance")) \(kelvin)", wbState, width) { openPanel(.wb) }
                if info.held, !stacking { releaseButton(font, width: tight ? 28 : cameraHitSize) }
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!vm.seriesRunning)
        }
    }

    /** The Exposure setting as the readout and the chip write it: "+⅔ EV". */
    private var evLabel: String { Self.formatExposure(vm.settings.exposureEv) + " EV" }

    /** One value of the top bar's readout, in a 44 pt target. */
    private func readoutValue(_ text: String, _ color: Color, _ font: Font, _ spoken: String, _ state: String,
                              _ width: CGFloat?, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Text(text)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 2)
                .frame(minWidth: width, minHeight: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Without the separator VoiceOver reads.
        .accessibilityLabel(spoken)
        .accessibilityValue(state)
        .accessibilityHint(tr("Opens the manual controls"))
    }

    /** The readout's ✕: every held value back to auto. */
    private func releaseButton(_ font: Font, width: CGFloat = cameraHitSize) -> some View {
        Button(action: vm.releaseHeldValues) {
            Text(verbatim: "✕")
                .font(font)
                .foregroundStyle(NoticeColors.lock)
                .frame(width: width, height: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("Goes back to auto"))
    }

    /** The manual panel from the readout, at `control`; the same value tapped again closes it. The stock tray gives way. */
    private func openPanel(_ control: ManualControl) {
        UISelectionFeedbackGenerator().selectionChanged()
        if panelShown && control == manual {
            closePanel()
            return
        }
        manual = control
        withAnimation(.easeOut(duration: 0.16)) { stockTrayOpen = false }
        panelOpen = true
    }

    private func closePanel() {
        guard panelOpen else { return }
        withAnimation(.easeOut(duration: 0.18)) { panelOpen = false }
    }

    /** A press and hold at [at] of the picture's [size]: focus and exposure lock there. */
    private func lockAt(_ at: CGPoint, in size: CGSize) {
        vm.lockFocusAndExposure(at.x / size.width, at.y / size.height)
        lockPulse = LockPulse(at: at)
    }

    /** A tap on the picture puts the manual panel away and focuses there. */
    private func tapPicture(_ x: CGFloat, _ y: CGFloat) {
        closePanel()
        tapFocus(Double(x), Double(y))
    }

    /** The recording's timer: red dot, m:ss. On the picture the time is white: red digits can't be read there. */
    private func recordingTimer(_ seconds: Int, onPicture: Bool = false) -> some View {
        let time = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return Group {
            if onPicture {
                HStack(spacing: 4) {
                    Text("●")
                    Text(time).foregroundStyle(.white)
                }
                .accessibilityElement(children: .ignore)
            } else {
                Text("● " + time)
            }
        }
            .font(.caption.monospacedDigit().weight(.semibold))
            // As text the red is the lighter one: the critical red is under 4.5:1 on dark grey.
            .foregroundStyle(onPicture ? NoticeColors.critical : RawBoyColors.danger)
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Recording %s seconds", seconds))
    }

    /**
     The one place beside the flash, laid out as wide as a button, so nothing in the bar moves: the merge button, or
     while recording the timer. While frames stack, its layers beat beside the count ("5/13"), from the first frame to
     the end of the merge; `countBelow` is landscape's narrow column, where the count sits under the layers. Saving
     shows on the gallery button, not here. White: amber in the photo modes is the shutter's.
     */
    @ViewBuilder private func mergeSlot(onPicture: Bool = false, countBelow: Bool = false) -> some View {
        Group {
            if let seconds = vm.recordingSeconds {
                if onPicture {
                    // The landscape timer's backing, tighter: the slot is only a button wide.
                    recordingTimer(seconds, onPicture: true)
                        .fixedSize()
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Color.cameraSurface).frame(height: 24))
                } else {
                    recordingTimer(seconds)
                }
            } else if mergeOffered || vm.stackProgress != nil {
                Group {
                    if mergeOffered {
                        mergeButton
                    } else if let progress = vm.stackProgress {
                        // LONG stacks its own frames: the same layers, with no button.
                        MergeLayersIcon(struck: false, merging: true)
                            .foregroundStyle(.white)
                            .accessibilityElement()
                            .accessibilityLabel(mergingSpoken(progress))
                    }
                }
                .frame(width: cameraHitSize, height: cameraHitSize)
                // Over the slot's edge, not in its layout: the count comes and goes and nothing else moves.
                .overlay(alignment: countBelow ? .top : .leading) {
                    if let progress = vm.stackProgress {
                        // Below the layers the count hangs from its top: LONG's two lines grow away from the icon.
                        stackCount(progress, centred: countBelow)
                            .offset(x: countBelow ? 0 : Self.stackCountStart, y: countBelow ? cameraHitSize - 8 : 0)
                    }
                }
            } else if vm.unsaved > 0, vm.pending == 0 {
                // Photos refused some files (no access, no space): they are kept on the phone, one tap saves them again.
                Button(action: vm.retryUnsaved) {
                    VStack(spacing: 0) {
                        Image(systemName: "arrow.clockwise")
                        Text("\(vm.unsaved)").font(.caption2.monospacedDigit())
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(RawBoyColors.danger)
                    .barHitArea()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("%s unsaved · Retry", vm.unsaved))
                .accessibilityHint(tr("Saves the kept photos to Photos again"))
            } else {
                Color.clear
            }
        }
        .frame(width: cameraHitSize, height: cameraHitSize)
    }

    /** Where the count starts from the slot's leading edge (just past the layers). */
    private static let stackCountStart: CGFloat = 38
    /** The room the count takes, fixed for the whole stack so that no digit moves anything: LONG counts in hundreds. */
    private static func stackCountWidth(_ total: Int) -> CGFloat { total < 100 ? 36 : 52 }
    /** What the readout gives up on each side while the count shows, so that it stays centred and clear of it. */
    private var stackCountRoom: CGFloat { vm.stackProgress.map { Self.stackCountWidth($0.total) - 8 } ?? 0 }

    /** The frames in, of the frames planned; LONG, which plans no seconds, adds the time passed under them. */
    private func stackCount(_ progress: StackProgress, centred: Bool) -> some View {
        VStack(alignment: centred ? .center : .leading, spacing: 0) {
            Text(verbatim: "\(progress.captured)/\(progress.total)")
                .font(.caption.monospacedDigit().weight(.semibold))
            if progress.plannedSeconds == nil, progress.elapsedSeconds >= 1 {
                Text(tr("%ss", Int(progress.elapsedSeconds)))
                    .font(.caption2.monospacedDigit())
            }
        }
        .foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.7)
        .frame(width: Self.stackCountWidth(progress.total), alignment: centred ? .center : .leading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func mergingSpoken(_ progress: StackProgress) -> String {
        switch progress.phase {
        case .capturing: tr("Capturing %s of %s frames", progress.captured, progress.total)
        case .stopping: tr("Stopping… %s", progress.counterText)
        default: tr("Merging frames")
        }
    }

    /** Burst merge applies to plain photos: not to video, LONG (its own stack) or DOUBLE. */
    private var mergeOffered: Bool { vm.takesPhotos && !vm.longExposureMode && !vm.doubleExposureMode }

    /**
     Burst merge's icon: a small A on Auto, struck through when Off, neither while Night decides (it merges whatever
     Burst merge says). While frames stack the sheets snap together and open, never struck through, and the A makes
     room for the count.
     */
    private func mergeIcon(merging: Bool) -> some View {
        let mode = vm.settings.burstMode
        let night = vm.nightActive
        return MergeLayersIcon(struck: mode == .off && !night, merging: merging)
            .overlay(alignment: .bottomTrailing) {
                if mode == .auto, !night, !merging {
                    // In the corner the layers leave free, inside the icon's height.
                    Text(verbatim: "A").font(.system(size: 10, weight: .heavy)).offset(x: 5)
                }
            }
            .foregroundStyle(.white)
            .frame(width: cameraHitSize, height: cameraHitSize)
    }

    /**
     Burst merge: a tap steps On, Auto, Off (the choice in Settings), also while photos save, for the next shot. A red
     number counts the photos that Photos refused; press and hold saves them again, as the notice's Retry does.
     */
    @ViewBuilder private var mergeButton: some View {
        let merging = vm.stackProgress != nil
        let unsaved = merging || vm.pending > 0 ? 0 : vm.unsaved
        Group {
            if unsaved > 0 {
                Menu {
                    Button(action: vm.retryUnsaved) {
                        Label(tr("%s unsaved · Retry", unsaved), systemImage: "arrow.clockwise")
                    }
                } label: {
                    mergeIcon(merging: false)
                        .overlay(alignment: .topTrailing) {
                            Text("\(unsaved)")
                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Capsule().fill(NoticeColors.badge))
                                .offset(x: -2, y: 2)
                        }
                        .contentShape(Rectangle())
                } primaryAction: {
                    cycleMerge()
                }
                .menuIndicator(.hidden)
                .accessibilityAction(named: tr("%s unsaved · Retry", unsaved), vm.retryUnsaved)
            } else {
                Button(action: cycleMerge) { mergeIcon(merging: merging).contentShape(Rectangle()) }
                    // Not `disabled`, which would dim the beating layers.
                    .allowsHitTesting(!merging)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(vm.stackProgress.map(mergingSpoken) ?? tr("Burst merge"))
        .accessibilityValue(mergeSpokenState)
        .accessibilityIdentifier("cam.merge")
    }

    /** The merge button's state for VoiceOver: the choice, what it means for the next photo, and what is going on. */
    private var mergeSpokenState: String {
        var spoken = [mergeModeName(vm.settings.burstMode)]
        if let note = vm.mergeNote { spoken.append(note) }
        if vm.pending > 0 {
            spoken.append(tr("Saving %s…", vm.pending))
        } else if vm.unsaved > 0 {
            spoken.append(tr("%s unsaved · Retry", vm.unsaved))
        }
        return spoken.joined(separator: ", ")
    }

    private func mergeModeName(_ mode: BurstMode) -> String {
        switch mode {
        case .off: tr("Off")
        case .auto: tr("Auto")
        case .on: tr("On")
        }
    }

    private func cycleMerge() {
        // VoiceOver still reaches the button while frames stack, when the choice can't change.
        guard !vm.isMerging else { return }
        let mode = vm.settings.burstMode.next
        vm.setBurstMode(mode)
        UISelectionFeedbackGenerator().selectionChanged()
        // The icon says the choice; the note, what it means for the next photo and why.
        let name = "\(tr("Burst merge")): \(mergeModeName(mode))"
        showHint(vm.mergeNote.map { "\(name) · \($0)" } ?? name)
    }

    /** A recording's red is the critical notices' red (the design system's one red). */
    private static let recordRed = NoticeColors.critical

    /** The camera records another format than the chosen one. Before it is up, `recording` says nothing yet. */
    private var rawMismatch: Bool { vm.status == .ready && vm.recording != vm.settings.rawFormat }

    /**
     * RAW on = white, off = struck through and dim; "RAW JXL" when the next photo's DNG will be compressed. A tap turns
     * RAW on or off; touch and hold opens the choice of compression (RawMenu). Not in video mode: its place stays, so
     * Settings doesn't move. `inBar`: in the top bar the longer mark reaches left, clear of the gear.
     */
    @ViewBuilder private func rawButton(inBar: Bool) -> some View {
        if vm.intervalOn {
            // The format is beside the interval and the length (IntervalSetup).
            Color.clear.frame(width: cameraHitSize, height: cameraHitSize)
        } else if !vm.videoMode {
            let toggle = { vm.setKeepDng(!vm.settings.keepDng) }
            let compressed = vm.nextShotCompressesRaw
            // Typed values: written inline, these made CI's Xcode 26 give up type-checking the label.
            let keep: Bool = vm.settings.keepDng
            let proRawInstead: Bool = rawMismatch && vm.recording == .proRaw
            let title: String = (proRawInstead ? "ProRAW" : "RAW") + (compressed ? " JXL" : "")
            let tint: Color = rawMismatch && keep ? NoticeColors.warning : Color.white
            let trailing: Bool = compressed && inBar
            let textWidth: CGFloat? = compressed ? 58 : nil
            let textAlignment: Alignment = inBar ? .trailing : .center
            let boxAlignment: Alignment = trailing ? .trailing : .center
            let spoken: String = rawSpoken(compressed: compressed)
            Group {
                // Orange where the format being recorded isn't the chosen one (the lens has no ProRAW, or no Bayer RAW),
                // whichever way round. Off records none, so it is only dim.
                // The merge button and the shutter's badge say when the next shot merges frames.
                Text(title)
                    .strikethrough(!keep)
                    .font(.caption.bold())
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .foregroundStyle(tint.opacity(keep ? 1 : 0.45))
                    // The longer mark reaches past the button's box; the box stays, so nothing moves.
                    .frame(width: textWidth, alignment: textAlignment)
                    .padding(.trailing, trailing ? 9 : 0)
                    .frame(width: cameraHitSize, height: cameraHitSize, alignment: boxAlignment)
                    .contentShape(Rectangle())
            }
            // Exclusive: a hold must not also switch RAW when the finger lifts.
            .gesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in openRawMenu() }
                .exclusively(before: TapGesture().onEnded { toggle() }))
            .anchorPreference(key: RawButtonPlace.self, value: .bounds) { $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(tr("Keep RAW (DNG)"))
            .accessibilityValue(spoken)
            .accessibilityAction { toggle() }
            .accessibilityActions {
                if rawMenuAvailable { Button(tr("RAW compression")) { openRawMenu() } }
            }
            .accessibilityIdentifier("cam.raw")
        } else {
            Color.clear.frame(width: cameraHitSize, height: cameraHitSize)
        }
    }

    /** The RAW button's state for VoiceOver. */
    private func rawSpoken(compressed: Bool) -> String {
        var spoken: String = vm.settings.keepDng ? tr("On") : tr("Off")
        if rawMismatch { spoken += vm.recording == .proRaw ? ", ProRAW" : ", RAW" }
        if compressed { spoken += ", JPEG XL" }
        return spoken
    }

    /** Not while merging or recording, and not in LONG or DOUBLE (their raws are compressed too, as the setting says). */
    private var rawMenuAvailable: Bool {
        !vm.isMerging && vm.recordingSeconds == nil && !vm.longExposureMode && !vm.doubleExposureMode
    }

    /**
     * What the readout gives up for "RAW JXL", as for the stack's count: on each side, so it stays centred, but with
     * values held only on the mark's side, or the values were squeezed.
     */
    private var rawMarkRoom: CGFloat { vm.nextShotCompressesRaw ? 20 : 0 }

    private func openRawMenu() {
        guard rawMenuAvailable else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        closePanel()
        withAnimation(.easeOut(duration: 0.16)) {
            stockTrayOpen = false
            fxOpen = false
            longMenu = nil
            rawMenu = true
        }
    }

    private func closeRawMenu() {
        guard rawMenu else { return }
        withAnimation(.easeOut(duration: 0.16)) { rawMenu = false }
    }

    /** The RAW button's menu: under it, upright; beside it in landscape's column. Anywhere else closes it. */
    private func rawMenuLayer(_ place: Anchor<CGRect>) -> some View {
        GeometryReader { geo in
            let button = geo[place]
            let upright = geo.size.height > geo.size.width
            let right = button.midX > geo.size.width / 2
            let width = RawMenu.width
            let x = upright ? geo.size.width - 8 - width : right ? button.minX - 8 - width : button.maxX + 8
            let y = upright ? button.maxY : max(8, min(button.minY, geo.size.height - 160))
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { closeRawMenu() }
                    .accessibilityHidden(true)
                RawMenu(vm: vm, close: closeRawMenu)
                    .offset(x: x, y: y)
            }
        }
        .transition(.opacity)
    }

    @ViewBuilder private var flashButton: some View {
        // DOUBLE's shots are Bayer frames without the flash.
        if vm.takesPhotos && !vm.doubleExposureMode && vm.flashAvailable {
            Button(action: vm.toggleFlash) {
                Image(systemName: vm.settings.flash == .on ? "bolt.fill" : "bolt.slash")
                    .barHitArea()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(vm.settings.flash == .on ? tr("Flash on") : tr("Flash off"))
        } else {
            Color.clear.frame(width: cameraHitSize, height: cameraHitSize)
        }
    }

    private var settingsButton: some View {
        Button { showSettings = true } label: { Image(systemName: "gearshape").barHitArea() }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Settings"))
            .accessibilityIdentifier("cam.settings")
    }

    /**
     * The tracking frame between the tracker's answers (~15 a second): a spring keeps its speed when the next place
     * comes, where a timed animation would start again from rest each time and move in steps.
     */
    private static let trackGlide = Animation.interactiveSpring(response: 0.18, dampingFraction: 1)

    /** Where the focus mark stands: the followed object's frame, else 72 points around the point. */
    private func focusMark(_ p: CGPoint, _ picture: CGSize) -> CGRect {
        let centre = CGPoint(x: p.x * picture.width, y: p.y * picture.height)
        func around(_ c: CGPoint) -> CGRect { CGRect(x: c.x - 36, y: c.y - 36, width: 72, height: 72) }
        guard vm.tracking, vm.dragPoint == nil, let mark = vm.trackMark else { return around(centre) }
        // The followed thing's middle (beside the place on it that is focused), as the zoomed picture shows it.
        let zoom = CGFloat(vm.digitalZoom)
        func shown(_ v: CGFloat) -> CGFloat { 0.5 + (v - 0.5) * max(1, zoom) }
        let middle = CGPoint(x: shown(mark.centre.x) * picture.width, y: shown(mark.centre.y) * picture.height)
        guard let size = mark.size else {
            return around(CGPoint(x: min(max(middle.x, 0), picture.width), y: min(max(middle.y, 0), picture.height)))
        }
        return SubjectPick.frame(size: size, zoom: zoom, centre: middle, picture: picture)
    }

    /** A tap that places (or re-places) the focus point. */
    private func tapFocus(_ x: Double, _ y: Double) {
        // Not between the frames of a multi-frame capture: a new point refocuses and re-meters them.
        guard !vm.isMerging else { return }
        // A tap ends a press and hold's lock: its square goes with it.
        lockPulse = nil
        lastFocusTap = Date()
        lastFocusPoint = CGPoint(x: x, y: y)
        vm.focusAt(x, y)
    }

    /**
     * Where the focus ring centred at `centre` (points; a followed subject's frame) can be grabbed: a finger held for a moment and then moved drags the point (with a
     * loupe) and focuses there on release; one that moves at once is the viewfinder's own drag (exposure, film), so a
     * swipe may start on the ring; a tap focuses at the tap as anywhere else, and a second tap right after the one that
     * placed the ring tracks the subject (no `count: 2` gesture: that would hold every single tap back). It sits above the viewfinder's own
     * gestures, which get nothing from a touch here, so the drag is passed on by hand.
     */
    private func focusHandle(_ centre: CGPoint, _ size: CGSize, turns: Int) -> some View {
        Color.clear
            .frame(width: Self.focusHandleSize, height: Self.focusHandleSize)
            .contentShape(Circle())
            .gesture(SpatialTapGesture(coordinateSpace: .named(Self.viewfinderSpace)).onEnded { tap in
                if Date().timeIntervalSince(lastFocusTap) <= Self.doubleTapSeconds {
                    // The stamp stays: a third quick tap must not drop the tracking just started.
                    lastFocusTap = Date()
                    vm.trackFocusPoint()
                } else {
                    tapPicture(tap.location.x / size.width, tap.location.y / size.height)
                }
            })
            .simultaneousGesture(
                // From the touch itself: `time` of the first change is when the finger landed.
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.viewfinderSpace))
                    .updating($ringHeld) { _, active, _ in active = true }
                    .onChanged { drag in
                        var touch = ringTouch ?? RingTouch(start: drag.time)
                        if touch.focuses == nil, hypot(drag.translation.width, drag.translation.height) >= Self.ringMoveDistance {
                            touch.focuses = drag.time.timeIntervalSince(touch.start) >= Self.ringHoldSeconds
                        }
                        if ringTouch?.focuses != touch.focuses || ringTouch == nil { ringTouch = touch }
                        switch touch.focuses {
                        case true?:
                            // From where the point was, not where the finger landed on the ring.
                            guard let start = dragStart ?? vm.focusPoint else { return }
                            if dragStart == nil { dragStart = start }
                            let point = CGPoint(x: start.x + drag.translation.width / size.width,
                                                y: start.y + drag.translation.height / size.height)
                            vm.dragFocus(point.x, point.y, loupe: Self.loupe(at: point, in: size))
                        case false?:
                            swipeChanged(drag.translation, turns: turns)
                        case nil:
                            break
                        }
                    }
                    .onEnded { drag in
                        if ringTouch?.focuses == false {
                            swipeEnded(drag.translation, turns: turns)
                        } else {
                            dragStart = nil
                            vm.endDragFocus()
                        }
                        ringTouch = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(tr("Focus point"))
            .accessibilityIdentifier("cam.focusring")
            .accessibilityValue(vm.subjectName.map { tr($0) } ?? "")
            // The default activation is the tap: with double-tap tracking on it is the second tap (tracks the subject);
            // off, it is the plain tap (focuses again at the point).
            .accessibilityAction {
                if vm.settings.doubleTapTracking {
                    vm.trackFocusPoint()
                } else if let p = vm.focusPoint {
                    tapFocus(p.x, p.y)
                }
            }
            .accessibilityActions {
                if !vm.tracking, vm.settings.doubleTapTracking {
                    Button(tr("Track subject")) { vm.trackFocusPoint() }
                }
            }
            .position(centre)
    }

    /** A touch on the focus ring: when it landed, and what it turned out to be (nil until it moves). */
    private struct RingTouch {
        let start: Date
        var focuses: Bool?
    }

    /**
     * The loupe for a drag at `p` (normalised) of a viewfinder of `size`: a square loupeGap above the point (under the
     * finger otherwise), or below it near the top, kept inside the view.
     */
    private static func loupe(at p: CGPoint, in size: CGSize) -> ViewfinderRenderer.Loupe? {
        guard size.width > 0, size.height > 0 else { return nil }
        let s = min(loupeSize, size.width, size.height)
        let above = p.y * size.height - loupeGap - s / 2
        let cy = above >= s / 2 ? above : p.y * size.height + loupeGap + s / 2
        let cx = min(max(p.x * size.width, s / 2), size.width - s / 2)
        return ViewfinderRenderer.Loupe(
            x: Float(p.x), y: Float(p.y), centerX: Float(cx / size.width),
            centerY: Float(min(max(cy, s / 2), size.height - s / 2) / size.height), size: Float(s / size.width),
            zoom: loupeZoom)
    }

    // Viewfinder, at the raw's aspect ratio, in whatever height the controls leave.
    /**
     The viewfinder's top centre, on one row with the eye and the histogram (centres 30 pt under its top): the one lock
     chip (InfoReadout.chip), a yellow pill that a tap releases. Notices are not up here: they sit above the lens
     buttons (`bottomStack`).
     */
    @ViewBuilder private func topStack(landscape: Bool) -> some View {
        ZStack(alignment: .top) {
            if !stockTrayOpen, let chip = infoState.chip {
                lockPill(chip)
                    // The 44 pt box around the 26 pt pill.
                    // Sideways, under the readout.
                    .padding(.top, landscape ? Self.chipTopSideways : Self.rowCenter - cameraHitSize / 2)
                    // Clear of the histogram's side, and as much on the eye's so it stays centred.
                    .padding(.horizontal, Self.histogramWidth + Self.rowInset + 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func lockPill(_ chip: InfoReadout.Chip) -> some View {
        let text: String
        let label: String
        switch chip {
        case .tracking: (text, label) = (tr("TRACKING  ✕"), tr("Stop tracking"))
        case .aeAfLock: (text, label) = (tr("AE/AF LOCK  ✕"), tr("Unlock focus and exposure"))
        case .afLock: (text, label) = (tr("AF LOCK  ✕"), tr("Unlock focus"))
        }
        return LockPill(text) {
            // The pill appears at the top centre after a tap: a double-tap there must still track.
            let quick = Date().timeIntervalSince(lastFocusTap) <= Self.doubleTapSeconds
            if case .afLock = chip, quick {
                lastFocusTap = Date()
                vm.trackFocusPoint()
            } else if case .tracking = chip, quick {
                // The second tap of a double-tap, on the pill that the first one's tracking just put there: it means
                // to track, not to stop.
                lastFocusTap = Date()
            } else {
                vm.release(chip)
            }
        }.accessibilityLabel(label).accessibilityIdentifier("cam.lockchip")
    }

    /** The histogram at the top right of the viewfinder. */
    @ViewBuilder private func infoWidget(landscape: Bool, narrow: Bool) -> some View {
        let width = narrow ? Self.narrowHistogramWidth : Self.histogramWidth
        if vm.settings.showHistogram, series == nil {
            HistogramLayer(state: vm.histogramState)
                // The levels sit inside the widget's rounded corners.
                .frame(width: width - 12, height: 28)
                .frame(width: width, height: 36)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
                // Upright in video, a row lower: the stabilization button has the corner.
                .padding(.top, landscape ? Self.sidewaysInset
                    : Self.rowCenter - 18 + (stabilizationShown ? cameraHitSize : 0))
                .padding(.trailing, landscape ? Self.sidewaysInset : Self.rowInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    /** Free space and what it holds, under the histogram, in video and timelapse (design page 22). */
    @ViewBuilder private func freeSpaceWidget(landscape: Bool) -> some View {
        if vm.videoMode, vm.status == .ready, !vm.compare {
            let top = landscape ? Self.sidewaysInset : Self.rowCenter - 18 + (stabilizationShown ? cameraHitSize : 0)
            FreeSpaceWidget(timelapse: vm.timelapseMode, elapsed: vm.recordingSeconds, bitrate: vm.settings.videoQuality.bitrate)
                .padding(.top, top + (vm.settings.showHistogram ? 36 + 6 : 4))
                .padding(.trailing, landscape ? Self.sidewaysInset : Self.rowInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        } else if series != nil, vm.status == .ready, !vm.compare {
            SeriesSpaceWidget(interval: vm.interval)
                .padding(.top, landscape ? Self.sidewaysInset : Self.rowCenter - 18)
                .padding(.trailing, landscape ? Self.sidewaysInset : Self.rowInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    /** Interval's own things over the picture: smooth exposure under the eye, and the menu of formats. */
    @ViewBuilder private func intervalTop(landscape: Bool, mirrored: Bool) -> some View {
        if vm.intervalOn, !stockTrayOpen {
            if !vm.seriesRunning {
                SmoothExposureSwitch(vm: vm, interval: vm.interval)
                    .padding(.top, 58)
                    .padding(.leading, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if formatMenu {
                // Anywhere else closes it, and does nothing more.
                Color.black.opacity(0.35).contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.16)) { formatMenu = false } }
                    .accessibilityHidden(true)
                SeriesFormatMenu(vm: vm, interval: vm.interval, close: { withAnimation(.easeOut(duration: 0.16)) { formatMenu = false } },
                                 pickDrive: { drivePicker = true })
                    // Upright right over its button; sideways there is no room above it.
                    .padding(landscape ? 8 : 12)
                    .padding(.bottom, landscape ? 0 : setupHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: landscape ? (mirrored ? .topTrailing : .topLeading) : .bottomTrailing)
                    .transition(.opacity)
            }
        }
    }

    /**
     Sideways, at the top centre of the picture: the readout in its pill, and left of it the recording's timer (the
     column with the merge button's place is hidden while recording).
     */
    private func readoutPill(narrow: Bool) -> some View {
        readout(infoState, narrow: narrow)
            .padding(.horizontal, 10)
            .background(Capsule().fill(Color.black.opacity(0.6)).frame(height: 24))
            // Empty when not recording. Not under an `if`: the alignment guide is lost through one.
            .overlay(alignment: .leading) {
                Group {
                    if let seconds = vm.recordingSeconds {
                        // The readout's own backing: red text straight on a bright picture can't be read.
                        recordingTimer(seconds, onPicture: true)
                            .padding(.horizontal, 10)
                            .background(Capsule().fill(Color.cameraSurface).frame(height: 24))
                    }
                }
                    .fixedSize()
                    .alignmentGuide(.leading) { $0[.trailing] + 8 }
            }
            // The 44 pt targets around the pill's centre line, 24 pt under the top.
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /** Widest notice card in the viewfinder. */
    private static let noticeMaxWidth: CGFloat = 328

    /** Sideways: the histogram's distance from the picture's corner, and the lock chip's from its top (under the pill). */
    private static let sidewaysInset: CGFloat = 8
    private static let chipTopSideways: CGFloat = 34
    /** The top row on the viewfinder (eye, chip, histogram): its centre under the top, and the sides' inset. */
    private static let rowCenter: CGFloat = 30
    private static let rowInset: CGFloat = 12
    private static let histogramWidth: CGFloat = 80
    private static let narrowHistogramWidth: CGFloat = 72
    /** Screens under these widths, upright or sideways (iPhone SE), get the narrow histogram and the smaller readout. */
    private static let narrowWidth: CGFloat = 390
    private static let narrowLandscapeWidth: CGFloat = 700
    /** From this width the readout with its ✕ fits centred between two buttons' width on each side. */
    private static let centredHeldWidth: CGFloat = 430

    /** The manual panel is on screen: opened, and neither the stock tray nor the FX panel is over its place. */
    private var panelShown: Bool { panelOpen && !stockTrayOpen && !fxShown }

    /** The FX button (or chip) is offered: switched on in Settings, in photo mode, and not while recording. */
    /** The quick DR switch: photo only, not while recording, and not on a lens that shoots JPEG only (DR is bypassed there). */
    private var drQuickShown: Bool { vm.takesPhotos && vm.recordingSeconds == nil && !vm.isJpegOnly }

    /** The double exposure's chip: photo only, not while recording, and not on a lens that shoots JPEG only (no raw to blend). */
    private var doubleChipShown: Bool { vm.takesPhotos && vm.recordingSeconds == nil && !vm.isJpegOnly }

    /**
     * Tap = DR off, or back to the last mode it was on (Auto the first time); hold = the four choices, in step with the
     * manual panel's DR chips (both read `settings.highlightProtection`).
     */
    private var drQuickPill: some View {
        let setting = vm.settings.highlightProtection
        let on = setting != .off
        let resolved: String = {
            if setting == .auto { return vm.drAutoLevel > 0 ? "+\(vm.drAutoLevel)ᴬ" : HighlightProtection.auto.shortLabel }
            return setting.shortLabel
        }()
        return Menu {
            ForEach(HighlightProtection.panelOrder, id: \.self) { option in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    vm.setHighlightProtection(option)
                } label: {
                    if option == setting { Label(option.shortLabel, systemImage: "checkmark") } else { Text(option.shortLabel) }
                }
            }
        } label: {
            Text("DR \(resolved)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(on ? NoticeColors.lock : Color(white: 0.6))
                .padding(.horizontal, 12)
                .frame(minWidth: 96, minHeight: 44)
                .background(Capsule().fill(Color.black.opacity(0.65)))
                .contentShape(Capsule())
        } primaryAction: {
            UISelectionFeedbackGenerator().selectionChanged()
            vm.toggleHighlightProtection()
        }
        .buttonStyle(.plain)
        .hapticOnHold()
        .accessibilityLabel("\(tr("Highlight protection")) \(setting.spokenLabel(resolvedEv: vm.drAutoEv))")
        .accessibilityHint(tr("Double tap to switch DR off or on. Hold for more choices"))
        .accessibilityIdentifier("cam.drquick")
    }

    private var fxAvailable: Bool { vm.settings.showEffectsButton && vm.takesPhotos && vm.recordingSeconds == nil }

    /** The FX panel is on screen. */
    private var fxShown: Bool { fxOpen && fxAvailable }

    /**
     The viewfinder's bottom, bottom up: the manual panel or the stock tray, the film's name (landscape), the zoom or lens
     buttons, the QR code's bar, and the notices (critical, warning, info; at most two cards, `noticeMaxWidth` wide at
     most). Stacked, so a card never covers the buttons and rises when something below it grows. `bottomInset` is the home
     indicator's, where the picture runs under it.
     */
    private func bottomStack(landscape: Bool, bottomInset: CGFloat) -> some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            SeriesNotices().padding(.horizontal, 16)
            NoticeStack(notices: $vm.notices, maxWidth: Self.noticeMaxWidth, dismissLabel: tr("Dismiss"))
                .padding(.horizontal, 16)
            // Notices stay bright over the dimmed screen; what follows dims with it.
            Group {
            if let series {
                SeriesProgress(run: series, free: vm.interval.free)
                    .padding(.bottom, max(16, bottomInset))
            } else if stockTrayOpen {
                if vm.recordingSeconds == nil {
                    stockTray.padding(.bottom, bottomInset)
                        .swipeDownToClose { withAnimation(.easeOut(duration: 0.16)) { stockTrayOpen = false } }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else if fxShown {
                VStack(spacing: 8) {
                    effectsPanel
                        // Sideways the settings scroll vertically: the Done button closes there.
                        .modifier(FxSwipe(on: !landscape) { withAnimation(.easeOut(duration: 0.16)) { fxOpen = false } })
                        .frame(maxWidth: landscape ? Self.panelWidthSideways : .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: landscape ? 12 : 0))
                    if landscape { sidewaysChips }
                }
                .padding(.bottom, landscape ? 8 : bottomInset)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                if let code = vm.qrCode {
                    QrBar(code: code, onOpen: { vm.openQr(code) }, onDismiss: vm.dismissQr)
                        .padding(.horizontal, 16)
                }
                let panel = panelOpen
                VStack(spacing: 8) {
                    Group {
                    if vm.settings.zoomMode == .zoom && (vm.zoomPresets.count > 1 || vm.displayZoom > 1.05) {
                        ZoomSelector(presets: vm.zoomPresets, displayZoom: vm.displayZoom, onSelect: { preset in
                            UISelectionFeedbackGenerator().selectionChanged()
                            closeLongMenu()
                            vm.selectZoomPreset(preset)
                        })
                        .padding(.bottom, panel || landscape ? 0 : 16)
                    } else if vm.settings.zoomMode == .lensSwitch && vm.lenses.count > 1 {
                        LensSelector(labels: vm.lenses.map(\.label), selected: vm.settings.lens, onSelect: vm.selectLens)
                            .disabled(vm.recordingSeconds != nil)
                            .padding(.bottom, panel || landscape ? 0 : 16)
                    } else {
                        // One lens only (the selfie camera): no selector, but the pills below still need the selector's
                        // row, or they sit lower and clip at the bottom.
                        Color.clear.frame(height: drQuickShown || (doubleChipShown && !landscape)
                                          ? 52 + (panel || landscape ? 0 : 16) : 8)
                    }
                    }
                    .frame(maxWidth: .infinity)
                    // The quick DR switch sits level with the lens row, on its left (design page 32).
                    .overlay(alignment: .leading) {
                        if drQuickShown { drQuickPill.padding(.leading, 16).padding(.bottom, panel || landscape ? 0 : 16) }
                    }
                    // The double exposure's chip mirrors it on the right (landscape: it is in the chip row).
                    .overlay(alignment: .trailing) {
                        if doubleChipShown && !landscape {
                            DoubleExposureChip(vm: vm).padding(.trailing, 16).padding(.bottom, panel ? 0 : 16)
                        }
                    }
                    if panel {
                        ManualPanel(vm: vm, selected: $manual)
                            // A tap between the values must not reach the viewfinder and move the focus.
                            .contentShape(Rectangle())
                            .onTapGesture {}
                            // A swipe down on the panel puts it away; over the picture it stays EV's.
                            .swipeDownToClose(closePanel)
                            .frame(maxWidth: landscape ? Self.panelWidthSideways : .infinity)
                            // Sideways the panel lies on the picture; beside it the picture still takes taps
                            // and swipes.
                            .padding(.top, landscape ? 8 : 0)
                            .padding(.bottom, landscape ? max(bottomInset - 5, 0) : 0)
                            // Narrow screens: the panel stays clear of the stabilization button at the corner.
                            .padding(.horizontal, landscape && stabilizationShown ? Self.stabilizationColumn : 0)
                            .frame(maxWidth: .infinity)
                    } else {
                        if vm.intervalOn { IntervalSetup(vm: vm, interval: vm.interval, formats: $formatMenu.animation(.easeOut(duration: 0.16)))
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { setupHeight = $0 }
                        }
                        if landscape {
                            sidewaysChips
                            if vm.timelapseMode, vm.recordingSeconds == nil { IntervalSwitch(vm: vm) }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, panel && !landscape ? 8 : 0)
                .padding(.bottom, landscape && !panel ? 8 : 0)
            }
            }
            .opacity(1 - vm.idleStage.dim)
        }
    }

    /**
     Landscape's film, B&W and FX chips, under the lenses (they were the side column's buttons). Their place stays while
     recording and comparing, so the lenses don't move; recording hides the FX chip (it hides the panel too).
     */
    private var sidewaysChips: some View {
        HStack(spacing: 8) {
            ScreenChip(title: vm.settings.look.name, systemImage: "film", selected: stockTrayOpen, action: toggleStockTray)
                .accessibilityLabel(tr("Look"))
                .accessibilityValue(vm.settings.look.name)
                .accessibilityIdentifier("cam.film")
                // No stock name button sideways: VoiceOver steps the stocks here.
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: stepStock(1)
                    case .decrement: stepStock(-1)
                    @unknown default: break
                    }
                }
            if !Edition.monoLooks.isEmpty {
                // The new stock is announced as after a swipe, as the portrait button does.
                ScreenChip(title: tr("B&W"), selected: vm.settings.monoMode) {
                    changeStock(slide: 0) { vm.setMono(!vm.settings.monoMode); return true }
                }
                .accessibilityLabel(tr("Black and white"))
                .accessibilityValue(vm.settings.monoMode ? tr("On") : tr("Off"))
                .accessibilityIdentifier("cam.mono")
            }
            if fxAvailable {
                ScreenChip(title: FxText.chip(halation: vm.settings.extremeHalation, leak: vm.settings.randomLightLeak, frame: vm.settings.photoFrame),
                           selected: fxShown, action: toggleFx)
                    .accessibilityLabel(tr("Film effects"))
                    .accessibilityValue(FxText.value(halation: vm.settings.extremeHalation, leak: vm.settings.randomLightLeak, frame: vm.settings.photoFrame))
                    .accessibilityIdentifier("cam.fx")
            }
            if doubleChipShown { DoubleExposureChip(vm: vm, compact: true) }
        }
        .padding(.horizontal, 16)
        .frame(height: 24)
        .hidden(when: vm.compare || vm.recordingSeconds != nil)
    }

    /** The FX panel's content, over the picture's foot in both orientations. */
    private var effectsPanel: some View {
        EffectsPanel(
            halation: vm.settings.extremeHalation,
            leak: vm.settings.randomLightLeak,
            rate: vm.settings.randomLightLeakRate,
            shortSides: vm.settings.shortSideSprockets,
            frame: vm.settings.photoFrame,
            onHalation: vm.setExtremeHalation,
            onLeak: vm.setRandomLightLeak,
            onRate: vm.setRandomLightLeakRate,
            onShortSides: vm.setShortSideSprockets,
            onFrame: vm.tapPhotoFrame,
            onClose: { withAnimation(.easeOut(duration: 0.16)) { fxOpen = false } }
        )
    }

    // Film mode lists the film stocks; B&W mode only the mono stocks (Film on or not) and has Filter where Warmth is.
    private var stockTray: some View {
        // Non-blocking: keeps the upper viewfinder live while auditioning stocks.
        StockTray(
            looks: vm.settings.activeLooks,
            selected: vm.settings.look,
            onSelect: pickStock,
            onClose: {
                withAnimation(.easeOut(duration: 0.16)) { stockTrayOpen = false }
            },
            film: vm.settings.film,
            onFilm: { on in changeList { vm.setFilm(on) } },
            mono: Edition.monoLooks.isEmpty ? nil : vm.settings.monoMode,
            onMono: { on in changeList { vm.setMono(on) } },
            filter: vm.settings.filter,
            onFilter: vm.setFilter,
            warmth: vm.settings.warmth,
            onWarmth: vm.setWarmth
        )
    }

    /**
     The picture with its gestures, focus ring and level, in the slot the layout gives it; what lies over the viewfinder is
     `overlays`, placed on its own. `tall`: it runs on under the buttons (upright video).
     */
    private func picture(turns: Int, tall: Bool) -> some View {
        ZStack {
            Color.black
            ZStack {
                Color(white: 0.04)
                // The picture, taps, focus ring and loupe in the upright picture's coordinates, turned with it.
                Turned(turns: turns) {
                    ZStack {
                        // Asleep, the last frame stays.
                        Viewfinder(renderer: vm.renderer,
                                   paused: showSettings || showGallery || vm.interrupted || vm.idleStage == .asleep)
                        // Photos: shade what the chosen photo shape (1:1, 16:9...) crops off the saved JPEG.
                        if !vm.videoMode && vm.settings.frameAspect != .full {
                            FrameShade(aspect: vm.settings.frameAspect)
                        }
                        // DOUBLE: the held first shot is blended into the picture itself (ViewfinderRenderer.heldFrame).
                        GeometryReader { geo in
                          ZStack(alignment: .topLeading) {
                            Color.clear.contentShape(Rectangle())
                                // Press and hold: focus and exposure lock there. A tap dismisses the stock tray if open, else locks focus there.
                                .gesture(
                                    LongPressGesture(minimumDuration: 0.5, maximumDistance: 12)
                                        .onEnded { _ in
                                            guard !stockTrayOpen, !fxShown, !longMenuOpen, pinchBaseZoom == nil else {
                                                closeLongMenu()
                                                return
                                            }
                                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                            if let at = pressAt {
                                                lockAt(at, in: geo.size)
                                            } else {
                                                pressPending = Date()
                                            }
                                        }
                                        .exclusively(before: SpatialTapGesture().onEnded { tap in
                                            if stockTrayOpen || fxShown || longMenuOpen {
                                                withAnimation(.easeOut(duration: 0.16)) {
                                                    stockTrayOpen = false
                                                    fxOpen = false
                                                    longMenu = nil
                                                }
                                            } else if FocusTap.isSecond(
                                                sinceLast: Date().timeIntervalSince(lastFocusTap),
                                                last: CGPoint(x: lastFocusPoint.x * geo.size.width,
                                                              y: lastFocusPoint.y * geo.size.height),
                                                tap: tap.location, radius: Self.focusHandleSize / 2) {
                                                // Too quick for the ring to be there yet: it lands here.
                                                lastFocusTap = Date()
                                                vm.trackFocusPoint()
                                            } else {
                                                tapPicture(tap.location.x / geo.size.width, tap.location.y / geo.size.height)
                                            }
                                        })
                                )
                                // Where the finger went down: the long press itself reports no location. The system may tell
                                // it only after the long press has fired (a finger held quite still), so either can come first.
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 0)
                                        .updating($pressAt) { touch, at, _ in at = touch.startLocation }
                                        .onChanged { touch in
                                            guard let since = pressPending else { return }
                                            pressPending = nil
                                            // Not a press left over from a touch that never told where it was.
                                            if Date().timeIntervalSince(since) < 1 { lockAt(touch.startLocation, in: geo.size) }
                                        }
                                )
                                // A drag: sideways steps the active mode's stocks/looks, up and down the
                                // exposure (the shutter while set by hand). Directions are as on the screen.
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: ViewfinderSwipe.lockDistance)
                                        .updating($dragging) { _, active, _ in active = true }
                                        // A second finger stays out of a swipe that started on the focus ring.
                                        .onChanged { if ringTouch?.focuses != false { swipeChanged($0.translation, turns: turns) } }
                                        .onEnded { if ringTouch?.focuses != false { swipeEnded($0.translation, turns: turns) } }
                                )
                            // While the ring is dragged it shows there, with a loupe; it focuses on release. Only this
                            // part observes the ring's state, which a followed subject moves ~15 times a second.
                            Observing(vm.ring) { ring in
                            if let p = vm.dragPoint ?? ring.point {
                                // The controller's focus state isn't published: the ring looks at it ten times a second
                                // while a point is set, instead of riding on the view model's other updates.
                                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                                    let state = vm.controller.frames
                                    ZStack {
                                        let mark = focusMark(p, geo.size)
                                        FocusRing(scanning: vm.dragPoint == nil && state.focusing,
                                                  box: CGFloat(state.focusBox) * min(geo.size.width, geo.size.height),
                                                  tracking: vm.dragPoint == nil && vm.tracking,
                                                  searching: vm.dragPoint == nil && vm.searching,
                                                  frame: mark.size)
                                            .position(x: mark.midX, y: mark.midY)
                                            // Glides after a followed subject; a tap or a drag jumps.
                                            .animation(vm.tracking && vm.dragPoint == nil ? Self.trackGlide : nil,
                                                       value: mark)
                                            // One marker at a time: the press and hold's square stands in for it.
                                            .opacity(lockPulse == nil || vm.dragPoint != nil ? 1 : 0)
                                        ZStack {
                                            if let name = vm.subjectLabel, vm.tracking, vm.dragPoint == nil {
                                                SubjectName(tr(name))
                                                    .onGeometryChange(for: CGSize.self) { $0.size } action: {
                                                        labelSize = $0
                                                    }
                                                    .rotationEffect(.degrees(Double(-turns) * 90))
                                                    .position(SubjectPick.labelPosition(mark, picture: geo.size,
                                                                                        turns: turns,
                                                                                        label: labelSize))
                                                    .transition(.opacity)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: vm.subjectLabel)
                                        .animation(vm.tracking ? Self.trackGlide : nil, value: mark)
                                        .allowsHitTesting(false)
                                        // Read as the focus point's value.
                                        .accessibilityHidden(true)
                                        if vm.dragPoint != nil, let l = Self.loupe(at: p, in: geo.size) {
                                            let side = CGFloat(l.size) * geo.size.width
                                            LoupeFrame(box: CGFloat(state.focusBox) * min(geo.size.width, geo.size.height) * CGFloat(l.zoom))
                                                .frame(width: side, height: side)
                                                .position(x: CGFloat(l.centerX) * geo.size.width, y: CGFloat(l.centerY) * geo.size.height)
                                        }
                                    }
                                }
                                // On the brackets' middle, where a followed subject's frame is drawn.
                                if !stockTrayOpen && !fxShown && !longMenuOpen {
                                    let mark = focusMark(p, geo.size)
                                    focusHandle(CGPoint(x: mark.midX, y: mark.midY), geo.size, turns: turns)
                                }
                            }
                            }
                            if let pulse = lockPulse {
                                LockSquare()
                                    .id(pulse.id)
                                    .position(pulse.at)
                                    .task(id: pulse.id) {
                                        try? await Task.sleep(nanoseconds: LockSquare.lifetime)
                                        if !Task.isCancelled { lockPulse = nil }
                                    }
                            }
                          }
                          // Two-finger pinch: continuous multi-lens zoom when Zoom mode is active. On the picture and
                          // the focus ring together, so a finger may land on the ring.
                          .simultaneousGesture(
                              MagnifyGesture()
                                  .onChanged { value in
                                      lastPinch = Date()
                                      closeLongMenu()
                                      if swipe?.axis != nil { cancelSwipe() }
                                      guard vm.settings.zoomMode == .zoom, !stockTrayOpen else { return }
                                      if vm.compare { vm.setCompare(false) }
                                      let base = pinchBaseZoom ?? vm.displayZoom
                                      if pinchBaseZoom == nil { pinchBaseZoom = base }
                                      vm.setZoom(base * Float(value.magnification), commitLensSwitch: false)
                                  }
                                  .onEnded { value in
                                      lastPinch = Date()
                                      guard vm.settings.zoomMode == .zoom, let base = pinchBaseZoom else {
                                          pinchBaseZoom = nil
                                          return
                                      }
                                      pinchBaseZoom = nil
                                      vm.setZoom(base * Float(value.magnification), commitLensSwitch: true)
                                  }
                          )
                        }
                        .coordinateSpace(.named(Self.viewfinderSpace))
                        if vm.settings.showLevel { LevelLayer(state: vm.levelState) }
                    }
                }
                if vm.settings.showGrid { GridOverlay(aspect: vm.videoMode ? .full : vm.settings.frameAspect) }
            }
            // The buttons over a tall picture's foot stay readable.
            .overlay(alignment: .bottom) {
                if tall {
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.footShadeHeight)
                        .allowsHitTesting(false)
                }
            }
            .overlay(Color.black.opacity(vm.idleStage.dim).allowsHitTesting(false))
            .overlay(Color.black.opacity(blink).allowsHitTesting(false))
            .aspectRatio(turns % 2 == 1 ? 1 / vm.aspect : vm.aspect, contentMode: .fit)
        }
        .onChange(of: dragging) { _, active in
            if !active && ringTouch?.focuses != false { finishSwipe() }
        }
        .onChange(of: ringHeld) { _, active in
            if !active {
                // Cancelled by the system (a normal end has already cleared `ringTouch`): the drag must not stay up.
                if ringTouch?.focuses == true { vm.endDragFocus() }
                ringTouch = nil
                dragStart = nil
                finishSwipe()
            }
        }
    }

    /**
     What lies over the viewfinder: the eye, histogram, lock chip and ruler, the camera's state, and the bottom stack. In
     portrait the zone keeps its place whatever the picture is (design page 18); in landscape it is the picture between
     the columns. Its empty parts pass touches on to the picture.
     */
    private func overlays(landscape: Bool, mirrored: Bool, narrow: Bool, bottomInset: CGFloat) -> some View {
        ZStack {
            switch vm.status {
            case .needsPermission:
                Button(tr("Allow camera")) { vm.openSettingsApp() }.buttonStyle(.borderedProminent)
            case .opening:
                ProgressView()
            case .failed:
                // The critical card above the lenses says why; red here would be a second error style.
                Text(tr("Camera unavailable")).foregroundStyle(.white.opacity(0.7))
            case .ready:
                EmptyView()
            }
            Group {
                // Top left: press and hold for the auto develop without the look.
                if !stockTrayOpen {
                    Image(systemName: "eye")
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.4)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 3600, maximumDistance: 60, perform: {},
                                            onPressingChanged: { vm.setCompare($0) })
                        .accessibilityLabel(tr("Without look"))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { vm.setCompare(!vm.compare) }
                        .padding([.top, .leading], 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if vm.tripod {
                        Text(tr("Tripod"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: 68, height: 24)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            // Beside the eye in Interval, whose own switch is under it.
                            .padding(.top, vm.intervalOn ? 18 : 56)
                            .padding(.leading, vm.intervalOn ? 58 : 8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .allowsHitTesting(false)
                    }
                }
                infoWidget(landscape: landscape, narrow: narrow)
                freeSpaceWidget(landscape: landscape)
                if landscape { readoutPill(narrow: narrow) }
                topStack(landscape: landscape)
                if let hint {
                    HintPill(text: hint)
                        // Under the top row (eye, lock chip, histogram), or under the readout sideways.
                        .padding(.top, landscape ? 66 : Self.rulerTop)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .transition(.opacity)
                }
                rulerLayer(landscape: landscape, mirrored: mirrored, bottomInset: bottomInset)
            }
            .opacity(1 - vm.idleStage.dim)
            if vm.idleStage == .asleep {
                Text(tr("Tap to continue"))
                    .font(.system(size: 17, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("cam.tapToContinue")
            }
            bottomStack(landscape: landscape, bottomInset: bottomInset)
            intervalTop(landscape: landscape, mirrored: mirrored)
                .opacity(1 - vm.idleStage.dim)
            // Over the bottom stack: sideways it stands at the foot, and stays when the columns hide in a recording.
            // Not under the tray sideways, where the tray takes the whole foot.
            if !(landscape && stockTrayOpen) {
                Group {
                    if stabilizationShown { stabilizationButton(landscape: landscape, mirrored: mirrored) }
                    stabilizationPillView(landscape: landscape)
                }
                .opacity(1 - vm.idleStage.dim)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Stabilization button

    /** Video mode on a lens that can stabilize. */
    private var stabilizationShown: Bool { vm.videoMode && vm.stabilizationAvailable }

    /**
     * Settings › Video stabilization on the viewfinder, one tap: top right upright, under the gear; sideways at the
     * foot, left, or right when the island is there. A take keeps its framing, so it is off while recording.
     */
    private func stabilizationButton(landscape: Bool, mirrored: Bool) -> some View {
        let on = vm.settings.videoStabilization
        let recording = vm.recordingSeconds != nil
        let corner: Alignment = !landscape ? .topTrailing : mirrored ? .bottomTrailing : .bottomLeading
        return Button(action: toggleStabilization) {
            StabilizationGlyph(on: on)
                .frame(width: 36, height: 36)
                .background(Circle().fill(on ? Color.white : Color.black.opacity(0.4)))
                // Dimmed as one picture: layer by layer the glyph would fade into the white circle.
                .compositingGroup()
                .opacity(recording ? 0.4 : 1)
                .barHitArea()
        }
        // Not `.plain`: it dims a disabled label again, on top of the 40%.
        .buttonStyle(UndimmedButtonStyle())
        .disabled(recording)
        .accessibilityLabel(tr("Stabilization"))
        .accessibilityValue(on ? tr("Turned on") : tr("Turned off"))
        .accessibilityIdentifier("cam.stabilization")
        .padding(.horizontal, 8)
        .padding(.top, landscape ? 0 : 8)
        .padding(.bottom, landscape ? Self.stabilizationBottomSideways : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: corner)
    }

    private func toggleStabilization() {
        let on = !vm.settings.videoStabilization
        vm.setVideoStabilization(on)
        UISelectionFeedbackGenerator().selectionChanged()
        stabilizationPillTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { stabilizationPill = on }
        stabilizationPillTask = Task {
            try? await Task.sleep(nanoseconds: Self.stockHudDurationNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { stabilizationPill = nil }
        }
    }

    /** What the tap did, under the lock chip's row. VoiceOver reads the button's value instead. */
    @ViewBuilder private func stabilizationPillView(landscape: Bool) -> some View {
        if let on = stabilizationPill, vm.videoMode {
            Text(on ? tr("Stabilization: on") : tr("Stabilization: off"))
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Color.black.opacity(0.65), in: Capsule())
                // Between the histogram and as much on the other side, as the lock chip.
                .padding(.horizontal, Self.histogramWidth + Self.rowInset + 4)
                .padding(.top, landscape ? Self.pillTopSideways : Self.pillTop)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    /** The pill's top, under the lock chip: upright and sideways. */
    private static let pillTop: CGFloat = 58
    private static let pillTopSideways: CGFloat = 72
    /**
     Sideways: the button's 44 pt box over the foot, just above the gear's level and under the B&W button, which hangs
     over the picture's edge from 68 pt up; and the width it keeps at its side.
     */
    private static let stabilizationBottomSideways: CGFloat = 20
    private static let stabilizationColumn: CGFloat = 52

    /** The swipe's ruler at the right edge: from under the histogram down the zone. Its mark
     * is at the middle of that. */
    @ViewBuilder private func rulerLayer(landscape: Bool, mirrored: Bool, bottomInset: CGFloat) -> some View {
        if let ruler {
            // A GeometryReader takes what the zone offers: a fixed height alone would hold the zone at the size it had.
            // Upright, under the histogram, which video moves a row down; sideways with the island on the right,
            // above the stabilization button.
            let top = Self.rulerTop
                + (!landscape && stabilizationShown && vm.settings.showHistogram ? cameraHitSize : 0)
            let button = landscape && mirrored && stabilizationShown
                ? Self.stabilizationBottomSideways + cameraHitSize + 4 : 0
            GeometryReader { geo in
                SwipeRuler(value: ruler, text: rulerText(ruler), label: { rulerLabel(ruler.kind, $0) })
                    .frame(height: rulerSpan(zone: geo.size.height, top: top, bottomInset: bottomInset, button: button))
                    .padding(.top, top)
                    .padding(.trailing, Self.rowInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    /** The ruler's height in the zone. Over the manual panel it stops above the panel. */
    private func rulerSpan(zone: CGFloat, top: CGFloat, bottomInset: CGFloat, button: CGFloat) -> CGFloat {
        // Above the home indicator sideways (`bottomInset`) and a `button` under it, and never past the zone, even where
        // the minimum doesn't fit.
        let foot = max(bottomInset, button)
        let room = max(0, zone - top - foot)  // the zone may be 0 on a first layout pass
        let panel = panelShown ? max(Self.rulerBottomOverPanel - (foot - bottomInset), 0) : 0
        return min(max(Self.rulerMinHeight, room - panel), room)
    }

    /** The whole stop written beside a long tick. */
    private func rulerLabel(_ kind: SwipeValue.Kind, _ index: Int) -> String {
        switch kind {
        case .ev: return InfoReadout.evText(thirds: index)
        case .shutter: return Self.formatShutter(ManualExposure.shutterStopsNs[index])
        }
    }

    private func rulerText(_ value: SwipeValue) -> String {
        switch value.kind {
        case .ev: return InfoReadout.evText(thirds: value.index) + " EV"
        case .shutter: return Self.formatShutter(vm.manualExposure?.exposureNs ?? ManualExposure.shutterStopsNs[value.index])
        }
    }

    /** The ruler's place under the top row. The lens buttons are in the middle, clear of the right edge. */
    private static let rulerTop: CGFloat = 56
    private static let rulerBottomOverPanel: CGFloat = 176
    /** The manual panel's width, and the foot shade's height under the buttons (the design's numbers). */
    private static let panelWidthSideways: CGFloat = 430
    private static let footShadeHeight: CGFloat = 220
    private static let rulerMinHeight: CGFloat = 120

    /** The B&W switch beside the shutter (portrait; sideways it is a chip under the lenses). Steps aside while the stock tray is open and while recording. */
    @ViewBuilder private var monoButton: some View {
        if !Edition.monoLooks.isEmpty {
            // The new stock is announced under the picture as after a swipe (as Android's toggleMono): no list shows it.
            MonoToggle(on: vm.settings.monoMode) { on in
                changeStock(slide: 0) { vm.setMono(on); return true }
            }
                .accessibilityIdentifier("cam.mono")
                .hidden(when: stockTrayOpen || vm.recordingSeconds != nil)
        }
    }

    /** Look, B&W | shutter | FX, adjust, and under them last photo | PHOTO VIDEO | camera flip. */
    @ViewBuilder private var bottomControls: some View {
        if let series {
            VStack(spacing: 14) {
                SeriesStopButton(vm: vm, run: series, size: 76, narrow: false)
                SeriesDarkNote(at: vm.interval.darkAt).frame(height: 30)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            readyControls
        }
    }

    private var readyControls: some View {
        VStack(spacing: 8) {
            if vm.timelapseMode { IntervalSwitch(vm: vm).hidden(when: vm.recordingSeconds != nil || stockTrayOpen) }
            HStack(spacing: 0) {
                // Both sides take the same width, so the shutter stays in the middle; B&W sits between it and the film.
                HStack(spacing: 0) {
                    lookButton
                    Spacer(minLength: 0)
                    monoButton
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
                shutterButton
                HStack(spacing: 0) {
                    // Mirrors the film and B&W pair: FX between the shutter and the sliders. Its place stays in video.
                    Spacer(minLength: 0)
                    fxButton
                    Spacer(minLength: 0)
                    adjustButton
                }
                .frame(maxWidth: .infinity)
            }
            HStack {
                lastPhoto
                // The scrolling strip takes all the room between the gallery and the flip button.
                modeSwitch(vertical: false)
                switchButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        // Swiping sideways on the shutter area switches too: left for video, right back to photo.
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { drag in
            if abs(drag.translation.width) > 2 * abs(drag.translation.height) {
                swipeMode(toTheLeft: drag.translation.width < 0)
            }
        })
    }

    private func toggleStockTray() {
        withAnimation(.easeOut(duration: 0.18)) {
            stockTrayOpen.toggle()
            if stockTrayOpen { fxOpen = false }
        }
    }

    /** Opens or closes the FX panel; opening it takes the stock tray's place. */
    private func toggleFx() {
        withAnimation(.easeOut(duration: 0.18)) {
            fxOpen = !fxShown
            if fxOpen { stockTrayOpen = false }
        }
    }

    /** Portrait's FX button: its place stays while the screen is in video mode, the button itself doesn't. */
    @ViewBuilder private var fxButton: some View {
        if vm.settings.showEffectsButton {
            FxButton(halation: vm.settings.extremeHalation, leak: vm.settings.randomLightLeak,
                     frame: vm.settings.photoFrame, open: fxShown, action: toggleFx)
                .accessibilityIdentifier("cam.fx")
                .hidden(when: !vm.takesPhotos || vm.recordingSeconds != nil)
        }
    }

    /** Just stepped: the name is white, with what the stock is under it for a moment. */
    private var stockFresh: Bool { stockHudVisible && !vm.compare }

    private var stockAbout: some View {
        let look = vm.settings.look
        let about = ([tr(Looks.categoryLabel(look))] + [look.note.map { tr($0) }].compactMap { $0 })
            .joined(separator: " · ")
        return Text(about)
            .font(.caption)
            .foregroundStyle(.white.opacity(0.72))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 16)
            // The text is swapped at once, only its showing and going fade.
            .transaction(value: look.id) { $0.animation = nil }
            .opacity(stockFresh ? 1 : 0)
            .accessibilityHidden(true)
    }

    /**
     * The loaded stock or look: a tap opens the tray; VoiceOver steps it up and down. `paired`: a capsule of that
     * fill, only as wide as the name, beside Long Exposure's; a long name is cut short there.
     */
    private func stockName(pill: Bool, paired: Color? = nil) -> some View {
        let look = vm.settings.look
        let fresh = stockFresh
        let names = ZStack {
            let slide = reduceMotion ? 0 : stockSlide
            if let old = oldStockName {
                stockNameText(old, fresh: fresh, pill: pill, paired: paired != nil)
                    .modifier(NameMotion(progress: nameProgress, incoming: false, slide: slide))
            }
            stockNameText(look.name, fresh: fresh, pill: pill, paired: paired != nil)
                .modifier(NameMotion(progress: nameProgress, incoming: true, slide: slide))
        }
        return Button(action: toggleStockTray) {
            Group {
                if let paired {
                    names
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(paired)
                        .clipShape(Capsule())
                        .frame(minWidth: cameraHitSize, minHeight: cameraHitSize)
                } else {
                    VStack(spacing: 2) {
                        names.clipped()
                        // Its line is always there, so nothing moves when it comes and goes.
                        stockAbout
                    }
                    .frame(maxWidth: .infinity, minHeight: cameraHitSize)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vm.recordingSeconds != nil || vm.isMerging)
        .accessibilityLabel(tr("Film stock"))
        .accessibilityValue(([vm.settings.look.name] + (vm.settings.photoFrame == .none ? [] : [tr(vm.settings.photoFrame.label)]))
            .joined(separator: ", "))
        .accessibilityIdentifier("cam.stock")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepStock(1)
            case .decrement: stepStock(-1)
            @unknown default: break
            }
        }
    }

    /** The film's name, and while a frame is on " · its name" in a text of its own, so the slide moves the name alone as before. */
    private func stockNameText(_ name: String, fresh: Bool, pill: Bool, paired: Bool) -> some View {
        HStack(spacing: 0) {
            Text(name).lineLimit(1).minimumScaleFactor(0.8)
            if vm.settings.photoFrame != .none {
                Text(" · " + tr(vm.settings.photoFrame.label)).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
            .font(.subheadline.weight(fresh ? .semibold : .regular))
            .foregroundStyle(.white.opacity(fresh ? 1 : paired ? 0.85 : 0.65))
            .padding(.horizontal, paired ? 0 : 16)
            .padding(.vertical, paired ? 0 : 3)
            // Over the picture (upright video) it needs a backing; paired, the capsule around it is one.
            .background(Capsule().fill(Color.black.opacity(pill && !paired ? 0.5 : 0)))
            .frame(maxWidth: paired ? nil : .infinity)
    }

    private var lookButton: some View {
        Button(action: toggleStockTray) {
            Image(systemName: "film").font(.title2)
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vm.recordingSeconds != nil)
        .opacity(vm.recordingSeconds != nil ? 0.4 : 1)
        .accessibilityLabel(tr("Look"))
        .accessibilityValue(vm.settings.look.name)
        // Landscape has no stock name button: VoiceOver steps the stocks here.
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepStock(1)
            case .decrement: stepStock(-1)
            @unknown default: break
            }
        }
    }

    /** Opens and closes the manual panel (yellow while it is open); over the stock tray or the FX panel it swaps that for it. */
    private var adjustButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                if stockTrayOpen || fxShown {
                    stockTrayOpen = false
                    fxOpen = false
                    panelOpen = true
                } else {
                    panelOpen.toggle()
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.title2)
                .foregroundStyle(panelShown ? NoticeColors.lock : .white)
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("Manual controls"))
        .accessibilityValue(panelShown ? tr("On") : tr("Off"))
        .accessibilityIdentifier("cam.manual")
    }

    /** What VoiceOver says of the gallery button besides its name. */
    private var lastPhotoState: String {
        var parts: [String] = []
        if savingShown { parts.append(tr("Saving %s…", vm.pending)) }
        if vm.compressingSeries { parts.append(tr("Compressing RAW")) }
        if vm.settings.onlyInRawBoy { parts.append(tr("Only in RawBoy")) }
        return parts.joined(separator: ", ")
    }

    private var lastPhoto: some View {
        ZStack {
            if let shot = vm.lastShot {
                Button {
                    // A timelapse lies in the grid, not among the photos the viewer pages through.
                    if vm.lastShotIsTimelapse { galleryFilter = .all }
                    vm.gallery.refresh()
                    showGallery = true
                } label: {
                    Image(uiImage: shot).resizable().scaledToFill()
                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                        // The fill spills past the square: the clip doesn't clip touches.
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cam.gallery")
                .accessibilityLabel(tr("Gallery"))
                .accessibilityValue(lastPhotoState)
            } else {
                Color.clear
            }
            if vm.settings.onlyInRawBoy {
                // Where the next shot goes, before it is taken: also with no photo here yet.
                Image(systemName: InAppMark.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if savingShown || vm.compressingSeries {
                // Over the picture it has, dimmed: the new one isn't in its file yet, or a series is being compressed.
                RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.5)).allowsHitTesting(false)
                ProgressView().controlSize(.small).tint(.white).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(width: 56, height: 56)
        .disabled(savingShown)
        .task(id: vm.savingPhoto) { await showSaving(vm.savingPhoto) }
    }

    /**
     * The gallery button waits only for a save that takes long: a quick one never flashes it. Once shown it stays a
     * moment, so it can't blink. A new save before it goes keeps it.
     */
    private func showSaving(_ saving: Bool) async {
        guard saving != savingShown else { return }
        try? await Task.sleep(for: .seconds(saving ? 1 : 0.4))
        if !Task.isCancelled { savingShown = saving }
    }

    /**
     * The shutter's badge, only for a merged shot: how long its frames take together ("0.5s"), then the seconds left
     * while they are taken. The number of frames where the seconds aren't known (no exposure yet, a long exposure).
     */
    private func shutterBadge(progress: StackProgress?, ready: Bool) -> String? {
        func seconds(_ s: Double) -> String { tr("%ss", CaptureDuration.formatSeconds(s)) }
        if let progress {
            guard progress.canStopEarly else { return nil }
            return progress.remainingSeconds.map(seconds) ?? "\(progress.captured)/\(progress.total)"
        }
        guard vm.takesPhotos, ready, let n = vm.plannedBurstFrames else { return nil }
        return vm.plannedBurstSeconds().map(seconds) ?? "×\(n)"
    }

    /** What the shutter's badge says, for VoiceOver: the frames and their seconds. */
    private var mergeSpoken: String {
        guard let frames = vm.plannedBurstFrames else { return "" }
        let merges = tr("merges %s", trFrames(frames))
        return vm.plannedBurstSeconds().map { "\(merges), \(tr("%ss", CaptureDuration.formatSeconds($0)))" } ?? merges
    }

    private var shutterButton: some View {
        let ready = vm.status == .ready && !vm.switchingLens
        let progress = vm.stackProgress
        // The series doesn't fit, or the lens lacks its format: grey, and a tap says why.
        let lit = ready && !(vm.intervalOn && (vm.interval.blocked || vm.seriesFormatRefusal != nil))
        let shutterEnabled = ready && (progress == nil || progress?.canStopEarly == true)
        let accessibilityLabelText: String = {
            if let progress {
                return progress.canStopEarly ? tr("Stop capture") : tr("Merging frames")
            }
            if vm.intervalOn { return vm.seriesStarting ? tr("Cancel the start") : tr("Start the series") }
            if vm.videoMode {
                return vm.recordingSeconds != nil ? tr("Stop recording") : tr("Record")
            }
            return tr("Shutter")
        }()
        return Button(action: vm.shutter) {
            Group {
                if vm.videoMode || vm.intervalOn {
                    // Video: a red dot; while recording a red square in the ring.
                    ZStack {
                        Circle().stroke(lit ? Color.white : .gray, lineWidth: 4)
                        if vm.recordingSeconds != nil {
                            RoundedRectangle(cornerRadius: 8).fill(Self.recordRed).padding(24)
                        } else {
                            Circle().fill(lit ? Self.recordRed : .gray).padding(8)
                        }
                    }
                } else if let progress {
                    // Multi-frame capture: radial progress ring; tap again while capturing to stop early & keep frames.
                    ZStack {
                        Circle().stroke(Color.cameraAccent.opacity(0.28), lineWidth: 4)
                        Circle()
                            .trim(from: 0, to: CGFloat(progress.fraction))
                            .stroke(Color.cameraAccent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(reduceMotion ? nil : .linear(duration: 0.15), value: progress.fraction)
                        if progress.canStopEarly {
                            RoundedRectangle(cornerRadius: 8).fill(Color.white).padding(24)
                        } else {
                            ProgressView().tint(.white)
                        }
                    }
                } else if vm.mergeArmed, ready {
                    // The next shot merges frames: an amber ring round the white disc (no text, haptic or sound).
                    ZStack {
                        Circle().fill(Color.white).padding(8)
                        Circle().stroke(Color.cameraAccent, lineWidth: 4)
                    }
                } else {
                    Circle().fill(ready ? Color.white : .gray).padding(8)
                        .overlay(Circle().stroke(ready ? Color.white : .gray, lineWidth: 4))
                }
            }
            .frame(width: 76, height: 76)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            if vm.thermalHot {
                // The phone is hot: the camera holds back (a simpler viewfinder, shots developed later). The same
                // symbol and colour as the heat notice's (orange warning, red critical), so the two read as one.
                Image(systemName: NoticeState.thermal.icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(Circle().fill(vm.thermalCritical ? NoticeColors.critical : NoticeColors.warning))
                    .offset(x: 6, y: -6)
                    .accessibilityLabel(tr("The phone is hot"))
            }
        }
        // The frames' exposure time together, counted down while they are taken. A number, so it isn't colour alone.
        .overlay(alignment: .bottomTrailing) {
            if progress != nil || vm.plannedBurstFrames != nil {
                // The live exposure isn't published: read a few times a second, as the readout does.
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    if let text = shutterBadge(progress: progress, ready: ready) {
                        Text(text)
                            .font(.system(size: 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(Color.black)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 8)
                            .frame(minWidth: 28, minHeight: 28)
                            .background(Capsule().fill(Color.cameraAccent))
                            .overlay(Capsule().stroke(Color.black, lineWidth: 2))
                    }
                }
                .offset(x: 3, y: 12)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .disabled(!shutterEnabled)
        .scaleEffect(shutterScale)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(progress.map { tr("%s of %s frames", $0.captured, $0.total) }
            ?? (ready && vm.takesPhotos ? mergeSpoken : ""))
        .accessibilityIdentifier("cam.shutter")
        .anchorPreference(key: ShutterPlace.self, value: .bounds) { $0 }
    }

    /** A sideways swipe on the shutter area: left goes towards TIMELAPSE (PHOTO, VIDEO, TIMELAPSE), right back to PHOTO. */
    private func swipeMode(toTheLeft: Bool) {
        if toTheLeft {
            if vm.timelapseMode { return }
            if vm.videoMode { vm.setTimelapseMode(true) } else { vm.setVideoMode(true) }
        } else if vm.timelapseMode {
            vm.setVideoMode(true)
        } else {
            vm.setVideoMode(false)
        }
    }

    /** PHOTO / LONG / VIDEO / TIMELAPSE by the shutter: the active side sits in a capsule. Not while recording or merging. */
    private func modeSwitch(vertical: Bool, itemHeight: CGFloat = cameraHitSize) -> some View {
        let locked = vm.recordingSeconds != nil || vm.isMerging
        return Group {
            if vertical {
                VStack(spacing: 0) {
                    modeItem("PHOTO", active: vm.takesPhotos && !vm.longExposureMode, id: "photo", accent: NoticeColors.lock, height: itemHeight) {
                        vm.setVideoMode(false)
                    }
                    // DOUBLE (a PHOTO switch) shows its blend and the held shot's ✕ under PHOTO, as LONG its capsule.
                    if vm.doubleExposureMode { doubleCapsule(height: itemHeight) }
                    if vm.longExposureMode {
                        longCapsule(height: itemHeight)
                    } else {
                        modeItem("LONG", active: false, id: "long", accent: NoticeColors.lock, height: itemHeight) {
                            vm.setLongExposureMode(true)
                        }
                    }
                    modeItem("VIDEO", active: vm.videoMode && !vm.timelapseMode, id: "video", accent: NoticeColors.lock, height: itemHeight) {
                        vm.setVideoMode(true)
                    }
                    modeItem("TIMELAPSE", active: vm.timelapseMode, id: "timelapse", accent: NoticeColors.lock, height: itemHeight) {
                        vm.setTimelapseMode(true)
                    }
                }
            } else {
                // Four names don't fit between the gallery and the flip button: the strip scrolls and the active mode
                // stays in the middle, as the system camera's does.
                let activeId = vm.timelapseMode ? "timelapse" : vm.longExposureMode ? "long" : vm.videoMode ? "video" : "photo"
                GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            modeItem("PHOTO", active: vm.takesPhotos && !vm.longExposureMode, id: "photo") {
                                vm.setVideoMode(false)
                            }.id("photo")
                            modeItem("LONG", active: vm.longExposureMode, id: "long") {
                                vm.setLongExposureMode(true)
                            }.id("long")
                            modeItem("VIDEO", active: vm.videoMode && !vm.timelapseMode, id: "video") {
                                vm.setVideoMode(true)
                            }.id("video")
                            modeItem("TIMELAPSE", active: vm.timelapseMode, id: "timelapse") {
                                vm.setTimelapseMode(true)
                            }.id("timelapse")
                        }
                        // Room at both ends so the first and the last can reach the middle.
                        .padding(.horizontal, max(40, geo.size.width / 2 - 40))
                    }
                    .frame(maxWidth: .infinity)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                                 .init(color: .black, location: 0.93), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                    .onAppear { proxy.scrollTo(activeId, anchor: .center) }
                    .onChange(of: activeId) { _, id in withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) } }
                }
                }
                .frame(height: cameraHitSize)
            }
        }
        .disabled(locked || vm.status != .ready || vm.switchingLens)
        .opacity(locked ? 0.4 : 1)
    }

    private func modeItem(_ title: String, active: Bool, id: String, accent: Color = .white, height: CGFloat = cameraHitSize,
                          action: @escaping () -> Void) -> some View {
        return Button(action: action) {
            Text(tr(title)).font(.caption.weight(.semibold))
                .foregroundStyle(active ? accent : .white.opacity(0.6))
                .padding(.horizontal, 12).padding(.vertical, height < cameraHitSize ? 6 : 8)
                .background(Capsule().fill(active ? Color(white: 0.2) : .clear))
                .frame(minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr(title.capitalized))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("cam.mode.\(id)")
    }

    /** Sideways the chosen LONG says its duration, and a tap opens the card with the presets and durations. */
    private func longCapsule(height: CGFloat) -> some View {
        let preset = vm.settings.longExposurePreset
        let seconds = vm.settings.longExposureDuration
        return Button(action: toggleLongMenu) {
            HStack(spacing: 3) {
                Text("\(tr("LONG")) · \(tr("%ss", seconds))")
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(NoticeColors.lock)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color(white: 0.2)))
            .frame(minWidth: cameraHitSize, minHeight: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: LongCapsuleAnchor.self, value: .bounds) { $0 }
        .accessibilityLabel(tr("Long exposure"))
        .accessibilityValue("\(tr(preset.titleKey)), \(tr("%s seconds", seconds))")
        .accessibilityHint(tr("Opens presets and durations"))
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("cam.mode.long")
    }

    /**
     Sideways, once the double exposure's first shot is held, a capsule under PHOTO says "Mix · 1/2" and a ✕ under it lets
     the first shot go (the chip in the chip row switches the mode on and off).
     */
    @ViewBuilder private func doubleCapsule(height: CGFloat) -> some View {
        let blend = vm.settings.doubleExposureBlend
        if vm.doubleFirstHeld {
            Text("\(tr(blend.titleKey)) · 1/2")
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .font(.caption.weight(.semibold))
                .foregroundStyle(NoticeColors.lock)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(white: 0.2)))
                .frame(minWidth: cameraHitSize, minHeight: height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Double exposure"))
                .accessibilityValue(tr("%s, first shot taken", tr(blend.titleKey)))
                .accessibilityIdentifier("cam.double.blend")
            Button(action: vm.discardDoubleExposure) {
                Image(systemName: "xmark").font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: cameraHitSize, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("Discard the first shot"))
            .accessibilityIdentifier("cam.double.discard")
        }
    }

    private var switchButton: some View {
        Group {
            if vm.frontAvailable {
                Button(action: vm.switchFacing) {
                    Image(systemName: "arrow.triangle.2.circlepath.camera").font(.title2)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Color(white: 0.16)).padding(4))
                }
                .buttonStyle(.plain)
                .disabled(vm.status == .opening || vm.switchingLens || vm.recordingSeconds != nil || vm.isMerging)
                .accessibilityLabel(vm.settings.front ? tr("Back camera") : tr("Selfie camera"))
                .accessibilityIdentifier("cam.switch")
            } else {
                Color.clear
            }
        }
        .frame(width: 56, height: 56)
    }

    /** Landscape's narrow column (the island's side): flash, Burst merge and RAW at the top, the camera flip and Settings at the bottom. Film, B&W and FX are chips under the lenses. */
    private func sideColumn() -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 11) {
                flashButton
                mergeSlot(countBelow: true)
                rawButton(inBar: false)
            }
            Spacer(minLength: 0)
            // In a stack of its own: alone beside the spacer it took the whole column as its accessibility frame (VoiceOver
            // would activate it in the middle of the empty column).
            VStack(spacing: 6) {
                switchButton
                settingsButton
            }
        }
        .font(.title3)
        .padding(.top, 11)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity)
        // While recording only the stop button and the manual controls stay in the columns.
        .hidden(when: vm.recordingSeconds != nil || series != nil)
    }

    /**
     Landscape's shutter column: PHOTO / LONG / VIDEO at the top, the shutter at the middle, under the thumb,
     the adjust button and the last photo at the bottom. `height` is the screen's: a low one draws them closer.
     */
    private func shutterColumn(height: CGFloat) -> some View {
        let roomy = height >= 400
        let recording = vm.recordingSeconds != nil
        // Four names have to end above the shutter (80 pt, at the middle): they stand closer where the screen is low.
        let modeHeight = min(cameraHitSize, ((height / 2 - 40 - (roomy ? 16 : 4)) / 4).rounded(.down))
        return ZStack {
            if let series {
                VStack(spacing: 10) {
                    SeriesTimer(run: series)
                    SeriesStopButton(vm: vm, run: series, size: 72, narrow: true)
                }
            } else {
            shutterButton
            VStack(spacing: 0) {
                // The flip button is in the other column: with it here, three 44 pt modes put VIDEO under the shutter.
                modeSwitch(vertical: true, itemHeight: modeHeight)
                    .hidden(when: recording)
                Spacer(minLength: 0)
                adjustButton
                Color.clear.frame(height: roomy ? 28 : 8).allowsHitTesting(false)
                lastPhoto.hidden(when: recording)
            }
            .padding(.top, roomy ? 16 : 4)
            .padding(.bottom, roomy ? 16 : 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /** The Exposure setting in EV, written as `InfoReadout.evText` does. */
    static func formatExposure(_ ev: Float) -> String {
        InfoReadout.evText(thirds: Int((ev * ExposureProgram.stepsPerEv).rounded()))
    }

    /** A shutter speed as cameras show it: 1/125, 1/4, 0.5", 2". */
    static func formatShutter(_ ns: Int64) -> String {
        let seconds = Double(ns) / 1e9
        if seconds >= 0.4 {
            let rounded = (seconds * 10).rounded() / 10
            return rounded == rounded.rounded() ? "\(Int(rounded))\"" : "\(rounded)\""
        }
        return "1/\(Int((1 / seconds).rounded()))"
    }
}

/** UW · W · T: the selected lens in a filled circle. */
/**
 * A QR code the viewfinder sees, as the system camera shows it: what it holds and what a tap does
 * ("example.com  Open"), with ✕ to hide it until the code leaves the view.
 */
private struct QrBar: View {
    let code: QrPayload
    let onOpen: () -> Void
    let onDismiss: () -> Void

    /** A map code's label is our own word, every other one is the code's content. */
    private var label: String {
        if case .action(_, _, _, "Map", _) = code { return tr(code.label) }
        return code.label
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode").font(.subheadline)
                    if case let .link(_, _, host) = code { LinkHostText(host: LinkHost(host)) }
                    else { Text(label).font(.subheadline).lineLimit(1).truncationMode(.tail) }
                    Text(tr(code.verb)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                        .fixedSize()
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .frame(minHeight: cameraHitSize)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(tr("QR code: %s, %s", label, tr(code.verb)))
            Button(action: onDismiss) {
                Text("✕").font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    .frame(width: 44, height: cameraHitSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(tr("Hide QR code"))
        }
        // Plain: Button Shapes would draw a capsule behind each half.
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        // A capsule at one line; a very long domain makes it taller.
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.black.opacity(0.8)))
        .frame(maxWidth: 360)
    }
}

/** A link's site: the domain always whole, on more lines if it must, and as much of the subdomains as fits before it. */
private struct LinkHostText: View {
    let host: LinkHost

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(host.shortened, id: \.self) { text($0).lineLimit(1) }
            text("").fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
    }

    private func text(_ subdomains: String) -> Text {
        Text(subdomains).foregroundStyle(.white.opacity(0.65)) + Text(host.domain).fontWeight(.semibold)
    }
}

private struct LensSelector: View {
    let labels: [String]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(labels, id: \.self) { label in
                let isSelected = label == selected
                Text(label).font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? .black : .white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(isSelected ? Color(white: 0.82) : .clear))
                    .tapButton(selected: isSelected) { onSelect(label) }
                    .accessibilityLabel(label)
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.cameraSurface))
    }
}

/** Zoom mode preset pills (`0.5`, `1`, `2`, `5`…): the active pill shows the live zoom factor (e.g. `1.7×`). */
private struct ZoomSelector: View {
    let presets: [ZoomPolicy.Preset]
    let displayZoom: Float
    let onSelect: (ZoomPolicy.Preset) -> Void

    var body: some View {
        let activeIdx = ZoomPolicy.activePresetIndex(displayZoom: displayZoom, presets: presets)
        HStack(spacing: 4) {
            ForEach(Array(presets.enumerated()), id: \.offset) { idx, preset in
                let isSelected = idx == activeIdx
                let text = isSelected ? "\(ZoomPolicy.formatFactor(displayZoom))×" : preset.label
                Text(text)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(isSelected ? .black : .white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(isSelected ? Color(white: 0.82) : .clear))
                    .tapButton(selected: isSelected) { onSelect(preset) }
                    .accessibilityLabel(tr("Zoom %s times", isSelected ? ZoomPolicy.formatFactor(displayZoom) : preset.label))
                    .accessibilityIdentifier("cam.zoom.\(preset.label)")
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.cameraSurface))
    }
}

/**
 * The mark on the focus point: a ring with the AF box for a focus lock, yellow corner brackets on a followed subject,
 * the same brackets dimmed and dashed while a lost one is looked for (pulsing unless Reduce Motion is on).
 */
/** One press and hold that locked the exposure: where the finger was. */
private struct LockPulse {
    let id = UUID()
    let at: CGPoint
}

/**
 * The yellow square of a press and hold: it closes in on the finger, blinks three times and fades. Reduce Motion: it
 * only appears and fades.
 */
private struct LockSquare: View {
    /** How long the square is on screen (ns): the whole animation. */
    static let lifetime: UInt64 = 1_800_000_000

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 0

    var body: some View {
        Rectangle()
            .stroke(NoticeColors.lock, lineWidth: 1.5)
            .frame(width: 88, height: 88)
            .scaleEffect(scale)
            .opacity(opacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task { await run() }
    }

    private func run() async {
        if !reduceMotion { scale = 1.5 }
        withAnimation(.easeOut(duration: 0.25)) { scale = 1; opacity = 1 }
        guard await rest(0.3) else { return }
        if !reduceMotion {
            for _ in 0..<3 {
                withAnimation(.easeInOut(duration: 0.14)) { opacity = 0.25; scale = 0.92 }
                guard await rest(0.14) else { return }
                withAnimation(.easeInOut(duration: 0.14)) { opacity = 1; scale = 1 }
                guard await rest(0.14) else { return }
            }
        }
        guard await rest(0.3) else { return }
        withAnimation(.easeIn(duration: 0.3)) { opacity = 0 }
    }

    private func rest(_ seconds: Double) async -> Bool {
        (try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))) != nil
    }
}

private struct FocusRing: View {
    let scanning: Bool
    let box: CGFloat
    let tracking: Bool
    let searching: Bool
    /** The brackets' size: the followed object's, else the ring's. */
    let frame: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    // A followed subject keeps autofocus running: the brackets don't blink with it.
    private var pulsing: Bool { searching ? !reduceMotion : scanning && !tracking }

    var body: some View {
        ZStack {
            if tracking {
                CornerBrackets()
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2.5, dash: searching ? [6, 4] : []))
                    .shadow(color: .black.opacity(0.5), radius: 1)
                    .frame(width: frame.width, height: frame.height)
                    .opacity(searching ? 0.65 : 1)
                    .transition(.scale(scale: 1.25).combined(with: .opacity))
            } else {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 2).frame(width: 72, height: 72)
                    if box < 56 {
                        Rectangle().stroke(Color.white, lineWidth: 1.5).frame(width: box, height: box)
                    } else {
                        Circle().fill(Color.white).frame(width: 6, height: 6)  // AF uses about the ring
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: tracking)
        .opacity(pulsing && pulse ? 0.4 : 1)
        // Pulses only while the camera is focusing or a subject is searched for: a locked ring that animated for ever
        // kept the screen redrawing.
        .animation(pulsing ? .easeInOut(duration: searching ? 0.7 : 0.35).repeatForever() : .default, value: pulse)
        .onChange(of: pulsing, initial: true) { _, pulsing in pulse = pulsing }
        .allowsHitTesting(false)
    }
}

/** The four corners of a square: what a followed subject is framed with. */
private struct CornerBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = min(18, min(rect.width, rect.height) / 4)
        var path = Path()
        for (x, dx) in [(rect.minX, arm), (rect.maxX, -arm)] {
            for (y, dy) in [(rect.minY, arm), (rect.maxY, -arm)] {
                path.move(to: CGPoint(x: x, y: y + dy))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + dx, y: y))
            }
        }
        return path
    }
}

/** The focus loupe's frame (the renderer draws the image inside it), with the AF box magnified at its centre. */
private struct LoupeFrame: View {
    let box: CGFloat

    var body: some View {
        ZStack {
            Rectangle().stroke(Color.white, lineWidth: 2)
            Rectangle().stroke(Color.white, lineWidth: 1).frame(width: box, height: box)
        }
        .allowsHitTesting(false)
    }
}

/** The label as it is, disabled or not: the button dims itself. */
private struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/** The stabilization button's glyph; off, a slash across it (the symbol has no slashed variant). */
private struct StabilizationGlyph: View {
    let on: Bool

    var body: some View {
        Image(systemName: "iphone.radiowaves.left.and.right")
            .font(.system(size: 15, weight: .semibold))
            // Its own rendering greys the phone's screen.
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(on ? Color.black : Color.white)
            .overlay {
                if !on {
                    // A dark edge parts the slash from the glyph's own strokes.
                    Capsule().fill(Color.white).frame(width: 2, height: 25)
                        .padding(.horizontal, 1.5)
                        .background(Color.black.opacity(0.7))
                        .rotationEffect(.degrees(-45))
                }
            }
    }
}

/**
 * Colour / black and white switch: "B&W", filled while B&W mode is on. B&W mode keeps its own stock and filter, and
 * colour mode its look and warmth, so the two can be swapped back and forth. Mirrors Android's MonoToggle.
 */
private struct MonoToggle: View {
    let on: Bool
    var compact = false
    let onChange: (Bool) -> Void

    var body: some View {
        Button { onChange(!on) } label: {
            Text(tr("B&W")).font(.caption.weight(.semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(on ? Color.white : Color(white: 0.16)))
                .frame(width: cameraHitSize, height: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, compact ? -4 : 0)
        .accessibilityLabel(tr("Black and white"))
        .accessibilityValue(on ? tr("On") : tr("Off"))
    }
}

/**
 * The Film toggle (a film strip, filled while Film mode is on): the film stocks or the LUT looks. Each mode keeps its own
 * pick, so the two can be swapped back and forth. It sits next to B&W in the stock tray; turning it on in B&W mode
 * leaves B&W. Mirrors Android's FilmToggle.
 */
private struct FilmToggle: View {
    let on: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Button { onChange(!on) } label: {
            Image(systemName: "film").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(on ? Color.white : Color(white: 0.16)))
                .frame(width: cameraHitSize, height: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -4)
        .accessibilityLabel(tr("Film stocks"))
        .accessibilityValue(on ? tr("On") : tr("Off"))
    }
}

/** B&W mode's colour filter in the stock tray: one capsule per BwFilter, a dot of its colour before the name. */
private struct FilterRow: View {
    let selected: BwFilter
    let onSelect: (BwFilter) -> Void

    private static func dot(_ f: BwFilter) -> Color? {
        switch f {
        case .off: return nil
        case .yellow: return Color(red: 0.91, green: 0.77, blue: 0)
        case .orange: return Color(red: 0.94, green: 0.54, blue: 0)
        case .red: return Color(red: 0.82, green: 0.13, blue: 0.13)
        case .green: return Color(red: 0.13, green: 0.67, blue: 0.13)
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BwFilter.allCases, id: \.self) { f in
                    let on = f == selected
                    Button { onSelect(f) } label: {
                        HStack(spacing: 4) {
                            if let c = Self.dot(f) { Circle().fill(c).frame(width: 8, height: 8) }
                            Text(tr(f.label)).font(.caption)
                        }
                        .padding(.horizontal, 12)
                        .frame(minWidth: cameraHitSize, minHeight: 32)
                        .foregroundStyle(on ? Color.black : Color.white)
                        .background(Capsule().fill(on ? Color.white : Color(white: 0.16)))
                        .frame(minHeight: cameraHitSize)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .accessibilityIdentifier("tray.filter.\(f.key)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Filter"))
    }
}

/**
 * Non-blocking bottom-docked stock picker over the bottom edge of the viewfinder: the Film and B&W toggles, category
 * filter chips when the mode has multiple families (Colour negative / Cinema print / Slide, or Colour / Experimental),
 * a horizontally scrollable strip of stocks that stays open so each tap previews live, a 1-line character note for the
 * loaded stock, and the look's own setting: Warmth, or the colour Filter in B&W mode.
 */
private struct StockTray: View {
    let looks: [Look]
    let selected: Look
    let onSelect: (Look) -> Void
    let onClose: () -> Void
    let film: Bool
    let onFilm: (Bool) -> Void
    /** nil = no B&W toggle. */
    let mono: Bool?
    let onMono: (Bool) -> Void
    let filter: BwFilter
    let onFilter: (BwFilter) -> Void
    let warmth: Float
    let onWarmth: (Float) -> Void

    @State private var activeCategory: String? = nil

    private var sections: [LookPickerSection] { Looks.pickerSections(looks) }
    private var filterableSections: [LookPickerSection] {
        sections.count > 1 ? sections.filter { $0.id != FilmStockGroup.natural.rawValue } : []
    }
    private var visibleLooks: [Look] {
        if let activeCategory, let sec = sections.first(where: { $0.id == activeCategory }) {
            return sec.looks
        }
        return looks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                FilmToggle(on: film, onChange: onFilm)
                if let mono { MonoToggle(on: mono, compact: true, onChange: onMono) }
                if !filterableSections.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            categoryChip(label: tr("All"), isSelected: activeCategory == nil) { activeCategory = nil }
                            ForEach(filterableSections) { sec in
                                categoryChip(label: tr(sec.shortLabel), isSelected: activeCategory == sec.id) {
                                    activeCategory = sec.id
                                }
                            }
                        }
                    }
                } else {
                    Text(tr(Looks.categoryLabel(selected)))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                    Spacer()
                }
                Button(action: onClose) {
                    Text(tr("Done"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.85))
                        .lineLimit(1)
                        .frame(minWidth: cameraHitSize, minHeight: cameraHitSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tray.done")
            }

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(visibleLooks) { look in
                            let isSelected = look.id == selected.id
                            Button { onSelect(look) } label: {
                                Text(look.name)
                                    .font(.caption.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? Color.black : Color(white: 0.93))
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(isSelected ? Color.white : Color(white: 0.11))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isSelected ? Color.white : Color(white: 0.2), lineWidth: 1)
                                    )
                                    .frame(minHeight: cameraHitSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(look.id)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityIdentifier("tray.look.\(look.id)")
                        }
                    }
                }
                .onAppear { proxy.scrollTo(selected.id, anchor: .center) }
                .onChange(of: selected.id) { _, id in
                    withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: activeCategory) { _, _ in
                    proxy.scrollTo(selected.id, anchor: .center)
                }
            }

            HStack(spacing: 4) {
                Text(tr(Looks.categoryLabel(selected)))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
                if let note = selected.note {
                    Text("· " + tr(note))
                        .font(.caption2)
                        .foregroundStyle(Color(white: 0.62))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if mono == true {
                FilterRow(selected: filter, onSelect: onFilter)
            } else {
                ValueSlider(tr("Warmth"), value: warmth, range: -100...100, defaultValue: 0,
                            accessory: AnyView(warmthReset), resetText: Self.resetText, valueAccessible: false, height: cameraHitSize,
                            onChange: onWarmth)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(Color(white: 0.2)).frame(height: 1) }
        .onChange(of: looks.map(\.id)) { _, _ in activeCategory = nil }
    }

    private var warmthReset: some View {
        Button { onWarmth(0) } label: {
            Image(systemName: "arrow.counterclockwise").font(.caption.weight(.semibold))
                .frame(width: cameraHitSize, height: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(warmth == 0)
        .opacity(warmth == 0 ? 0.3 : 1)
        .accessibilityLabel(Self.resetText.label(tr("Warmth"), "\(Int(warmth.rounded()))"))
    }

    /** What VoiceOver says of a slider's reset, in the language in force (the engine's sliders speak English by default). */
    private static var resetText: SliderResetText {
        SliderResetText(actionName: tr("Reset"), hint: { tr("Resets %s", $0) }, label: { tr("Reset %s, now %s", $0, $1) })
    }

    private func categoryChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption2.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.black : Color(white: 0.82))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? Color.white : Color(white: 0.16))
                )
                .frame(minWidth: cameraHitSize, minHeight: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/**
 * Volume up / down and the Camera Control button take a photo (one per press, on release), as Android's volume keys;
 * no volume change while the camera runs. Not while the settings or the help are open. iOS 18+ (the SwiftUI capture event).
 */
private struct HardwareShutter: ViewModifier {
    let enabled: Bool
    let down: () -> Void
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(isEnabled: enabled) { event in
                if event.phase == .began { down() }
                if event.phase == .ended { action() }
            }
        } else {
            content
        }
    }
}

/**
 * Lays the content out at this view's size turned by `turns` clockwise quarter turns and turns it: in its own
 * coordinates it stays upright-portrait, so the viewfinder's tap points, focus ring and loupe need no change. Port of
 * Android's `Modifier.turned`.
 */
private struct Turned<Content: View>: View {
    let turns: Int
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geo in
            let odd = turns % 2 == 1
            content
                .frame(width: odd ? geo.size.height : geo.size.width, height: odd ? geo.size.width : geo.size.height)
                .rotationEffect(.degrees(Double(turns) * 90))
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }
}

/**
 * Clockwise quarter turns from the upright viewfinder picture (as the portrait screen shows it) to the window for an
 * interface `orientation`. The camera turns with the phone, so the picture stays put on the glass while the UI turns:
 * landscapeRight (phone turned anticlockwise) turns it back anticlockwise (3). The selfie picture turns the same way
 * (the other way showed it upside down on the Pixel). Port of Android's `viewfinderTurns`.
 */
private func viewfinderTurns(_ orientation: UIInterfaceOrientation) -> Int {
    let r: Int
    switch orientation {
    case .landscapeRight: r = 1 // Android's ROTATION_90
    case .portraitUpsideDown: r = 2
    case .landscapeLeft: r = 3
    default: r = 0
    }
    return (4 - r) % 4
}

/** The window scene's interface orientation, kept up to date (a turn from one landscape to the other changes no size). */
@MainActor
private final class InterfaceOrientation: ObservableObject {
    @Published private(set) var value: UIInterfaceOrientation = .portrait
    private var observation: NSKeyValueObservation?

    func start() {
        guard observation == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        value = scene.effectiveGeometry.interfaceOrientation
        observation = scene.observe(\.effectiveGeometry, options: [.new]) { [weak self] scene, _ in
            let o = scene.effectiveGeometry.interfaceOrientation
            Task { @MainActor in self?.value = o }
        }
    }
}

/**
 * The camera screen's parts in one layout, so the viewfinder's Metal view stays when the phone turns. Subviews: the
 * picture, the bar, what lies over the viewfinder, the stock name, the shutter's buttons.
 * Portrait: the bar on top, the viewfinder zone at full width right under it (narrower only where the height doesn't
 * allow), the button rows at the bottom and the stock name in the space between. The picture fills the zone; a taller one
 * (video) runs on under the buttons, which stay where they are.
 * Landscape: the picture over the screen's whole height, a narrow column on the island's side and the shutter column on
 * the other (`CameraGeometry`, design page 20).
 */
private struct CameraLayout: Layout {
    let landscape: Bool
    let mirrored: Bool
    /** The viewfinder zone's upright width over height (portrait). */
    let zoneAspect: CGFloat
    /** The picture's upright width over height. */
    let aspect: CGFloat
    let safeArea: EdgeInsets
    /** The manual panel is open: over the tall picture it takes the hidden film name's place too. */
    let panel: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 5 else { return }
        let picture = subviews[0], bar = subviews[1], overlay = subviews[2], name = subviews[3], shutter = subviews[4]
        func place(_ view: LayoutSubview, _ r: CGRect) {
            view.place(at: CGPoint(x: bounds.minX + r.minX, y: bounds.minY + r.minY),
                       proposal: ProposedViewSize(width: r.width, height: r.height))
        }
        let w = bounds.width, h = bounds.height
        if landscape {
            let g = CameraGeometry.landscape(size: bounds.size, aspect: aspect, mirrored: mirrored)
            place(picture, g.picture)
            place(bar, g.side)
            place(overlay, g.overlay)
            place(name, .zero)
            place(shutter, g.shutter)
        } else {
            let barH = bar.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let shutterH = shutter.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let nameH = name.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let vh = min(w / zoneAspect, max(h - barH - shutterH - nameH, 0))
            let zone = CGRect(x: 0, y: barH, width: w, height: vh)
            place(picture, aspect < zoneAspect - 0.01
                ? CameraGeometry.tallPicture(size: bounds.size, barHeight: barH, aspect: aspect, safeTop: safeArea.top,
                                             safeBottom: safeArea.bottom)
                : zone)
            place(bar, CGRect(x: 0, y: 0, width: w, height: barH))
            let tall = aspect < zoneAspect - 0.01
            place(overlay, tall && panel ? CGRect(x: 0, y: barH, width: w, height: max(h - barH - shutterH, vh)) : zone)
            place(name, CGRect(x: 0, y: barH + vh, width: w, height: max(h - barH - vh - shutterH, 0)))
            place(shutter, CGRect(x: 0, y: h - shutterH, width: w, height: shutterH))
        }
    }
}

/// Thin lines at the thirds of the photo's shape in the viewfinder; they take no touches.
private struct GridOverlay: View {
    let aspect: FrameAspect

    var body: some View {
        Canvas { context, size in
            let kept = FrameAspect.shownRect(aspect, width: Double(size.width), height: Double(size.height))
            let r = CGRect(x: kept.x, y: kept.y, width: kept.width, height: kept.height)
            var path = Path()
            for i in 1...2 {
                let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
                path.move(to: CGPoint(x: x, y: r.minY)); path.addLine(to: CGPoint(x: x, y: r.maxY))
                path.move(to: CGPoint(x: r.minX, y: y)); path.addLine(to: CGPoint(x: r.maxX, y: y))
            }
            context.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// The level overlay, observing the tilt alone: it changes up to 20 times a second, and the screen needn't redraw with it.
private struct LevelLayer: View {
    @ObservedObject var state: LevelState

    var body: some View {
        if let tilt = state.tilt { LevelOverlay(tilt: tilt) }
    }
}

/// The histogram, observing the levels alone (about three updates a second).
private struct HistogramLayer: View {
    @ObservedObject var state: HistogramState

    var body: some View {
        // The widget's own background (with the readout in landscape) is behind it.
        HistogramView(histogram: state.histogram, cornerRadius: 4, background: 0)
    }
}

/// A horizon line through the middle of the viewfinder, turned against the phone's tilt (continuous degrees clockwise
/// from upright portrait). Accent-coloured within one degree of the nearest 90° upright, with a short fixed mark each side
/// along that axis to compare it with.
private struct LevelOverlay: View {
    let tilt: Double
    /// Straight is entered within one degree and left past 1.5, so the colour doesn't flicker on the edge.
    @State private var level = false

    var body: some View {
        // Yellow is the lock chips' alone: a straight phone lights the line in the app's accent.
        let colour: Color = level ? .cameraAccent : .white.opacity(0.7)
        let nearest = (tilt / 90).rounded() * 90
        // The line is a view turned with rotationEffect (a Canvas redraws without interpolating), so the spring can animate it.
        GeometryReader { geo in
            let half = min(geo.size.width, geo.size.height) * 0.22
            ZStack {
                Canvas { context, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    var marks = Path()
                    marks.move(to: CGPoint(x: c.x - half * 1.5, y: c.y)); marks.addLine(to: CGPoint(x: c.x - half * 1.25, y: c.y))
                    marks.move(to: CGPoint(x: c.x + half * 1.25, y: c.y)); marks.addLine(to: CGPoint(x: c.x + half * 1.5, y: c.y))
                    var turned = context
                    turned.translateBy(x: c.x, y: c.y)
                    turned.rotate(by: .degrees(-nearest))
                    turned.translateBy(x: -c.x, y: -c.y)
                    turned.stroke(marks, with: .color(colour.opacity(0.5)), lineWidth: 2)
                }
                Rectangle().fill(colour).frame(width: half * 2, height: 2)
                    .rotationEffect(.degrees(-tilt))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .animation(.spring(response: 0.25, dampingFraction: 1), value: tilt)
        .animation(.easeInOut(duration: 0.15), value: level)
        .onChange(of: tilt, initial: true) { _, t in
            let nearest = (t / 90).rounded() * 90
            level = abs(t - nearest) <= (level ? 1.5 : 1)
        }
        .allowsHitTesting(false)
    }
}

/** What is being followed, in a small dark pill by its brackets. */
/**
 * Draws `content` again whenever `model` changes, without the view it sits in: that view doesn't read the model, so it
 * isn't drawn again with it.
 */
private struct Observing<Model: ObservableObject, Content: View>: View {
    @ObservedObject var model: Model
    let content: (Model) -> Content

    init(_ model: Model, @ViewBuilder content: @escaping (Model) -> Content) {
        self.model = model
        self.content = content
    }

    var body: some View { content(model) }
}

private struct SubjectName: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.yellow)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.black.opacity(0.55)))
    }
}

/** A lock in force (AF, AE): a yellow pill at the viewfinder's top centre, as in Apple's Camera; a tap releases it. */
private struct LockPill: View {
    let text: String
    let action: () -> Void

    init(_ text: String, action: @escaping () -> Void) {
        self.text = text
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            // One line always: it shrinks before it wraps.
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(NoticeColors.lock))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/**
 * One of the two film names of a change, `progress` of the way through it: they slide past each other in `slide`'s
 * direction (the way the finger went, or the way the pick lies in the list). With `slide` 0 (Reduce Motion, or the list
 * itself changed) the old one fades out before the new one fades in, so they are never printed over each other.
 */
private struct NameMotion: ViewModifier, Animatable {
    var progress: CGFloat
    let incoming: Bool
    let slide: Int

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let shift = CGFloat(slide) * (incoming ? 1 - progress : -progress)
        let opacity = slide != 0 ? (incoming ? progress : 1 - progress)
            : max(0, incoming ? 2 * progress - 1 : 1 - 2 * progress)
        content
            .visualEffect { view, proxy in view.offset(x: proxy.size.width * shift) }
            .opacity(Double(opacity))
    }
}

/// Dims the parts of the upright viewfinder outside the photo's chosen shape (as Android's `FrameShade`): the shape keeps
/// the picture's own orientation, centred.
private struct FrameShade: View {
    let aspect: FrameAspect

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let kept = FrameAspect.shownRect(aspect, width: Double(w), height: Double(h))
            Path { p in
                guard w > 0, h > 0 else { return }
                p.addRect(CGRect(x: 0, y: 0, width: w, height: h))
                p.addRect(CGRect(x: kept.x, y: kept.y, width: kept.width, height: kept.height))
            }
            // Even-odd: what lies between the two.
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/**
 * The merge button's layers. While frames stack, the outer sheets snap onto the middle one in turn and spring open
 * again, to `LayersBeat`'s rhythm, in the symbol's own box; with Reduce Motion the symbol stays still and the count
 * alone tells. Nothing redraws at rest.
 */
private struct MergeLayersIcon: View {
    let struck: Bool
    let merging: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /** When the beat began: the drawn sheets stand in for the symbol from then. Nil at rest. */
    @State private var started: Date?
    /** When the stacking ended: the sheets spring back from where they were, then the symbol returns. */
    @State private var ended: Date?

    var body: some View {
        // The symbol keeps the box its size, drawn over or not.
        Image(systemName: struck && !merging && started == nil ? "square.3.layers.3d.slash" : "square.3.layers.3d")
            .font(.system(size: 19))
            .opacity(started == nil ? 1 : 0)
            .overlay {
                if let started {
                    // Positions come from the clock, not from animations chained one after another: the beat stays
                    // even however late the frames arrive or however busy the main thread is.
                    TimelineView(.animation) { context in
                        let sheets = LayersBeat.sheets(
                            after: context.date.timeIntervalSince(started),
                            endedAfter: ended.map { $0.timeIntervalSince(started) })
                        ZStack {
                            ForEach(sheets.indices, id: \.self) { index in
                                LayerSheet(sheet: sheets[index], above: index > 0 ? sheets[index - 1] : nil)
                                    .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            }
                        }
                    }
                    .frame(width: 28, height: 28)
                }
            }
            .task(id: merging) { await follow() }
    }

    private func follow() async {
        if merging {
            // A shot taken while the last one's sheets are still on their way goes on with the same beat: starting
            // over would tear the pile open.
            ended = nil
            if started == nil, !reduceMotion { started = Date() }
            return
        }
        guard let started else { return }
        let end = Date()
        ended = end
        let elapsed = end.timeIntervalSince(started)
        try? await Task.sleep(for: .seconds(LayersBeat.restAt(elapsed) - elapsed + LayersBeat.settle))
        guard !Task.isCancelled else { return }
        self.started = nil
        ended = nil
    }
}

/**
 * One of burst merge's three sheets, drawn to match `square.3.layers.3d` at 19 pt, so that it can move and stretch;
 * `above` is the sheet over it.
 */
private struct LayerSheet: Shape {
    var sheet: LayersBeat.Sheet
    var above: LayersBeat.Sheet?

    func path(in rect: CGRect) -> Path {
        let halfWidth = 9.7 * CGFloat(sheet.width), halfHeight = 5.3 * CGFloat(sheet.height), corner: CGFloat = 1.1
        let x = rect.midX, y = rect.midY + CGFloat(sheet.offset)
        let top = CGPoint(x: x, y: y - halfHeight), right = CGPoint(x: x + halfWidth, y: y)
        let bottom = CGPoint(x: x, y: y + halfHeight), left = CGPoint(x: x - halfWidth, y: y)
        func towards(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        // A sheet under another shows its near half, with the two ends the one above leaves free: all of it while that
        // one is still high, and never inside the corner's own curve, which would double back into a spike.
        // Up to where its edge meets the lower edge of the one above, which may be squashed to another size.
        let stub = above.map { over in
            let ratio = CGFloat(sheet.width / over.width), overHeight = 5.3 * CGFloat(over.height)
            let meet = (CGFloat(sheet.offset - over.offset) - overHeight * (1 - ratio)) / (halfHeight + overHeight * ratio)
            return min(max(meet, 0.18), 1)
        } ?? 1
        var path = Path()
        guard stub < 0.9 else {
            // Nothing over it: the whole diamond.
            path.move(to: towards(left, top, 0.5))
            path.addArc(tangent1End: top, tangent2End: right, radius: corner)
            path.addArc(tangent1End: right, tangent2End: bottom, radius: corner)
            path.addArc(tangent1End: bottom, tangent2End: left, radius: corner)
            path.addArc(tangent1End: left, tangent2End: top, radius: corner)
            path.closeSubpath()
            return path
        }
        path.move(to: towards(left, top, stub))
        path.addArc(tangent1End: left, tangent2End: bottom, radius: corner)
        path.addArc(tangent1End: bottom, tangent2End: right, radius: corner)
        path.addArc(tangent1End: right, tangent2End: top, radius: corner)
        path.addLine(to: towards(right, top, stub))
        return path
    }
}

/** Where the RAW button is: its menu opens beside it. */
private struct RawButtonPlace: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/** How the next raws are kept: as the camera wrote them, or as lossy JPEG XL (design page 45). */
private struct RawMenu: View {
    static let width: CGFloat = 304
    @ObservedObject var vm: CameraViewModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "RAW")
                .font(.caption2).foregroundStyle(.white.opacity(0.6))
                .padding(.horizontal, 12).padding(.vertical, 10)
            item("RAW", "Original without compression", compressed: false)
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 12)
            item("RAW · JXL", "Smaller DNG, slight loss", compressed: true)
        }
        .padding(.bottom, 6)
        .frame(width: Self.width)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.5), radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
    }

    private func item(_ name: String, _ about: String, compressed: Bool) -> some View {
        let on = vm.settings.compressRaw == compressed
        return Button {
            vm.keepRaw(compressed: compressed)
            close()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(NoticeColors.lock)
                    .opacity(on ? 1 : 0)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name).font(.subheadline.weight(.semibold))
                    Text(tr(about)).font(.caption2).foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("cam.raw.\(compressed ? "jxl" : "plain")")
    }
}

/** Where the shutter button is. */
private struct ShutterPlace: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = nextValue() ?? value }
}

/** Everything but a round [hole] (even-odd). */
private struct AllBut: Shape {
    let hole: CGRect

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addEllipse(in: hole)
        return path
    }
}
