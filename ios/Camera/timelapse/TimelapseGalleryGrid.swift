import RawBoyEngine
import SwiftUI
import UIKit

/**
 The gallery's "Timelapse" page: one tile per package, whatever is inside it (design page 22, tile 6): a stack of frames
 with a badge and the take's numbers under it. Packages live in the app (`TimelapseStore`), not in Photos.
 */
struct TimelapseGalleryGrid: View {
    let items: [TimelapseManifest]
    let onOpen: (TimelapseManifest) -> Void
    let onDelete: (TimelapseManifest) -> Void

    @State private var deleting: TimelapseManifest?

    var body: some View {
        if items.isEmpty {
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
                Text(tr("Timelapses are only in RawBoy and are not in the iPhone backup."))
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .accessibilityIdentifier("gallery.timelapse.backup")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 2), spacing: 18) {
                    ForEach(items, id: \.id) { item in
                        TimelapseTile(manifest: item)
                            .onTapGesture { onOpen(item) }
                            .hapticOnHold()
                            .contextMenu {
                                Button(role: .destructive) { deleting = item } label: {
                                    Label(tr("Delete"), systemImage: "trash")
                                }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction(named: tr("Delete")) { deleting = item }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .alert(tr("Delete this timelapse?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { item in
                Button(tr("Delete"), role: .destructive) { onDelete(item) }
                Button(tr("Cancel"), role: .cancel) {}
            } message: { item in
                Text(item.exported ? tr("The original recording is deleted with it.")
                     : tr("It was never exported: the original recording is lost."))
            }
        }
    }
}

private struct TimelapseTile: View {
    let manifest: TimelapseManifest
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
                HStack(spacing: 5) {
                    Image(systemName: "square.stack.fill").font(.system(size: 11))
                    Text(badge).font(.caption2.weight(.semibold).monospacedDigit())
                }
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.55), in: Capsule())
                .padding(8)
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
        .task { cover = await Self.loadCover(manifest.id) }
    }

    private var badge: String {
        TimelapseEditorView.clock(manifest.edits.outputSeconds(sourceDuration: manifest.duration))
    }

    private var meta: String {
        tr("%s frames · %s", manifest.frameCount,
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
