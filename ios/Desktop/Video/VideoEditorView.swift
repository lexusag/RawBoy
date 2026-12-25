import RawBoyEngine
import SwiftUI

/**
 * Video mode's window content: the versions and what the preview shows, the preview itself, the edit bar, the timeline
 * and, on the right, the settings of what is selected or of the whole video.
 */
struct VideoEditorView: View {
    /** What the side panel's settings have to fit into. */
    static let panelWidth = 282.0
    /** The side panel itself. A classic scroll bar takes room of its own: it gets the right margin, so that nothing moves over for it. */
    static let sideWidth: CGFloat = 14 + CGFloat(panelWidth) + max(14, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))

    @ObservedObject var model: VideoEditorModel
    @AppStorage("desktop.video.timelineHeight") private var timelineHeight = 210.0
    @State private var heightFrom: Double?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                VideoVersionBar(model: model)
                VideoPreview(model: model).frame(minHeight: 200)
                VideoEditBar(model: model)
                    .overlay(alignment: .top) { grabber }
                VideoTimelineStrip(model: model).frame(height: min(520, max(130, timelineHeight)))
            }
            // Neither side ever takes room from the other, whatever is in it.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
            Divider()
            ScrollView {
                VideoInspector(model: model).frame(width: Self.panelWidth, alignment: .leading).padding(.leading, 14).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: Self.sideWidth).clipped()
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .sheet(isPresented: $model.showingExport) { VideoExportSheet(model: model) }
        .sheet(isPresented: $model.showingMontage) { VideoMontageSheet(model: model) }
        .sheet(isPresented: $model.showingPaste) { VideoPasteSheet(model: model) }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        }
    }

    /** Drags the timeline higher or lower. */
    private var grabber: some View {
        Color.clear.frame(height: 6).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let from = heightFrom ?? timelineHeight
                    heightFrom = from
                    timelineHeight = min(520, max(130, from - g.translation.height))
                }
                .onEnded { _ in heightFrom = nil })
            .accessibilityHidden(true)
    }
}

