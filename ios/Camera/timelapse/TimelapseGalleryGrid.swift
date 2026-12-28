import AVFoundation
import RawBoyEngine
import SwiftUI
import UIKit

/**
 The gallery's "Timelapse" page: one tile per package, whatever is inside it (design page 22, tile 6): a stack of frames
 with a badge and the take's numbers under it. Packages live in the app (`TimelapseStore`), not in Photos.
 */
struct TimelapseGalleryGrid: View {
    let items: [TimelapseManifest]
    /** The take, and whether its export is wanted at once. */
    let onOpen: (TimelapseManifest, Bool) -> Void
    /** A package was changed from here. */
    let onChange: () -> Void
    let onDelete: (TimelapseManifest) -> Void
    /** A block of tiles inside the gallery's All grid, which scrolls; else the Timelapse page of its own. */
    var embedded = false

    @State private var deleting: TimelapseManifest?
    @State private var thinning: TimelapseManifest?
    @State private var failed = false
    @State private var unplugged: TimelapseManifest?
    @ObservedObject private var exporter = SeriesExports.shared
    /** The length of the video that "Keep only the video" would leave. */
    @State private var keptSeconds = 0.0

    var body: some View {
        content
        .alert(tr("Keep only the video?"), isPresented: Binding(get: { thinning != nil }, set: { if !$0 { thinning = nil } }),
               presenting: thinning) { item in
            Button(tr("Delete the originals"), role: .destructive) { Task { await thin(item) } }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { item in
            Text(tr("%s originals (≈ %s) are gone for good. The %s video, %s, stays in the gallery.", item.frameCount, FreeSpaceWidget.size(item.bytes),
                    TimelapseStore.clipURL(item.id).lastPathComponent == SeriesExportKind.fast.fileName ? "1080p" : "4K",
                    TimelapseEditorView.clock(keptSeconds)))
        }
        .alert(tr("The video could not be kept, so nothing was deleted."), isPresented: $failed) { Button("OK", role: .cancel) {} }
        .alert(tr("The originals are on an SSD that isn't connected"), isPresented: Binding(get: { unplugged != nil }, set: { if !$0 { unplugged = nil } }),
               presenting: unplugged) { item in
            Button(tr("Remove from the gallery only"), role: .destructive) { onDelete(item) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(tr("Connect it to delete them too."))
        }
        .alert(tr("Delete this timelapse?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { item in
            Button(tr("Delete"), role: .destructive) {
                // An export may have begun meanwhile: it reads the frames.
                guard exporter.job?.id != item.id else { return }
                // The frames on a drive go too, so it has to be there.
                if SeriesFolder.deleteOriginals(item) { onDelete(item) } else { unplugged = item }
            }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { item in
            Text(item.isSeries ? tr(hasMade(item) ? "%s originals (≈ %s) and the videos made of them are gone for good. Copies saved elsewhere stay."
                                    : "%s originals (≈ %s) are gone for good.", item.frameCount, FreeSpaceWidget.size(item.bytes))
                 : item.exported ? tr("The original recording is deleted with it.")
                 : tr("It was never exported: the original recording is lost."))
        }
    }

    @ViewBuilder private var content: some View {
        if embedded {
            VStack(spacing: 0) {
                note
                tiles
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 14)
            }
        } else if items.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "square.stack")
                    .font(.system(size: 36))
                    .foregroundColor(.white.opacity(0.4))
                Text(tr("No timelapses yet"))
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                note
                tiles
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
            }
        }
    }

    private var note: some View {
        Text(tr("Timelapses are only in RawBoy and are not in the iPhone backup."))
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .accessibilityIdentifier("gallery.timelapse.backup")
    }

    private var tiles: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 2), spacing: 18) {
            ForEach(items, id: \.id) { item in
                TimelapseTile(manifest: item, exported: exporter.job.flatMap { $0.id == item.id ? $0.fraction : nil })
                    .onTapGesture { onOpen(item, false) }
                    .contextMenu {
                        let busy = exporter.job?.id == item.id
                        if item.isSeries {
                            Button { onOpen(item, false) } label: { Label(tr("Open"), systemImage: "square.stack") }
                            Button { onOpen(item, true) } label: { Label(tr("Export"), systemImage: "square.and.arrow.up") }
                            // Only once there is a video to keep.
                            if hasClip(item) {
                                Button { askToThin(item) } label: { Label(tr("Keep only the video"), systemImage: "film") }.disabled(busy)
                            }
                        }
                        Button(role: .destructive) { deleting = item } label: {
                            Label(tr(item.isSeries ? "Delete the series" : "Delete"), systemImage: "trash")
                        }
                        .disabled(busy)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("gallery.timelapse.\(item.id)")
                    .accessibilityAction(named: tr("Delete")) {
                        // As the menu's: not while it is being exported.
                        if exporter.job?.id != item.id { deleting = item }
                    }
            }
        }
    }
}

private extension TimelapseGalleryGrid {
    func hasClip(_ item: TimelapseManifest) -> Bool { FileManager.default.fileExists(atPath: TimelapseStore.clipURL(item.id).path) }

