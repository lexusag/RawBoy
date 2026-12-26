import Photos
import RawBoyEngine
import SwiftUI

/** The photos around the one being edited, small, under it; a tap opens one. */
struct Filmstrip: View, Equatable {
    let gallery: GalleryStore
    let photos: [GalleryItemGroup]
    let current: String
    let onPick: (GalleryItemGroup) -> Void

    /** The ruler redraws the editor at every step; the strip only changes with its photos. */
    nonisolated static func == (a: Filmstrip, b: Filmstrip) -> Bool { a.current == b.current && a.photos == b.photos }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(photos) { item in
                        FilmstripCell(gallery: gallery, item: item, current: item.id == current)
                            .onTapGesture { onPick(item) }
                            .id(item.id)
                    }
                }
                .padding(.horizontal, 18)
                // Few photos stand in the middle.
                .containerRelativeFrame(.horizontal, alignment: .center) { width, _ in max(width, CGFloat(photos.count) * 50 + 30) }
            }
            .onAppear { scroll.scrollTo(current, anchor: .center) }
            .onChange(of: current) { _, id in withAnimation(.smooth(duration: 0.28)) { scroll.scrollTo(id, anchor: .center) } }
        }
        .frame(height: 44)
    }
}

private struct FilmstripCell: View {
    @ObservedObject var gallery: GalleryStore
    let item: GalleryItemGroup
    let current: Bool

    @State private var thumb: UIImage?
    @State private var request = PHInvalidImageRequestID

    private static let shape = RoundedRectangle(cornerRadius: 8)

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let thumb {
                Image(uiImage: thumb).resizable().scaledToFill().frame(width: 44, height: 44)
            } else {
                Color(white: 0.16)
            }
            if gallery.editing.isEdited(item) { EditedMark(size: 16).padding(3) }
        }
        .frame(width: 44, height: 44)
        .clipShape(Self.shape)
        .overlay { if current { Self.shape.strokeBorder(NoticeColors.lock, lineWidth: 2.5) } }
        .contentShape(Rectangle())
        .accessibilityElement()
        // With its name: a row of cells that all say "Photo" tells them apart by nothing.
        .accessibilityLabel(tr("Photo") + ", " + (item.primary.displayName as NSString).deletingPathExtension
                            + (gallery.editing.isEdited(item) ? ", " + tr("Edited") : ""))
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("editor.strip.photo")
        .onAppear(perform: load)
        // The open photo's picture is made when it is left.
        .onChange(of: gallery.editRevision) { _, _ in if !current { load() } }
        .onDisappear { gallery.cancelImageRequest(request) }
    }

    private func load() {
        gallery.cancelImageRequest(request)
        let px = 44 * UIScreen.main.scale
        request = gallery.requestThumbnail(for: item, targetSize: CGSize(width: px, height: px)) { image in
            if let image { thumb = image }
        }
    }
}

/** Marks a photo that has edits. */
struct EditedMark: View {
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: "slider.horizontal.3")
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(.black.opacity(0.72), in: Circle())
            .accessibilityLabel(tr("Edited"))
    }
}

/** Which of the edits to copy, in the gallery; the choice stays for the next time. */
struct CopyPartsSheet: View {
    let onCopy: (Set<EditPart>) -> Void

    var body: some View {
        PartsSheet(title: tr("Copy parts"), offered: Set(EditPart.allCases), start: CopyPartsChoice.load(), button: { _ in tr("Copy selected") }) { parts in
            CopyPartsChoice.save(parts)
            onCopy(parts)
        }
    }
}

/** Parts of the edits to tick, and one button. */
struct PartsSheet: View {
    let title: String
    let offered: [EditPart]
    /** How many there are of a part, said after its name. */
    var count: (EditPart) -> Int? = { _ in nil }
    let button: (Int) -> String
    let onDone: (Set<EditPart>) -> Void
    @State private var parts: Set<EditPart>

    init(title: String, offered: Set<EditPart>, start: Set<EditPart>, count: @escaping (EditPart) -> Int? = { _ in nil }, button: @escaping (Int) -> String, onDone: @escaping (Set<EditPart>) -> Void) {
        self.title = title
        self.offered = EditPart.allCases.filter(offered.contains)
        self.count = count
        self.button = button
        self.onDone = onDone
        _parts = State(initialValue: start.intersection(offered))
    }

    var body: some View {
        VStack(spacing: 12) {
            Text(title).font(.system(size: 17, weight: .semibold)).padding(.top, 28)
            // A small screen, or one on its side, has no room for all of them.
            ScrollView {
                VStack(spacing: 12) {
                    VStack(spacing: 0) {
                        ForEach(offered, id: \.self) { part in
                            let on = parts.contains(part)
                            Button {
                                parts.formSymmetricDifference([part])
                            } label: {
                                HStack {
                                    Text(part.name + (count(part).map { " (\($0))" } ?? "")).font(.system(size: 17))
                                    Spacer()
                                    Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(Color.accentColor).opacity(on ? 1 : 0)
                                }
                                .padding(.horizontal, 20)
                                .frame(height: 52)
                                .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(on ? .isSelected : [])
                            .accessibilityIdentifier("copyParts.\(part.rawValue)")
                            if part != offered.last { Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20) }
                        }
                    }
                    .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
                    Text(tr("Faces are found again on each photo. On a JPEG, the white balance is skipped: the camera has already applied it."))
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Button { onDone(parts) } label: {
                Text(button(parts.count))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.1, green: 0.07, blue: 0.02))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(parts.isEmpty)
            .opacity(parts.isEmpty ? 0.4 : 1)
            .accessibilityIdentifier("copyParts.copy")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .modifier(SheetClose())
        .presentationDetents([.height(CGFloat(220 + offered.count * 53))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.11))
        .preferredColorScheme(.dark)
    }
}
