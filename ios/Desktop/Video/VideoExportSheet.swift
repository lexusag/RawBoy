import SwiftUI

/**
 * Export: presets, codec, how bits are spent (quality, bitrate or file size), passes, sound bitrate; the queue with each
 * file's progress, and Cancel.
 */
struct VideoExportSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var presetName = ""

    private var s: Binding<VideoExportSettings> { $model.exportSettings }
    private var settings: VideoExportSettings { model.exportSettings }
    private var project: VideoProject { model.project }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Video").font(.headline)
            let range = project.exportRange
            Text("\(project.width) × \(project.height), \(project.fps) fps, \(VideoEditBar.clock(range.end - range.start))\(project.rangeIn != nil || project.rangeOut != nil ? " (the In–Out range)" : ""), \(project.clips.count) clip\(project.clips.count == 1 ? "" : "s")")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Menu("Presets") {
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
                TextField("Preset name", text: $presetName).frame(width: 150)
                Button("Save Preset") {
                    model.savePreset(named: presetName)
                    presetName = ""
                }
                .disabled(presetName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.small)

            Picker("Codec", selection: s.codec) {
                ForEach(VideoCodecChoice.allCases, id: \.self) { Text($0.label).tag($0) }
            }

            if settings.codec.hasRateControl {
                Picker("Size by", selection: s.rateMode) {
                    ForEach(VideoRateMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                switch settings.rateMode {
                case .quality:
                    HStack {
                        Text("Quality")
                        Slider(value: s.quality, in: 0.3...1)
                        Text("\(Int((settings.quality * 100).rounded())) %").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                case .bitrate:
                    HStack {
                        Text("Video bitrate")
                        TextField("", value: s.bitrateMbps, format: .number.precision(.fractionLength(0...1))).frame(width: 70)
                        Text("Mbit/s")
                    }
                case .fileSize:
                    HStack {
                        Text("Target size")
                        TextField("", value: s.targetMB, format: .number.precision(.fractionLength(0...1))).frame(width: 70)
                        Text("MB")
                    }
                }
                HStack {
                    Text("Sound")
                    Picker("", selection: s.audioKbps) {
                        ForEach([128.0, 192, 256, 320], id: \.self) { Text("\(Int($0)) kbit/s").tag($0) }
                    }
                    .labelsHidden().frame(width: 120)
                }
                if settings.rateMode != .quality {
                    Toggle("Multi-pass", isOn: s.multiPass)
                    Text("The encoder looks at the video more than once and spends the bits where they show. Where this Mac's encoder does one pass only, a size target gets a second, corrected pass instead.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let line = estimateLine { Text(line).font(.caption).foregroundStyle(.secondary) }
                if let warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            } else {
                Text("ProRes keeps its own fixed quality (large files, for further editing).").font(.caption).foregroundStyle(.secondary)
            }

            if !model.jobs.isEmpty {
                Divider()
                Text("QUEUE").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(model.jobs) { job in
                    HStack {
                        Text(job.url.lastPathComponent).lineLimit(1)
                        Spacer()
                        switch job.state {
                        case .waiting: Text("Waiting").foregroundStyle(.secondary)
                        case .running(let p, let pass):
                            ProgressView(value: p).frame(width: 90)
                            Text("\(Int((p * 100).rounded())) %\(pass > 1 ? ", pass \(pass)" : "")").monospacedDigit()
                        case .done(let line): Text(line).foregroundStyle(.secondary)
                        case .failed(let why): Text(why).foregroundStyle(.orange).lineLimit(2)
                        case .cancelled: Text("Cancelled").foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
            }

            HStack {
                if model.exporting {
                    Button("Cancel Exports") { model.cancelExport() }
                } else if !model.jobs.isEmpty {
                    Button("Clear List") { model.clearFinishedJobs() }
                }
                Spacer()
                Button("Close") { model.showingExport = false }.keyboardShortcut(.cancelAction)
                Button(model.exporting ? "Add to Queue…" : "Export…") { model.export() }
                    .keyboardShortcut(.defaultAction).disabled(project.clips.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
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
