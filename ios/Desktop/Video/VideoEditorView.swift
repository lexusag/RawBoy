import AVFoundation
import RawBoyEngine
import SwiftUI

/**
 * Video mode's window content: over the picture the versions, what the picture shows and Export; under it adding, playing
 * and cutting; then the timeline; at the right the settings of what is selected or of the whole video. An empty project
 * shows how to begin instead.
 */
struct VideoEditorView: View {
    /** What the side panel's settings have to fit into. */
    static let panelWidth = 282.0
    /** The side panel itself. A classic scroll bar takes room of its own: it gets the right margin, so that nothing moves over for it. */
    static let sideWidth: CGFloat = 14 + CGFloat(panelWidth) + max(14, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))

    @ObservedObject var model: VideoEditorModel
    /** Set false when hosted inside `DesktopRoot`, which already displays the shared window-wide Claude banner. */
    var showAssistantNotice = true
    @Environment(\.interfaceScale) private var scale
    /** The timeline's height as last dragged; 0 = as high as its rows need. */
    @AppStorage("desktop.video.timelineOwnHeight") private var ownHeight = 0.0
    @State private var heightFrom: Double?

    var body: some View {
        GeometryReader { geo in
            // The panel never takes more than its share of the window.
            let size = max(min(scale, 1), min(scale, 0.45 * geo.size.width / Self.sideWidth))
            Group {
                if model.isEmpty {
                    VStack(spacing: 0) {
                        if showAssistantNotice { VideoAssistantNotice(model: model).interfaceScaled() }
                        VideoStartView(model: model).interfaceScaled()
                    }
                } else {
                    editor(geo.size, size)
                }
            }
            .environment(\.interfaceScale, size)
        }
        .sheet(isPresented: $model.showingExport) { VideoExportSheet(model: model).interfaceScaled() }
        .sheet(isPresented: $model.showingMontage) { VideoMontageSheet(model: model).interfaceScaled() }
        .sheet(isPresented: $model.showingPaste) { VideoPasteSheet(model: model).interfaceScaled() }
        .sheet(isPresented: $model.showingMusic) { VideoMusicSheet(model: model).interfaceScaled() }
        .sheet(item: $model.claudeCheckTarget) { target in VideoClaudeCheckSheet(model: model, target: target).interfaceScaled() }
        .alert("Mark every clip OK for Claude?",
               isPresented: Binding(get: { model.claudeMarkAllPrompt != nil }, set: { if !$0 { model.claudeMarkAllPrompt = nil } }),
               presenting: model.claudeMarkAllPrompt) { prompt in
            Button("Mark All") { model.confirmMarkAllClaudeChecks(prompt) }
            Button("Cancel", role: .cancel) { model.claudeMarkAllPrompt = nil }
        } message: { prompt in
            let skippedText: String = {
                guard !prompt.skipped.isEmpty else { return "" }
                let names = prompt.skipped.prefix(40).map(\.name).joined(separator: ", ")
                let more = prompt.skipped.count > 40 ? " (+\(prompt.skipped.count - 40) more)" : ""
                return "\n\nLeft out (\(prompt.skipped.count) can't be marked): \(names)\(more)."
            }()
            Text("\(prompt.uncheckedCount) clip\(prompt.uncheckedCount == 1 ? "" : "s") in \(prompt.versionName) \(prompt.uncheckedCount == 1 ? "wasn't" : "weren't") played here. RawBoy and Auto Cover can miss things — close-ups, or people who are small, dark or half hidden. Only mark them if you are sure frames from \(prompt.versionName) may be sent to Anthropic.\(skippedText)")
        }
        .alert(model.message ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        }
        .alert("Cannot save \(model.saveFailure?.url.lastPathComponent ?? "the project")",
               isPresented: Binding(get: { model.saveFailure != nil }, set: { if !$0 { model.saveFailure = nil } }),
               presenting: model.saveFailure) { f in
            // The panel opens after this alert has gone.
            Button("Save As…") { Task { model.saveAs() } }.keyboardShortcut(.defaultAction)
            Button("Save Anyway") { Task { _ = model.write(to: f.url, force: true) } }
            Button("Cancel", role: .cancel) {}
        } message: { f in
            Text("\(f.reason)\n\nFolder: \((f.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)\n\nSave Anyway makes the folder again if it is gone.")
        }
    }

    private func editor(_ room: CGSize, _ size: CGFloat) -> some View {
        let wanted = ownHeight > 0 ? ownHeight : VideoTimelineLayout.wanted(model.shown)
        // The picture keeps 200 points; the bars take about 130.
        let timeline = max(120, min(CGFloat(wanted) * size, room.height - 130 * size - 200))
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                VideoTopBar(model: model).interfaceScaled()
                VideoNotices(model: model, showAssistantNotice: showAssistantNotice).interfaceScaled()
                VideoPreview(model: model).frame(minHeight: 120)
                VideoEditBar(model: model).interfaceScaled()
                    .overlay(alignment: .top) { grabber(timeline / size, size) }
                VideoTimelineStrip(model: model, size: size).frame(height: timeline)
            }
            // Neither side ever takes room from the other, whatever is in it.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
            Divider()
            VideoSidePanel(model: model).interfaceScaled().frame(width: Self.sideWidth * size).clipped()
                .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    /** Drags the timeline higher or lower; a double click has it follow its rows again. */
    private func grabber(_ now: Double, _ size: CGFloat) -> some View {
        Color.clear.frame(height: 6).contentShape(Rectangle())
            .onHover { if $0 { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
            .onTapGesture(count: 2) { ownHeight = 0 }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    let from = heightFrom ?? now
                    heightFrom = from
                    ownHeight = min(520, max(130, from - g.translation.height / size))
                }
                .onEnded { _ in heightFrom = nil })
            .accessibilityHidden(true)
    }
}

