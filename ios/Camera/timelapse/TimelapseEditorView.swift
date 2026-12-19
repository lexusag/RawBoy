import AVFoundation
import RawBoyEngine
import SwiftUI
import UIKit

/**
 * The quick edit of one timelapse (design page 22): the picture as it will be exported, the trim bar, the speed chips,
 * Loop and Crop, and the export sheet. Every touch target is at least 44 pt.
 */
struct TimelapseEditorView: View {
    @StateObject private var model: TimelapseEditorModel
    let onClose: () -> Void
    @State private var showExport = false
    @State private var panel: Panel?

    /** The tools that open a strip of their own under the row. */
    private enum Panel { case film, stabilize, blur }

    init(manifest: TimelapseManifest, saveToPhotos: @escaping (URL) async -> Error?, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: TimelapseEditorModel(manifest: manifest, saveToPhotos: saveToPhotos))
        self.onClose = onClose
    }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.07).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack(alignment: .topLeading) {
                    TimelapsePlayerView(player: model.player)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { model.togglePlay() }
                        .accessibilityLabel(tr("Timelapse preview"))
                        .accessibilityAddTraits(.isButton)
                    if let still = model.scrubFrame {
                        filmSampleView(still, label: false)
                    } else if let sample = model.filmSample {
                        filmSampleView(sample, label: true)
                    }
                    if let p = model.previewProgress {
                        Text(tr("Preparing the preview %s%%", "\(Int((p * 100).rounded()))"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.6), in: Capsule())
                            .foregroundColor(.white)
                            .padding(8)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .allowsHitTesting(false)
                    }
                }
                controls
            }
            NoticeStack(notices: $model.notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
                .padding(.top, 64)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let job = model.job {
                progressCard(job)
            }
        }
        .preferredColorScheme(.dark)
        // Plain: the system's Button Shapes would draw a capsule behind every one of our own shapes.
        .buttonStyle(.plain)
        .onAppear {
            model.appeared()
            model.notices.post(Notice(tr("The original stays in RawBoy until you export it. Deleting the app deletes it."),
                                      key: "timelapseOriginal"))
        }
        .onDisappear { model.disappeared() }
        .sheet(isPresented: $showExport, onDismiss: { model.setCovered(model.shareURLs != nil) }) {
            TimelapseExportSheet(model: model, dismiss: { showExport = false })
                .presentationDetents([.medium, .large])
        }
        .onChange(of: showExport) { _, open in model.setCovered(open || model.shareURLs != nil) }
        .sheet(isPresented: Binding(get: { model.shareURLs != nil }, set: { if !$0 { model.shareURLs = nil } })) {
            GalleryShareSheet(items: model.shareURLs ?? [])
        }
        .onChange(of: model.shareURLs == nil) { _, none in model.setCovered(!none || showExport) }
    }

    // MARK: - Pieces

    private var topBar: some View {
        HStack(spacing: 8) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(tr("Close"))
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.dateText(model.manifest.created))
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Text(tr("TIMELAPSE") + " · " + Self.clock(model.manifest.duration))
                    .font(.caption2)
                    .foregroundColor(.accentColor)
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            HStack {
                Text(Self.clock(model.edits.clampedTrim(duration: model.manifest.duration).start * model.manifest.duration)
                    + " – " + Self.clock(model.edits.clampedTrim(duration: model.manifest.duration).end * model.manifest.duration))
                Spacer()
                Text(tr("%s frames · %s fps", model.manifest.frameCount, Int(model.manifest.fps.rounded())))
            }
            .font(.caption2.monospacedDigit())
            .foregroundColor(.white.opacity(0.6))
            .padding(.horizontal, 20)

            TimelapseTrimBar(strip: model.strip, start: model.edits.trimStart, end: model.edits.trimEnd,
                             setStart: model.setTrimStart, setEnd: model.setTrimEnd,
                             begin: model.beginScrub, finish: model.endScrub)
                .frame(height: 54)
                .padding(.horizontal, 20)

            HStack(spacing: 8) {
                ForEach(TimelapseEdits.speeds, id: \.self) { speed in
                    let active = model.edits.speed == speed
                    Button { model.setSpeed(speed) } label: {
                        Text("\(speed)×")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(active ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(active ? Color(red: 0.1, green: 0.07, blue: 0.02) : .white)
                    }
                    .accessibilityLabel(tr("Speed %s times", speed))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    tool(icon: "repeat", title: tr("Loop"), on: model.edits.loop) { model.toggleLoop() }
                    tool(icon: "arrow.left.arrow.right", title: tr("Boomerang"), on: model.edits.boomerang) { model.toggleBoomerang() }
                    tool(icon: "crop", title: cropTitle, on: model.edits.crop != .original) { model.cycleCrop() }
                    tool(icon: "film", title: tr("Film"), on: model.edits.film != nil || panel == .film) { toggle(.film) }
                    tool(icon: "gyroscope", title: tr("Stabilize"), on: model.edits.stabilize != .off || panel == .stabilize) { toggle(.stabilize) }
                    tool(icon: "wind", title: tr("Blur"), on: model.edits.blurFrames > 1 || panel == .blur) { toggle(.blur) }
                }
                .padding(.horizontal, 20)
            }
            if let panel {
                panelView(panel)
                    .padding(.horizontal, 20)
            }

            Button { showExport = true } label: {
                Text(tr("Export") + " · " + Self.clock(model.outputSeconds))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14))
                    .foregroundColor(Color(red: 0.1, green: 0.07, blue: 0.02))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .padding(.top, 8)
        .background(Color(white: 0.11))
    }

    private func toggle(_ next: Panel) { withAnimation(.easeOut(duration: 0.15)) { panel = panel == next ? nil : next } }

    /** The film look at a glance, over the player: a sample picture, not the render. */
    private func filmSampleView(_ sample: CGImage, label: Bool) -> some View {
        let aspect = model.edits.crop.aspect ?? Double(sample.width) / Double(max(1, sample.height))
        return ZStack {
            Color.black
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .overlay(Image(decorative: sample, scale: 1).resizable().scaledToFill())
                .clipped()
                .overlay(alignment: .topLeading) {
                    if label { Text(tr("Sample picture"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: Capsule())
                        .foregroundColor(.white)
                        .padding(8) }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func panelView(_ panel: Panel) -> some View {
        switch panel {
        case .film:
            VStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip(tr("Off"), on: model.edits.film == nil) { model.setFilm(nil) }
                        ForEach(TimelapseFilm.looks) { look in
                            chip(look.name, on: model.edits.film == look.id) { model.setFilm(look.id) }
                        }
                    }
                }
                if model.edits.film != nil {
                    slider(tr("Strength"), value: model.edits.filmStrength, set: model.setFilmStrength)
                    Text(tr("The preview is rendered the way the export will be. A sample picture shows meanwhile."))
                        .font(.caption).foregroundColor(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .stabilize:
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(TimelapseEdits.Stabilize.allCases, id: \.self) { mode in
                        chip(stabilizeTitle(mode), on: model.edits.stabilize == mode) { model.setStabilize(mode) }
                    }
                }
                Text(tr("Smooths the camera's shake and crops the edges a little."))
                    .font(.caption).foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .blur:
            VStack(spacing: 8) {
                slider(tr("Motion blur"), value: model.edits.motionBlur, set: model.setMotionBlur)
                    .disabled(!model.blurAvailable)
                    .opacity(model.blurAvailable ? 1 : 0.4)
                Text(model.blurAvailable
                     ? tr("Blends the pictures between two shown ones. The preview is rendered the way the export will be.")
                     : tr("Motion blur needs a speed of 4× or more."))
                    .font(.caption).foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func stabilizeTitle(_ mode: TimelapseEdits.Stabilize) -> String {
        switch mode {
        case .off: tr("Off")
        case .light: tr("Light")
        case .strong: tr("Strong")
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minWidth: 64, minHeight: 44)
                .background(on ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 10))
                .foregroundColor(on ? Color(red: 0.1, green: 0.07, blue: 0.02) : .white)
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func slider(_ title: String, value: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.subheadline).foregroundColor(.white)
            Slider(value: Binding(get: { Double(value) }, set: { set(Int($0.rounded())) }), in: 0...100)
                .tint(.accentColor)
            Text("\(value)").font(.subheadline.monospacedDigit()).foregroundColor(.white.opacity(0.7))
                .frame(width: 36, alignment: .trailing)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private var cropTitle: String {
        switch model.edits.crop {
        case .original: tr("Crop")
        case .portrait9x16: "9:16"
        case .square: "1:1"
        case .portrait4x5: "4:5"
        }
    }

    private func tool(icon: String, title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17, weight: .medium))
                Text(title).font(.caption2.weight(.medium))
            }
            .frame(width: 64, height: 52)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
            .foregroundColor(on ? .accentColor : .white)
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func progressCard(_ job: TimelapseJob) -> some View {
        VStack(spacing: 12) {
            ProgressView(value: model.progress)
                .tint(.accentColor)
                .frame(width: 200)
            Text(job == .gif ? tr("Making the GIF…") : tr("Rendering the video…"))
                .font(.subheadline)
                .foregroundColor(.white)
            Button(tr("Cancel")) { model.cancelExport() }
                .font(.subheadline.weight(.semibold))
                .frame(minWidth: 88, minHeight: 44)
        }
        .padding(20)
        .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 16))
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func dateText(_ date: Date) -> String { dateFormatter.string(from: date) }
}

// MARK: - Player

/** The composition's picture, fitted; no controls (a tap plays and pauses). */
private struct TimelapsePlayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ view: PlayerLayerView, context: Context) {}

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - Trim

/**
 The source as a strip of pictures with a handle at each end of the kept piece. A handle is 12 pt to look at and 44 pt
 wide to grab.
 */
struct TimelapseTrimBar: View {
    let strip: [CGImage]
    let start: Double
    let end: Double
    let setStart: (Double) -> Void
    let setEnd: (Double) -> Void
    /** A handle is taken / let go: the preview shows the picture under it meanwhile. */
    let begin: () -> Void
    let finish: () -> Void

    @State private var startAtDrag: Double?
    @State private var endAtDrag: Double?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(Array(strip.enumerated()), id: \.offset) { _, image in
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: strip.isEmpty ? 0 : w / CGFloat(strip.count), height: geo.size.height)
                            .clipped()
                    }
                }
                .frame(width: w, height: geo.size.height, alignment: .leading)
                .background(Color(white: 0.16))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                // What the trim drops, dimmed.
                Rectangle().fill(Color.black.opacity(0.6))
                    .frame(width: max(0, w * start), height: geo.size.height)
                Rectangle().fill(Color.black.opacity(0.6))
                    .frame(width: max(0, w * (1 - end)), height: geo.size.height)
                    .offset(x: w * end)

                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .frame(width: max(0, w * (end - start)), height: geo.size.height)
                    .offset(x: w * start)

                handle(height: geo.size.height)
                    .offset(x: w * start - 22 + 6)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if startAtDrag == nil { begin() }
                            let base = startAtDrag ?? start
                            startAtDrag = base
                            setStart(base + Double(drag.translation.width / max(1, w)))
                        }
                        .onEnded { _ in startAtDrag = nil; finish() })
                    .accessibilityLabel(tr("Trim start"))
                    .accessibilityValue("\(Int((start * 100).rounded()))%")
                    .accessibilityAdjustableAction { direction in
                        // Each step is 2% of the clip; the setter keeps the handles apart.
                        begin()
                        setStart(start + (direction == .increment ? 0.02 : -0.02))
                        finish()
                    }
                handle(height: geo.size.height)
                    .offset(x: w * end - 22 - 6)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if endAtDrag == nil { begin() }
                            let base = endAtDrag ?? end
                            endAtDrag = base
                            setEnd(base + Double(drag.translation.width / max(1, w)))
                        }
                        .onEnded { _ in endAtDrag = nil; finish() })
                    .accessibilityLabel(tr("Trim end"))
                    .accessibilityValue("\(Int((end * 100).rounded()))%")
                    .accessibilityAdjustableAction { direction in
                        // Each step is 2% of the clip; the setter keeps the handles apart.
                        begin()
                        setEnd(end + (direction == .increment ? 0.02 : -0.02))
                        finish()
                    }
            }
        }
    }

    private func handle(height: CGFloat) -> some View {
        ZStack {
            Color.clear
            Capsule().fill(Color.accentColor).frame(width: 12, height: height)
            Capsule().fill(Color.black.opacity(0.5)).frame(width: 2, height: height * 0.4)
        }
        .frame(width: 44, height: max(44, height))
        .contentShape(Rectangle())
    }
}

