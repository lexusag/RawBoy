import RawBoyEngine
import SwiftUI
import UIKit

/** The editor that fits what is in a timelapse's package: a RAW series has one of its own. */
struct TimelapseEditor: View {
    let manifest: TimelapseManifest
    let saveToPhotos: (URL) async -> Error?
    let onClose: () -> Void
    /** Opened from the tile's menu for its export alone. */
    var exports = false

    var body: some View {
        Group {
            if manifest.isSeries {
                SeriesEditorView(manifest: manifest, exports: exports, onClose: onClose)
            } else {
                TimelapseEditorView(manifest: manifest, saveToPhotos: saveToPhotos, onClose: onClose)
            }
        }
        // Compressing a series waits meanwhile.
        .onAppear { TimelapseStore.editorOpen = true }
        .onDisappear { TimelapseStore.editorOpen = false }
    }
}

/** "The whole series" (design page 43): the picture, the strip with its trim, and four tabs. One edit is every frame's. */
struct SeriesEditorView: View {
    @StateObject private var model: SeriesEditorModel
    @ObservedObject private var exporter = SeriesExports.shared
    let exports: Bool
    let onClose: () -> Void
    @State private var showExport = false
    @State private var showProgress = false
    @State private var filesOpen = false

    init(manifest: TimelapseManifest, exports: Bool, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: SeriesEditorModel(manifest))
        self.exports = exports
        self.onClose = onClose
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                topBar
                if wide {
                    HStack(spacing: 12) {
                        stage
                        VStack(spacing: 10) {
                            Spacer(minLength: 0)
                            trim
                            panel
                            Spacer(minLength: 0)
                            tabs
                        }
                        .frame(width: min(380, geo.size.width * 0.46))
                    }
                } else {
                    stage
                    trim.padding(.top, 10)
                    panel.frame(height: 150)
                    tabs
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) {
            NoticeStack(notices: $exporter.notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
                .padding(.top, 60)
                .padding(.horizontal, 16)
        }
        .preferredColorScheme(.dark)
        .buttonStyle(.plain)
        .onAppear {
            model.open()
            if exporter.job?.id == model.manifest.id { showProgress = true }
        }
        // Asked for from the gallery: once the first frame is read, as the export needs the develop and a sheet the screen.
        .onChange(of: model.params != nil) { _, ready in
            if ready, exports, exporter.job == nil { showExport = true }
        }
        .onDisappear { model.close() }
        // Made already: the menu, as soon as this sheet is gone.
        .sheet(isPresented: $showExport, onDismiss: exporter.share) {
            SeriesExportSheet(model: model, start: startExport, files: { showExport = false; filesOpen = true })
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showProgress, onDismiss: {
            exporter.watched = false
            exporter.share()
        }) {
            SeriesProgressSheet(exporter: exporter, manifest: model.manifest, close: { showProgress = false })
                .presentationDetents([.medium])
        }
        .onChange(of: exporter.job == nil) { _, none in if none { showProgress = false } }
        .onChange(of: showProgress) { _, up in if up { exporter.watched = true } }
        .sheet(isPresented: $filesOpen) {
            if let folder = SeriesFolder(model.manifest) { FolderExporter(folder: folder).ignoresSafeArea() }
        }
    }

    private func startExport(_ kind: SeriesExports.Kind) {
        showExport = false
        guard let state = model.exportState else { return }
        model.stop()
        exporter.start(kind, model.manifest, state: state)
        // The progress stands where the sheet was, once that is gone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showProgress = exporter.job?.id == model.manifest.id }
    }

    // MARK: - Bar

    private var topBar: some View {
        ZStack {
            Text(tr("The whole series"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
            HStack(spacing: 0) {
                icon("chevron.left", tr("Close"), id: "series.close", action: onClose)
                icon("arrow.uturn.backward", tr("Undo"), enabled: model.canUndo, id: "series.undo", action: model.undo)
                icon("arrow.uturn.forward", tr("Redo"), enabled: model.canRedo, id: "series.redo", action: model.redo)
                Spacer()
                icon("square.and.arrow.up", tr("Export"), enabled: model.params != nil, id: "series.export") {
                    if exporter.job?.id == model.manifest.id { showProgress = true } else { showExport = true }
                }
                Menu {
                    Button(action: model.resetAll) { Label(tr("Back to how it was shot"), systemImage: "arrow.counterclockwise") }
                        .disabled(!model.edited)
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 17, weight: .medium)).foregroundStyle(.white).frame(width: 44, height: 44)
                }
                .accessibilityLabel(tr("More"))
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 48)
    }

    private func icon(_ name: String, _ label: String, enabled: Bool = true, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.35))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    // MARK: - The picture