/** The side panel: which settings to show stays at its top, they scroll under it. */
struct VideoSidePanel: View {
    @ObservedObject var model: VideoEditorModel
    @AppStorage("desktop.video.closedSections") private var closed = ""

    var body: some View {
        VStack(spacing: 0) {
            VideoPanelHead(model: model).frame(width: VideoEditorView.panelWidth, alignment: .leading).padding(.leading, 14).padding(.top, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            ScrollViewReader { reader in
                ScrollView {
                    VideoInspector(model: model).frame(width: VideoEditorView.panelWidth, alignment: .leading).padding(.leading, 14).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: model.panelSection, initial: true) { _, title in
                    guard let title else { return }
                    if InspectorSections.closed(closed).contains(title) { closed = InspectorSections.toggled(closed, title) }
                    // The settings of the whole video may only be coming up now.
                    Task {
                        try? await Task.sleep(nanoseconds: 60_000_000)
                        if let at = model.captionWanted { reader.scrollTo(VideoCaptionRow.place(at), anchor: .center) } else { reader.scrollTo(title, anchor: .top) }
                        model.panelSection = nil
                    }
                }
            }
        }
    }
}

// MARK: The bars

/** What a tool in the bars looks like: a picture over its word, or the picture alone where room is short; amber while [on]. */
struct VideoToolLabel: View {
    let icon: String
    let label: String
    let words: Bool
    var on = false

    var body: some View {
        Group {
            if words { BarToolLabel(icon: icon, label: label) } else { Image(systemName: icon).font(.title3).frame(width: 22, height: 28) }
        }
        .foregroundStyle(on ? RawBoyColors.amber : Color.primary)
        .contentShape(Rectangle())
    }
}

private struct VideoTool: View {
    let icon: String
    let label: String
    let help: String
    let words: Bool
    var on: Bool?
    let run: () -> Void

    init(_ icon: String, _ label: String, _ help: String, words: Bool, on: Bool? = nil, run: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.help = help
        self.words = words
        self.on = on
        self.run = run
    }