/** Over the preview: the shapes the video goes out in, and what the preview shows besides the picture. */
struct VideoVersionBar: View {
    @ObservedObject var model: VideoEditorModel
    @State private var renaming: UUID?
    @State private var name = ""

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    tab(nil, "Main", model.project.width, model.project.height)
                    ForEach(model.project.versions) { v in
                        tab(v.id, v.name, v.width, v.height).contextMenu {
                            Button("Rename…") {
                                name = v.name
                                renaming = v.id
                            }
                            Button("Frame Every Clip Afresh") { model.editVersion(v.id) { $0.framings = [:]; $0.places = [:]; $0.captionY = nil } }
                            Button("Delete This Version") { model.removeVersion(v.id) }
                        }
                    }
                    Menu {
                        ForEach(VideoVersion.offered, id: \.name) { o in Button(o.name) { model.addVersion(o.name, o.width, o.height) } }
                    } label: { Image(systemName: "plus") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
                        .help("Add a version of this video in another shape. Cuts, looks and sound stay shared; framing is each version's own")
                        .accessibilityLabel("Add a version")
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 4)
            Menu {
                Button("None") { model.safeAreaOf = nil }
                ForEach(VideoDestination.all.filter { $0.safe != nil }) { d in Button(d.name) { model.safeAreaOf = d.id } }
            } label: { Image(systemName: model.safeAreaOf == nil ? "rectangle.dashed" : "rectangle.inset.filled") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24)
                .help("Show what an app's buttons and text cover").accessibilityLabel("Safe areas")
            toggle("square.split.2x1", model.aids.divider > 0, "Before and after: drag the line (B)") { model.toggleDivider() }
            toggle("exclamationmark.triangle", model.aids.clipping, "Mark burnt-out (red) and blocked-up (blue) parts") { model.aids.clipping.toggle() }
            toggle("chart.bar.xaxis", model.scopesShown, "Histogram and waveform of the picture") { model.scopesShown.toggle() }
            toggle("arrow.up.left.and.arrow.down.right", false, "Full screen (F)") { model.toggleFullScreen() }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .alert("Rename Version", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $name)
            Button("Rename") {
                let n = name.trimmingCharacters(in: .whitespaces)
                if let id = renaming, !n.isEmpty { model.editVersion(id) { $0.name = n } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func toggle(_ symbol: String, _ on: Bool, _ help: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).foregroundStyle(on ? RawBoyColors.amber : Color.primary).frame(width: 22, height: 22) }
            .help(help).accessibilityLabel(help).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func tab(_ id: UUID?, _ name: String, _ width: Int, _ height: Int) -> some View {
        let on = model.versionID == id
        let k = 13 / Double(max(width, height, 1))
        return Button { model.versionID = id } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1).strokeBorder(lineWidth: 1.2).frame(width: Double(width) * k, height: Double(height) * k)
                Text(name)
            }
            .font(.callout)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .foregroundStyle(on ? Color.primary : Color.secondary)
            .background(on ? Color.white.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(width) × \(height)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** The row under the preview: adding, playing, cutting at the playhead, the time, the timeline's zoom, export. */
struct VideoEditBar: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        // One row, or two where the window is narrow: a row wider than its place would push the picture and the panel apart.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                tools
                grab
                Spacer(minLength: 6)
                VideoTimeReadout(model: model, clock: model.clock)
                Spacer(minLength: 6)
                view
            }
            .frame(height: 36)
            twoRows.labelStyle(.titleAndIcon)
            twoRows.labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .labelStyle(.titleAndIcon)
        .padding(.horizontal, 12)
    }

    private var twoRows: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                tools
                Spacer(minLength: 0)
            }
            .frame(height: 32)
            HStack(spacing: 5) {
                VideoTimeReadout(model: model, clock: model.clock)
                Spacer(minLength: 6)
                grab
                view
            }
            .frame(height: 32)
        }
    }

    /** Adding, playing and cutting. */
    @ViewBuilder
    private var tools: some View {
        Menu {
            Button("Clips, Photos and RAW Takes…") { model.addClipsPanel() }
            Button("At the Playhead…") { model.insertPanel() }.disabled(model.shown.clips.isEmpty)
            Button("Logo or Picture Above…") { model.addAbovePanel() }.disabled(model.shown.clips.isEmpty)
            Divider()
            Button("Music or Sound…") { model.addSoundPanel() }
            Button("Light Leak") { model.addLight(.leak) }.disabled(model.shown.clips.isEmpty)
            Button("Lens Flare") { model.addLight(.flare) }.disabled(model.shown.clips.isEmpty)
            Divider()
            Button("New Montage…") { model.showingMontage = true }
        } label: { Label("Add", systemImage: "plus") }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Clips, pictures above the video, music, lights")
        Menu {
            ForEach(VideoTitleStyle.allCases, id: \.self) { s in Button(s.label) { model.addTitle(s) } }
        } label: { Label("Title", systemImage: "textformat") }
            .menuStyle(.borderlessButton).fixedSize().disabled(model.shown.clips.isEmpty)
            .help("A title at the playhead, typed right in the picture (T)")
        Menu {
            Picker("Cover", selection: Binding(get: { model.project.autoCover?.search }, set: { model.setAutoCover($0) })) {
                Text("Off").tag(VideoBodySearch?.none)
                ForEach(VideoAutoCover.searches, id: \.self) { s in Text(s.label).tag(VideoBodySearch?.some(s)) }
            }
            .pickerStyle(.inline)
            if let auto = model.project.autoCover {
                if auto.search != .faces { Toggle("Bare Skin Only", isOn: Binding(get: { auto.bareOnly }, set: { model.setBareOnly($0) })) }
                Picker("Look", selection: Binding(get: { auto.look.kind }, set: { v in model.changeAutoLook { $0.kind = v } })) {
                    ForEach(VideoCoverKind.allCases, id: \.self) { k in Text(k.label).tag(k) }
                }
                .pickerStyle(.inline)
                if auto.look.kind != .blur { Button("Another One") { model.varyAutoLook() } }
            }
        } label: { Label("Auto Cover", systemImage: model.project.autoCover == nil ? "eye.slash" : "eye.slash.fill") }
            .menuStyle(.borderlessButton).fixedSize().disabled(model.project.clips.isEmpty)
            .foregroundStyle(model.project.autoCover == nil ? Color.primary : RawBoyColors.amber)
            .help("Finds private parts or faces in every clip and covers them by itself")
            .accessibilityValue(model.project.autoCover?.search.label ?? "Off")
        button(model.recordingFrom == nil ? "mic" : "stop.circle.fill", "Record a voice-over from the playhead while the video plays") { model.toggleVoiceOver() }
        line
        button("backward.fill", "Play backwards, faster each press (J)") { model.shuttle(-1) }
        button("playpause.fill", "Play or pause (Space; K stops)") { model.togglePlay() }
        button("forward.fill", "Play forwards, faster each press (L)") { model.shuttle(1) }
        line
        button("scissors", "Cut what is under the playhead in two (S)") { model.splitAtPlayhead() }
        button("arrow.right.to.line", "Start the clip under the playhead here (Q)") { model.trimStartAtPlayhead() }
        button("arrow.left.to.line", "End the clip under the playhead here (W)") { model.trimEndAtPlayhead() }
        button("snowflake", "Hold this frame for two seconds") { model.freezeFrame() }
        button("trash", "Remove what is selected (⌫)", model.selected != nil) { model.deleteSelected() }
        line
        button("bookmark", "Add or remove a marker at the playhead (M)") { model.toggleMarker() }
    }

    private var grab: some View { button("camera", "Save this frame as a picture (G)") { model.grabFrame() } }

    /** Snapping, the timeline's zoom and export. */
    @ViewBuilder
    private var view: some View {
        Button { model.snapping.toggle() } label: {
            Image(systemName: "arrow.right.and.line.vertical.and.arrow.left").foregroundStyle(model.snapping ? RawBoyColors.amber : Color.primary)
        }
        .help("Edges stick to cuts, markers, beats and the playhead (N)").accessibilityLabel("Snapping")
        .accessibilityAddTraits(model.snapping ? .isSelected : [])
        button("minus.magnifyingglass", "Shorter timeline (-)", true) { model.timelineZoom(1 / 1.5) }
        button("arrow.left.and.right.square", "Show the whole timeline (0)", true) { model.timelineZoom(nil) }
        button("plus.magnifyingglass", "Longer timeline (=)", true) { model.timelineZoom(1.5) }
        if let p = model.exportProgress {
            ProgressView(value: p.progress).frame(width: 50).help("Exporting, pass \(p.pass)")
        }
        Button("Export…") { model.showingExport = true }
            .buttonStyle(.rawboyPrimary).foregroundStyle(Color(red: 0.1, green: 0.07, blue: 0.02))
            .controlSize(.small).disabled(model.project.clips.isEmpty)
    }

    private var line: some View { Divider().frame(height: 18) }

    private func button(_ symbol: String, _ help: String, _ enabled: Bool? = nil, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).frame(width: 18) }.help(help).accessibilityLabel(help)
            .disabled(!(enabled ?? !model.shown.clips.isEmpty))
    }

    /** m:ss.ff (hundredths). */
    static func clock(_ t: Double) -> String {
        let s = max(0, t)
        let m = Int(s) / 60
        let rest = s - Double(m * 60)
        return String(format: "%d:%05.2f", m, rest)
    }
}

