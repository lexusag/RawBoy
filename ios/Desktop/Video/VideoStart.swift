import RawBoyEngine
import SwiftUI

/** An empty project: how to begin, and the projects opened before. */
struct VideoStartView: View {
    @ObservedObject var model: VideoEditorModel

    private struct Shape {
        let name: String
        let size: VideoFrameSize?
    }

    /** The shapes to begin in; the first follows the first clip. */
    private static let shapes = [
        Shape(name: "As the first clip", size: nil),
        Shape(name: "16:9", size: VideoFrameSize.presets.first { $0.width == 1920 && $0.height == 1080 }),
        Shape(name: "9:16", size: VideoFrameSize.presets.first { $0.width == 1080 && $0.height == 1920 }),
        Shape(name: "1:1", size: VideoFrameSize.presets.first { $0.width == 1080 && $0.height == 1080 }),
    ]

    var body: some View {
        VStack(spacing: 0) {
            VideoRecoveryNotice(model: model)
            Spacer(minLength: 20)
            VStack(spacing: 22) {
                VStack(spacing: 8) {
                    Text("Drop clips, photos or RAW takes here").font(.title2)
                    Text("MOV and MP4 (H.264, HEVC, ProRes), flat log and HLG clips, RawBoy Video takes, photos. MKV, WebM, MPG and others through ffmpeg.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
                }
                if let busy = model.busy {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(busy).font(.callout).lineLimit(1)
                        Button("Cancel") { model.cancelImport() }.controlSize(.small)
                    }
                } else {
                    HStack(spacing: 10) {
                        Button("Add Clips…") { model.addClipsPanel() }.buttonStyle(.rawboyPrimary).foregroundStyle(RawBoyColors.amberInk)
                        Button("Open Project…") { model.openPanel() }
                        Button("New Montage…") { model.showingMontage = true }
                    }
                }
                VStack(spacing: 8) {
                    Text("Shape").font(.callout).foregroundStyle(.secondary)
                    FittedSegments("Shape", Self.shapes.indices.map { ($0, Self.shapes[$0].name) }, selection: shape) { i in
                        if let size = Self.shapes[i].size { model.setFrameSize(size) } else { model.setAutomaticSize() }
                    }
                    .frame(width: 340)
                }
                let recent = model.recent
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recent projects").font(.callout).foregroundStyle(.secondary).padding(.bottom, 4)
                        ForEach(recent, id: \.self) { url in
                            Button { if model.confirmDiscard() { model.open(url) } } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "film").foregroundStyle(.secondary)
                                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                    Spacer(minLength: 12)
                                    Text(url.deletingLastPathComponent().lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .font(.callout).padding(.vertical, 5).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).help(url.path)
                        }
                    }
                    .frame(width: 340)
                }
            }
            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { VideoHelpButton(model: model).padding(12) }
        .background(Color(white: 0.07))
    }

    private var shape: Int {
        guard !model.project.automaticSize else { return 0 }
        return Self.shapes.firstIndex { $0.size?.width == model.project.width && $0.size?.height == model.project.height } ?? -1
    }
}