    private var stage: some View {
        ZStack {
            if let picture = model.picture {
                Image(decorative: picture, scale: 1).resizable().scaledToFit()
                    .overlay { GeometryReader { geo in cropLayer(geo.size) } }
                    // On the picture itself, whose size follows the crop.
                    .overlay(alignment: .topLeading) { tag("\(trFrames(model.count)) · \(IntervalText.name(model.series.format))").padding(8) }
                    .overlay(alignment: .topTrailing) { tag(tr(model.comparing ? "as shot" : "preview")).padding(8) }
            } else if model.missing {
                Text(tr("The frames can't be opened. If they are on an SSD, connect it."))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.72)).multilineTextAlignment(.center).padding(32)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { playButton.padding(.bottom, 4) }
        .contentShape(Rectangle())
        // Held: the series as it was shot, as in the photo editor.
        .onLongPressGesture(minimumDuration: 0.25, maximumDistance: 12, perform: { model.comparing = true },
                            onPressingChanged: { if !$0 { model.comparing = false } })
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func cropLayer(_ size: CGSize) -> some View {
        if model.tab == .crop, model.cropped {
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4)
                    .onChanged { model.moveCrop(dx: $0.translation.width / max(1, size.width), dy: $0.translation.height / max(1, size.height)) }
                    .onEnded { _ in model.endCrop() })
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Color.black.opacity(0.65), in: Capsule())
            .allowsHitTesting(false)
    }

    private var playButton: some View {
        Button(action: model.togglePlay) {
            HStack(spacing: 5) {
                Image(systemName: model.playing ? "pause.fill" : "play.fill").font(.system(size: 11))
                Text(TimelapseEditorView.clock(model.clock)).monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.black.opacity(0.65), in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(model.params == nil)
        .accessibilityLabel(tr(model.playing ? "Pause" : "Play"))
        .accessibilityIdentifier("series.play")
    }

    private var trim: some View {
        TimelapseTrimBar(strip: model.strip, start: model.series.trimStart, end: model.series.trimEnd,
                         setStart: model.setTrimStart, setEnd: model.setTrimEnd, begin: model.beginTrim, finish: model.endTrim)
            .overlay {
                GeometryReader { geo in
                    let w = geo.size.width, x = w * (Double(model.index) + 0.5) / Double(max(1, model.count))
                    Capsule().fill(.white).frame(width: 3, height: geo.size.height + 8).position(x: x, y: geo.size.height / 2)
                        .allowsHitTesting(false)
                    // Between the handles the strip scrubs.
                    let from = w * model.series.trimStart + 28, to = w * model.series.trimEnd - 28
                    if to > from {
                        Color.clear.contentShape(Rectangle())
                            .frame(width: to - from, height: geo.size.height)
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("series.strip"))
                                .onChanged { model.scrub(to: $0.location.x / w) }
                                .onEnded { model.scrub(to: $0.location.x / w, resting: true) })
                            .offset(x: from)
                    }
                }
                .accessibilityHidden(true)
            }
            .coordinateSpace(name: "series.strip")
            .frame(height: 44)
            .padding(.horizontal, 16)
            .disabled(model.params == nil)
    }

    // MARK: - Tabs

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(SeriesTab.allCases, id: \.self) { tab in
                let on = tab == model.tab
                Button { model.tab = tab } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon).font(.system(size: 17))
                        Text(tr(tab.title)).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(on ? 1 : 0.6))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(on ? EditorStyle.button : .clear, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topTrailing) {
                        Circle().fill(NoticeColors.lock).frame(width: 5, height: 5).padding(8).opacity(edited(tab) ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityValue(edited(tab) ? tr("Edited") : "")
                .accessibilityIdentifier("series.tab.\(tab.rawValue)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }

    private func edited(_ tab: SeriesTab) -> Bool {
        switch tab {
        case .look: model.params?.lookPick != nil
        case .adjust: model.adjusted
        case .clip: model.series.every != 1 || model.series.fps != IntervalForecast.clipFps
        case .crop: model.cropped
        }
    }

    @ViewBuilder private var panel: some View {
        Group {
            switch model.tab {
            case .look: looks
            case .adjust: adjust
            case .clip: clip
            case .crop: crop
            }
        }
        .disabled(model.params == nil)
        .opacity(model.params == nil ? 0.4 : 1)
        .frame(maxWidth: .infinity)
    }

    private var looks: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LookCard.all) { card in
                            let on = model.isPicked(card)
                            Button { model.pick(card) } label: { chip(card.pick == nil ? tr(card.title) : card.title, on: on) }
                                .accessibilityAddTraits(on ? .isSelected : [])
                                .id(card.id)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .onAppear { if let c = LookCard.all.first(where: model.isPicked) { proxy.scrollTo(c.id, anchor: .center) } }
            }
            Text(tr("The look is the same on every frame of the series."))
                .font(.caption2).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 16)
        }
    }

    private var adjust: some View {
        let d = model.dial, v = model.value(d)
        return VStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.dials, id: \.self) { item($0) }
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 56)
            HStack(spacing: 4) {
                Color.clear.frame(width: 44, height: 44)
                ValueRuler(title: tr(d.title), spoken: d.text(v), scale: d, value: v, home: model.homeValue(d), range: model.range(d),
                           enabled: model.params != nil, begin: model.beginDrag, move: model.drag(to:), end: model.endDrag,
                           reset: { model.reset(d) }, nudge: { model.nudge(d, up: $0) })
                    .id(d)
                ResetValue(shown: !model.isHome(d)) { model.reset(d) }
            }
            .frame(height: 76)
            .padding(.horizontal, 8)
        }
    }

    private func item(_ d: EditDial) -> some View {
        let on = d == model.dial, home = model.isHome(d)
        return Button { if !model.dragging { model.dial = d } } label: {
            VStack(spacing: 3) {
                Text(tr(d.title)).font(.system(size: 11, weight: .medium))
                Text(d.text(model.value(d), turning: on && model.dragging)).font(.system(size: 15, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(on ? NoticeColors.lock : .white.opacity(home ? 0.6 : 1))
            .lineLimit(1)
            .frame(minWidth: 64, minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(d.title))
        .accessibilityValue(d.text(model.value(d)))
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("series.\(d.rawValue)")
    }

    private var clip: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                label(tr("Frames per second"))
                HStack(spacing: 6) {
                    ForEach(TimelapseManifest.Series.rates, id: \.self) { rate in
                        option("\(rate)", on: model.series.fps == rate, id: "series.fps.\(rate)") { model.applySeries { $0.fps = rate } }
                    }
                }
                label(tr("Which frames to take"))
                HStack(spacing: 6) {
                    ForEach(TimelapseManifest.Series.steps, id: \.self) { step in
                        option(tr(step == 1 ? "All" : step == 2 ? "Every 2nd" : "Every 4th"), on: model.series.every == step, id: "series.every.\(step)") {
                            model.applySeries { $0.every = step }
                        }
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                label(tr("Clip"))
                Text(TimelapseEditorView.clock(model.clipSeconds)).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 16)
    }

    private var crop: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    option(tr("As shot"), on: !model.cropped, id: "series.crop.shot") { model.setShape(.full) }
                    ForEach([FrameAspect.sixteenNine, .square, .fourFive, .cinema], id: \.self) { a in
                        option(a.rawValue, on: model.cropped && model.shape == a, id: "series.crop.\(a.rawValue)") { model.setShape(a) }
                    }
                }
                .padding(.horizontal, 16)
            }
            Text(tr("Drag the picture to choose what stays in the frame."))
                .font(.caption2).foregroundStyle(.white.opacity(model.cropped ? 0.6 : 0)).padding(.horizontal, 16)
        }
    }

    private func label(_ text: String) -> some View { Text(text).font(.caption2).foregroundStyle(.white.opacity(0.6)) }

    private func chip(_ text: String, on: Bool) -> some View {
        Text(text).font(.caption.weight(.semibold)).lineLimit(1)
            .foregroundStyle(on ? .black : .white)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(on ? NoticeColors.lock : EditorStyle.button, in: Capsule())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }

    private func option(_ text: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { chip(text, on: on) }
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier(id)
    }
}

