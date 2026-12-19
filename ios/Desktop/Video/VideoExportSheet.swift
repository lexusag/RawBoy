import SwiftUI

/** Export: codec, how bits are spent (quality, bitrate or file size), sound bitrate; progress and Cancel while it runs. */
struct VideoExportSheet: View {
    @ObservedObject var model: VideoEditorModel

    private var s: Binding<VideoExportSettings> { $model.exportSettings }
    private var settings: VideoExportSettings { model.exportSettings }
    private var project: VideoProject { model.project }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export Video").font(.headline)
            Text("\(project.width) × \(project.height), \(project.fps) fps, \(VideoEditBar.clock(project.duration)), \(project.clips.count) clip\(project.clips.count == 1 ? "" : "s")")
                .font(.caption).foregroundStyle(.secondary)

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
                if let line = estimateLine { Text(line).font(.caption).foregroundStyle(.secondary) }
                if let warning { Text(warning).font(.caption).foregroundStyle(.orange) }
                Text("One pass. Multi-pass comes in a later version.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("ProRes keeps its own fixed quality (large files, for further editing).").font(.caption).foregroundStyle(.secondary)
            }

            if let p = model.exportProgress {
                ProgressView(value: p)
                Text("\(Int((p * 100).rounded())) %").font(.caption).monospacedDigit()
            }

            HStack {
                Spacer()
                if model.exporting {
                    Button("Cancel Export") { model.cancelExport() }
                } else {
                    Button("Cancel") { model.showingExport = false }.keyboardShortcut(.cancelAction)
                    Button("Export…") { model.export() }.keyboardShortcut(.defaultAction).disabled(project.clips.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    /** The bitrate a size target gives, or the size a bitrate gives. */
    private var estimateLine: String? {
        let d = project.duration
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
        guard let bps = VideoExportMath.videoBitrate(settings, duration: project.duration) else { return nil }
        let floor = VideoExportMath.minimumSensibleBitrate(width: project.width, height: project.height, fps: project.fps,
                                                           codec: settings.codec)
        guard bps < floor else { return nil }
        return String(format: "Under %.1f Mbit/s the picture breaks up at this size: allow a bigger file or a smaller frame.", floor / 1e6)
    }
}
