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
}

/** Viewfinder with the stock name, shutter and the last photo; the manual panel and the stock tray open over it. */
struct CameraScreen: View {
    @ObservedObject var vm: CameraViewModel
    @State private var showSettings = false
    @State private var showGallery = false
    @State private var stockTrayOpen = false
    /** The manual panel (the adjust button), and which of its values the scale stands under. */
    @State private var panelOpen = false
    @State private var manual = ManualControl.ev
    @State private var stockHudVisible = false
    @State private var stockHudTask: Task<Void, Never>?
    @State private var blink = 0.0
    @State private var shutterScale = 1.0
    /** The focus point when the ring's drag began. */
    @State private var dragStart: CGPoint?
    /** Unified zoom factor at the start of a two-finger pinch gesture, nil when not pinching. */
    @State private var pinchBaseZoom: Float?
    /** When a pinch last moved or ended: the swipe that two fingers leaving the glass can end must not step the stock. */
    @State private var lastPinch = Date.distantPast
    private static let pinchSwipeGap: TimeInterval = 0.4
    @StateObject private var orientation = InterfaceOrientation()

    /** Width of the landscape controls column (look button, manual panel, adjust button) beside the shutter column. */
    private static let landscapeControlsWidth: CGFloat = 184

    private static let viewfinderSpace = "viewfinder"
    /** Grab area around the focus ring (the ring is 72 pt). */
    private static let focusHandleSize: CGFloat = 96
    /** Focus loupe: its side, its distance from the point (clear of the finger) and its magnification. */
    private static let loupeSize: CGFloat = 128
    private static let loupeGap: CGFloat = 64
    private static let loupeZoom: Float = 3
    private static let stockSwipeThreshold: Double = 44
    private static let stockHudDurationNs: UInt64 = 1_350_000_000
    /** Landscape's film name above the lenses stays a little longer. */
    private static let filmNameDurationNs: UInt64 = 2_000_000_000

    private func flashStockHud(for duration: UInt64 = stockHudDurationNs) {
        stockHudTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { stockHudVisible = true }
        stockHudTask = Task {
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { stockHudVisible = false }
        }
    }

    private func stepStock(_ delta: Int) {
        if vm.stepLook(delta) != nil {
            UISelectionFeedbackGenerator().selectionChanged()
            if !stockTrayOpen { flashStockHud() }
        }
    }