// MARK: - Export

private struct SeriesExportSheet: View {
    @ObservedObject var model: SeriesEditorModel
    let start: (SeriesExports.Kind) -> Void
    let files: () -> Void

    var body: some View {
        let clip = TimelapseEditorView.clock(model.clipSeconds), fps = model.series.fps
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(spacing: 6) {
                    Text(tr("Export")).font(.headline)
                    Text("\(trFrames(model.picked.count)) · \(tr("clip %s", clip)) · \(tr("%s fps", fps))").font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 22)
                VStack(spacing: 0) {
                    row(tr("Fast video"), "1080p · " + time(.fast), id: "fast") { start(.fast) }
                    line
                    row(tr("Final video"), "4K · " + time(.final), id: "final") { start(.final) }
                    line
                    row("GIF", tr("%s px · %s fps", SeriesExports.gifWidth, SeriesExports.gifFps) + " · " + time(.gif), id: "gif") { start(.gif) }
                    line
                    row(tr("Originals to Files"), "\(model.count) \(model.series.format.fileExtension.uppercased()) · ≈ \(FreeSpaceWidget.size(model.manifest.bytes))", id: "files", action: files)
                }
                .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 14))
                Text(tr("The time is approximate and depends on how warm the iPhone is. When the video or the GIF is ready, the iPhone's menu opens: save it or share it."))
                if model.clipSeconds > Double(SeriesExports.gifSeconds) { Text(tr("A GIF holds at most 30 seconds: the rest is cut.")) }
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
        }
        .background(Color(white: 0.11).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .buttonStyle(.plain)
    }

    private func time(_ kind: SeriesExports.Kind) -> String {
        guard let format = model.manifest.series?.format else { return "" }
        if let state = model.exportState, SeriesExports.isMade(kind, model.manifest, state: state, frames: model.count) { return tr("ready") }
        let frames = kind == .gif ? SeriesExports.gifFrames(model.picked.count, fps: model.series.fps) : model.picked.count
        return IntervalText.time(SeriesPace().seconds(format, kind, frames: frames))
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.leading, 14) }

    private func row(_ title: String, _ detail: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Text(detail).font(.footnote.monospacedDigit())
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("series.export.\(id)")
    }
}