    var body: some View {
        Button(action: run) { VideoToolLabel(icon: icon, label: label, words: words, on: on == true) }
            .buttonStyle(BarButtonStyle())
            .help(help).accessibilityLabel(label).accessibilityHint(help)
            .accessibilityAddTraits(on == true ? .isSelected : [])
    }
}

/** A tool that opens a menu. */
private struct VideoToolMenu<Content: View>: View {
    let icon: String
    let label: String
    let help: String
    let words: Bool
    var on = false
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu { content } label: { VideoToolLabel(icon: icon, label: label, words: words, on: on) }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .opacity(enabled ? 1 : 0.35)
            .help(help).accessibilityLabel(label).accessibilityHint(help)
    }
}

/** Over the picture: the shapes the video goes out in, undo, what the picture shows besides itself, and Export. */
struct VideoTopBar: View {
    @ObservedObject var model: VideoEditorModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared
    @State private var renaming: UUID?
    @State private var name = ""

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(words: true)
            row(words: false)
            row(words: false, folded: true)
        }
        .padding(.horizontal, 12)
        .frame(height: 50)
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

    /** [folded]: the versions go into one menu, where their tabs would be cut off. */
    private func row(words: Bool, folded: Bool = false) -> some View {
        HStack(spacing: words ? 14 : 6) {
            if folded { versionMenu } else { ScrollView(.horizontal) { versions(words: words) }.scrollIndicators(.never) }
            Spacer(minLength: 0)
            tools(words: words)
            VideoProgressButton(model: model, words: words)
            VideoHelpButton(model: model)
            Button("Export…") { model.showingExport = true }
                .buttonStyle(.rawboyPrimary).foregroundStyle(RawBoyColors.amberInk).fixedSize()
                .disabled(model.project.clips.isEmpty)
                .help("Files for YouTube, Reels and the others, or one with your own settings\(hotkey("app.export"))")
        }
    }

    private func versions(words: Bool) -> some View {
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
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                    if words { Text("Version") }
                }
                .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Add this video in another shape. Cuts, looks and sound stay shared; framing is each version's own")
            .accessibilityLabel("Add a version")
        }
    }

    private var versionMenu: some View {
        Menu {
            Picker("Version", selection: $model.versionID) {
                Text("Main").tag(UUID?.none)
                ForEach(model.project.versions) { v in Text(v.name).tag(UUID?.some(v.id)) }
            }
            .pickerStyle(.inline).labelsHidden()
            if let v = model.version {
                Divider()
                Button("Rename \u{201C}\(v.name)\u{201D}…") {
                    name = v.name
                    renaming = v.id
                }
                Button("Frame Every Clip Afresh") { model.editVersion(v.id) { $0.framings = [:]; $0.places = [:]; $0.captionY = nil } }
                Button("Delete This Version") { model.removeVersion(v.id) }
            }
            Divider()
            Menu("Add a Version") {
                ForEach(VideoVersion.offered, id: \.name) { o in Button(o.name) { model.addVersion(o.name, o.width, o.height) } }
            }
        } label: {
            Image(systemName: "rectangle.on.rectangle").font(.title3).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Version: \(model.version?.name ?? "Main")")
        .accessibilityLabel("Version").accessibilityValue(model.version?.name ?? "Main")
    }

    @ViewBuilder
    private func tools(words: Bool) -> some View {
        VideoTool("arrow.uturn.backward", "Undo", model.undoLabel.map { "Undo \($0)\(hotkey("app.undo"))" } ?? "Undo\(hotkey("app.undo"))", words: words) { model.undo() }.disabled(!model.canUndo)
        VideoTool("arrow.uturn.forward", "Redo", model.redoLabel.map { "Redo \($0)\(hotkey("app.redo"))" } ?? "Redo\(hotkey("app.redo"))", words: words) { model.redo() }.disabled(!model.canRedo)
        Divider().frame(height: 26)
        VideoTool("square.split.2x1", "Compare", "Before and after: drag the line\(hotkey("video.beforeAfter"))", words: words, on: model.aids.divider > 0) { model.toggleDivider() }
        VideoToolMenu(icon: "iphone", label: "Safe area", help: "Show what an app's buttons and text cover", words: words, on: model.safeAreaOf != nil) {
            Picker("Safe area", selection: $model.safeAreaOf) {
                Text("None").tag(String?.none)
                ForEach(VideoDestination.all.filter { $0.safe != nil }) { d in Text(d.name).tag(String?.some(d.id)) }
            }
            .pickerStyle(.inline).labelsHidden()
        }
        VideoTool("chart.bar.xaxis", "Scopes", "Histogram and waveform of the picture, in the side panel", words: words, on: model.scopesShown) { model.scopesShown.toggle() }
        VideoTool("exclamationmark.triangle", "Clipping", "Mark burnt-out (red) and blocked-up (blue) parts", words: words, on: model.aids.clipping) { model.aids.clipping.toggle() }
        Divider().frame(height: 26)
        VideoTool("camera", "Frame", "Save this frame as a picture\(hotkey("video.grabFrame"))", words: words) { model.grabFrame() }.disabled(model.shown.clips.isEmpty)
        VideoTool("arrow.up.left.and.arrow.down.right", "Full screen", "The video alone on the whole screen\(hotkey("video.fullScreen"))", words: words) { model.toggleFullScreen() }
            .disabled(model.shown.clips.isEmpty)
    }

    private func tab(_ id: UUID?, _ name: String, _ width: Int, _ height: Int) -> some View {
        let on = model.versionID == id
        let k = 13 / Double(max(width, height, 1))
        return Button { model.versionID = id } label: {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1).strokeBorder(lineWidth: 1.2).frame(width: Double(width) * k, height: Double(height) * k)
                Text(name).lineLimit(1).fixedSize()
            }
            .font(.callout)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(on ? Color.primary : Color.secondary)
            .background(on ? Color.white.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(width) × \(height)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** Long jobs under way: how many and how far, and on a click what each does, with its Cancel. */
struct VideoProgressButton: View {
    @ObservedObject var model: VideoEditorModel
    let words: Bool
    @State private var open = false

    var body: some View {
        let jobs = lines
        if !jobs.isEmpty {
            let queued = jobs.filter(\.waiting).count, running = jobs.count - queued
            let summary = queued == 0 ? (running == 1 ? "1 job" : "\(running) jobs") : "\(running) running, \(queued) queued"
            let known = jobs.filter { !$0.waiting }.compactMap(\.progress)
            let done = known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
            Button { open.toggle() } label: {
                HStack(spacing: 7) {
                    if let done { ProgressView(value: min(1, max(0, done))).progressViewStyle(.circular).controlSize(.small) } else { ProgressView().controlSize(.small) }
                    if words {
                        Text(summary + (done.map { ", \(Int(($0 * 100).rounded()))%" } ?? ""))
                            .font(.callout.monospacedDigit()).fixedSize()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("What is running: \(jobs[0].name)")
            .accessibilityLabel(summary).accessibilityValue(done.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                // A scroll view has no height of its own in a popover, so only a long list gets one.
                Group {
                    if jobs.count > 6 {
                        ScrollView { list(jobs) }.frame(height: 420)
                    } else {
                        list(jobs)
                    }
                }
                .frame(width: 340)
            }
        }
    }

    private func list(_ jobs: [Line]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(jobs) { j in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(j.name).font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        if j.waiting {
                            Text("Queued").font(.caption).foregroundStyle(.secondary)
                        } else if let p = j.progress {
                            ProgressView(value: min(1, max(0, p)))
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                    Button("Cancel", action: j.cancel).controlSize(.small)
                }
            }
        }
        .padding(14)
    }

    private struct Line: Identifiable {
        let id: AnyHashable
        let name: String
        /** 0 to 1, nil when nobody knows. */
        let progress: Double?
        /** In the queue, not started. */
        var waiting = false
        let cancel: () -> Void
    }

    /** What runs, then what is queued in the order it will run, then the exports behind the current one. */
    private var lines: [Line] {
        var out: [Line] = []
        out += model.imports.map { i in
            Line(id: i.id, name: i.name, progress: nil, waiting: i.waiting) { i.work.cancel() }
        }
        for j in model.jobs {
            guard case .running(let p, let pass) = j.state else { continue }
            out.append(Line(id: j.id, name: "Exporting \(j.url.lastPathComponent)\(pass > 1 ? ", pass \(pass)" : "")", progress: p,
                            waiting: model.exportWaiting == j.id) { model.cancelExport(id: j.id) })
        }
        out += model.works.map { w in
            Line(id: w.id, name: w.name, progress: w.progress, waiting: w.waiting) { w.work.cancel() }
        }
        // Frame jobs behind the running one line up in `inTurn`, before they have a line of their own.
        let behind = model.frameQueue.dropFirst().filter { !$0.isCancelled }
        out += behind.map { work in
            Line(id: ObjectIdentifier(work), name: "Making frames", progress: nil, waiting: true) { work.cancel() }
        }
        for j in model.jobs where j.state == .waiting {
            out.append(Line(id: j.id, name: "Export \(j.url.lastPathComponent)", progress: nil, waiting: true) { model.cancelExport(id: j.id) })
        }
        return out.filter { !$0.waiting } + out.filter(\.waiting)
    }
}

/** What needs an answer, on a line of its own over the picture: a video a crash left, files that moved, the microphone. */
struct VideoNotices: View {
    @ObservedObject var model: VideoEditorModel
    var showAssistantNotice = true

    var body: some View {
        VStack(spacing: 0) {
            if showAssistantNotice { VideoAssistantNotice(model: model) }
            if model.recovery != nil { VideoRecoveryNotice(model: model) }
            if !model.missing.isEmpty {
                VideoNotice {
                    Image(systemName: "questionmark.folder").foregroundStyle(RawBoyColors.danger)
                    Text(model.missing.count == 1 ? "\((model.missing[0] as NSString).lastPathComponent) isn't where it was."
                        : "\(model.missing.count) files aren't where they were.").lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Locate…") { model.locatePanel() }
                }
            }
            if model.recordingFrom != nil {
                TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                    VideoNotice {
                        Image(systemName: "mic.fill").foregroundStyle(RawBoyColors.danger)
                        Text("Recording")
                        ProgressView(value: min(1, model.recorder.level)).frame(maxWidth: 200).accessibilityLabel("Microphone level")
                        Spacer(minLength: 4)
                        Button("Stop") { model.toggleVoiceOver() }
                    }
                }
            }
        }
    }
}

struct VideoNotice<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) { content }
            .font(.callout).controlSize(.small)
            .padding(.horizontal, 14).frame(height: 34)
            .background(Color.white.opacity(0.07))
    }
}

