import SwiftUI

/** Reject and Keep in the gallery's viewer; the one the photo has is lit. */
struct CullButtons: View {
    let mark: PhotoMark?
    /** In the column beside the photo, one over the other. */
    let sideways: Bool
    let onMark: (PhotoMark) -> Void

    var body: some View {
        let layout = sideways ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            button(.reject, "xmark", tr("Reject"))
            button(.keep, "checkmark", tr("Keep"))
        }
        .frame(maxWidth: sideways ? 196 : 420)
        .padding(.horizontal, 18)
        .padding(.bottom, sideways ? 0 : 8)
        .frame(maxWidth: .infinity)
    }

    private func button(_ m: PhotoMark, _ icon: String, _ title: String) -> some View {
        let on = mark == m
        return Button { onMark(m) } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundStyle(on ? .black : .white)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(on ? Color(red: 0xD1 / 255, green: 0xD1 / 255, blue: 0xD1 / 255) : Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2C / 255),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityRemoveTraits(on ? [] : .isSelected)
        .accessibilityIdentifier("gallery.\(m.rawValue)")
    }
}

/** A grid cell's mark: a tick, or a cross over the dimmed photo. */
struct MarkBadge: View {
    let mark: PhotoMark

    var body: some View {
        ZStack(alignment: .topLeading) {
            if mark == .reject { Color.black.opacity(0.62) }
            Image(systemName: mark == .keep ? "checkmark" : "xmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(.black.opacity(0.72), in: Circle())
                .padding(5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel(tr(mark == .keep ? "Kept" : "Rejected"))
        .accessibilityIdentifier("gallery.mark.\(mark.rawValue)")
    }
}
