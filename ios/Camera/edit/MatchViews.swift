import Photos
import RawBoyEngine
import SwiftUI

/** What was evened out in each photo of a paste, and the two switches for all of them. They take effect as the sheet closes. */
struct MatchSheet: View {
    let gallery: GalleryStore
    let title: String
    let photos: [(item: GalleryItemGroup, match: MatchedPhoto)]
    @Binding var choice: MatchChoice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(title).font(.system(size: 17, weight: .semibold)).padding(.top, 28)
            VStack(spacing: 0) {
                toggle("Exposure", $choice.exposure, "match.exposure")
                Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20)
                toggle("White balance", $choice.white, "match.white")
            }
            .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(photos, id: \.item.id) { photo in
                        row(photo.item, photo.match)
                        if photo.item.id != photos.last?.item.id { Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20) }
                    }
                }
                .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
                Text(tr("Differences are added to the pasted values. Fine-tune any photo in the editor."))
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            Button { dismiss() } label: {
                Text(tr("Done"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.1, green: 0.07, blue: 0.02))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(NoticeColors.lock, in: RoundedRectangle(cornerRadius: 12))
            }
            .accessibilityIdentifier("match.done")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .presentationDetents([.fraction(0.76), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.11))
        .preferredColorScheme(.dark)
    }

    private func toggle(_ name: String, _ on: Binding<Bool>, _ id: String) -> some View {
        Toggle(isOn: on) { Text(tr(name)).font(.system(size: 15)) }
            .tint(NoticeColors.lock)
            .padding(.horizontal, 20)
            .frame(minHeight: 52)
            .accessibilityIdentifier(id)
    }

    private func row(_ item: GalleryItemGroup, _ m: MatchedPhoto) -> some View {
        HStack(spacing: 16) {
            SmallPicture(gallery: gallery, item: item)
            if m.change == nil {
                Text(tr("Another scene, left as pasted")).foregroundStyle(.white.opacity(0.72))
                Spacer(minLength: 0)
            } else {
                Text(choice.exposure ? m.evText : "0 EV")
                Spacer(minLength: 8)
                Text(m.kelvin.map { MatchedPhoto.kelvinText(choice.white ? $0 : 0) } ?? tr("JPEG, unchanged"))
            }
        }
        .font(.system(size: 15).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, 16)
        .frame(minHeight: 60)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("match.row")
    }
}

/** A photo of the gallery, 44 points square. */
private struct SmallPicture: View {
    let gallery: GalleryStore
    let item: GalleryItemGroup
    @State private var picture: UIImage?
    @State private var request = PHInvalidImageRequestID

    var body: some View {
        ZStack {
            if let picture { Image(uiImage: picture).resizable().scaledToFill() } else { Color(white: 0.25) }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onAppear {
            let px = 44 * UIScreen.main.scale
            request = gallery.requestThumbnail(for: item, targetSize: CGSize(width: px, height: px)) { if let i = $0 { picture = i } }
        }
        .onDisappear { gallery.cancelImageRequest(request) }
    }
}
