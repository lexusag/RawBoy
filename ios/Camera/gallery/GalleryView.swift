import AVKit
import Photos
import RawBoyEngine
import SwiftUI
import UIKit

/**
 * Full-screen in-app gallery for RawBoy Camera: opens directly on the newest shot with pinch-to-zoom,
 * horizontal paging, inline video playback, EXIF info, RAW/JPEG sharing, deletion, and a 3-column grid
 * with filters and multi-select.
 */
struct GalleryView: View {
    @ObservedObject var store: GalleryStore
    let onDismiss: () -> Void
    /// Saves a finished timelapse video to Photos (the camera's saver): nil when Photos has it, else why not.
    var saveTimelapse: (URL) async -> Error? = { _ in nil }

    @State private var selectedId: String?
    @State private var showGrid = false
    @State private var showChrome = true
    @State private var pagerDragY: CGFloat = 0
    @State private var gridScrollAtTop = true
    @State private var gridPullY: CGFloat = 0
    @State private var filter: GalleryFilter = .all
    @State private var selecting = false
    @State private var selectedIds: Set<String> = []
    @State private var sharePayload: GallerySharePayload?
    @State private var exifItem: GalleryItemGroup?
    /// Messages at the top, as the camera's: errors are critical cards (✕), the "session only" note a warning.
    @State private var notices: [Notice] = []
    @State private var busy = false
    /// False until the user pages or opens a photo from the grid: until then the newest photo stays the one shown,
    /// also when the first scan after opening brings a newer one than the list the gallery opened on.
    @State private var userBrowsed = false
    /// The "Timelapse" page: packages kept in the app, not Photos assets (see `TimelapseStore`).
    @State private var timelapses: [TimelapseManifest] = TimelapseStore.list()
    @State private var showTimelapses = false
    @State private var editingTimelapse: TimelapseManifest?

    /// Remembers the last filtered list: `visibleItems` is read many times per body, the filter must run once per change.
    private final class VisibleMemo {
        var items: [GalleryItemGroup]?
        var filter: GalleryFilter?
        var result: [GalleryItemGroup] = []
    }

    @State private var visibleMemo = VisibleMemo()

    private var visibleItems: [GalleryItemGroup] {
        let items = store.items
        if visibleMemo.filter != filter || visibleMemo.items != items {
            visibleMemo.result = GalleryPairing.filter(items, by: filter)
            visibleMemo.items = items
            visibleMemo.filter = filter
        }
        return visibleMemo.result
    }

    private var currentItem: GalleryItemGroup? {
        if let id = selectedId, let found = visibleItems.first(where: { $0.id == id }) {
            return found
        }
        return visibleItems.first
    }

    private var showFilterBar: Bool {
        let kinds = Set(store.items.map(\.kind))
        return kinds.count > 1 || kinds.contains(.rawPlusPhoto) || !timelapses.isEmpty
    }