// MARK: - Export sheet

private struct TimelapseExportSheet: View {
    @ObservedObject var model: TimelapseEditorModel
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Text(tr("Export"))
                .font(.headline)
                .padding(.top, 20)
                .padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 10) {
                    exportRow(icon: "square.and.arrow.down", title: tr("Save the video to Photos"),
                        detail: "MP4, " + TimelapseEditorView.clock(model.outputSeconds) + estimateText) {
                        dismiss()
                        model.exportVideo(toPhotos: true)
                    }
                    VStack(spacing: 10) {
                        exportRow(icon: "photo.stack", title: "GIF",
                            detail: tr("about %s", ByteCountFormatter.string(fromByteCount: model.gifEstimate, countStyle: .file))) {
                            dismiss()
                            model.exportGif()
                        }
                        if model.gifCut {
                            Text(tr("A GIF holds at most 30 seconds: the rest is cut."))
                                .font(.caption)
                                .foregroundColor(NoticeColors.warning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    exportRow(icon: "square.and.arrow.up", title: tr("Share"), detail: tr("The video file")) {
                        dismiss()
                        model.exportVideo(toPhotos: false)
                    }
                    exportRow(icon: "folder", title: tr("Original to Files"),
                        detail: ByteCountFormatter.string(fromByteCount: model.manifest.bytes, countStyle: .file)) {
                        dismiss()
                        // The share sheet can be presented only after this sheet is gone.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.shareOriginal() }
                    }
                    Text(tr("Photos gets only the finished video. The original stays in RawBoy."))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .background(Color(white: 0.11))
        .preferredColorScheme(.dark)
        // Plain: the system's Button Shapes would draw a capsule behind every one of our own shapes.
        .buttonStyle(.plain)
    }

    /** ", about 2 min to render" when the effects make the render slow. */
    private var estimateText: String {
        guard let seconds = model.renderEstimate, seconds >= 20 else { return "" }
        let minutes = max(1, Int((seconds / 60).rounded()))
        return ", " + tr("about %s min to render", minutes)
    }

    private func exportRow(icon: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .frame(width: 28)
                Text(title).font(.body)
                Spacer()
                Text(detail).font(.footnote).foregroundColor(.white.opacity(0.6))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .frame(minHeight: 52)
            .background(Color(white: 0.16), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