/** Visible line while Claude is working ("Claude: cutting 14 pauses" + Stop), paused after Stop, or asking to use a folder. */
struct VideoAssistantNotice: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        AssistantNoticeBanner(
            status: model.assistantStatus,
            folderRequests: model.assistantFolderRequests,
            onStop: { model.onStopAssistant?() },
            onAllowAgain: { model.onAllowAssistant?() },
            onAnswerFolder: { id, allow in model.onAnswerFolderRequest?(id, allow) }
        )
    }
}

/** RawBoy ended before this video was saved. */
struct VideoRecoveryNotice: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        if let r = model.recovery {
            VideoNotice {
                Text("RawBoy ended before “\(r.name)” was saved.").lineLimit(1)
                Spacer(minLength: 4)
                Button("Open It") { model.openRecovery() }
                Button("Forget It") { model.forgetRecovery() }
            }
        }
    }
}

/** The row under the picture: adding, the time and playing, cutting at the playhead, the timeline's zoom. */
struct VideoEditBar: View {
    @ObservedObject var model: VideoEditorModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared
    @State private var playing = false

    var body: some View {
        // One row, or two where the window is narrow: a row wider than its place would push the picture and the panel apart.
        ViewThatFits(in: .horizontal) {
            oneRow(16)
            oneRow(9)
            twoRows(words: true)
            twoRows(words: false)
        }
        .padding(.horizontal, 12)
        .onReceive(model.player.publisher(for: \.rate).receive(on: RunLoop.main)) { playing = $0 != 0 }
    }