/** What a series export has to say while its editor is closed: that the video is ready, or why it isn't. */
struct SeriesNotices: View {
    @ObservedObject private var exporter = SeriesExports.shared

    var body: some View {
        if !exporter.notices.isEmpty { NoticeStack(notices: $exporter.notices, maxWidth: 328, dismissLabel: tr("Dismiss")) }
    }
}

private struct SeriesProgressSheet: View {
    @ObservedObject var exporter: SeriesExports
    let manifest: TimelapseManifest
    let close: () -> Void
    @State private var stopping = false

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 6) {
                Text(tr(exporter.job?.kind == .gif ? "Making the GIF" : "Making the video")).font(.headline)
                if let kind = exporter.job?.kind, let series = manifest.series, kind != .gif {
                    Text("\(kind == .fast ? "1080p" : "4K") · \(tr("%s fps", series.fps))").font(.caption).foregroundStyle(.white.opacity(0.6))
                }
            }
            .padding(.top, 24)
            if let job = exporter.job {
                Text("\(Int(job.fraction * 100))%").font(.title2.weight(.semibold).monospacedDigit())
                ProgressView(value: job.fraction).tint(NoticeColors.lock)
                Text(tr("%s of %s frames", job.done, job.total) + (job.left.map { " · " + tr("%s left", FreeSpaceWidget.span($0)) } ?? ""))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
            Text(exporter.hot ? tr("The iPhone is too hot. The export goes on by itself when it cools down.")
                 : tr("The export goes on while RawBoy is open. The series' tile shows how far it is."))
                .font(.caption).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Button(action: close) {
                Text(tr("Hide")).font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(white: 0.24), in: Capsule())
            }
            .accessibilityIdentifier("series.export.hide")
            // Not once it has finished: the sheet is still up while it closes.
            Button { stopping = exporter.job != nil } label: {
                Text(tr("Stop the export")).font(.subheadline)
                    .foregroundStyle(RawBoyColors.danger)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("series.export.cancel")
        }
        // Finished while the question was up: nothing left to stop.
        .onChange(of: exporter.job == nil) { _, none in if none { stopping = false } }
        .alert(tr("Stop the export?"), isPresented: $stopping) {
            Button(tr("Stop"), role: .destructive) {
                exporter.cancel()
                close()
            }
            Button(tr("Go on"), role: .cancel) {}
        } message: {
            Text(tr("The next export starts over."))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .background(Color(white: 0.11).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .buttonStyle(.plain)
    }
}

/** Copies the folder of the originals where the person picks in Files. */
private struct FolderExporter: UIViewControllerRepresentable {
    /** Keeps a drive's folder open while the picker is. */
    let folder: SeriesFolder

    func makeCoordinator() -> SeriesFolder { folder }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [folder.url], asCopy: true)
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