    var body: some View {
        ZStack {
            Color(red: 0.07, green: 0.07, blue: 0.07)
                .opacity(showGrid ? 1 : GalleryGestures.dragDownBackdropAlpha(Double(pagerDragY)))
                .ignoresSafeArea()

            if showGrid {
                gridContent
            } else {
                pagerContent
            }

            if busy {
                ProgressView()
                    .tint(.white)
                    .padding(18)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            }

            // The one notice zone, under the top bar (the pager's and the grid's are about 60 pt tall).
            NoticeStack(notices: $notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
                .padding(.top, 64)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            store.isVisible = true
            store.refresh()
            timelapses = TimelapseStore.list()
            // The list may be a stale one from before the last shots (the camera screen only marks it stale while the
            // gallery is closed): start on its newest and move to the new newest when the scan lands (below).
            if selectedId == nil { selectedId = store.items.first?.id }
            syncAccessNotice()
        }
        .onDisappear { store.isVisible = false }
        .onChange(of: store.hasLibraryReadAccess) { _, _ in syncAccessNotice() }
        .onChange(of: store.items) { _, newItems in
            if newItems.isEmpty {
                selectedId = nil
                selectedIds.removeAll()
                selecting = false
                return
            }
            if let current = selectedId, !newItems.contains(where: { $0.id == current }) {
                selectedId = newItems.first?.id
            } else if selectedId == nil || !userBrowsed {
                selectedId = newItems.first?.id
            }
            let validIds = Set(newItems.map(\.id))
            selectedIds = selectedIds.intersection(validIds)
        }
        .fullScreenCover(item: $editingTimelapse, onDismiss: { timelapses = TimelapseStore.list() }) { manifest in
            TimelapseEditorView(manifest: manifest, saveToPhotos: saveTimelapse, onClose: { editingTimelapse = nil })
        }
        .sheet(item: $sharePayload) { payload in
            GalleryShareSheet(items: payload.urls)
        }
        .sheet(item: $exifItem) { item in
            GalleryExifSheet(store: store, item: item)
                .presentationDetents([.medium, .large])
        }
    }

    /// Without read access the list is this session's shots only: a warning that stays while that is so.
    private func syncAccessNotice() {
        if store.hasLibraryReadAccess {
            notices.clear(key: "photosAccess")
        } else {
            let settings = NoticeAction(tr("Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            notices.post(Notice(tr("Showing photos from this session. Allow Photos access in Settings for earlier shots."),
                                level: .warning, icon: "photo.on.rectangle", key: "photosAccess", action: settings))
        }
    }

    private func fail(_ text: String) {
        notices.post(Notice(text, level: .critical))
    }

    // MARK: - Pager

    private var pagerContent: some View {
        ZStack {
            if visibleItems.isEmpty {
                emptyState
            } else {
                TabView(selection: Binding(
                    get: { selectedId ?? visibleItems.first?.id ?? "" },
                    set: {
                        if $0 != selectedId { userBrowsed = true }
                        selectedId = $0
                    }
                )) {
                    ForEach(visibleItems) { item in
                        GalleryPageView(
                            store: store,
                            item: item,
                            isCurrent: item.id == (selectedId ?? visibleItems.first?.id),
                            onSingleTap: { withAnimation(.easeInOut(duration: 0.18)) { showChrome.toggle() } },
                            onVerticalDrag: { dy in pagerDragY = max(0, dy) },
                            onVerticalDragCancel: {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) { pagerDragY = 0 }
                            },
                            onSwipeDown: {
                                pagerDragY = 0
                                gridPullY = 0
                                gridScrollAtTop = true
                                withAnimation(.easeInOut(duration: 0.2)) { showGrid = true }
                            },
                            onSwipeUp: {
                                pagerDragY = 0
                                exifItem = item
                            }
                        )
                        .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scaleEffect(GalleryGestures.dragDownScale(Double(pagerDragY)))
                .offset(y: pagerDragY)
                .ignoresSafeArea()
            }

            if (showChrome || visibleItems.isEmpty) && pagerDragY < 8 {
                VStack(spacing: 0) {
                    pagerTopBar
                    Spacer()
                    if let item = currentItem {
                        pagerBottomBar(for: item)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    private var pagerTopBar: some View {
        HStack(spacing: 12) {
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(tr("Close gallery"))

            if let item = currentItem {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.dateText(Date(timeIntervalSince1970: item.dateAddedSeconds)))
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(GalleryPairing.badge(for: item))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundColor(.accentColor)
                        if let idx = visibleItems.firstIndex(where: { $0.id == item.id }) {
                            Text("\(idx + 1) / \(visibleItems.count)")
                                .font(.caption2)
                                .foregroundColor(.white.opacity(0.75))
                        }
                    }
                }
            }

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.18)) { showGrid = true }
            } label: {
                Image(systemName: "square.grid.3x3")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel(tr("Grid view"))
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(
            LinearGradient(colors: [.black.opacity(0.72), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private func pagerBottomBar(for item: GalleryItemGroup) -> some View {
        HStack {
            barAction(icon: "square.and.arrow.up", label: "Share") {
                share([item], preferRaw: false)
            }
            Spacer()
            if item.kind == .rawPlusPhoto {
                barAction(icon: "doc.badge.arrow.up", label: "Share RAW") {
                    share([item], preferRaw: true)
                }
                Spacer()
            }
            barAction(icon: "info.circle", label: "Info") {
                exifItem = item
            }
            Spacer()
            barAction(icon: "photo.on.rectangle", label: "Photos") {
                if let url = URL(string: "photos-redirect://") {
                    UIApplication.shared.open(url)
                }
            }
            Spacer()
            barAction(icon: "trash", label: "Delete", destructive: true) {
                deleteItems([item])
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func barAction(icon: String, label: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                Text(tr(label))
                    .font(.caption2)
            }
            .foregroundColor(destructive ? Color(red: 1.0, green: 0.42, blue: 0.42) : .white)
            .frame(minWidth: 48, minHeight: 44)
        }
    }

    // MARK: - Grid

    private var gridContent: some View {
        VStack(spacing: 0) {
            gridTopBar

            if showFilterBar {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(GalleryFilter.allCases) { option in
                            let active = filter == option && !showTimelapses
                            Button {
                                filter = option
                                showTimelapses = false
                            } label: {
                                Text(tr(option.title))
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(active ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 7))
                                    .foregroundColor(active ? Color(red: 0.1, green: 0.07, blue: 0.02) : .white)
                            }
                        }
                        if !timelapses.isEmpty {
                            Button {
                                showTimelapses = true
                                selecting = false
                                selectedIds.removeAll()
                            } label: {
                                Text(tr("Timelapse"))
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(showTimelapses ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 7))
                                    .foregroundColor(showTimelapses ? Color(red: 0.1, green: 0.07, blue: 0.02) : .white)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(showTimelapses ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }

            if showTimelapses && !timelapses.isEmpty {
                TimelapseGalleryGrid(items: timelapses, onOpen: { editingTimelapse = $0 }, onDelete: { item in
                    TimelapseStore.delete(item.id)
                    timelapses = TimelapseStore.list()
                    if timelapses.isEmpty { showTimelapses = false }
                })
            } else if visibleItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    GeometryReader { geo in
                        let minY = geo.frame(in: .named("galleryGrid")).minY
                        Color.clear
                            .onAppear { gridScrollAtTop = minY >= -2 }
                            .onChange(of: minY) { _, y in
                                gridScrollAtTop = y >= -2
                            }
                    }
                    .frame(height: 0)

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 3),
                        spacing: 2
                    ) {
                        ForEach(visibleItems) { item in
                            GalleryGridCell(
                                store: store,
                                item: item,
                                selecting: selecting,
                                selected: selectedIds.contains(item.id)
                            )
                            .onTapGesture {
                                if selecting {
                                    if selectedIds.contains(item.id) {
                                        selectedIds.remove(item.id)
                                    } else {
                                        selectedIds.insert(item.id)
                                    }
                                } else {
                                    selectedId = item.id
                                    userBrowsed = true
                                    showChrome = true
                                    withAnimation(.easeInOut(duration: 0.18)) { showGrid = false }
                                }
                            }
                            .onLongPressGesture(minimumDuration: 0.35) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                if !selecting { selecting = true }
                                selectedIds.insert(item.id)
                            }
                        }
                    }
                    .padding(.bottom, selecting ? 72 : 12)
                }
                .coordinateSpace(name: "galleryGrid")
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .onChanged { drag in
                            if gridScrollAtTop,
                               drag.translation.height > 0,
                               abs(drag.translation.height) > abs(drag.translation.width) * 1.25 {
                                gridPullY = min(220, drag.translation.height)
                            }
                        }
                        .onEnded { drag in
                            guard gridPullY > 0 else { return }
                            let predVel = Double(drag.predictedEndTranslation.height - drag.translation.height) * 4.0
                            let swipe = GalleryGestures.classifyVerticalSwipe(
                                dx: Double(drag.translation.width),
                                dy: Double(drag.translation.height),
                                velocityY: predVel
                            )
                            if swipe == .down {
                                gridPullY = 0
                                onDismiss()
                            } else {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) { gridPullY = 0 }
                            }
                        }
                )
            }

            if selecting {
                HStack {
                    Button {
                        let chosen = visibleItems.filter { selectedIds.contains($0.id) }
                        if !chosen.isEmpty { share(chosen, preferRaw: false) }
                    } label: {
                        Label(tr("Share"), systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(selectedIds.isEmpty)
                    .foregroundColor(selectedIds.isEmpty ? .gray : .white)

                    Spacer()

                    Text(tr("%s selected", selectedIds.count))
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.75))

                    Spacer()

                    Button(role: .destructive) {
                        let chosen = visibleItems.filter { selectedIds.contains($0.id) }
                        if !chosen.isEmpty { deleteItems(chosen) }
                    } label: {
                        Label(tr("Delete"), systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(selectedIds.isEmpty)
                    .foregroundColor(selectedIds.isEmpty ? .gray : Color(red: 1.0, green: 0.42, blue: 0.42))
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(Color(white: 0.11))
            }
        }
        // Only what the filter shows stays selected: Share and Delete act on that.
        .onChange(of: filter) { _, _ in selectedIds.formIntersection(visibleItems.map(\.id)) }
        .offset(y: gridPullY * 0.45)
    }

    private var gridTopBar: some View {
        VStack(spacing: 4) {
            Capsule()
                .fill(Color.white.opacity(0.28))
                .frame(width: 36, height: 4)
                .padding(.top, 6)
            HStack {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(tr("Close gallery"))

                Text(Edition.album)
                    .font(.headline)
                    .foregroundColor(.white)

                Spacer()

                if !visibleItems.isEmpty && !showTimelapses {
                    Button(selecting ? tr("Done") : tr("Select")) {
                        selecting.toggle()
                        if !selecting { selectedIds.removeAll() }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .background(Color(white: 0.11))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .global)
                .onChanged { drag in
                    if drag.translation.height > 0 {
                        gridPullY = min(220, drag.translation.height)
                    }
                }
                .onEnded { drag in
                    let predVel = Double(drag.predictedEndTranslation.height - drag.translation.height) * 4.0
                    let swipe = GalleryGestures.classifyVerticalSwipe(
                        dx: Double(drag.translation.width),
                        dy: Double(drag.translation.height),
                        velocityY: predVel
                    )
                    if swipe == .down {
                        gridPullY = 0
                        onDismiss()
                    } else {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) { gridPullY = 0 }
                    }
                }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundColor(.white.opacity(0.4))
            Text(store.loading ? tr("Loading…") : tr("No photos yet"))
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func share(_ targets: [GalleryItemGroup], preferRaw: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            let urls = await store.exportShareURLs(for: targets, preferRaw: preferRaw)
            busy = false
            if urls.isEmpty {
                fail(tr("Could not prepare the file for sharing."))
            } else {
                sharePayload = GallerySharePayload(urls: urls)
            }
        }
    }

    private func deleteItems(_ targets: [GalleryItemGroup]) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await store.delete(items: targets)
                selecting = false
                selectedIds.removeAll()
            } catch {
                // User cancelling Apple's system delete prompt throws PHPhotosError.userCancelled (3072).
                let ns = error as NSError
                if !(ns.domain == PHPhotosErrorDomain && ns.code == PHPhotosError.userCancelled.rawValue) {
                    fail(error.localizedDescription)
                }
            }
            busy = false
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    /// A date in the app's language (Settings › Language), not the phone's.
    private static func dateText(_ date: Date) -> String {
        dateFormatter.locale = Locale(identifier: Strings.effective())
        return dateFormatter.string(from: date)
    }
}

// MARK: - Single-item page

private struct GalleryPageView: View {
    @ObservedObject var store: GalleryStore
    let item: GalleryItemGroup
    let isCurrent: Bool
    let onSingleTap: () -> Void
    let onVerticalDrag: (CGFloat) -> Void
    let onVerticalDragCancel: () -> Void
    let onSwipeDown: () -> Void
    let onSwipeUp: () -> Void

    @State private var image: UIImage?
    @State private var requestId: PHImageRequestID = PHInvalidImageRequestID
    /// Larger bitmap, requested once when the user zooms past `zoomLoadThreshold`; dropped with the page.
    @State private var zoomImage: UIImage?
    @State private var zoomRequestId: PHImageRequestID = PHInvalidImageRequestID
    @State private var zoomRequested = false

    private let zoomLoadThreshold: CGFloat = 1.5

    var body: some View {
        Group {
            if item.kind == .video {
                GalleryVideoPageView(
                    store: store,
                    item: item,
                    isCurrent: isCurrent,
                    onSingleTap: onSingleTap,
                    onVerticalDrag: onVerticalDrag,
                    onVerticalDragCancel: onVerticalDragCancel,
                    onSwipeDown: onSwipeDown,
                    onSwipeUp: onSwipeUp
                )
            } else {
                ZStack {
                    if let shown = zoomImage ?? image {
                        ZoomablePhotoView(
                            image: shown,
                            onZoomChanged: { scale in
                                if scale > zoomLoadThreshold { loadZoomed() }
                            },
                            onSingleTap: onSingleTap,
                            onVerticalDrag: onVerticalDrag,
                            onVerticalDragCancel: onVerticalDragCancel,
                            onSwipeDown: onSwipeDown,
                            onSwipeUp: onSwipeUp
                        )
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .onAppear { load() }
                .onDisappear {
                    store.cancelImageRequest(requestId)
                    requestId = PHInvalidImageRequestID
                    store.cancelImageRequest(zoomRequestId)
                    zoomRequestId = PHInvalidImageRequestID
                    zoomImage = nil
                    zoomRequested = false
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func loadZoomed() {
        guard !zoomRequested else { return }
        zoomRequested = true
        let scale = UIScreen.main.scale
        let bounds = UIScreen.main.bounds
        let target = CGSize(width: bounds.width * scale * 3, height: bounds.height * scale * 3)
        zoomRequestId = store.requestFullImage(for: item, targetSize: target) { img in
            if let img { self.zoomImage = img }
        }
    }

    private func load() {
        let scale = UIScreen.main.scale
        let bounds = UIScreen.main.bounds
        // 1x the screen: the 2x request decoded a ~4x larger bitmap per page while the camera pipeline is resident.
        let target = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        requestId = store.requestFullImage(for: item, targetSize: target) { img in
            if let img { self.image = img }
        }
    }
}

private struct GalleryVideoPageView: View {
    @ObservedObject var store: GalleryStore
    let item: GalleryItemGroup
    let isCurrent: Bool
    let onSingleTap: () -> Void
    let onVerticalDrag: (CGFloat) -> Void
    let onVerticalDragCancel: () -> Void
    let onSwipeDown: () -> Void
    let onSwipeUp: () -> Void

    @State private var player: AVPlayer?
    /// `isCurrent` as it is now, for the task that outlives the render it started in.
    @State private var current = false

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onSingleTap)
            } else {
                ProgressView().tint(.white)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 24, coordinateSpace: .global)
                .onChanged { drag in
                    if abs(drag.translation.height) > abs(drag.translation.width) * 1.25, drag.translation.height > 0 {
                        onVerticalDrag(drag.translation.height)
                    }
                }
                .onEnded { drag in
                    let dx = Double(drag.translation.width)
                    let dy = Double(drag.translation.height)
                    let predDelta = Double(drag.predictedEndTranslation.height - drag.translation.height) * 4.0
                    switch GalleryGestures.classifyVerticalSwipe(dx: dx, dy: dy, velocityY: predDelta) {
                    case .down: onSwipeDown()
                    case .up: onSwipeUp()
                    case .none: onVerticalDragCancel()
                    }
                }
        )
        .task(id: item.id) {
            if let playerItem = await store.loadPlayerItem(for: item) {
                // The page may have been left while the (iCloud) video loaded: a player made now would play, with
                // sound, from a page nobody sees. `current` is read live (a copy of `isCurrent` is from when the task began).
                guard !Task.isCancelled else { return }
                let p = AVPlayer(playerItem: playerItem)
                self.player = p
                if current { p.play() }
            }
        }
        .onChange(of: isCurrent, initial: true) { _, active in
            current = active
            if !active { player?.pause() }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

// MARK: - Zoomable UIScrollView wrapper (no gesture fights with TabView paging)

private struct ZoomablePhotoView: UIViewRepresentable {
    let image: UIImage
    var onZoomChanged: (CGFloat) -> Void = { _ in }
    let onSingleTap: () -> Void
    let onVerticalDrag: (CGFloat) -> Void
    let onVerticalDragCancel: () -> Void
    let onSwipeDown: () -> Void
    let onSwipeUp: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onZoomChanged: onZoomChanged,
            onSingleTap: onSingleTap,
            onVerticalDrag: onVerticalDrag,
            onVerticalDragCancel: onVerticalDragCancel,
            onSwipeDown: onSwipeDown,
            onSwipeUp: onSwipeUp
        )
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 6.0
        scroll.bouncesZoom = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        ])

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scroll.addGestureRecognizer(singleTap)

        let verticalPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalPan(_:)))
        verticalPan.delegate = context.coordinator
        scroll.addGestureRecognizer(verticalPan)
        context.coordinator.verticalPan = verticalPan

        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.onZoomChanged = onZoomChanged
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onVerticalDrag = onVerticalDrag
        context.coordinator.onVerticalDragCancel = onVerticalDragCancel
        context.coordinator.onSwipeDown = onSwipeDown
        context.coordinator.onSwipeUp = onSwipeUp
        if context.coordinator.imageView?.image !== image {
            context.coordinator.imageView?.image = image
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        weak var verticalPan: UIPanGestureRecognizer?
        var onZoomChanged: (CGFloat) -> Void
        var onSingleTap: () -> Void
        var onVerticalDrag: (CGFloat) -> Void
        var onVerticalDragCancel: () -> Void
        var onSwipeDown: () -> Void
        var onSwipeUp: () -> Void

        init(
            onZoomChanged: @escaping (CGFloat) -> Void,
            onSingleTap: @escaping () -> Void,
            onVerticalDrag: @escaping (CGFloat) -> Void,
            onVerticalDragCancel: @escaping () -> Void,
            onSwipeDown: @escaping () -> Void,
            onSwipeUp: @escaping () -> Void
        ) {
            self.onZoomChanged = onZoomChanged
            self.onSingleTap = onSingleTap
            self.onVerticalDrag = onVerticalDrag
            self.onVerticalDragCancel = onVerticalDragCancel
            self.onSwipeDown = onSwipeDown
            self.onSwipeUp = onSwipeUp
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { onZoomChanged(scrollView.zoomScale) }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === verticalPan, let pan = verticalPan, let scroll = scrollView else { return true }
            if scroll.zoomScale > 1.02 { return false }
            let refView = scroll.window ?? scroll.superview ?? scroll
            let v = pan.velocity(in: refView)
            return abs(v.y) > abs(v.x) * 1.25
        }

        @objc func handleSingleTap() { onSingleTap() }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = scrollView, let imgView = imageView else { return }
            if scroll.zoomScale > 1.05 {
                scroll.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: imgView)
                let scale: CGFloat = 2.5
                let w = scroll.bounds.width / scale
                let h = scroll.bounds.height / scale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scroll.zoom(to: rect, animated: true)
            }
        }

        @objc func handleVerticalPan(_ gesture: UIPanGestureRecognizer) {
            guard let scroll = scrollView else { return }
            // Measure in fixed window/superview coordinates so SwiftUI's offset + scaleEffect on this view
            // doesn't feed back into the measured translation.
            let refView = scroll.window ?? scroll.superview ?? scroll
            let t = gesture.translation(in: refView)
            let v = gesture.velocity(in: refView)
            switch gesture.state {
            case .changed:
                onVerticalDrag(max(0, t.y))
            case .ended:
                switch GalleryGestures.classifyVerticalSwipe(dx: Double(t.x), dy: Double(t.y), velocityY: Double(v.y)) {
                case .down: onSwipeDown()
                case .up: onSwipeUp()
                case .none: onVerticalDragCancel()
                }
            case .cancelled, .failed:
                onVerticalDragCancel()
            default:
                break
            }
        }
    }
}

// MARK: - Grid cell

private struct GalleryGridCell: View {
    @ObservedObject var store: GalleryStore
    let item: GalleryItemGroup
    let selecting: Bool
    let selected: Bool

    @State private var thumb: UIImage?
    @State private var requestId: PHImageRequestID = PHInvalidImageRequestID

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                } else {
                    Color(white: 0.14)
                }

                // Bottom-left format / video duration badge
                HStack(spacing: 4) {
                    if item.kind == .video {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(GalleryPairing.formatDuration(item.primary.durationSeconds))
                    } else if item.kind != .photo {
                        Text(GalleryPairing.badge(for: item))
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .opacity(item.kind == .photo ? 0 : 1)
                .padding(5)

                if selecting {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundColor(selected ? .accentColor : .white.opacity(0.85))
                                .background(Circle().fill(.black.opacity(0.45)))
                                .padding(6)
                        }
                        Spacer()
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 0)
                    .stroke(selected ? Color.accentColor : .clear, lineWidth: 2.5)
            )
            .onAppear {
                let px = max(160, geo.size.width * UIScreen.main.scale)
                requestId = store.requestThumbnail(for: item, targetSize: CGSize(width: px, height: px)) { img in
                    if let img { self.thumb = img }
                }
            }
            .onDisappear {
                store.cancelImageRequest(requestId)
                requestId = PHInvalidImageRequestID
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - EXIF info sheet

private struct GalleryExifSheet: View {
    @ObservedObject var store: GalleryStore
    let item: GalleryItemGroup
    @State private var exif: GalleryExif?

    var body: some View {
        NavigationStack {
            List {
                if let exif {
                    row("File", exif.fileName)
                    row("Format", exif.formatBadge)
                    if let date = exif.capturedAt {
                        row("Date", Self.dateText(date))
                    }
                    if let dims = exif.dimensions { row("Dimensions", dims) }
                    if let size = exif.fileSize { row("Size", size) }
                    if let dur = exif.duration { row("Duration", dur) }
                    if let camera = exif.camera { row("Camera", camera) }
                    if let lens = exif.lens { row("Lens", lens) }
                    if let exp = exif.exposure { row("Exposure", exp) }
                    if let loc = exif.location { row("Location", loc) }
                } else {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
            .navigationTitle(tr("Info"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
        .task { exif = await store.loadExif(for: item) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(tr(label)).foregroundColor(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }

    private static let fullDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    /// A date in the app's language (Settings › Language), not the phone's.
    private static func dateText(_ date: Date) -> String {
        fullDate.locale = Locale(identifier: Strings.effective())
        return fullDate.string(from: date)
    }
}

// MARK: - Share sheet wrapper

private struct GallerySharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct GalleryShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