    private func oneRow(_ spacing: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: spacing) { adding(words: true) }
            Spacer(minLength: 12)
            play
            Spacer(minLength: 12)
            HStack(spacing: spacing) {
                cutting(words: true)
                Divider().frame(height: 26)
                view
            }
        }
        .frame(height: 52)
    }

    private func twoRows(words: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: words ? 12 : 3) { adding(words: words) }
                Spacer(minLength: 6)
                HStack(spacing: words ? 12 : 3) { cutting(words: words) }
            }
            .frame(height: words ? 48 : 34)
            HStack(spacing: 0) {
                play
                Spacer(minLength: 6)
                HStack(spacing: words ? 9 : 3) { view }
            }
            .frame(height: 38)
        }
    }

    /** The time and the player's keys. */
    private var play: some View {
        HStack(spacing: 10) {
            VideoTimeReadout(model: model, clock: model.clock)
            HStack(spacing: 6) {
                icon("backward.fill", "Play backwards", "Play backwards, faster each press\(hotkey("video.playBackwards"))") { model.shuttle(-1) }
                Button { model.togglePlay() } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 14))
                        .frame(width: 32, height: 32).background(Color.white.opacity(0.13), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(BarButtonStyle())
                .help("Play or pause\(hotkey("video.play"))").accessibilityLabel(playing ? "Pause" : "Play")
                icon("forward.fill", "Play forwards", "Play forwards, faster each press\(hotkey("video.playForwards"))") { model.shuttle(1) }
            }
        }
        .disabled(model.shown.clips.isEmpty)
    }

    @ViewBuilder
    private func adding(words: Bool) -> some View {
        let empty = model.shown.clips.isEmpty
        VideoToolMenu(icon: "plus", label: "Add", help: "Clips, pictures above the video, music, lights", words: words) {
            Button("Clips, Photos and RAW Takes…") { model.addClipsPanel() }
            Button("At the Playhead…") { model.insertPanel() }.disabled(empty)
            Button("Logo or Picture Above…") { model.addAbovePanel() }.disabled(empty)
            Divider()
            Button("Music or Sound…") { model.addSoundPanel() }
            if model.musicMaker != nil { Button("Generate Music…") { model.showMusic() } }
            Button("Light Leak") { model.addLight(.leak) }.disabled(empty)
            Button("Lens Flare") { model.addLight(.flare) }.disabled(empty)
            Divider()
            Button("New Montage…") { model.showingMontage = true }
        }
        VideoToolMenu(icon: "textformat", label: "Title", help: "A title at the playhead, typed right in the picture\(hotkey("video.title"))", words: words) {
            ForEach(VideoTitleStyle.allCases, id: \.self) { s in Button(s.label) { model.addTitle(s) } }
        }
        .disabled(empty)
        VideoTool("captions.bubble", "Captions", "What is said, written into the picture", words: words) { model.showWholeVideo("Captions") }.disabled(empty)
        VideoTool("music.note", "Music", "A song or another sound under the video", words: words) { model.addSoundPanel() }
        VideoTool(model.recordingFrom == nil ? "mic" : "stop.circle.fill", model.recordingFrom == nil ? "Voice" : "Stop",
                  "Record a voice-over from the playhead while the video plays", words: words, on: model.recordingFrom != nil) { model.toggleVoiceOver() }
            .disabled(empty)
        cover(words: words).disabled(model.project.clips.isEmpty)
    }

    private func cover(words: Bool) -> some View {
        VideoToolMenu(icon: model.project.autoCover == nil ? "eye.slash" : "eye.slash.fill", label: "Cover",
                      help: "Auto Cover finds private parts or faces in every clip and covers them by itself", words: words, on: model.project.autoCover != nil) {
            Picker("Cover", selection: Binding(get: { model.project.autoCover?.search }, set: { model.setAutoCover($0) })) {
                Text("Off").tag(VideoBodySearch?.none)
                ForEach(VideoAutoCover.searches, id: \.self) { s in Text(s.label).tag(VideoBodySearch?.some(s)) }
            }
            .pickerStyle(.inline)
            if let auto = model.project.autoCover {
                if auto.search != .faces { Toggle("Bare Skin Only", isOn: Binding(get: { auto.bareOnly }, set: { model.setBareOnly($0) })) }
                Button("Detection (\(auto.detection)%)…") { model.showWholeVideo("Auto Cover") }
                Picker("Look", selection: Binding(get: { auto.look.kind }, set: { v in model.changeAutoLook { $0.kind = v } })) {
                    ForEach(VideoCoverKind.allCases, id: \.self) { k in Text(k.label).tag(k) }
                }
                .pickerStyle(.inline)
                if auto.look.kind != .blur { Button("Another One") { model.varyAutoLook() } }
            }
        }
        .accessibilityValue(model.project.autoCover?.search.label ?? "Off")
    }

    @ViewBuilder
    private func cutting(words: Bool) -> some View {
        Group {
            VideoTool("scissors", "Split", "Cut what is under the playhead in two\(hotkey("video.split"))", words: words) { model.splitAtPlayhead() }
            VideoTool("arrow.right.to.line", "Start here", "The clip under the playhead starts here\(hotkey("video.trimStart"))", words: words) { model.trimStartAtPlayhead() }
            VideoTool("arrow.left.to.line", "End here", "The clip under the playhead ends here\(hotkey("video.trimEnd"))", words: words) { model.trimEndAtPlayhead() }
            VideoTool("snowflake", "Freeze", "Hold this frame for two seconds\(hotkey("video.freezeFrame"))", words: words) { model.freezeFrame() }
            VideoTool("bookmark", "Marker", "Add or remove a marker at the playhead\(hotkey("video.marker"))", words: words) { model.toggleMarker() }
        }
        .disabled(model.shown.clips.isEmpty)
        VideoTool("trash", "Delete", "Remove what is selected\(hotkey("video.delete"))", words: words) { model.deleteSelected() }.disabled(model.selected == nil)
    }

    /** Snapping and the timeline's zoom. */
    @ViewBuilder
    private var view: some View {
        icon("arrow.right.and.line.vertical.and.arrow.left", "Snapping", "Edges stick to cuts, markers, beats and the playhead\(hotkey("video.snapping"))", on: model.snapping) { model.snapping.toggle() }
        icon("minus.magnifyingglass", "Shorter timeline", "Shorter timeline\(hotkey("video.zoomOut"))") { model.timelineZoom(1 / 1.5) }
        icon("arrow.left.and.right.square", "Whole timeline", "Show the whole timeline\(hotkey("video.zoomAll"))") { model.timelineZoom(nil) }
        icon("plus.magnifyingglass", "Longer timeline", "Longer timeline\(hotkey("video.zoomIn"))") { model.timelineZoom(1.5) }
    }

    private func icon(_ symbol: String, _ name: String, _ help: String, on: Bool? = nil, _ run: @escaping () -> Void) -> some View {
        VideoTool(symbol, name, help, words: false, on: on, run: run)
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
        (Text(VideoEditBar.clock(clock.time)).font(.system(size: 15, design: .monospaced)).foregroundColor(.primary)
            + Text(" / \(VideoEditBar.clock(model.shown.duration))").font(.system(size: 12, design: .monospaced)).foregroundColor(.secondary))
            .lineLimit(1).fixedSize()
            .accessibilityLabel("Playhead").accessibilityValue("\(VideoEditBar.clock(clock.time)) of \(VideoEditBar.clock(model.shown.duration))")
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
                Text(model.selection.count > 1 ? "The selected clips" : "The selected clip").tag(false)
                Text("Every clip").tag(true)
            }
            .pickerStyle(.segmented).neutralSegments()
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
