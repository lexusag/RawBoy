import RawBoyEngine
import SwiftUI

/**
 * Export: for the sites (ticked ones get a file each, in the version, size and bitrate they want, with the extras), or one
 * file with chosen settings: presets, codec, how bits are spent (quality, bitrate or file size), passes, sound bitrate; and
 * the queue with each file's progress, and Cancel.
 */
struct VideoExportSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var presetName = ""
    @AppStorage("desktop.video.exportForSites") private var forSites = true

    private var s: Binding<VideoExportSettings> { $model.exportSettings }
    private var settings: VideoExportSettings { model.exportSettings }
    private var project: VideoProject { model.shown }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Export Video").font(.headline)
                Spacer()
                Picker("", selection: $forSites) {
                    Text("For sites").tag(true)
                    Text("One file").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().neutralSegments().frame(width: 180)
            }
            if forSites { VideoSiteList(model: model) } else { oneFile }
            queue
            HStack {
                if model.exporting {
                    Button("Cancel Exports") { model.cancelExport() }
                } else if !model.jobs.isEmpty {
                    Button("Clear List") { model.clearFinishedJobs() }
                    if model.lastExport != nil { Button("Show in Finder") { model.showLastExportInFinder() } }
                }
                Spacer()
                Button("Close") { model.showingExport = false }.keyboardShortcut(.cancelAction)
                Button(model.exporting ? "Add to Queue…" : "Export…") { if forSites { model.exportForSites() } else { model.export() } }
                    .keyboardShortcut(.defaultAction).buttonStyle(.rawboyPrimary)
                    .disabled(project.duration <= 0 || forSites && VideoDestination.all.allSatisfy { !model.siteChoice.sites.contains($0.id) || model.project(for: $0) == nil })
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    // MARK: One file

    @ViewBuilder
    private var oneFile: some View {
        let range = project.exportRange
        Text("\(model.version.map { $0.name + ", " } ?? "")\(String(project.width)) × \(String(project.height)), \(VideoRate.label(project.fps)) fps, \(VideoEditBar.clock(range.end - range.start))\(project.rangeIn != nil || project.rangeOut != nil ? " (the In to Out part)" : "")")
            .font(.caption).foregroundStyle(.secondary)

        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
            line("Presets") {
                Menu("Choose…") {
                    ForEach(VideoExportPreset.builtIn) { p in Button(p.name) { model.applyPreset(p) } }
                    if !model.userPresets.isEmpty {
                        Divider()
                        ForEach(model.userPresets) { p in Button(p.name) { model.applyPreset(p) } }
                        Divider()
                        Menu("Delete") {
                            ForEach(model.userPresets) { p in Button(p.name) { model.deletePreset(p) } }
                        }
                    }
                }
                .frame(width: 110)
                TextField("Name for these settings", text: $presetName)
                Button("Save") {
                    model.savePreset(named: presetName)
                    presetName = ""
                }
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            line("Codec") {
                Picker("Codec", selection: s.codec) {
                    ForEach(VideoCodecChoice.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
            }
            if settings.codec == .hevc {
                line("") {
                    Toggle("10 bits a colour", isOn: s.tenBit)
                        .help("Skies and walls keep their smooth steps. Every phone and site of the last years plays it; switch it off for old players")
                }
            }
            if settings.codec.hasRateControl {
                line("Size by") {
                    Picker("Size by", selection: s.rateMode) {
                        ForEach(VideoRateMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().neutralSegments()
                }
                switch settings.rateMode {
                case .quality:
                    line("Quality") {
                        Slider(value: s.quality, in: 0.3...1).accessibilityLabel("Quality")
                        Text("\(Int((settings.quality * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                case .bitrate:
                    line("Video bitrate") {
                        TextField("Video bitrate", value: s.bitrateMbps, format: .number.precision(.fractionLength(0...1))).labelsHidden().frame(width: 70)
                        Text("Mbit/s")
                    }
                case .fileSize:
                    line("Target size") {
                        TextField("Target size", value: s.targetMB, format: .number.precision(.fractionLength(0...1))).labelsHidden().frame(width: 70)
                        Text("MB")
                    }
                }
                line("Sound") {
                    Picker("Sound", selection: s.audioKbps) {
                        ForEach([128.0, 192, 256, 320], id: \.self) { Text("\(Int($0)) kbit/s").tag($0) }
                    }
                    .labelsHidden().frame(width: 120)
                }
                if settings.rateMode != .quality {
                    line("") {
                        Toggle("Multi-pass", isOn: s.multiPass)
                            .help("The encoder looks at the video more than once and spends the bits where they show. Where this Mac's encoder does one pass only, a size target gets a second, corrected pass instead")
                    }
                }
            }
        }
        if settings.codec.hasRateControl {
            if let line = estimateLine { Text(line).font(.caption).foregroundStyle(.secondary) }
            if let warning { Text(warning).font(.caption).foregroundStyle(RawBoyColors.danger) }
        } else {
            Text("ProRes keeps its own fixed quality (large files, for further editing).").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func line<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        SwiftUI.GridRow {   // the app has a GridRow of its own (the photo grid)
            Text(name).gridColumnAlignment(.trailing).accessibilityHidden(true)
            HStack { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: The queue

    @ViewBuilder
    private var queue: some View {
        if !model.jobs.isEmpty {
            Divider()
            Text("QUEUE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(model.jobs) { job in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(job.url.lastPathComponent).lineLimit(1)
                        Spacer()
                        switch job.state {
                        case .waiting:
                            Text("Waiting").foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelExport(id: job.id) }.controlSize(.mini)
                        case .running where model.exportWaiting == job.id:
                            Text("Waiting for other jobs").foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelExport(id: job.id) }.controlSize(.mini)
                        case .running(let p, let pass):
                            ProgressView(value: p).frame(width: 90)
                            Text("\(Int((p * 100).rounded())) %\(pass > 1 ? ", pass \(pass)" : "")").monospacedDigit()
                            Button("Cancel") { model.cancelExport(id: job.id) }.controlSize(.mini)
                        case .done(let line): Text(line).foregroundStyle(.secondary)
                        case .failed(let why): Text(why).foregroundStyle(RawBoyColors.danger).lineLimit(2)
                        case .cancelled: Text("Cancelled").foregroundStyle(.secondary)
                        }
                    }
                    if job.assistantJobID != nil, job.unmarkedForClaudeCount > 0 {
                        let shown = job.unmarkedForClaude.prefix(4).joined(separator: ", ")
                        let more = job.unmarkedForClaudeCount > 4 ? " (+\(job.unmarkedForClaudeCount - 4) more)" : ""
                        let full = job.unmarkedForClaude.joined(separator: ", ")
                        Text("Not OK for Claude (\(job.unmarkedForClaudeCount)): \(shown)\(more)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("Clips not marked OK for Claude in this export: \(full)")
                    }
                }
                .font(.caption)
            }
        }
    }

    /** The bitrate a size target gives, or the size a bitrate gives. */
    private var estimateLine: String? {
        let d = project.exportRange.end - project.exportRange.start
        guard d > 0 else { return nil }
        switch settings.rateMode {
        case .quality: return nil
        case .bitrate:
            let bytes = VideoExportMath.estimatedBytes(videoBitsPerSecond: settings.bitrateMbps * 1e6,
                                                       audioBitsPerSecond: settings.audioBitsPerSecond, duration: d)
            return String(format: "About %.0f MB", bytes / 1e6)
        case .fileSize:
            let bps = VideoExportMath.videoBitrate(targetBytes: settings.targetMB * 1e6, duration: d,
                                                   audioBitsPerSecond: settings.audioBitsPerSecond)
            return String(format: "Video at %.1f Mbit/s", bps / 1e6)
        }
    }

    /** Shown when the chosen or worked-out bitrate is below what the frame size needs to hold together. */
    private var warning: String? {
        guard let bps = VideoExportMath.videoBitrate(settings, duration: project.exportRange.end - project.exportRange.start) else { return nil }
        let floor = VideoExportMath.minimumSensibleBitrate(width: project.width, height: project.height, fps: project.fps,
                                                           codec: settings.codec)
        guard bps < floor else { return nil }
        return String(format: "Under %.1f Mbit/s the picture breaks up at this size: allow a bigger file or a smaller frame.", floor / 1e6)
    }
}

/** The sites, each with the version it gets and what stands in the way, and what goes out besides the videos. */
private struct VideoSiteList: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(VideoDestination.all) { site in row(site) }
            Divider()
            Text("ALSO").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            extra("Cover picture", "The frame under the playhead, as JPEG", \.cover)
            let chapters = VideoExtras.chapters(model.shown.markers, range: model.shown.exportRange)
            extra("YouTube chapters", chapters.problem ?? "\(chapters.text?.split(separator: "\n").count ?? 0) chapters from the named markers, as text to paste", \.chapters)
                .disabled(chapters.text == nil)
            extra("A version without music", "For a site that may claim the song", \.withoutMusic)
                .disabled(!model.project.audio.contains { !$0.isVoice })
            extra("Captions as SRT and VTT", model.captions.isEmpty ? "There are no captions yet" : "For the sites that take a caption file", \.captions)
                .disabled(model.captions.isEmpty)
            HStack {
                Toggle("Preview for a Patreon post", isOn: Binding(get: { model.siteChoice.preview > 0 }, set: { model.siteChoice.preview = $0 ? 30 : 0 }))
                if model.siteChoice.preview > 0 {
                    Picker("", selection: Binding(get: { model.siteChoice.preview }, set: { model.siteChoice.preview = $0 })) {
                        ForEach([10.0, 20, 30, 60, 120], id: \.self) { Text("first \(Int($0)) s").tag($0) }
                    }
                    .labelsHidden().frame(width: 110)
                }
            }
            VideoHint("The sites' sizes and limits were looked up in \(VideoDestination.checked).")
        }
    }

    private func extra(_ name: String, _ what: String, _ path: WritableKeyPath<VideoSiteChoice, Bool>) -> some View {
        Toggle(isOn: Binding(get: { model.siteChoice[keyPath: path] }, set: { model.siteChoice[keyPath: path] = $0 })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(what).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ site: VideoDestination) -> some View {
        let made = model.siteExport(site), from = model.version(for: site)
        let ticked = made != nil && model.siteChoice.sites.contains(site.id)
        let words = from.flatMap { site.coveredWords($0.project) }
        return HStack(alignment: .top) {
            Toggle(isOn: Binding(get: { ticked }, set: { on in
                if on { model.siteChoice.sites.insert(site.id) } else { model.siteChoice.sites.remove(site.id) }
            })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(site.name)
                    if let (p, s) = made {
                        Text((model.project.versions.isEmpty ? "" : "From \(model.versionName(from?.id)): ")
                            + String(format: "%d × %d, %.0f Mbit/s, %@", p.width, p.height, s.bitrateMbps, VideoDestination.length(p.exportRange.end - p.exportRange.start)))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(site.problems(p), id: \.self) { Text($0).font(.caption).foregroundStyle(RawBoyColors.danger).fixedSize(horizontal: false, vertical: true) }
                        if ticked, let words { Text(words).font(.caption).foregroundStyle(RawBoyColors.danger).fixedSize(horizontal: false, vertical: true) }
                    } else {
                        Text("No version has a shape it takes.").font(.caption).foregroundStyle(.secondary)
                    }
                    if ticked {
                        ForEach(site.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                }
            }
            .disabled(made == nil)
            Spacer()
            if ticked, words != nil {
                Button("Move Them") { model.freeWords(in: from?.id, for: site) }.controlSize(.small)
                    .help("Moves the words just out of what \(site.name) draws over them, in \(model.versionName(from?.id))")
            }
            if made == nil, model.project.duration > 0 {
                Button("Add \(site.bestWidth > site.bestHeight ? "16:9" : "9:16")") {
                    let o = VideoVersion.offered.first { ($0.width > $0.height) == (site.bestWidth > site.bestHeight) } ?? VideoVersion.offered[0]
                    model.addVersion(o.name, o.width, o.height)
                }
                .controlSize(.small).help("Adds a version in the shape \(site.name) shows")
            }
        }
    }
}