    var body: some View {
        // Portrait: the bar, the full-width viewfinder, the stock name and the two button rows. Landscape (the phone
        // turned sideways): the bar's buttons in a column at the left, the viewfinder, then the controls column and the
        // shutter column at the right edge, under the right thumb. One layout, so the Metal view stays on a turn.
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let turns = viewfinderTurns(orientation.value)
            // iPhone SE: a smaller readout and histogram.
            let narrow = geo.size.width < (landscape ? Self.narrowLandscapeWidth : Self.narrowWidth)
            CameraLayout(landscape: landscape, controlsWidth: Self.landscapeControlsWidth, aspect: vm.aspect) {
                Group {
                    if landscape {
                        // The status (recording timer, Retry, Saving…) belongs to the bar, here its column.
                        VStack(spacing: 0) {
                            statusLabel(compact: true)
                            Group {
                                flashButton
                                rawButton
                                settingsButton
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .font(.title3)
                        .frame(width: 52)
                        .padding(.vertical, 8)
                    } else {
                        topBar(narrow: narrow)
                    }
                }
                viewfinder(turns: turns, landscape: landscape, narrow: narrow)
                Group {
                    if landscape {
                        landscapeControls
                    } else {
                        stockName().frame(maxHeight: .infinity)
                    }
                }
                Group {
                    if landscape {
                        // The switch above, the shutter at the middle of the edge, the last photo below.
                        VStack(spacing: 0) {
                            switchButton
                            Spacer()
                            modeSwitch(vertical: true)
                            shutterButton
                            Spacer()
                            lastPhoto
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                    } else {
                        bottomControls
                    }
                }
            }
            // Landscape has no room for the film's name beside the picture: it shows above the lenses for a moment.
            .onChange(of: landscape) { _, turned in
                if turned { flashStockHud(for: Self.filmNameDurationNs) }
            }
            .onChange(of: vm.settings.look.id) { _, _ in
                if landscape && !stockTrayOpen { flashStockHud(for: Self.filmNameDurationNs) }
            }
        }
        .onAppear { orientation.start() }
        .background(Color.black)
        .foregroundStyle(.white)
        // Messages (heat, errors, saving) show in the viewfinder's bottom stack, above the lenses, never over the controls.
        .sheet(isPresented: $showSettings) { SettingsSheet(vm: vm) }
        .fullScreenCover(isPresented: $showGallery, onDismiss: { vm.syncLastShotFromGallery() }) {
            GalleryView(store: vm.gallery, onDismiss: { showGallery = false })
        }
        .modifier(HardwareShutter(enabled: !showSettings && !showGallery, action: vm.shutter))
        .onChange(of: vm.recordingSeconds != nil) { _, recording in
            if recording { stockTrayOpen = false }
        }
        // The camera behind a gallery that stays open is stopped (battery) and started again when it closes.
        .onChange(of: showGallery) { _, open in
            if open { vm.galleryOpened() } else { vm.galleryClosed() }
        }
        .onChange(of: vm.shutterCount) { _, _ in
            // Shutter feedback: the viewfinder blinks dark, the shutter button dips, and a haptic tick.
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            shutterScale = 0.85
            withAnimation(.easeOut(duration: 0.22)) { shutterScale = 1 }
            blink = 0.85
            withAnimation(.easeOut(duration: 0.2)) { blink = 0 }
        }
    }

    /** Flash at the left, RAW and Settings at the right; the status, else the info readout, at the screen's centre. */
    private func topBar(narrow: Bool) -> some View {
        ZStack {
            HStack(spacing: 4) {
                flashButton
                Spacer(minLength: 0)
                rawButton
                settingsButton
            }
            .font(.title3)
            Group {
                let info = infoState(landscape: false, narrow: narrow)
                if info.shows { readout(info, narrow: narrow, column: false) } else { statusLabel() }
            }
            // The wider side's two buttons on both sides, so the text stays centred and clear of them.
            .padding(.horizontal, 2 * cameraHitSize + 4)
        }
        // The buttons' 44 pt boxes already stand clear of the edges.
        .padding(.horizontal, 8)
        .frame(height: 44)
    }

    /** The readout and chip rules for what is on screen now. */
    private func infoState(landscape: Bool, narrow: Bool) -> InfoReadout {
        // Sideways on an iPhone SE two cards above the lenses reach the widget: the readout makes room for them.
        let cramped = landscape && narrow && vm.notices.shown.count + (stockHudVisible ? 1 : 0) > 1
        return InfoReadout(
            focusLocked: vm.focusPoint != nil, tracking: vm.tracking, aeLocked: vm.aeLock.isOn,
            manualExposure: vm.manualExposure != nil, whiteBalanceHeld: vm.whiteBalanceLocked,
            showExposureInfo: vm.settings.showExposureInfo, videoMode: vm.videoMode,
            // Landscape's status is in the buttons' column, the readout in the viewfinder: they don't compete.
            placeTaken: cramped || !landscape && (vm.recordingSeconds != nil || vm.pending > 0 || vm.unsaved > 0),
            panelOpen: panelShown)
    }

    /**
     * Shutter speed, ISO and white balance of the next photo: one line in the top bar, three under the histogram in
     * landscape (`column`). Held values are yellow with a ✕, and a tap goes back to auto.
     */
    private func readout(_ info: InfoReadout, narrow: Bool, column: Bool) -> some View {
        // The camera's exposure and white balance aren't published: read a few times a second, as the panel does.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let values = vm.manualReadout()
            let shutter = values.exposure.map { Self.formatShutter($0.exposureNs) } ?? "—"
            let iso = values.exposure.map { "ISO \($0.iso)" } ?? "ISO —"
            let kelvin = values.kelvin.map(InfoReadout.kelvinText) ?? "—"
            let exposureColor = info.exposureHeld ? NoticeColors.lock : Color.white
            let wbColor = info.whiteBalanceHeld ? NoticeColors.lock : Color.white
            let close = Text(info.held ? " ✕" : "").foregroundColor(NoticeColors.lock)
            let text: Text = column
                ? Text("\(shutter)\n\(iso)\n").foregroundColor(exposureColor) + Text(kelvin).foregroundColor(wbColor) + close
                : Text("\(shutter) · \(iso)").foregroundColor(exposureColor)
                    + Text(" · ").foregroundColor(info.exposureHeld && info.whiteBalanceHeld ? NoticeColors.lock : .white)
                    + Text(kelvin).foregroundColor(wbColor) + close
            let spoken = tr("Next photo: %s seconds, ISO %s", shutter, values.exposure?.iso ?? 0) + ", " + kelvin
            Button(action: vm.releaseHeldValues) {
                text
                    .font(.system(size: column || narrow ? 11 : 12).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .lineLimit(column ? 3 : 1)
                    .minimumScaleFactor(0.7)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(info.held)
            .accessibilityLabel(spoken)
            .accessibilityValue(info.held ? tr("Locked") : "")
            .accessibilityHint(info.held ? tr("Goes back to auto") : "")
            .accessibilityRemoveTraits(info.held ? [] : .isButton)
        }
    }

    private var statusText: String { vm.pending > 0 ? tr("Saving %s…", vm.pending) : "" }

    /**
     The recording's timer (red dot, m:ss) while recording, else the unsaved photos' Retry, else the saving count: the
     top bar's status. `compact` is the landscape column's (52 pt wide): the Retry button is its icon over the count.
     */
    @ViewBuilder private func statusLabel(compact: Bool = false) -> some View {
        if let seconds = vm.recordingSeconds {
            Text("● " + String(format: "%d:%02d", seconds / 60, seconds % 60))
                .font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(NoticeColors.critical)
                .accessibilityLabel(tr("Recording %s seconds", seconds))
        } else if vm.pending == 0 && vm.unsaved > 0 {
            // Photos refused some files (no access, no space): they are kept on the phone, one tap saves them again.
            Button(action: vm.retryUnsaved) {
                if compact {
                    VStack(spacing: 0) {
                        Image(systemName: "arrow.clockwise")
                        Text("\(vm.unsaved)").font(.caption2.monospacedDigit())
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(NoticeColors.critical)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                } else {
                    Label(tr("%s unsaved · Retry", vm.unsaved), systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold)).foregroundStyle(NoticeColors.critical)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .accessibilityLabel(tr("%s unsaved · Retry", vm.unsaved))
            .accessibilityHint(tr("Saves the kept photos to Photos again"))
        } else {
            Text(statusText).font(compact ? .caption2 : .caption).foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .lineLimit(compact ? 2 : 1)
                .minimumScaleFactor(compact ? 0.7 : 1)
        }
    }

    /** A recording's red is the critical notices' red (the design system's one red). */
    private static let recordRed = NoticeColors.critical

    /** RAW on = white, off = struck through and dim. Not in video mode. */
    @ViewBuilder private var rawButton: some View {
        if !vm.videoMode {
            Button { vm.setKeepDng(!vm.settings.keepDng) } label: {
                // The format being recorded, where it isn't the chosen one (the lens has no ProRAW, or no Bayer RAW).
                Text(vm.recording != vm.settings.rawFormat && vm.recording == .proRaw ? "ProRAW" : "RAW")
                    .font(.caption.bold()).strikethrough(!vm.settings.keepDng)
                    .foregroundStyle(vm.settings.keepDng ? Color.white : .white.opacity(0.45))
                    .barHitArea()
            }
            .accessibilityLabel(tr("Keep RAW (DNG)"))
            .accessibilityValue((vm.settings.keepDng ? tr("On") : tr("Off"))
                + (vm.recording != vm.settings.rawFormat ? ", " + (vm.recording == .proRaw ? "ProRAW" : "RAW") : ""))
        }
    }

    @ViewBuilder private var flashButton: some View {
        if !vm.videoMode && vm.flashAvailable {
            Button(action: vm.toggleFlash) {
                Image(systemName: vm.settings.flash == .on ? "bolt.fill" : "bolt.slash")
                    .barHitArea()
            }
            .accessibilityLabel(vm.settings.flash == .on ? tr("Flash on") : tr("Flash off"))
        } else {
            Color.clear.frame(width: cameraHitSize, height: cameraHitSize)
        }
    }

    private var settingsButton: some View {
        Button { showSettings = true } label: { Image(systemName: "gearshape").barHitArea() }
            .accessibilityLabel(tr("Settings"))
    }

    /**
     * Where the focus ring at `p` can be grabbed: a drag moves the point (with a loupe) and focuses there on release, a
     * tap focuses at the tap as anywhere else. It sits above the viewfinder's own gestures, so a drag here doesn't also
     * reach the long press for AE LOCK.
     */
    private func focusHandle(_ p: CGPoint, _ size: CGSize) -> some View {
        Color.clear
            .frame(width: Self.focusHandleSize, height: Self.focusHandleSize)
            .contentShape(Circle())
            .gesture(SpatialTapGesture(coordinateSpace: .named(Self.viewfinderSpace)).onEnded { tap in
                vm.focusAt(tap.location.x / size.width, tap.location.y / size.height)
            })
            .simultaneousGesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.viewfinderSpace))
                    .onChanged { drag in
                        // From where the point was, not where the finger landed on the ring.
                        guard let start = dragStart ?? vm.focusPoint else { return }
                        if dragStart == nil { dragStart = start }
                        let point = CGPoint(x: start.x + drag.translation.width / size.width,
                                            y: start.y + drag.translation.height / size.height)
                        vm.dragFocus(point.x, point.y, loupe: Self.loupe(at: point, in: size))
                    }
                    .onEnded { _ in
                        dragStart = nil
                        vm.endDragFocus()
                    }
            )
            .position(x: p.x * size.width, y: p.y * size.height)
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
     chip (InfoReadout.chip), a yellow pill that a tap releases. Under the row, in portrait, the stock name while
     swiping. Notices are not up here: they sit above the lens buttons (`bottomStack`).
     */
    @ViewBuilder private func topStack(landscape: Bool, narrow: Bool) -> some View {
        ZStack(alignment: .top) {
            if !stockTrayOpen, let chip = infoState(landscape: landscape, narrow: narrow).chip {
                lockPill(chip)
                    // The 44 pt box around the 26 pt pill.
                    .padding(.top, Self.rowCenter - cameraHitSize / 2)
                    // Clear of the histogram's side, and as much on the eye's so it stays centred.
                    .padding(.horizontal, Self.histogramWidth + Self.rowInset + 4)
            }
            if stockHudVisible && !landscape && !stockTrayOpen && !vm.compare {
                StockSwitchHud(look: vm.settings.look)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .padding(.top, Self.rowCenter + cameraHitSize / 2)
                    .padding(.horizontal, 16)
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
        case .aeWbLock: (text, label) = (tr("AE/WB LOCK  ✕"), tr("Unlock exposure and white balance"))
        case .aeLock: (text, label) = (tr("AE LOCK  ✕"), tr("Unlock exposure"))
        case .wbLock: (text, label) = (tr("WB LOCK  ✕"), tr("Unlock white balance"))
        }
        return LockPill(text) { vm.release(chip) }.accessibilityLabel(label)
    }

    /** The histogram, and in landscape the readout under it, at the top right of the viewfinder. */
    @ViewBuilder private func infoWidget(landscape: Bool, narrow: Bool) -> some View {
        let info = infoState(landscape: landscape, narrow: narrow)
        let lines = landscape && info.shows
        let width = narrow ? Self.narrowHistogramWidth : Self.histogramWidth
        if vm.settings.showHistogram || lines {
            VStack(spacing: 0) {
                if vm.settings.showHistogram {
                    HistogramLayer(state: vm.histogramState)
                        // The levels sit inside the widget's rounded corners.
                        .frame(width: width - 12, height: 28)
                        .frame(width: width, height: 36)
                        .allowsHitTesting(false)
                }
                if lines {
                    readout(info, narrow: narrow, column: true).frame(width: width, height: 48)
                }
            }
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
            .padding(.top, Self.rowCenter - 18)
            .padding(.trailing, Self.rowInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
    }

    /** Widest notice card in the viewfinder. */
    private static let noticeMaxWidth: CGFloat = 328

    /** The top row on the viewfinder (eye, chip, histogram): its centre under the top, and the sides' inset. */
    private static let rowCenter: CGFloat = 30
    private static let rowInset: CGFloat = 12
    private static let histogramWidth: CGFloat = 80
    private static let narrowHistogramWidth: CGFloat = 72
    /** Screens under these widths, upright or sideways (iPhone SE), get the narrow histogram and the smaller readout. */
    private static let narrowWidth: CGFloat = 390
    private static let narrowLandscapeWidth: CGFloat = 700

    /** The manual panel is on screen: opened, and the stock tray isn't over its place. */
    private var panelShown: Bool { panelOpen && !stockTrayOpen }

    /**
     The viewfinder's bottom, bottom up: the manual panel (portrait; landscape has its column) or the stock tray, the
     zoom or lens buttons, the QR code's bar, and the notices (critical, warning, info; at most two cards,
     `noticeMaxWidth` wide at most). Stacked, so a card never covers the buttons and rises when something below it grows.
     */
    private func bottomStack(landscape: Bool) -> some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            NoticeStack(notices: $vm.notices, maxWidth: Self.noticeMaxWidth, dismissLabel: tr("Dismiss"))
                .padding(.horizontal, 16)
            if stockTrayOpen {
                if vm.recordingSeconds == nil {
                    stockTray.transition(.move(edge: .bottom).combined(with: .opacity))
                }
            } else {
                if let code = vm.qrCode {
                    QrBar(code: code, onOpen: { vm.openQr(code) }, onDismiss: vm.dismissQr)
                        .padding(.horizontal, 16)
                }
                let panel = panelOpen && !landscape
                VStack(spacing: 8) {
                    if landscape && stockHudVisible && !vm.compare {
                        Text(vm.settings.look.name)
                            .font(.subheadline)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(Color.black.opacity(0.65), in: Capsule())
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                    if vm.settings.zoomMode == .zoom && (vm.zoomPresets.count > 1 || vm.displayZoom > 1.05) {
                        ZoomSelector(presets: vm.zoomPresets, displayZoom: vm.displayZoom, onSelect: { preset in
                            UISelectionFeedbackGenerator().selectionChanged()
                            vm.selectZoomPreset(preset)
                        })
                        .padding(.bottom, panel ? 0 : 16)
                    } else if vm.settings.zoomMode == .lensSwitch && vm.lenses.count > 1 {
                        LensSelector(labels: vm.lenses.map(\.label), selected: vm.settings.lens, onSelect: vm.selectLens)
                            .disabled(vm.recordingSeconds != nil)
                            .padding(.bottom, panel ? 0 : 16)
                    } else {
                        Color.clear.frame(height: 8)
                    }
                    if panel {
                        ManualPanel(vm: vm, selected: $manual)
                            // A tap between the values must not reach the viewfinder and move the focus.
                            .contentShape(Rectangle())
                            .onTapGesture {}
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, panel ? 8 : 0)
                .background {
                    if panel {
                        LinearGradient(stops: [.init(color: .clear, location: 0),
                                               .init(color: .black.opacity(0.65), location: 0.45),
                                               .init(color: .black.opacity(0.85), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    // Film mode lists the film stocks; B&W mode only the mono stocks (Film on or not) and has Filter where Warmth is.
    private var stockTray: some View {
        // Non-blocking: keeps the upper viewfinder live while auditioning stocks.
        StockTray(
            looks: vm.settings.activeLooks,
            selected: vm.settings.look,
            onSelect: { look in
                vm.setLook(look.id)
                UISelectionFeedbackGenerator().selectionChanged()
            },
            onClose: {
                withAnimation(.easeOut(duration: 0.16)) { stockTrayOpen = false }
            },
            film: vm.settings.film,
            onFilm: vm.setFilm,
            mono: Edition.monoLooks.isEmpty ? nil : vm.settings.monoMode,
            onMono: vm.setMono,
            filter: vm.settings.filter,
            onFilter: vm.setFilter,
            warmth: vm.settings.warmth,
            onWarmth: vm.setWarmth
        )
    }

    private func viewfinder(turns: Int, landscape: Bool, narrow: Bool) -> some View {
        ZStack {
            Color.black
            ZStack {
                Color(white: 0.04)
                // The picture, taps, focus ring and loupe in the upright picture's coordinates, turned with it.
                Turned(turns: turns) {
                    ZStack {
                        Viewfinder(renderer: vm.renderer, paused: showSettings || showGallery || vm.interrupted)
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle())
                                // Press and hold: AE LOCK. A tap dismisses the stock tray if open, else locks focus there.
                                .gesture(
                                    LongPressGesture(minimumDuration: 0.5, maximumDistance: 12)
                                        .onEnded { _ in
                                            guard !stockTrayOpen, pinchBaseZoom == nil else { return }
                                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                            vm.lockExposure()
                                        }
                                        .exclusively(before: SpatialTapGesture().onEnded { tap in
                                            if stockTrayOpen {
                                                withAnimation(.easeOut(duration: 0.16)) { stockTrayOpen = false }
                                            } else {
                                                vm.focusAt(tap.location.x / geo.size.width, tap.location.y / geo.size.height)
                                            }
                                        })
                                )
                                // Horizontal swipe: step through the active mode's stocks/looks (in screen coordinates).
                                .simultaneousGesture(
                                    DragGesture(minimumDistance: 16)
                                        .onEnded { drag in
                                            guard pinchBaseZoom == nil, Date().timeIntervalSince(lastPinch) > Self.pinchSwipeGap,
                                                  vm.recordingSeconds == nil, vm.dragPoint == nil, !vm.compare else { return }
                                            let delta = CameraOrientation.swipeStockDelta(
                                                dx: drag.translation.width,
                                                dy: drag.translation.height,
                                                turns: turns,
                                                threshold: Self.stockSwipeThreshold
                                            )
                                            if delta != 0 { stepStock(delta) }
                                        }
                                )
                                // Two-finger pinch: continuous multi-lens zoom when Zoom mode is active.
                                .simultaneousGesture(
                                    MagnifyGesture()
                                        .onChanged { value in
                                            lastPinch = Date()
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
                            // While the ring is dragged it shows there, with a loupe; it focuses on release.
                            if let p = vm.dragPoint ?? vm.focusPoint {
                                // The controller's focus state isn't published: the ring looks at it ten times a second
                                // while a point is set, instead of riding on the view model's other updates.
                                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                                    let state = vm.controller.frames
                                    ZStack {
                                        FocusRing(scanning: vm.dragPoint == nil && state.focusing,
                                                  box: CGFloat(state.focusBox) * min(geo.size.width, geo.size.height))
                                            .position(x: p.x * geo.size.width, y: p.y * geo.size.height)
                                        if vm.dragPoint != nil, let l = Self.loupe(at: p, in: geo.size) {
                                            let side = CGFloat(l.size) * geo.size.width
                                            LoupeFrame(box: CGFloat(state.focusBox) * min(geo.size.width, geo.size.height) * CGFloat(l.zoom))
                                                .frame(width: side, height: side)
                                                .position(x: CGFloat(l.centerX) * geo.size.width, y: CGFloat(l.centerY) * geo.size.height)
                                        }
                                    }
                                }
                                if !stockTrayOpen { focusHandle(p, geo.size) }
                            }
                        }
                        .coordinateSpace(.named(Self.viewfinderSpace))
                        if vm.videoMode { VideoFrameMask() }
                        if vm.settings.showLevel { LevelLayer(state: vm.levelState) }
                    }
                }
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
                }
                infoWidget(landscape: landscape, narrow: narrow)
                topStack(landscape: landscape, narrow: narrow)
                if vm.settings.showGrid { GridOverlay() }
                bottomStack(landscape: landscape)
                Color.black.opacity(blink).allowsHitTesting(false)
            }
            .aspectRatio(turns % 2 == 1 ? 1 / vm.aspect : vm.aspect, contentMode: .fit)
        }
    }

    /** Look | shutter | adjust, and under them last photo | PHOTO VIDEO | camera flip. */
    private var bottomControls: some View {
        VStack(spacing: 8) {
            HStack {
                lookButton
                Spacer()
                shutterButton
                Spacer()
                adjustButton
            }
            HStack {
                lastPhoto
                Spacer()
                modeSwitch(vertical: false)
                Spacer()
                switchButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        // Swiping sideways on the shutter area switches too: left for video, right back to photo.
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { drag in
            if abs(drag.translation.width) > 2 * abs(drag.translation.height) {
                vm.setVideoMode(drag.translation.width < 0)
            }
        })
    }

    private func toggleStockTray() {
        withAnimation(.easeOut(duration: 0.18)) { stockTrayOpen.toggle() }
    }

    /** The loaded stock or look: a tap opens the tray; VoiceOver steps it up and down. */
    private func stockName() -> some View {
        Button(action: toggleStockTray) {
            Text(vm.settings.look.name)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(vm.recordingSeconds != nil)
        .accessibilityLabel(tr("Film stock"))
        .accessibilityValue(vm.settings.look.name)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: stepStock(1)
            case .decrement: stepStock(-1)
            @unknown default: break
            }
        }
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

    /** Opens and closes the manual panel (yellow while it is open); over the stock tray it swaps the tray for it. */
    private var adjustButton: some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                if stockTrayOpen {
                    stockTrayOpen = false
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
    }

    private var lastPhoto: some View {
        Group {
            if let shot = vm.lastShot {
                Button {
                    vm.gallery.refresh()
                    showGallery = true
                } label: {
                    Image(uiImage: shot).resizable().scaledToFill()
                        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                        // The fill spills past the square: the clip doesn't clip touches.
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Gallery"))
            } else {
                Color.clear
            }
        }
        .frame(width: 56, height: 56)
    }

    private var shutterButton: some View {
        let ready = vm.status == .ready && !vm.switchingLens
        return Button(action: vm.shutter) {
            Group {
                if vm.videoMode {
                    // Video: a red dot; while recording a red square in the ring.
                    ZStack {
                        Circle().stroke(ready ? Color.white : .gray, lineWidth: 4)
                        if vm.recordingSeconds != nil {
                            RoundedRectangle(cornerRadius: 8).fill(Self.recordRed).padding(24)
                        } else {
                            Circle().fill(ready ? Self.recordRed : .gray).padding(8)
                        }
                    }
                } else {
                    Circle().fill(ready ? Color.white : .gray).padding(8)
                        .overlay(Circle().stroke(ready ? Color.white : .gray, lineWidth: 4))
                }
            }
            .frame(width: 76, height: 76)
        }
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
        .disabled(!ready)
        .scaleEffect(shutterScale)
        .accessibilityLabel(vm.videoMode ? (vm.recordingSeconds != nil ? tr("Stop recording") : tr("Record")) : tr("Shutter"))
    }

    /** PHOTO / VIDEO by the shutter: the active side sits in a capsule. Not while recording. */
    private func modeSwitch(vertical: Bool) -> some View {
        Group {
            if vertical {
                VStack(spacing: 0) { modeItem("PHOTO", video: false); modeItem("VIDEO", video: true) }
            } else {
                HStack(spacing: 8) { modeItem("PHOTO", video: false); modeItem("VIDEO", video: true) }
            }
        }
        .disabled(vm.recordingSeconds != nil || vm.status != .ready || vm.switchingLens)
        .opacity(vm.recordingSeconds != nil ? 0.4 : 1)
    }

    private func modeItem(_ title: String, video: Bool) -> some View {
        let active = vm.videoMode == video
        return Button { vm.setVideoMode(video) } label: {
            Text(tr(title)).font(.caption.weight(.semibold))
                .foregroundStyle(active ? Color.white : .white.opacity(0.6))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Capsule().fill(active ? Color(white: 0.2) : .clear))
                .frame(minHeight: cameraHitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr(title.capitalized))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /** Dims what a 9:16 video leaves out of the (4:3) viewfinder, in the upright picture's coordinates. */
    private struct VideoFrameMask: View {
        var body: some View {
            GeometryReader { geo in
                let target = 9.0 / 16.0
                let aspect = geo.size.width / max(geo.size.height, 1)
                let side = target < aspect ? (1 - target / aspect) / 2 * geo.size.width : 0
                HStack(spacing: 0) {
                    Color.black.opacity(0.55).frame(width: side)
                    Spacer(minLength: 0)
                    Color.black.opacity(0.55).frame(width: side)
                }
            }
            .allowsHitTesting(false)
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
                .disabled(vm.status == .opening || vm.switchingLens || vm.recordingSeconds != nil)
                .accessibilityLabel(vm.settings.front ? tr("Back camera") : tr("Selfie camera"))
            } else {
                Color.clear
            }
        }
        .frame(width: 56, height: 56)
    }

    /** Landscape: the look button on top, the manual panel when open, the adjust button below. */
    private var landscapeControls: some View {
        VStack(spacing: 0) {
            lookButton
            if panelShown {
                ManualPanel(vm: vm, selected: $manual, vertical: true).frame(maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
            adjustButton
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
    }

    /** Exposure as cameras show it: 0, +⅓, −1⅔, +3. */
    static func formatExposure(_ ev: Float) -> String {
        let thirds = Int((ev * ExposureProgram.stepsPerEv).rounded())
        if thirds == 0 { return "0" }
        let whole = abs(thirds) / 3
        let fraction = ["", "⅓", "⅔"][abs(thirds) % 3]
        return (thirds > 0 ? "+" : "−") + (whole > 0 ? "\(whole)" : "") + fraction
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

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    Image(systemName: "qrcode").font(.subheadline)
                    Text(code.label).font(.subheadline).lineLimit(1).truncationMode(.tail)
                    Text(tr(code.verb)).font(.subheadline.weight(.semibold)).foregroundStyle(Color.accentColor)
                }
                .padding(.leading, 14)
                .padding(.vertical, 10)
                .frame(minHeight: cameraHitSize)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(tr("QR code: %s, %s", code.label, tr(code.verb)))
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
        .background(Capsule().fill(Color.black.opacity(0.8)))
        .frame(maxWidth: 360)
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
        .background(Capsule().fill(Color.black.opacity(0.6)))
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
            }
        }
        .padding(4)
        .background(Capsule().fill(Color.black.opacity(0.6)))
    }
}

/**
 * Focus lock ring: pulsing while focusing. The ring is about the metered spot; the square inside it is the AF box
 * (`box` points: the focus rectangle on iOS 26); a dot when AF uses about the ring's area.
 */
private struct FocusRing: View {
    let scanning: Bool
    let box: CGFloat
    @State private var pulse = false

    var body: some View {
        ZStack {
            Circle().stroke(Color.white, lineWidth: 2).frame(width: 72, height: 72)
            if box < 56 {
                Rectangle().stroke(Color.white, lineWidth: 1.5).frame(width: box, height: box)
            } else {
                Circle().fill(Color.white).frame(width: 6, height: 6)  // AF uses about the ring
            }
        }
        .opacity(scanning && pulse ? 0.4 : 1)
        // Pulses only while the camera is focusing: a locked ring that animated for ever kept the screen redrawing.
        .animation(scanning ? .easeInOut(duration: 0.35).repeatForever() : .default, value: pulse)
        .onChange(of: scanning, initial: true) { _, scanning in pulse = scanning }
        .allowsHitTesting(false)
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

/**
 * Colour / black and white switch: "B&W", filled while B&W mode is on. B&W mode keeps its own stock and filter, and
 * colour mode its look and warmth, so the two can be swapped back and forth. Mirrors Android's MonoToggle.
 */
private struct MonoToggle: View {
    let on: Bool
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
        .padding(.horizontal, -4)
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
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Filter"))
    }
}

/** Brief translucent readout over the viewfinder when swiping stocks or toggling Film/B&W. */
private struct StockSwitchHud: View {
    let look: Look

    var body: some View {
        VStack(spacing: 2) {
            Text(tr(Looks.categoryLabel(look)).uppercased())
                .font(.caption2.weight(.semibold))
                .tracking(0.6)
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
            Text(look.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let note = look.note {
                Text(tr(note))
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08).opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.2), lineWidth: 1))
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
                if let mono { MonoToggle(on: mono, onChange: onMono) }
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

private struct SettingsSheet: View {
    @ObservedObject var vm: CameraViewModel
    @State private var confirmReset = false
    /** Cameras without RAW asks before it turns on (what their photos lose). */
    @State private var confirmNonRaw = false
    @State private var sharedFile: SharedFile?
    @State private var preparingShare = false

    /** A switch with a one-line hint; same rows and wording as Android's Settings. */
    private func row(_ title: String, _ hint: String?, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(title))
                if let hint { Text(tr(hint)).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func slider(_ title: String, value: Double, range: ClosedRange<Double>, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(tr(title))
            Slider(value: Binding(get: { value }, set: { set($0.rounded()) }), in: range, step: 1)
            Text("\(Int(value))").foregroundStyle(Color.cameraAccent).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CameraHelpRow()
                }
                Section(tr("Language")) {
                    Picker(tr("Interface language"), selection: Binding(get: { vm.settings.language }, set: vm.setLanguage)) {
                        ForEach(AppLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                }
                Section(tr("Photo")) {
                    Picker(tr("Raw format"), selection: Binding(get: { vm.settings.rawFormat }, set: vm.setRawFormat)) {
                        Text(tr("ProRAW: cleaner in low light")).tag(RawFormat.proRaw)
                        Text(tr("RAW: single exposure")).tag(RawFormat.bayer)
                    }
                    slider("Look strength", value: Double(vm.settings.strength), range: 0...100) { vm.setStrength(Float($0)) }
                    row("Grain", "Film grain on the viewfinder and photos",
                        Binding(get: { vm.settings.grain }, set: vm.setGrain))
                    row("Random light leak", "Adds a random film light leak to saved photos",
                        Binding(get: { vm.settings.randomLightLeak }, set: vm.setRandomLightLeak))
                    if vm.settings.randomLightLeak {
                        Picker(tr("Frequency"), selection: Binding(get: { vm.settings.randomLightLeakRate }, set: vm.setRandomLightLeakRate)) {
                            ForEach(CameraSettings.lightLeakRates, id: \.self) { rate in
                                Text(rate == CameraSettings.lightLeakSequenceSize ? tr("Every shot")
                                     : tr("%s of every %s shots", rate, CameraSettings.lightLeakSequenceSize)).tag(rate)
                            }
                        }
                        row("Short-side sprockets", "Also on the short edges; off keeps them on the long edges",
                            Binding(get: { vm.settings.shortSideSprockets }, set: vm.setShortSideSprockets))
                    }
                    NavigationLink {
                        FramesSettingsView(vm: vm)
                    } label: {
                        HStack {
                            Text(tr("Frames"))
                            Spacer()
                            Text(tr(vm.settings.photoFrame.label)).foregroundStyle(.secondary)
                        }
                    }
                    row("Instant capture", "Shoot again without waiting for the last photo",
                        Binding(get: { vm.settings.instantCapture }, set: vm.setInstantCapture))
                    // Where the law requires the click, iOS plays it anyway: shown on and locked.
                    row("Shutter sound", vm.shutterSoundRequired ? "Required on this iPhone" : nil,
                        Binding(get: { vm.settings.shutterSound || vm.shutterSoundRequired }, set: vm.setShutterSound))
                        .disabled(vm.shutterSoundRequired)
                    row("Cameras without RAW",
                        vm.settings.nonRawLenses ? "Shown; photos from them are lower quality" : "Hidden; only cameras with RAW are listed",
                        Binding(get: { vm.settings.nonRawLenses }, set: { on in
                            if on { confirmNonRaw = true } else { vm.setNonRawLenses(false) }
                        }))
                }
                Section(tr("Video")) {
                    Picker(tr("Frame rate"), selection: Binding(get: { vm.settings.videoFrameRate }, set: vm.setVideoFrameRate)) {
                        ForEach(VideoFrameRate.allCases, id: \.self) { rate in
                            Text(tr(rate.label)).tag(rate)
                        }
                    }
                    Picker(tr("Video quality"), selection: Binding(get: { vm.settings.videoQuality }, set: vm.setVideoQuality)) {
                        ForEach(VideoQuality.allCases, id: \.self) { q in
                            Text("\(tr(q.label)) · \(q.bitrate / 1_000_000) " + tr("Mbit/s")).tag(q)
                        }
                    }
                    row("Video stabilization", "The camera's own: crops the picture a little, only in video mode",
                        Binding(get: { vm.settings.videoStabilization }, set: vm.setVideoStabilization))
                    #if DEBUG
                    Picker(tr("Capture tier (Debug)"), selection: Binding(get: { vm.settings.videoTierPreference }, set: vm.setVideoTierPreference)) {
                        ForEach(VideoTierPreference.allCases, id: \.self) { pref in
                            Text(tr(pref.label)).tag(pref)
                        }
                    }
                    if !vm.activeVideoSummary.isEmpty {
                        Text(tr("Active: %s", vm.activeVideoSummary))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                    #endif
                }
                Section(tr("Viewfinder")) {
                    Picker(tr("Zoom mode"), selection: Binding(get: { vm.settings.zoomMode }, set: vm.setZoomMode)) {
                        Text(tr("Zoom: pinch across lenses")).tag(ZoomMode.zoom)
                        Text(tr("Lens switch: discrete lenses")).tag(ZoomMode.lensSwitch)
                    }
                    row("Track subject after tap", "Focus follows what you tapped",
                        Binding(get: { vm.settings.trackFocus }, set: vm.setTrackFocus))
                    row("QR codes", "Tap to open a link or copy the text or Wi-Fi password",
                        Binding(get: { vm.settings.scanQr }, set: vm.setScanQr))
                    row("Grid", nil, Binding(get: { vm.settings.showGrid }, set: vm.setShowGrid))
                    row("Keep screen on", "The phone doesn't lock by itself while the camera is open",
                        Binding(get: { vm.settings.keepScreenOn }, set: vm.setKeepScreenOn))
                    if #available(iOS 26.0, *) {
                        row("Smudged lens warning", "Tells you when the phone thinks the lens needs wiping",
                            Binding(get: { vm.settings.lensSmudgeWarning }, set: vm.setLensSmudgeWarning))
                    }
                    row("Level", nil, Binding(get: { vm.settings.showLevel }, set: vm.setShowLevel))
                    row("Histogram", nil, Binding(get: { vm.settings.showHistogram }, set: vm.setShowHistogram))
                    row("Shutter speed and ISO", "What the next photo will be shot at",
                        Binding(get: { vm.settings.showExposureInfo }, set: vm.setShowExposureInfo))
                }
                Section(tr("Saving")) {
                    row("Save as HEIC", vm.settings.saveHeic ? "About half a JPEG's size, 8-bit" : "JPEG (jpegli, 16-bit, 4:4:4)",
                        Binding(get: { vm.settings.saveHeic }, set: vm.setSaveHeic))
                    slider(vm.settings.saveHeic ? "HEIC quality" : "JPEG quality", value: Double(vm.settings.jpegQuality),
                           range: Double(CameraSettings.minQuality)...100) {
                        vm.setJpegQuality(Int($0))
                    }
                    row("Smaller photos", tr("%s px long side; off saves full size", CameraSettings.smallLongSide),
                        Binding(get: { vm.settings.smallExport }, set: vm.setSmallExport))
                    row("Keep raw (DNG)",
                        vm.settings.rawWithJpeg
                            ? "Saved to Photos › RawBoy Camera RAW (with JPEG)"
                            : "RAW only, saved to Photos › RawBoy Camera RAW",
                        Binding(get: { vm.settings.keepDng }, set: vm.setKeepDng))
                    if vm.settings.keepDng {
                        row("Also save JPEG", "Save a developed JPEG alongside each DNG",
                            Binding(get: { vm.settings.rawWithJpeg }, set: vm.setRawWithJpeg))
                        Picker(tr("Embedded preview"), selection: Binding(get: { vm.settings.rawPreview }, set: vm.setRawPreview)) {
                            Text(tr("3000 px (Q85)")).tag(RawPreview.p3000)
                            Text(tr("12 MP (Q85)")).tag(RawPreview.mp12)
                            Text(tr("Pure RAW (off)")).tag(RawPreview.none)
                        }
                    }
                    row("Geotag", "GPS position in the JPEG and DNG", Binding(get: { vm.settings.geotag }, set: vm.setGeotag))
                }
                Section(tr("Opening the camera")) {
                    row("Remember camera & settings", "Off: each start uses W, Yellow Portrait 400, default sliders",
                        Binding(get: { vm.settings.rememberLast }, set: vm.setRememberLast))
                }
                Section {
                    Button(tr("Reset settings to defaults"), role: .destructive) { confirmReset = true }
                }
                tuningSection
                Section {
                    ForEach(Edition.credits, id: \.self) { line in
                        Text(tr(line)).font(.caption).foregroundStyle(.secondary)
                    }
                    NavigationLink(tr("Open-source licences")) { LicensesView() }
                }
            }
            .navigationTitle(tr("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $sharedFile) { ActivityView(items: [$0.url]) }
            .confirmationDialog(tr("Reset settings to defaults?"), isPresented: $confirmReset, titleVisibility: .visible) {
                Button(tr("Reset"), role: .destructive) { vm.resetSettings() }
                Button(tr("Cancel"), role: .cancel) {}
            } message: {
                Text(tr("Photo, capture, viewfinder and look settings return to their defaults. Learned camera calibration is kept."))
            }
            .alert(tr("Show cameras without RAW?"), isPresented: $confirmNonRaw) {
                Button(tr("Show them")) { vm.setNonRawLenses(true) }
                Button(tr("Cancel"), role: .cancel) {}
            } message: {
                Text(tr("Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed JPEG. "
                    + "RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights and shadows, "
                    + "and the phone's noise reduction and sharpening already baked in. No DNG is kept for them."))
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension SettingsSheet {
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

/**
 * Volume up / down and the Camera Control button take a photo (one per press, on release), as Android's volume keys;
 * no volume change while the camera runs. Not while the settings or the help are open. iOS 18+ (the SwiftUI capture event).
 */
private struct HardwareShutter: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onCameraCaptureEvent(isEnabled: enabled) { event in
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
 * The camera screen's four parts in one layout, so the viewfinder's Metal view stays when the phone turns. Portrait:
 * the bar on top, the viewfinder at full width right under it (narrower only where the height doesn't allow), the
 * button rows at the bottom and the stock name in the space between.
 * Landscape: the bar a column at the left edge, the viewfinder, the controls a `controlsWidth` column and the shutter
 * column at the right edge, where the right thumb is. Port of Android's `CameraLayout`.
 */
private struct CameraLayout: Layout {
    let landscape: Bool
    let controlsWidth: CGFloat
    /** The viewfinder's upright width over height (portrait). */
    let aspect: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let bar = subviews[0], viewfinder = subviews[1], controls = subviews[2], shutter = subviews[3]
        let w = bounds.width, h = bounds.height
        if landscape {
            let barW = bar.sizeThatFits(ProposedViewSize(width: nil, height: h)).width
            let shutterW = shutter.sizeThatFits(ProposedViewSize(width: nil, height: h)).width
            let cw = min(controlsWidth, w * 0.3)
            let vw = max(w - barW - cw - shutterW, 0)
            bar.place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: ProposedViewSize(width: barW, height: h))
            viewfinder.place(at: CGPoint(x: bounds.minX + barW, y: bounds.minY), proposal: ProposedViewSize(width: vw, height: h))
            controls.place(at: CGPoint(x: bounds.maxX - shutterW - cw, y: bounds.minY), proposal: ProposedViewSize(width: cw, height: h))
            shutter.place(at: CGPoint(x: bounds.maxX - shutterW, y: bounds.minY), proposal: ProposedViewSize(width: shutterW, height: h))
        } else {
            let barH = bar.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let shutterH = shutter.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let controlsH = controls.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            let vh = min(w / aspect, max(h - barH - shutterH - controlsH, 0))
            bar.place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: ProposedViewSize(width: w, height: barH))
            viewfinder.place(at: CGPoint(x: bounds.minX, y: bounds.minY + barH), proposal: ProposedViewSize(width: w, height: vh))
            controls.place(at: CGPoint(x: bounds.minX, y: bounds.minY + barH + vh),
                           proposal: ProposedViewSize(width: w, height: max(h - barH - vh - shutterH, 0)))
            shutter.place(at: CGPoint(x: bounds.minX, y: bounds.maxY - shutterH), proposal: ProposedViewSize(width: w, height: shutterH))
        }
    }
}

/// Thin lines at the thirds of the viewfinder; they take no touches.
private struct GridOverlay: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            for i in 1...2 {
                let x = size.width * CGFloat(i) / 3, y = size.height * CGFloat(i) / 3
                path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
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