struct VideoTimeReadout: View {
    @ObservedObject var model: VideoEditorModel
    @ObservedObject var clock: VideoClock

    var body: some View {
        Text("\(VideoEditBar.clock(clock.time)) / \(VideoEditBar.clock(model.shown.duration))")
            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            .accessibilityLabel("Playhead")
    }
}

/** ⌥⌘V: which of the copied clip's settings to paste, and onto what. */
struct VideoPasteSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var parts = VideoPasteParts()
    @State private var all = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste Settings").font(.headline)
            Text("From \(model.copiedClip?.name ?? "")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Toggle("Look: grade, exposure, colour", isOn: $parts.look)
            Toggle("Framing", isOn: $parts.framing)
            Toggle("Speed", isOn: $parts.speed)
            Toggle("Sound: volume and fades", isOn: $parts.sound)
            Picker("Onto", selection: $all) {
                Text("The selected clip").tag(false)
                Text("Every clip").tag(true)
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Cancel") { model.showingPaste = false }.keyboardShortcut(.cancelAction)
                Button("Paste") {
                    model.showingPaste = false
                    model.paste(parts, all: all)
                }
                .buttonStyle(.rawboyPrimary).keyboardShortcut(.defaultAction).disabled(parts == VideoPasteParts(look: false))
            }
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { all = model.selectedClip == nil }
    }
}