    /** Whether any export of the series is in its package, to go with it. */
    func hasMade(_ item: TimelapseManifest) -> Bool {
        [SeriesExportKind.fast, .final, .gif].contains { FileManager.default.fileExists(atPath: TimelapseStore.madeURL(item.id, $0).path) }
    }

    /** The question names the video that stays, so its length is read first. */
    func askToThin(_ item: TimelapseManifest) {
        Task {
            keptSeconds = (try? await AVURLAsset(url: TimelapseStore.clipURL(item.id)).load(.duration).seconds) ?? 0
            thinning = item
        }
    }

    /** The originals go only when the video is known to play. */
    func thin(_ item: TimelapseManifest) async {
        let asset = AVURLAsset(url: TimelapseStore.clipURL(item.id))
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let duration = try? await asset.load(.duration).seconds,
              let size = try? await track.load(.naturalSize), let fps = try? await track.load(.nominalFrameRate), duration > 0, fps > 0,
              SeriesFolder(item) != nil,
              (try? TimelapseStore.keepOnlyVideo(item.id, duration: duration, fps: Double(fps), frames: Int((duration * Double(fps)).rounded()),
                                                 width: Int(size.width), height: Int(size.height))) != nil else {
            failed = true
            return
        }
        // The video is in place: now the frames on a drive may go as well.
        _ = SeriesFolder.deleteOriginals(item)
        onChange()
    }
}

private struct SeriesBarOnTile: View {
    let done: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.3)).overlay(alignment: .leading) { Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, done))) }
        }
        .accessibilityHidden(true)
    }
}

private struct TimelapseTile: View {
    let manifest: TimelapseManifest
    /** How far its export is, 0...1. */
    let exported: Double?
    @State private var cover: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                // Two frames peeking out behind the front one: the stack that says "a set of pictures".
                ForEach([2, 1], id: \.self) { depth in
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color(white: 0.20 - Double(depth) * 0.03))
                        .padding(.horizontal, CGFloat(depth) * 7)
                        .offset(y: -CGFloat(depth) * 5)
                }
                // A fixed 0.72 box whatever the take's shape; the cover fills it and the overflow is cut.
                Color(white: 0.16)
                    .aspectRatio(0.72, contentMode: .fit)
                    .overlay {
                        if let cover {
                            Image(uiImage: cover).resizable().scaledToFill()
                        }
                    }
                    .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10))
                if let bar {
                    SeriesBarOnTile(done: bar.done, color: bar.color).frame(height: 3).padding(.horizontal, 8).padding(.bottom, 38)
                }
                HStack(spacing: 5) {
                    Image(systemName: manifest.isSeries ? "film" : "square.stack.fill").font(.system(size: 11))
                    Text(badge).font(.caption2.weight(.semibold).monospacedDigit())
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.55), in: Capsule())
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                if manifest.isSeries {
                    Text(manifest.series.map { IntervalText.name($0.format) } ?? "RAW").font(.caption2.weight(.bold)).foregroundColor(.white)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        .padding(8)
                }
            }
            .padding(.top, 10)
            Text(Self.dateText(manifest.created))
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white)
            Text(meta)
                .font(.caption2)
                .foregroundColor(.white.opacity(0.55))
        }
        .contentShape(Rectangle())
        .task(id: manifest) { cover = await Self.loadCover(manifest.id) }
    }

    /** Ended before its planned end, not by hand. */
    private var cutShort: Bool {
        guard let s = manifest.series, let ended = s.ended else { return false }
        return ended != .done && ended != .stopped
    }

    private var bar: (done: Double, color: Color)? {
        if let exported { return (exported, NoticeColors.lock) }
        guard cutShort, let planned = manifest.series?.planned, planned > 0 else { return nil }
        return (Double(manifest.frameCount) / Double(planned), NoticeColors.critical)
    }

    private var badge: String {
        if let exported { return tr("Export %s%%", Int(exported * 100)) }
        if let s = manifest.series {
            if cutShort, s.planned > 0 { return "\(manifest.frameCount) / \(s.planned)" }
            return TimelapseEditorView.clock(manifest.duration) + (s.drive == nil ? "" : " · SSD")
        }
        return TimelapseEditorView.clock(manifest.edits.outputSeconds(sourceDuration: manifest.duration))
    }

    private var meta: String {
        if manifest.isSeries {
            let size = ByteCountFormatter.string(fromByteCount: manifest.bytes, countStyle: .file)
            return (cutShort ? tr("interrupted") : trFrames(manifest.frameCount)) + " · " + size
        }
        return tr("%s frames · %s", manifest.frameCount,
           TimelapseEditorView.clock(manifest.duration)) + " · " + ByteCountFormatter.string(fromByteCount: manifest.bytes, countStyle: .file)
    }

    private nonisolated static func loadCover(_ id: String) async -> UIImage? {
        await Task.detached(priority: .utility) { UIImage(contentsOfFile: TimelapseStore.coverURL(id).path) }.value
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func dateText(_ date: Date) -> String { formatter.string(from: date) }
}
