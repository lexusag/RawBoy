import RawBoyEngine
import SwiftUI

/** The colours of the export screen (design page 40, section 14). */
private enum ExportLook {
    static let sheet = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255)
    static let card = Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255)
    static let button = Color(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3C / 255)
    static let grey = Color.white.opacity(0.72)
    static let onAccent = Color(red: 0.1, green: 0.07, blue: 0.02)
}

/** The one Export screen: how the photos go out, then how far they are. */
struct ExportScreen: View {
    @ObservedObject var exports: PhotoExporter
    let gallery: GalleryStore

    var body: some View {
        if case let .settings(form) = exports.sheet {
            ExportSheet(form: form, gallery: gallery)
        } else {
            ExportProgress(exports: exports)
        }
    }
}

/** From the bottom when the phone is upright; held sideways a card in the middle, as wide as [width]. */
private struct ExportPanel: ViewModifier {
    let height: CGFloat
    let width: CGFloat
    let close: () -> Void
    @Environment(\.verticalSizeClass) private var room

    func body(content: Content) -> some View {
        Group {
            if room == .compact {
                ZStack {
                    Color.black.opacity(0.55).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
                    content
                        .background(ExportLook.sheet)
                        .clipShape(RoundedRectangle(cornerRadius: 20))
                        .overlay(alignment: .topTrailing) {
                            Button(action: close) {
                                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(tr("Close"))
                            .accessibilityIdentifier("sheet.close")
                        }
                        .frame(maxWidth: width)
                        .padding(.vertical, 12)
                }
                .accessibilityAddTraits(.isModal)
            } else {
                content.frame(maxHeight: .infinity, alignment: .top)
                    .presentationBackground(ExportLook.sheet)
                    .presentationDetents([.height(height)])
                    .presentationDragIndicator(.visible)
            }
        }
        .foregroundStyle(.white)
        .font(.subheadline)
        .preferredColorScheme(.dark)
    }
}

private struct ExportButton: View {
    let title: String
    var primary = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(primary ? ExportLook.onAccent : .white)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(primary ? NoticeColors.lock : ExportLook.button, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/** How the photos are saved, how much they weigh, and where they go. */
private struct ExportSheet: View {
    @ObservedObject var form: ExportForm
    @ObservedObject private var estimate: ExportEstimate
    private let exports: PhotoExporter
    private let gallery: GalleryStore
    @State private var height: CGFloat = 480
    @Environment(\.verticalSizeClass) private var room

    init(form: ExportForm, gallery: GalleryStore) {
        self.form = form
        self.gallery = gallery
        estimate = form.estimate
        exports = gallery.exports
    }

    private var request: PhotoExporter.Request { form.request }
    private var choice: ExportChoice { form.choice }
    private var raws: Bool { form.raws }
    private var photos: [PhotoExporter.Photo] { request.photos }
    private var several: Bool { photos.count > 1 }
    private var rawFiles: [PhotoExporter.Photo] { photos.compactMap(exports.rawFile) }
    /** Of the photos, or of the videos that go along with Share. */
    private var hasPlace: Bool {
        photos.contains { gallery.facts($0.item, raw: $0.raw)?.hasPlace == true }
            || !raws && request.videos.contains { gallery.facts($0, raw: false)?.hasPlace == true }
    }

    var body: some View {
        Group { if room == .compact { sideways } else { upright } }
            .modifier(ExportPanel(height: height, width: 760, close: { exports.sheet = nil }))
            .task(id: raws) { if raws { await estimate.weighRaws(rawFiles) } }
    }

    private var upright: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 6) {
                    title
                    count
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 8)
                look
                place
                size
                note
                actions.padding(.top, 12)
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { geo in
                Color.clear.onAppear { height = geo.size.height }.onChange(of: geo.size.height) { _, h in height = h }
            })
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var sideways: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                title
                count
            }
            .frame(minHeight: 44)
            HStack(alignment: .top, spacing: 20) {
                ScrollView { look }.scrollBounceBehavior(.basedOnSize).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    place
                    size
                    note
                    Spacer(minLength: 0)
                    actions
                }
                .frame(maxWidth: 320)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .frame(maxHeight: 400)
    }

    private var title: some View { Text(tr("Export")).font(.headline).accessibilityAddTraits(.isHeader) }

    private var count: some View {
        Text(([Self.photos(photos.count)] + (request.videos.isEmpty ? [] : [tr(request.videos.count == 1 ? "1 video" : "%s videos", request.videos.count)]))
            .joined(separator: ", "))
            .font(.footnote).foregroundStyle(ExportLook.grey)
            .accessibilityIdentifier("export.count")
    }

    private static func photos(_ n: Int) -> String { n == 1 ? tr("1 photo") : tr("%s photos", n) }

    // MARK: - Settings

    private var look: some View {
        VStack(spacing: 0) {
            formats
            if !raws {
                line
                menu(tr("Dimensions"), sideText(choice.side), id: "export.side") {
                    Picker(tr("Dimensions"), selection: $form.choice.side) {
                        ForEach(several ? ExportChoice.Side.allCases : ExportChoice.Side.offered(estimate.size.width, estimate.size.height), id: \.self) {
                            Text(sideText($0)).tag($0)
                        }
                    }
                }
                line
                menu(tr("Color"), choice.p3 ? "Display P3" : "sRGB", id: "export.color") {
                    Picker(tr("Color"), selection: $form.choice.p3) {
                        Text("Display P3").tag(true)
                        Text("sRGB").tag(false)
                    }
                }
                line
                quality
            }
        }
        .background(ExportLook.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private var formats: some View {
        // All five side by side on a small iPhone too, with less room in each.
        ViewThatFits(in: .horizontal) {
            formats(room: 12, gap: 8).padding(.horizontal, 18)
            formats(room: 9, gap: 5).padding(.horizontal, 14)
            formats(room: 7, gap: 3).padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Format"))
    }

    private func formats(room: CGFloat, gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            ForEach(ExportChoice.Format.allCases, id: \.self) { format in
                chip(format.engine.rawValue, room: room, on: !raws && choice.format == format) {
                    form.raws = false
                    form.choice.format = format
                }
            }
            if !rawFiles.isEmpty { chip(tr("RAW + edits"), room: room, on: raws) { form.raws = true }.accessibilityIdentifier("export.raw") }
        }
    }

    private func chip(_ title: String, room: CGFloat, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(on ? ExportLook.onAccent : .white)
                .padding(.horizontal, room)
                .frame(minHeight: 32)
                .background(on ? NoticeColors.lock : ExportLook.button, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var quality: some View {
        HStack(spacing: 12) {
            Text(tr("Quality"))
            if choice.format.engine.isLossy {
                Slider(value: Binding(get: { Double(choice.quality) }, set: { form.choice.quality = Int($0.rounded()) }),
                       in: Double(ExportChoice.qualities.lowerBound)...Double(ExportChoice.qualities.upperBound))
                    .tint(NoticeColors.lock)
                    .accessibilityLabel(tr("Quality"))
                    .accessibilityValue("\(choice.quality)%")
                    .accessibilityIdentifier("export.quality")
                Text("\(choice.quality)%").monospacedDigit().frame(width: 46, alignment: .trailing)
                    .accessibilityHidden(true)
            } else {
                Spacer()
                Text(tr("Lossless")).foregroundStyle(ExportLook.grey)
            }
        }
        .modifier(Row())
    }

    private var line: some View { Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.horizontal, 20) }

    private func menu<Items: View>(_ title: String, _ value: String, id: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(.white)
                Spacer()
                Text(value).foregroundStyle(NoticeColors.lock).lineLimit(1).minimumScaleFactor(0.8)
            }
            .modifier(Row())
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    /** "Medium · 1536 × 2048"; photos of several sizes have only the long side in common. */
    private func sideText(_ side: ExportChoice.Side) -> String {
        if several {
            var c = choice
            c.side = side
            return c.sideText
        }
        let s = side.size(estimate.size.width, estimate.size.height)
        return s.width > 0 ? "\(tr(side.title)) · \(s.width) × \(s.height)" : tr(side.title)
    }

    @ViewBuilder private var place: some View {
        if hasPlace {
            Toggle(tr("Include location"), isOn: $form.choice.location)
                .tint(NoticeColors.lock)
                .modifier(Row())
                .background(ExportLook.card, in: RoundedRectangle(cornerRadius: 12))
                .accessibilityIdentifier("export.location")
        }
    }

    // MARK: - Size

    private var size: some View {
        HStack {
            Text(tr("File size"))
            Spacer()
            Text(sizeText).font(.body.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                .opacity(!raws && estimate.working && estimate.bytes != nil ? 0.5 : 1)
                .accessibilityIdentifier("export.bytes")
        }
        .modifier(Row())
        .background(ExportLook.card, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private var sizeText: String {
        func text(_ bytes: Int, _ count: Int) -> String {
            let sum = PhotoExporter.text(bytes: bytes)
            return "≈ " + (count > 1 ? tr("%s for %s photos", sum, count) : sum)
        }
        if raws { return estimate.rawBytes.map { $0 > 0 ? text($0, rawFiles.count) : "–" } ?? tr("Calculating…") }
        guard let bytes = estimate.bytes else { return estimate.working ? tr("Calculating…") : "–" }
        guard several else { return text(bytes, 1) }
        // The others by their size next to the first one's.
        func pixels(_ s: (width: Int, height: Int)) -> Double {
            let o = choice.side.size(s.width, s.height)
            return Double(o.width) * Double(o.height)
        }
        let own = pixels(estimate.size)
        guard own > 0 else { return "–" }
        var all: Double = 0
        for photo in photos { all += pixels(ExportEstimate.size(photo, gallery)) }
        return text(Int(all / own * Double(bytes)), photos.count)
    }

    private var note: some View {
        var lines: [String] = []
        if raws {
            lines.append(tr("The RAW files with your edits beside them, for RawBoy on a computer."))
            if rawFiles.count < photos.count { lines.append(tr("Left out, without a RAW of their own: %s.", photos.count - rawFiles.count)) }
        } else {
            lines.append(tr(several ? "Each photo is exported with its own edits." : "Edits stay in RawBoy. The original is not changed."))
        }
        if !request.videos.isEmpty { lines.append(tr(raws ? "Videos are left out." : "Videos go along only with Share.")) }
        return Text(lines.joined(separator: " "))
            .font(.footnote).foregroundStyle(ExportLook.grey)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
    }

    // MARK: - Buttons

    private var actions: some View {
        HStack(spacing: 10) {
            ExportButton(title: tr(raws ? "Save to Files" : "Save to Photos"), primary: true) {
                if raws { exports.gatherRaws(photos, choice, toFiles: true) } else { exports.save(photos, choice, open: estimate.handOver()) }
            }
            .accessibilityIdentifier("export.save")
            ExportButton(title: tr("Share")) {
                if raws { exports.gatherRaws(photos, choice, toFiles: false) } else { exports.share(request, choice, open: estimate.handOver()) }
            }
            .accessibilityIdentifier("export.share")
        }
    }

    private struct Row: ViewModifier {
        func body(content: Content) -> some View { content.padding(.horizontal, 20).frame(minHeight: 52) }
    }
}

/** How far it is, and Stop. Pulled down it goes on, with a small card in its place. */
private struct ExportProgress: View {
    @ObservedObject var exports: PhotoExporter
    @State private var last: PhotoExporter.Running?

    var body: some View {
        // What was said last while the screen goes down.
        let now = exports.running ?? last
        VStack(spacing: 8) {
            Text(now?.title ?? tr("Exporting…")).font(.headline).monospacedDigit().accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("export.title")
            Text(now?.detail ?? "").font(.footnote).foregroundStyle(ExportLook.grey)
            ProgressView(value: exports.running == nil && last != nil ? 1 : now?.done ?? 0).tint(NoticeColors.lock).padding(.vertical, 10)
            ExportButton(title: tr("Stop"), action: exports.stop).accessibilityIdentifier("export.stop")
            if now?.keeps == true { Text(tr("Photos already exported stay.")).font(.caption).foregroundStyle(ExportLook.grey).padding(.top, 2) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 20)
        .padding(.top, 26)
        .padding(.bottom, 16)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .modifier(ExportPanel(height: 226, width: 440, close: { exports.sheet = nil }))
        .onChange(of: exports.running, initial: true) { _, r in if let r { last = r } }
    }
}

/** Where in Files the files go. */
private struct FilesPicker: UIViewControllerRepresentable {
    let urls: [URL]
    let onSaved: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSaved) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onSaved: () -> Void

        init(_ onSaved: @escaping () -> Void) { self.onSaved = onSaved }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onSaved() }
    }
}

/**
 * What the exports say over the gallery and the editor when their screen is down: how far they are, what was saved, and what went wrong. Below
 * the photo and above the controls, which stay free.
 */
struct ExportOverlay: View {
    @ObservedObject var exports: PhotoExporter
    let gallery: GalleryStore
    let place: Place
    @Environment(\.verticalSizeClass) private var room

    enum Place: Equatable {
        case viewer
        case grid(selecting: Bool)
        case editor
    }

    init(gallery: GalleryStore, place: Place) {
        self.gallery = gallery
        exports = gallery.exports
        self.place = place
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            // Sideways the editor's controls stand on the right.
            let shape = EditorShape(geo, facing: .other), beside = place == .editor && wide
            let room = beside ? shape.photo.width : geo.size.width
            ZStack {
                VStack {
                    Spacer()
                    bottom.frame(maxWidth: 420).padding(.horizontal, 16)
                }
                .padding(.bottom, bottomInset(shape))
                NoticeStack(notices: $exports.notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
                    .padding(.top, place == .editor ? 56 : 64)
                    .padding(.horizontal, 16)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: room)
            // Over the photo, not over the buttons left of it.
            .offset(x: beside ? shape.photo.minX - geo.safeAreaInsets.leading : 0)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .overlay { if panel, sideways { ExportScreen(exports: exports, gallery: gallery) } }
        // Sideways a sheet is as large as the screen, and nothing is drawn under it.
        .sheet(item: Binding(get: { panel && sideways ? nil : exports.sheet }, set: { if $0 == nil, !(panel && Self.isSideways) { exports.sheet = nil } })) { sheet in
            switch sheet {
            case .settings, .progress: ExportScreen(exports: exports, gallery: gallery)
            case let .share(urls): GalleryShareSheet(items: urls)
            case let .files(urls): FilesPicker(urls: urls, onSaved: exports.savedToFiles).ignoresSafeArea()
            }
        }
    }

    private var sideways: Bool { room == .compact }
    /** As it is now: the phone was turned, and the sheet goes for that alone, before this view knows. */
    private static var isSideways: Bool {
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.traitCollection.verticalSizeClass == .compact }
    }
    /** Ours to place, not the system's. */
    private var panel: Bool { exports.sheet?.id == 0 }

    private func bottomInset(_ shape: EditorShape) -> CGFloat {
        switch place {
        // Over the photo's lower edge.
        case .editor: shape.wide ? 12 : shape.panel + 8
        case .viewer: sideways ? 12 : 146
        // Over the toolbar.
        case let .grid(selecting): sideways ? 56 : selecting ? 84 : 60
        }
    }

    @ViewBuilder private var bottom: some View {
        if let now = exports.running, exports.sheet == nil {
            // The progress was pulled down, or it goes on after the app was left.
            VStack(spacing: 4) {
                HStack(spacing: 12) {
                    texts(now.title, now.detail)
                    stop
                }
                ProgressView(value: now.done).tint(NoticeColors.lock).accessibilityHidden(true)
            }
            .modifier(CardLook())
            .transition(.opacity)
        } else if let card = exports.card {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(.green).accessibilityHidden(true)
                texts(card.title, card.detail)
                if !exports.lastPhotos.isEmpty {
                    Button { exports.openSheet(exports.lastPhotos) } label: {
                        Text(tr("Settings")).font(.subheadline.weight(.semibold)).foregroundStyle(NoticeColors.lock)
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("export.settings")
                }
            }
            .modifier(CardLook())
            .transition(.opacity)
            .task(id: card.id) {
                AccessibilityNotification.Announcement("\(card.title). \(card.detail)").post()
                try? await Task.sleep(nanoseconds: UIAccessibility.isVoiceOverRunning ? 10_000_000_000 : 4_000_000_000)
                if !Task.isCancelled { Motion.animate { exports.dismissCard() } }
            }
        }
    }

    private var stop: some View {
        Button(action: exports.stop) {
            Text(tr("Stop")).font(.subheadline.weight(.semibold)).foregroundStyle(NoticeColors.lock)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("export.stop")
    }

    private func texts(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityIdentifier("export.title")
            Text(detail).font(.caption).foregroundStyle(.white.opacity(0.72))
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct CardLook: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 56)
                .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
