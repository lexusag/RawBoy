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
    /// The photo to go on editing: the system ended the app in the editor.
    var restore: EditSession?
    /// The photo editor went up.
    var onEditor: () -> Void = {}
    /// New shots stay in RawBoy: that Photos can't be read is no news then.
    var savesInApp = false
    /// Opens on the grid with this filter (Settings › In RawBoy now).
    var openFilter: GalleryFilter?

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
    /// Read when the gallery appears, not here: a `@State` default is worked out at every init of the view, and this
    /// one reads the disk.
    @State private var timelapses: [TimelapseManifest] = []
    @State private var showTimelapses = false
    @State private var editingTimelapse: TimelapseManifest?
    /// The tile's menu asked for its export: the series opens with that sheet.
    @State private var exportTimelapse: String?
    @State private var editingPhoto: GalleryItemGroup?
    @State private var restoring: EditSession?
    @State private var restoreDone = false
    @State private var confirmRevert: GalleryItemGroup?
    /// Shots kept in the app that are about to be deleted: nobody else asks about them.
    @State private var confirmDelete: DeleteRequest?
    @State private var copyingParts: GalleryItemGroup?
    /// The last paste over several photos, until something else is begun.
    @State private var pasteUndo: GalleryStore.PasteUndo?
    @State private var undoTitle = ""
    /// The sheet of what a paste evened out, and its switches.
    @State private var showingMatch = false
    @State private var matchChoice = MatchChoice.load()
    /// When the app left the screen with the editor open.
    @State private var leftAt: Date?
    @Environment(\.scenePhase) private var phase
    @Environment(\.verticalSizeClass) private var verticalSize
    @StateObject private var facing = EditorFacing()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When the last photo was marked Keep or Reject.
    @State private var markedAt = -TimeInterval.infinity

    private struct DeleteRequest {
        let items: [GalleryItemGroup]
        let title: String
        let text: String
    }

    /// Remembers the last filtered list: `visibleItems` is read many times per body, the filter must run once per change.
    private final class VisibleMemo {
        var items: [GalleryItemGroup]?
        var filter: GalleryFilter?
        var marks = -1
        var result: [GalleryItemGroup] = []
    }

    @State private var visibleMemo = VisibleMemo()

    private var visibleItems: [GalleryItemGroup] {
        let items = store.items
        // The marks matter to one filter only: with the others a mark doesn't go through the whole list again.
        let marks = filter == .kept ? store.marks.revision : -1
        if visibleMemo.filter != filter || visibleMemo.marks != marks || visibleMemo.items != items {
            visibleMemo.result = store.marks.filter(items, by: filter)
            visibleMemo.marks = marks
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
        return kinds.count > 1 || kinds.contains(.rawPlusPhoto) || !timelapses.isEmpty || filter != .all
            || !store.marks.marks.isEmpty || hasOnlyInRawBoy
    }

    private var hasOnlyInRawBoy: Bool { store.items.contains(where: \.onlyInRawBoy) }
    /// The filters that have something to show.
    private var filters: [GalleryFilter] { GalleryFilter.allCases.filter { $0 != .onlyInRawBoy || hasOnlyInRawBoy } }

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

            if busy || ((store.batch != nil || store.toPhotos != nil) && !showGrid) {
                ProgressView()
                    .tint(.white)
                    .padding(18)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
            }

            // The one notice zone, under the top bar (the pager's and the grid's are about 60 pt tall).
            VStack(spacing: 8) {
                SeriesNotices()
                NoticeStack(notices: $notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
            }
                .padding(.top, 64)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityHidden(editingPhoto != nil)
        // Over the viewer, not a cover sliding up: the photo stays where it is and the controls change around it.
        .overlay {
            if let item = editingPhoto {
                PhotoEditorView(item: item, photos: visibleItems.filter(store.canEdit), gallery: store, restore: restoring,
                                picture: restoring == nil ? store.pagePictures.object(forKey: item.id as NSString) : nil,
                                onItem: { selectedId = $0.id }, onClose: closeEditor)
                    .id(item.id)
            }
        }
        .overlay { ExportOverlay(gallery: store, place: editingPhoto != nil ? .editor : showGrid ? .grid(selecting: selecting) : .viewer) }
        .preferredColorScheme(.dark)
        .onAppear {
            if let openFilter {
                filter = openFilter
                showGrid = true
            }
            store.isVisible = true
            store.refresh()
            // Before Edit is tapped: the first photo after an update stood still for a second.
            if ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue {
                Task.detached(priority: .userInitiated) { DevelopRenderer.warm() }
            }
            // Off the main thread: it reads every package's manifest.
            Task { timelapses = await Task.detached { TimelapseStore.list() }.value }
            // The list may be a stale one from before the last shots (the camera screen only marks it stale while the
            // gallery is closed): start on its newest and move to the new newest when the scan lands (below).
            if selectedId == nil { selectedId = store.items.first?.id }
            syncAccessNotice()
            openRestored()
        }
        .onDisappear { store.isVisible = false }
        // Nothing but timelapses: the viewer would say there are no photos, so the grid that has them shows.
        .onChange(of: !timelapses.isEmpty && !store.loading && store.items.isEmpty) { _, only in if only { showGrid = true } }
        .onChange(of: store.hasLibraryReadAccess) { _, _ in syncAccessNotice() }
        .onChange(of: store.items) { oldItems, newItems in
            openRestored()
            // The last of them went to Photos or was deleted, and the chip with it.
            if filter == .onlyInRawBoy, !newItems.contains(where: \.onlyInRawBoy) { filter = .all }
            if newItems.isEmpty {
                selectedId = nil
                selectedIds.removeAll()
                selecting = false
                return
            }
            if editingPhoto != nil {
                // The editor says what became of its photo, and which one comes next.
            } else if let current = selectedId, !newItems.contains(where: { $0.id == current }) {
                // The photo in view is gone (deleted, moved): the one beside it comes, not the newest, or the next
                // trash or share would be for a photo nobody was looking at.
                let before = store.marks.filter(oldItems, by: filter).map(\.id)
                let left = Set(store.marks.filter(newItems, by: filter).map(\.id))
                selectedId = GalleryPairing.neighbour(of: current, in: before, left: left) ?? newItems.first?.id
            } else if selectedId == nil || !userBrowsed {
                selectedId = newItems.first?.id
            }
            let validIds = Set(newItems.map(\.id))
            selectedIds = selectedIds.intersection(validIds)
        }
        // Read here, so that the editor below gets today's value and not the one of the last update.
        .onChange(of: exportTimelapse) { _, _ in }
        .onReceive(SeriesExports.shared.$changes) { _ in if !timelapses.isEmpty { timelapses = TimelapseStore.list() } }
        .fullScreenCover(item: $editingTimelapse, onDismiss: { timelapses = TimelapseStore.list() }) { manifest in
            TimelapseEditor(manifest: manifest, saveToPhotos: saveTimelapse, onClose: { editingTimelapse = nil }, exports: exportTimelapse == manifest.id)
        }
        // Back after a while, or after the phone was put away: it was picked up to take a photo. The edits are saved.
        .onChange(of: phase) { _, p in
            if p == .background { leftAt = Date() }
            guard p == .active, let left = leftAt else { return }
            leftAt = nil
            if editingPhoto != nil, Date().timeIntervalSince(left) > EditSession.maxAge {
                editingPhoto = nil
                onDismiss()
            }
        }
        .alert(tr("Revert to original?"), isPresented: Binding(get: { confirmRevert != nil }, set: { if !$0 { confirmRevert = nil } }),
               presenting: confirmRevert) { item in
            Button(tr("Revert"), role: .destructive) { revert(item) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(tr("The photo goes back to how it was shot, with the look chosen in the camera."))
        }
        .alert(confirmDelete?.title ?? "", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
               presenting: confirmDelete) { request in
            Button(tr("Delete"), role: .destructive) { deleteNow(request.items) }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { Text($0.text) }
        .sheet(item: $sharePayload) { payload in
            GalleryShareSheet(items: payload.urls)
        }
        .sheet(item: $copyingParts) { item in
            CopyPartsSheet { parts in
                copyingParts = nil
                copyEdits(item, parts)
            }
        }
        .sheet(isPresented: $showingMatch, onDismiss: rematch) {
            let matched = pasteUndo.map(store.matched) ?? []
            MatchSheet(gallery: store, title: matchTitle(matched), photos: matched.compactMap { m in
                store.items.first { $0.id == m.item }.map { ($0, m) }
            }, choice: $matchChoice)
        }
        .sheet(item: $exifItem) { item in
            GalleryExifSheet(store: store, item: item)
                .presentationDetents([.medium, .large])
        }
    }

    /// Without read access the list is this session's shots only: a warning that stays while that is so.
    private func syncAccessNotice() {
        if store.hasLibraryReadAccess || savesInApp {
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

    /// The photo that was open when the app was ended, once the list has it.
    private func openRestored() {
        guard let restore, !restoreDone else { return }
        if let item = store.items.first(where: { $0.id == restore.item }), store.canEdit(item) {
            restoreDone = true
            selectedId = item.id
            userBrowsed = true
            edit(item, restore: restore)
        } else if !store.loading, !store.items.isEmpty {
            // Deleted meanwhile, or Photos access was taken away.
            restoreDone = true
            store.editing.store.session = nil
        }
    }

    private func closeEditor() {
        editingPhoto = nil
        if !store.items.contains(where: { $0.id == selectedId }) { selectedId = store.items.first?.id }
    }

    private func edit(_ item: GalleryItemGroup, restore: EditSession? = nil) {
        // The photos being pasted to are open already, one by one.
        guard store.batch == nil else { return }
        guard store.canEdit(item) else {
            fail(tr("Allow Photos access in Settings to edit photos."))
            return
        }
        // Back from the editor it is this photo again, not a newer one (a copy saved there).
        userBrowsed = true
        restoring = restore
        editingPhoto = item
        onEditor()
    }

    /// Undone from the notice: the viewer has no undo button.
    private func revert(_ item: GalleryItemGroup) {
        let was = store.editing.badge(item)[0]
        let undo = store.editing.takeBack(item)
        // A pair whose other file was edited too, when that could still be done.
        let text = store.editing.isEdited(item) ? tr("%s is back to the original. The edits of %s show now", was, store.editing.badge(item)[0]) : tr("Back to the original")
        notices.post(Notice(text, key: "reverted", action: undo.map { undo in
            NoticeAction(tr("Undo")) {
                undo()
                notices.clear(key: "reverted")
            }
        }))
    }

    private func copyEdits(_ item: GalleryItemGroup, _ parts: Set<EditPart> = Set(EditPart.allCases)) {
        guard !busy, !parts.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await store.copyEdits(item, parts: parts)
                notices.post(Notice(tr("Edits copied"), key: "copied"))
            } catch { fail(error as? OriginalError == .offline ? OriginalError.offlineText : tr("Couldn't open the photo")) }
        }
    }

    /// Onto one photo in the viewer (undone from the notice) or several in the grid (undone from the bar under it).
    /// [preset]: a preset instead of what was copied.
    private func paste(_ targets: [GalleryItemGroup], inGrid: Bool, preset: EditPreset? = nil) {
        guard let copied = preset?.edits ?? store.clipboard, store.batch == nil, !busy else { return }
        pasteUndo = nil
        userBrowsed = true
        Task {
            let (report, undo) = await store.paste(copied, on: targets)
            selecting = false
            selectedIds.removeAll()
            if report.pasted == 0, report.failed > 0 { return fail(tr("Couldn't open: %s. Originals in iCloud need a connection.", report.failed)) }
            var text = report.pasted == 0 ? tr("The photo already has these edits")
                : preset != nil ? tr("%s: put on %s photos", preset?.name ?? "", report.pasted)
                : report.pasted == 1 ? tr("Edits pasted") : tr("Pasted to %s photos", report.pasted)
            if report.whiteSkipped > 0 { text += ". " + tr("White balance skipped on %s JPEG", report.whiteSkipped) }
            if report.failed > 0 { text += ". " + tr("Not opened: %s", report.failed) }
            let action = report.pasted > 0 && !inGrid ? NoticeAction(tr("Undo")) {
                store.undo(undo)
                notices.clear(key: "copied")
            } : nil
            notices.post(Notice(text, level: report.failed > 0 ? .warning : .info, key: "copied", action: action))
            if inGrid, report.pasted > 0 {
                undoTitle = tr(preset == nil ? "Undo paste" : "Undo preset")
                pasteUndo = undo
            }
        }
    }

    private func matchTitle(_ matched: [MatchedPhoto]) -> String {
        matched.first.flatMap { GalleryStore.number(of: $0.source, in: visibleItems) }.map { tr("Matched to photo %s", $0) }
            ?? tr("Matched to the copied photo")
    }

    /// The sheet of the matches was closed: its photos follow its switches, and Undo paste still undoes all of it.
    private func rematch() {
        guard matchChoice != MatchChoice.load() else { return }
        matchChoice.save()
        guard let undo = pasteUndo, store.batch == nil else { return }
        Task {
            let now = await store.rematch(undo, matchChoice)
            if pasteUndo != nil { pasteUndo = now }
        }
    }

    /// The one Export: a photo in the viewer or those picked in the grid.
    private func export(_ targets: [GalleryItemGroup]) {
        let photos = targets.filter { $0.kind != .video }
        guard store.batch == nil, !busy, !targets.isEmpty else { return }
        // Nothing to set for a video, and without Photos access there are only this session's pictures: they are shared.
        guard !photos.isEmpty, photos.allSatisfy(store.canEdit) else { return share(targets, preferRaw: false) }
        // This photo again after its copy is in the list, not a newer one.
        userBrowsed = true
        store.exports.openSheet(photos.map(store.exports.shownFile), videos: targets.filter { $0.kind == .video })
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
                        // Beside the column with the buttons, where the editor has it too.
                        .padding(.leading, sideways && showChrome ? EditorShape.rail : 0)
                        .padding(.trailing, sideways && showChrome ? Self.column + columnEdge : 0)
                        .tag(item.id)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .scaleEffect(GalleryGestures.dragDownScale(Double(pagerDragY)))
                .offset(y: pagerDragY)
                .ignoresSafeArea()
            }

            if (showChrome || visibleItems.isEmpty) && pagerDragY < 8 {
                if sideways {
                    pagerColumn.transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        pagerTopBar
                        Spacer()
                        if let item = currentItem {
                            if item.kind != .video {
                                CullButtons(mark: store.marks[item], sideways: false) { mark(item, $0) }
                            }
                            pagerBottomBar(for: item)
                                .padding(.horizontal, 24)
                                .padding(.top, 12)
                                .padding(.bottom, 14)
                                .background(
                                    LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                                        .ignoresSafeArea(edges: .bottom)
                                )
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    /// Held sideways: what is over and under the photo upright stands at its right.
    private static let column: CGFloat = 293
    /// Kept free at the right edge, where the island is when the phone lies the other way round.
    private var columnEdge: CGFloat { facing.side == .islandRight ? 62 : 14 }

    private var pagerColumn: some View {
        HStack(alignment: .top, spacing: 0) {
            closeButton.padding(.leading, 11).padding(.top, 14)
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 8) {
                        pagerTitle
                        Spacer(minLength: 0)
                        moreMenu
                    }
                    allPhotosButton
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                if let item = currentItem {
                    if item.kind != .video { CullButtons(mark: store.marks[item], sideways: true) { mark(item, $0) } }
                    Spacer(minLength: 8)
                    pagerBottomBar(for: item)
                }
            }
            .padding(.leading, 16)
            .padding(.top, 14)
            .padding(.bottom, 26)
            .frame(width: Self.column)
            .padding(.trailing, columnEdge)
        }
        .ignoresSafeArea()
    }

    /// Held sideways the buttons stand beside the photo: over the bar they would cover it.
    private var sideways: Bool { verticalSize == .compact }

    private func markText(_ item: GalleryItemGroup) -> String {
        store.marks[item].map { " · " + tr($0 == .keep ? "Kept" : "Rejected") } ?? ""
    }

    /// Marks the photo and goes on to the next one; the same button again takes the mark back, and stays.
    private func mark(_ item: GalleryItemGroup, _ mark: PhotoMark) {
        // The next photo is still sliding in: a second tap would mark one nobody has looked at.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - markedAt > 0.3 else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        userBrowsed = true
        // Found before the mark: with the Kept filter the photo may go with it.
        let shown = visibleItems
        let at = shown.firstIndex { $0.id == item.id } ?? 0
        let next = shown.indices.contains(at + 1) ? shown[at + 1] : nil
        if store.marks[item] == mark {
            // Kept taken back under the Kept filter: the photo leaves the list, the one beside it is shown.
            if filter == .kept, mark == .keep { selectedId = (next ?? (at > 0 ? shown[at - 1] : nil))?.id }
            return store.mark(item, nil)
        }
        markedAt = now
        let goes = filter == .kept && mark == .reject
        if goes {
            selectedId = (next ?? (at > 0 ? shown[at - 1] : nil))?.id
            store.mark(item, mark)
            return
        }
        store.mark(item, mark)
        if let next { withAnimation(reduceMotion ? nil : .default) { selectedId = next.id } }
    }

    private var pagerTopBar: some View {
        HStack(spacing: 12) {
            closeButton
            pagerTitle
            Spacer(minLength: 0)
            allPhotosButton
            moreMenu
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .background(
            LinearGradient(colors: [.black.opacity(0.72), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private var closeButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.45), in: Circle())
        }
        .accessibilityLabel(tr("Close gallery"))
    }

    @ViewBuilder private var pagerTitle: some View {
        if let item = currentItem {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.dateText(Date(timeIntervalSince1970: item.dateAddedSeconds)))
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    let files = store.editing.badge(item)
                    (Text(files[0]).fontWeight(.semibold) + Text(files.dropFirst().map { " + " + $0 }.joined()))
                        .font(.caption2)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundColor(.accentColor)
                    if let idx = visibleItems.firstIndex(where: { $0.id == item.id }) {
                        Text(placeText(item, idx))
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.75))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .accessibilityIdentifier("gallery.place")
                    }
                }
            }
        }
    }

    /** "3 of 12", then what there is to say about the photo. */
    private func placeText(_ item: GalleryItemGroup, _ index: Int) -> String {
        var text: String = tr("%s of %s", "\(index + 1)", "\(visibleItems.count)")
        text += markText(item)
        if store.editing.isEdited(item) { text += " · " + tr("Edited") }
        if item.onlyInRawBoy { text += " · " + tr("Only in RawBoy") }
        return text
    }

    private var allPhotosButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { showGrid = true }
        } label: {
            Label(tr("All Photos"), systemImage: "square.grid.3x3")
                .labelStyle(.titleAndIcon)
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(Color(white: 0.16).opacity(0.85), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("gallery.grid")
    }

    private var moreMenu: some View {
        Menu {
            if let item = currentItem, item.kind == .rawPlusPhoto {
                Button { share([item], preferRaw: true) } label: { Label(tr("Share RAW"), systemImage: "doc.badge.arrow.up") }
            }
            if let item = currentItem, item.kind != .video {
                Section {
                    Button { copyEdits(item) } label: { Label(tr("Copy edits"), systemImage: "doc.on.doc") }
                        .disabled(!store.editing.isEdited(item))
                        .accessibilityIdentifier("gallery.copyEdits")
                    Button { copyingParts = item } label: { Label(tr("Copy some edits…"), systemImage: "checklist") }
                        .disabled(!store.editing.isEdited(item))
                    Button { paste([item], inGrid: false) } label: { Label(tr("Paste edits"), systemImage: "doc.on.clipboard") }
                        .disabled(store.clipboard == nil || !store.canEdit(item))
                        .accessibilityIdentifier("gallery.pasteEdits")
                }
                Button(action: openPhotos) { Label(tr("Open Photos"), systemImage: "photo.on.rectangle") }
                Button(role: .destructive) { confirmRevert = item } label: {
                    Label(tr("Revert to original"), systemImage: "arrow.counterclockwise")
                }
                .disabled(!store.editing.isEdited(item))
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(.black.opacity(0.45), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(tr("More"))
        .accessibilityIdentifier("gallery.more")
    }

    private func pagerBottomBar(for item: GalleryItemGroup) -> some View {
        HStack {
            barAction(icon: "square.and.arrow.up", label: item.kind == .video ? "Share" : "Export") { export([item]) }
                .accessibilityIdentifier("gallery.export")
            Spacer()
            barAction(icon: "info.circle", label: "Info") {
                exifItem = item
            }
            Spacer()
            if item.kind != .video {
                barAction(icon: "slider.horizontal.3", label: "Edit") { edit(item) }
                    .accessibilityIdentifier("gallery.edit")
                Spacer()
            }
            if item.onlyInRawBoy {
                barAction(icon: "square.and.arrow.down", label: "To Photos") { saveToPhotos([item]) }
                    .accessibilityIdentifier("gallery.toPhotos")
                Spacer()
            } else if item.kind == .video {
                barAction(icon: "photo.on.rectangle", label: "Photos", action: openPhotos)
                Spacer()
            }
            barAction(icon: "trash", label: "Delete", destructive: true) {
                deleteItems([item])
            }
            // Nothing is deleted while copies go to Photos: the button says so.
            .disabled(store.toPhotos != nil)
            .opacity(store.toPhotos != nil ? 0.4 : 1)
        }
    }

    private func barAction(icon: String, label: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(icon: icon, label: label, destructive: destructive) }
    }

    private func barLabel(icon: String, label: String, destructive: Bool = false) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .regular))
            // Held sideways the grid's toolbar is a compact one.
            if !(sideways && showGrid) {
                Text(tr(label))
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr(label))
        .foregroundColor(destructive ? Self.red : .white)
        .frame(minWidth: 48, minHeight: 44)
    }

    // MARK: - Grid

    private var gridContent: some View {
        VStack(spacing: 0) {
            gridTopBar

            if showFilterBar {
                ScrollViewReader { bar in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(filters) { option in
                            let active = filter == option && !showTimelapses
                            Button {
                                filter = option
                                showTimelapses = false
                            } label: {
                                HStack(spacing: 4) {
                                    if option == .onlyInRawBoy { Image(systemName: InAppMark.symbol) }
                                    Text(tr(option.title))
                                }
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(active ? Color.accentColor : Color(white: 0.16), in: RoundedRectangle(cornerRadius: 7))
                                    .foregroundColor(active ? Color(red: 0.1, green: 0.07, blue: 0.02) : .white)
                            }
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityIdentifier("gallery.filter.\(option.rawValue)")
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
                // Opened on a filter that is past the edge.
                .onAppear { bar.scrollTo(filter.id) }
                }
            }

            if showTimelapses && !timelapses.isEmpty {
                timelapseGrid(embedded: false)
            } else if visibleItems.isEmpty && !(filter == .all && !timelapses.isEmpty) {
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

                    // All is all: timelapses aren't in the photo library, so they stand above its photos.
                    if filter == .all, !selecting, !timelapses.isEmpty {
                        timelapseGrid(embedded: true)
                            .frame(maxWidth: sideways ? 734 : .infinity)
                            .frame(maxWidth: .infinity)
                    }

                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: sideways ? 5 : 3),
                        spacing: 2
                    ) {
                        ForEach(visibleItems) { item in
                            GalleryGridCell(
                                store: store,
                                item: item,
                                selecting: selecting,
                                selected: selectedIds.contains(item.id)
                            )
                            .onTapGesture { tapCell(item) }
                            .onLongPressGesture(minimumDuration: 0.35) { holdCell(item) }
                            .accessibilityAction { tapCell(item) }
                            .accessibilityActions {
                                if !selecting { Button(tr("Select")) { holdCell(item) } }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                    .frame(maxWidth: sideways ? 734 : .infinity)
                    .frame(maxWidth: .infinity)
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

            if let batch = store.batch {
                HStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(tr("Pasting %s of %s", "\(min(batch.done + 1, batch.total))", "\(batch.total)"))
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.white)
                    Spacer()
                    pill(tr("Stop"), id: "gallery.stop", action: store.stopBatch)
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 72)
                .background(Color(white: 0.11))
            } else if let batch = store.toPhotos {
                HStack(spacing: 14) {
                    ProgressView().tint(.white)
                    Text(tr("Saving to Photos: %s of %s", "\(min(batch.done + 1, batch.total))", "\(batch.total)"))
                        .font(.subheadline.monospacedDigit())
                        .foregroundColor(.white)
                    Spacer()
                    pill(tr("Stop"), id: "gallery.stopToPhotos") { store.toPhotosTask?.cancel() }
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 72)
                .background(Color(white: 0.11))
            } else if selecting {
                selectBar
            } else if pasteUndo == nil, !showTimelapses {
                cullBar
            } else if let undo = pasteUndo {
                HStack(spacing: 16) {
                    if store.matched(undo).contains(where: { $0.change != nil }) {
                        pill(tr(MatchChoice.load().on ? "Matched: On" : "Matched: Off"), id: "gallery.matched") {
                            matchChoice = MatchChoice.load()
                            showingMatch = true
                        }
                    }
                    pill(undoTitle, id: "gallery.undoPaste") {
                        store.undo(undo)
                        pasteUndo = nil
                        notices.clear(key: "copied")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(Color(white: 0.11))
            }
        }
        // Only what the filter shows stays selected: Share and Delete act on that.
        .onChange(of: filter) { _, _ in selectedIds.formIntersection(visibleItems.map(\.id)) }
        .offset(y: gridPullY * 0.45)
    }

    /// Where Keep and Reject lead: what the filter shows of each, all at once.
    @ViewBuilder private var cullBar: some View {
        let kept = visibleItems.filter { store.marks[$0] == .keep }, rejected = visibleItems.filter { store.marks[$0] == .reject }
        if !kept.isEmpty || !rejected.isEmpty {
            HStack(spacing: 12) {
                if !kept.isEmpty {
                    Button {
                        selecting = true
                        selectedIds = Set(kept.map(\.id))
                    } label: { cullLabel(tr("Select Kept (%s)", kept.count)).foregroundColor(.accentColor) }
                        .accessibilityIdentifier("gallery.selectKept")
                }
                Spacer(minLength: 0)
                if !rejected.isEmpty {
                    Button { deleteRejected(rejected) } label: { cullLabel(tr("Delete Rejected (%s)", rejected.count)).foregroundColor(Self.red) }
                        .accessibilityIdentifier("gallery.deleteRejected")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .frame(minHeight: sideways ? 32 : 49)
            .modifier(GridToolbar())
        }
    }

    private func cullLabel(_ text: String) -> some View {
        Text(text).font(.body).lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 44).contentShape(Rectangle())
    }

    private static let red = Color(red: 1.0, green: 0.42, blue: 0.42)

    /// As the system's: over the home indicator, with a hairline on top.
    private struct GridToolbar: ViewModifier {
        func body(content: Content) -> some View {
            content
                .background(Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1E / 255).ignoresSafeArea())
                .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.16)).frame(height: 0.5).ignoresSafeArea(edges: .horizontal) }
        }
    }

    private func pill(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 24)
                .frame(minHeight: 32)
                .background(Color(white: 0.17), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var selectBar: some View {
        let chosen = visibleItems.filter { selectedIds.contains($0.id) }
        let photos = chosen.filter { $0.kind != .video && store.canEdit($0) }
        return HStack(alignment: .top, spacing: 0) {
            Group {
                barAction(icon: "square.and.arrow.up", label: chosen.isEmpty || !photos.isEmpty ? "Export" : "Share") { export(chosen) }
                    .accessibilityIdentifier("gallery.exportSelected")
                    .disabled(chosen.isEmpty)
                    .opacity(chosen.isEmpty ? 0.4 : 1)
                barAction(icon: "doc.on.clipboard", label: "Paste edits") { paste(photos, inGrid: true) }
                    .disabled(photos.isEmpty || store.clipboard == nil)
                    .opacity(photos.isEmpty || store.clipboard == nil ? 0.4 : 1)
                    .accessibilityIdentifier("gallery.pasteSelected")
                if !store.presets.presets.isEmpty {
                    Menu {
                        ForEach(store.presets.presets) { preset in
                            Button(preset.name) { paste(photos, inGrid: true, preset: preset) }
                        }
                    } label: { barLabel(icon: "square.stack", label: "Presets") }
                        .accessibilityIdentifier("gallery.presets")
                        .disabled(photos.isEmpty)
                        .opacity(photos.isEmpty ? 0.4 : 1)
                    }
                if chosen.contains(where: \.onlyInRawBoy) {
                    barAction(icon: "square.and.arrow.down", label: "To Photos") { saveToPhotos(chosen) }
                        .accessibilityIdentifier("gallery.selectedToPhotos")
                    }
                barAction(icon: "trash", label: "Delete", destructive: true) { deleteItems(chosen) }
                    .disabled(chosen.isEmpty || store.toPhotos != nil)
                    .opacity(chosen.isEmpty || store.toPhotos != nil ? 0.4 : 1)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, sideways ? 0 : 10)
        .frame(maxWidth: .infinity, minHeight: sideways ? 44 : 72, alignment: .top)
        .modifier(GridToolbar())
    }

    private var gridTopBar: some View {
        ZStack {
            Text(selecting && !selectedIds.isEmpty ? tr("%s Selected", selectedIds.count) : tr("All Photos"))
                .font(.headline)
                .foregroundColor(.white)
                .lineLimit(1)
                .padding(.horizontal, 90)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(tr("Close gallery"))

                Spacer()

                if !visibleItems.isEmpty && !showTimelapses {
                    Button {
                        selecting.toggle()
                        pasteUndo = nil
                        if !selecting { selectedIds.removeAll() }
                    } label: {
                        Text(selecting ? tr("Done") : tr("Select"))
                            .font(.system(size: 17, weight: selecting ? .semibold : .regular))
                            .foregroundColor(.accentColor)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(store.batch != nil || store.toPhotos != nil)
                    .accessibilityIdentifier("gallery.select")
                }
            }
            .padding(.leading, 5)
            .padding(.trailing, 16)
        }
        .frame(minHeight: 50)
        .background(Color(white: 0.11).ignoresSafeArea())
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

    private func timelapseGrid(embedded: Bool) -> some View {
        TimelapseGalleryGrid(items: timelapses, onOpen: { item, export in
            exportTimelapse = export ? item.id : nil
            editingTimelapse = item
        }, onChange: { timelapses = TimelapseStore.list() }, onDelete: { item in
            TimelapseStore.delete(item.id)
            timelapses = TimelapseStore.list()
            if timelapses.isEmpty { showTimelapses = false }
        }, embedded: embedded)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundColor(.white.opacity(0.4))
            Text(store.loading ? tr("Loading…") : filter == .kept ? tr("No kept photos yet") : tr("No photos yet"))
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private func tapCell(_ item: GalleryItemGroup) {
        if store.batch != nil { return }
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

    private func holdCell(_ item: GalleryItemGroup) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        guard store.batch == nil else { return }
        pasteUndo = nil
        if !selecting { selecting = true }
        selectedIds.insert(item.id)
    }

    private func openPhotos() {
        if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
    }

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
                // Said, not passed over: the share sheet shows fewer photos than were picked.
                if urls.count < targets.count {
                    fail(tr("%s of %s could not be prepared for sharing", "\(targets.count - urls.count)", "\(targets.count)"))
                }
            }
        }
    }

    /// Copies of the shots that Photos doesn't have; they stay here as they are.
    private func saveToPhotos(_ targets: [GalleryItemGroup]) {
        guard !busy, store.batch == nil, store.toPhotos == nil else { return }
        // This photo again once its copy is there, not a newer one.
        userBrowsed = true
        // And not the next one under the same button: with its copy this one leaves the filter.
        if !showGrid, filter == .onlyInRawBoy { filter = .all }
        selecting = false
        selectedIds.removeAll()
        Task {
            let report = await store.saveToPhotos(targets)
            if let notice = report.notice() { notices.post(notice) }
        }
    }

    private func deleteItems(_ targets: [GalleryItemGroup]) {
        guard !busy, store.toPhotos == nil else { return }
        guard let question = store.deleteQuestion(targets) else { return deleteNow(targets) }
        confirmDelete = DeleteRequest(items: targets, title: question.title, text: question.text)
    }

    /// Photos asks by itself for what it has; the app asks for its own.
    private func deleteRejected(_ targets: [GalleryItemGroup]) {
        guard !busy, store.batch == nil, store.toPhotos == nil else { return }
        guard let question = store.deleteQuestion(targets) else { return deleteNow(targets) }
        confirmDelete = DeleteRequest(items: targets, title: targets.count == 1 ? tr("Delete the Rejected Photo?") : tr("Delete %s Rejected Photos?", targets.count),
                                      text: question.text)
    }

    private func deleteNow(_ targets: [GalleryItemGroup]) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await store.delete(items: targets)
                store.dropMarks(targets)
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
    fileprivate static func dateText(_ date: Date) -> String {
        // Set only on a change: every grid cell asks, and setting it anew rebuilds the formatter.
        let language = Strings.effective()
        if dateFormatter.locale.identifier != language { dateFormatter.locale = Locale(identifier: language) }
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
                .onChange(of: store.editRevision) { _, _ in
                    store.cancelImageRequest(zoomRequestId)
                    zoomImage = nil
                    zoomRequested = false
                    load()
                }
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
            guard let img else { return }
            self.image = img
            store.pagePictures.setObject(img, forKey: item.id as NSString)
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

    private var badge: String { store.editing.badge(item).joined(separator: " + ") }

    /** What VoiceOver says of the cell: what the tile and its badges show, and when the shot was taken. */
    private var spoken: String {
        var parts = [item.kind == .video ? tr("Video") + " " + GalleryPairing.formatDuration(item.primary.durationSeconds) : tr("Photo"),
                     GalleryView.dateText(Date(timeIntervalSince1970: item.dateAddedSeconds))]
        if item.kind != .video, item.kind != .photo || item.onlyInRawBoy { parts.append(badge) }
        if item.onlyInRawBoy { parts.append(tr("Only in RawBoy")) }
        if store.editing.isEdited(item) { parts.append(tr("Edited")) }
        if let mark = store.marks[item] { parts.append(tr(mark == .keep ? "Kept" : "Rejected")) }
        return parts.joined(separator: ", ")
    }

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
                    if item.onlyInRawBoy { Image(systemName: InAppMark.symbol).font(.system(size: 9)) }
                    if item.kind == .video {
                        Image(systemName: "play.fill").font(.system(size: 8))
                        Text(GalleryPairing.formatDuration(item.primary.durationSeconds))
                    } else if item.kind != .photo || item.onlyInRawBoy {
                        Text(badge)
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                .opacity(item.kind == .photo && !item.onlyInRawBoy ? 0 : 1)
                .padding(5)

                if let mark = store.marks[item] { MarkBadge(mark: mark) }

                if store.editing.isEdited(item) {
                    EditedMark().padding(5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }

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
            .onAppear { load(geo.size.width) }
            .onChange(of: store.editRevision) { _, _ in load(geo.size.width) }
            .onDisappear {
                store.cancelImageRequest(requestId)
                requestId = PHInvalidImageRequestID
            }
        }
        .aspectRatio(1, contentMode: .fit)
        // One element for VoiceOver. A marked cell keeps the mark's identifier, which the UI tests look for.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(selecting && selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(store.marks[item].map { "gallery.mark.\($0.rawValue)" } ?? "gallery.cell")
    }

    private func load(_ width: CGFloat) {
        store.cancelImageRequest(requestId)
        let px = max(160, width * UIScreen.main.scale)
        requestId = store.requestThumbnail(for: item, targetSize: CGSize(width: px, height: px)) { img in
            if let img { self.thumb = img }
        }
    }
}

/** The sign of a shot that is only in RawBoy: a box, never a lock, since nothing is locked. */
enum InAppMark {
    static let symbol = "archivebox.fill"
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
                    row("Stored in", exif.storedIn)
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
