import RawBoyEngine
import SwiftUI
import UIKit

/**
 * The photo editor (design page 40). The bar with the name of what is edited, the photo, a row of names, the ruler that turns the one picked, and the tabs: nothing
 * else is always there. Held sideways the controls stand beside the photo.
 */
struct PhotoEditorView: View {
    @StateObject private var model: PhotoEditorModel
    let onClose: () -> Void
    private let gallery: GalleryStore
    /** The photos the gallery shows, all there are, and the count of its new pictures: handed on as they change. */
    private let photos: [GalleryItemGroup]
    private let all: [GalleryItemGroup]
    private let revision: Int
    private let exports: PhotoExporter
    @State private var confirmRevert = false
    @State private var choosingParts = false
    /** The other photos, over this one's edge: a tap on "3 / 8". */
    @State private var stripUp = false
    /** How far the photo is slid towards a neighbour, and the neighbour it is on its way to. */
    @State private var slide: CGFloat = 0
    @State private var sliding: GalleryItemGroup?
    /** On the way to a photo tapped in the strip. */
    @State private var jump: Task<Void, Never>?
    @State private var roomWidth: CGFloat = 0
    @StateObject private var facing = EditorFacing()
    /** A word about the part of the editor just opened. */
    @State private var hinted = false
    /** The photo stands in the editor's place with the controls around it; before and after, where the gallery shows it. */
    @State private var settled: Bool
    @State private var leaving = false
    /** The editor's own picture is on screen; once it is all there the gallery's under it can go ([covered]). */
    @State private var drawn = false
    @State private var covered = false
    @State private var gone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    init(item: GalleryItemGroup, photos: [GalleryItemGroup], gallery: GalleryStore, restore: EditSession?, picture: UIImage?,
         onItem: @escaping (GalleryItemGroup) -> Void, onClose: @escaping () -> Void) {
        _model = StateObject(wrappedValue: {
            let m = PhotoEditorModel(item: item, photos: photos, gallery: gallery, restore: restore, picture: picture)
            m.onItem = onItem
            return m
        }())
        self.onClose = onClose
        self.gallery = gallery
        self.photos = photos
        all = gallery.items
        revision = gallery.editRevision
        exports = gallery.exports
        // Nothing to start from (back after the app was ended): the editor is simply there.
        _settled = State(initialValue: picture == nil)
    }

    var body: some View {
        GeometryReader { geo in
            let shape = EditorShape(geo, facing: facing.side)
            let wide = shape.wide
            ZStack {
                Color.black.opacity(settled ? 1 : 0).ignoresSafeArea()
                    .animation(settled ? .easeOut(duration: 0.16) : .easeIn(duration: 0.2).delay(0.12), value: settled)
                // One place for the photo in both shapes: its view, with all it holds, stays when the phone is turned.
                EditorLayout(shape: shape) {
                    picture(in: geo.size, shape)
                    ZStack { if wide { rail } else { topBar(shape.size.width) } }.modifier(Around(settled: settled))
                    ZStack(alignment: .bottom) {
                        if wide {
                            // Under a panel they are gone, not only clear: VoiceOver still found them.
                            if !panelOpen || overValues {
                                HStack(spacing: 10) {
                                    side.overlay(alignment: .top) {
                                        if overValues { panel(least: shape.size.height - shape.underPanel, most: shape.size.height - shape.underPanel) }
                                    }
                                    tabs(column: true, shape).frame(width: EditorShape.wideTabs)
                                }
                                .transition(.opacity)
                            }
                            if !overValues { panel(least: shape.size.height, most: shape.size.height) }
                        } else {
                            VStack(spacing: 4) {
                                let free = overValues ? shape.underPanel : 0, least = shape.names + shape.ruler - free
                                ZStack(alignment: .bottom) {
                                    if !panelOpen || overValues { controls.transition(.opacity) }
                                    panel(least: least, most: max(geo.size.height * 0.6 - free, least)).padding(.bottom, free)
                                }
                                // A panel comes from under the tabs, not over them.
                                .mask(alignment: .bottom) { Rectangle().frame(height: 2 * shape.size.height) }
                                tabs(column: false, shape)
                            }
                        }
                    }
                    .environment(\.editorNames, shape.names)
                    .environment(\.editorRuler, shape.ruler)
                    .environment(\.editorCovered, overValues)
                    .environment(\.editorWide, wide)
                    .modifier(Around(settled: settled))
                }
                .frame(width: shape.size.width, height: shape.size.height)
                .offset(shape.offset)
                NoticeStack(notices: $model.notices, maxWidth: 328, dismissLabel: tr("Dismiss"))
                    .padding(.top, 56)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .task(id: hintKey) {
                hinted = hintKey != nil
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.3)) { hinted = false } }
            }
        }
        .coordinateSpace(name: Self.space)
        .opacity(gone ? 0 : 1)
        .allowsHitTesting(settled && !leaving)
        .preferredColorScheme(.dark)
        .tint(NoticeColors.lock)
        .statusBarHidden()
        // The frame's edges may lie on the screen's.
        .defersSystemGestures(on: model.tab == .crop ? .all : [])
        // Plain: the system's Button Shapes would draw a capsule behind every one of our own shapes.
        .buttonStyle(.plain)
        .onAppear {
            model.open()
            #if DEBUG
            if !settled { EditorStats.watchMove("move in") }
            #endif
            withAnimation(Self.move) { settled = true }
        }
        .onDisappear { model.close() }
        .onChange(of: photos) { _, now in model.update(photos: now, all: all) }
        .onChange(of: all) { _, now in model.update(photos: photos, all: now) }
        .onChange(of: revision) { _, _ in model.picturesChanged() }
        .onReceive(NotificationCenter.default.publisher(for: Connection.changed)) { _ in model.connectionChanged() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in model.memoryLow() }
        .onChange(of: model.item.id) { _, _ in
            drawn = false
            covered = false
        }
        .sheet(isPresented: $choosingParts) {
            if let p = model.pastedParts {
                PartsSheet(title: tr("Choose parts"), offered: p.held, start: p.parts, count: p.count, button: trPasteParts) { parts in
                    choosingParts = false
                    model.paste(parts: parts)
                }
            }
        }
        .sheet(isPresented: $model.savingPreset) {
            SavePresetSheet(suggested: model.presetShelf.freeName) { name, parts in
                model.savingPreset = false
                model.savePreset(name, parts)
            }
        }
        // Also from the card of a finished export: the export screen needs the full-size photo the 100% view holds.
        .onReceive(exports.$sheet) { if case .settings = $0 { _ = model.readyToExport() } }
        .onChange(of: phase) { _, p in if p == .active { model.resume() } else { model.pause() } }
        .alert(tr("Revert to original?"), isPresented: $confirmRevert) {
            Button(tr("Revert"), role: .destructive) { model.revert() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("The photo goes back to how it was shot, with the look chosen in the camera. You can undo this."))
        }
    }

    // MARK: - Top bar

    private func topBar(_ width: CGFloat) -> some View {
        let narrow = width < 420
        return ZStack {
            name.frame(maxWidth: narrow ? width - 284 : 176)
            HStack(spacing: 0) {
                backButton.padding(.trailing, narrow ? 0 : 14)
                undoButton
                redoButton
                Spacer()
                exportButton
                moreMenu
            }
            .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    /** What the controls change: the whole photo, its effects, or a part of it, with the way back from that. */
    @ViewBuilder private var name: some View {
        if model.layers.onPhoto {
            Text(model.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("editor.target")
        } else {
            Button(action: model.layers.leave) {
                HStack(spacing: 4) {
                    Text(model.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .frame(minHeight: 28)
                .background(NoticeColors.lock, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(model.title)
            .accessibilityHint(tr("Back to the whole photo"))
            .accessibilityIdentifier("editor.target")
        }
    }

    /** The same beside the photo. The room in the middle is the island's. */
    private var rail: some View {
        VStack(spacing: 2) {
            backButton
            undoButton
            redoButton
            Spacer(minLength: 0)
            exportButton
            Spacer().frame(height: 16)
            moreMenu
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12)
    }

    private var backButton: some View {
        Button(action: leave) {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(EditorStyle.button, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(tr("Back"))
        .accessibilityIdentifier("editor.back")
    }

    private var undoButton: some View { barButton("arrow.uturn.backward", tr("Undo"), enabled: model.canUndo, action: model.undo) }
    private var redoButton: some View { barButton("arrow.uturn.forward", tr("Redo"), enabled: model.canRedo, action: model.redo) }

    private var exportButton: some View {
        barButton("square.and.arrow.up", tr("Export"), enabled: model.photo != nil) {
            if let photo = model.readyToExport() { exports.openSheet([photo]) }
        }
        .accessibilityIdentifier("editor.export")
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { model.copy() } label: { Label(tr("Copy edits"), systemImage: "doc.on.doc") }
                    .disabled(!model.isEdited)
                    .accessibilityIdentifier("editor.copyEdits")
                Button(action: model.paste) { Label(tr("Paste edits"), systemImage: "doc.on.clipboard") }
                    .disabled(model.copied == nil || model.photo == nil)
                    .accessibilityIdentifier("editor.pasteEdits")
                Button(action: model.layers.openPresets) { Label(tr("Presets…"), systemImage: "square.stack") }
                    .disabled(model.photo == nil || model.layers.movingAll)
                    .accessibilityIdentifier("editor.presets")
            }
            Section {
                Toggle(isOn: Binding(get: { model.histogramShown }, set: { _ in model.toggleHistogram() })) {
                    Label(tr("Show histogram"), systemImage: "chart.bar.xaxis")
                }
                .accessibilityIdentifier("editor.showHistogram")
            }
            Button(role: .destructive) { confirmRevert = true } label: {
                Label(tr("Revert to original"), systemImage: "arrow.counterclockwise")
            }
            .disabled(!model.isEdited)
            .accessibilityIdentifier("editor.revert")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(tr("More"))
        .accessibilityIdentifier("editor.more")
    }

    private func barButton(_ icon: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .opacity(enabled ? 1 : 0.35)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    // MARK: - Photo

    private static let space = "editor"
    private static let move = Animation.smooth(duration: 0.35)

    /** Back to the gallery the way it came: the controls go, the photo grows to where the gallery shows it. */
    private func leave() {
        guard !leaving else { return }
        leaving = true
        let saved = model.close()
        #if DEBUG
        EditorStats.watchMove("move out")
        // What stays, once the gallery's picture is made. SwiftUI lets go of this editor only at the next touch.
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            EditorStats.note("closed 5 s ago")
        }
        #endif
        withAnimation(Self.move) { settled = false }
        Task {
            // The gallery behind must have the edited picture first, or the old one would flash. Not for long, though.
            async let moved: Void? = try? await Task.sleep(nanoseconds: 380_000_000)
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await saved?.value }
                group.addTask { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                await group.next()
                group.cancelAll()
            }
            _ = await moved
            // The page reads the picture from disk.
            if saved != nil { try? await Task.sleep(nanoseconds: 120_000_000) }
            withAnimation(.easeOut(duration: 0.15)) { gone = true }
            try? await Task.sleep(nanoseconds: 160_000_000)
            onClose()
        }
    }

    /**
     * The photo in the room it has; until [settled] scaled and moved to where the gallery shows it, fitted into [screen]. Only a
     * transform: the preview isn't drawn again for the move. Slid aside, the neighbour's picture comes in beside it.
     */
    private func picture(in screen: CGSize, _ shape: EditorShape) -> some View {
        GeometryReader { geo in
            let scale = UIScreen.main.scale
            let hot = model.dragging && model.hot && model.zoomCenter == nil
            let ready = model.pictures[model.item.id]
            let own = model.photo == nil ? PhotoEditorModel.fit(ready?.size ?? geo.size, in: geo.size) : model.fitSize(in: geo.size)
            let there = PhotoEditorModel.fit(own, in: screen)
            let room = geo.frame(in: .named(Self.space))
            let still = settled || reduceMotion
            let far = geo.size.width + Self.gap
            ZStack {
                ForEach([-1, 1], id: \.self) { side in
                    if slide * CGFloat(side) < 0, let next = model.neighbour(side) {
                        neighbour(next).offset(x: CGFloat(side) * far)
                    }
                }
                ZStack {
                    if let ready, !covered || model.photo == nil {
                        Image(uiImage: ready).resizable().scaledToFit()
                            .blur(radius: waiting ? 14 : 0, opaque: true)
                            .overlay { if waiting { Color.black.opacity(0.35) } }
                            .frame(width: own.width, height: own.height)
                            .clipped()
                    }
                    if let photo = model.photo {
                        DevelopPreview(image: model.preview ?? photo.copy.preview, params: model.shader, zoomCenter: model.zoomCenter, detail: model.shownDetail,
                                       clipWarning: model.clippingShown, clipLevels: model.clipLevels, zoomScale: model.zoomScale, staged: true, backdrop: 0, pixelShare: hot ? 0.5 : 1)
                            // The empty view around the photo would cover the gallery while it moves.
                            .mask { Rectangle().frame(width: settled && drawn ? geo.size.width : own.width, height: settled && drawn ? geo.size.height : own.height) }
                            .opacity(drawn || ready == nil ? 1 : 0)
                            .accessibilityElement()
                            .accessibilityLabel(tr("Photo"))
                            .accessibilityHint(tr("Hold to see it as shot"))
                            .accessibilityIdentifier("editor.photo")
                            .task(id: model.item.id) {
                                // Its first frame needs a moment; then it fades in over the gallery's picture.
                                try? await Task.sleep(nanoseconds: 150_000_000)
                                guard !Task.isCancelled else { return }
                                withAnimation(.easeInOut(duration: 0.2)) { drawn = true }
                                // Whole until then: two half-clear pictures would let the black through.
                                try? await Task.sleep(nanoseconds: 220_000_000)
                                guard !Task.isCancelled else { return }
                                covered = true
                            }
                    } else if ready == nil, !waiting {
                        ProgressView().tint(.white)
                    }
                }
            }
            .offset(x: slide)
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay {
                PictureTouches(zoomed: model.zoomCenter != nil, still: model.tab == .crop || model.retouch.healing || model.color.isOpen,
                               picking: model.tone.picking || model.pickingWhite || model.color.picking || model.retouch.active,
                               white: model.pickingWhite || model.color.picking, rings: model.color.isOpen, healing: model.retouch.healing,
                               model: model, scale: scale, swipe: swipe)
                    .allowsHitTesting(!waiting)
            }
            .overlay {
                if model.pickingWhite || model.color.picking || model.color.repicking, !waiting, let photo = model.photo {
                    WhiteLoupe(image: photo.copy.preview, shader: model.shader, spot: model.loupe, unit: scale, ring: loupeRing)
                }
            }
            .overlay {
                // Handles take the fingers on them, pins a tap.
                if model.layers.takesFingers, !waiting { MaskTouches(model: model, unit: scale) }
                if model.photo != nil, slide == 0 { MaskPins(layers: model.layers, model: model, unit: scale).modifier(Around(settled: settled)) }
            }
            .overlay {
                if model.photo != nil, slide == 0, !waiting {
                    MaskOutlines(layers: model.layers, model: model, unit: scale)
                        .opacity(model.comparing ? 0 : 1)
                        .clipped()
                        .modifier(Around(settled: settled))
                }
            }
            .overlay {
                // The badges lie on the photo itself, which rarely fills the room it has.
                Color.clear.frame(width: own.width, height: own.height)
                    // Under the counter and the switch in the corners, where a word may be too long to stand between them.
                    .overlay(alignment: .top) { pills.padding(.top, own.width < 480 || hintShown || switched ? 40 : 0) }
                    .modifier(Around(settled: settled))
                    .opacity(slide == 0 ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear.frame(width: own.width, height: own.height)
                    .allowsHitTesting(false)
                    .overlay(alignment: .topTrailing) { histogram }
                    .modifier(Around(settled: settled))
                    .opacity(slide == 0 ? 1 : 0)
            }
            .overlay {
                if model.tone.active, model.photo != nil, !model.comparing, !waiting {
                    // Beside the controls the channels lie over the photo's lower edge.
                    let covered: CGFloat = shape.wide ? 52 : 0
                    ToneGraph(tone: model.tone, model: model)
                        .frame(width: max(min(own.width - 28, 344), 0), height: min(ToneGraph.height(model.tone.section), max(own.height - 64 - covered, 110)))
                        .padding(.bottom, 8 + covered)
                        .frame(width: own.width, height: own.height, alignment: .bottom)
                        .modifier(Around(settled: settled))
                        .opacity(slide == 0 ? 1 : 0)
                }
            }
            .overlay {
                if model.photo != nil, !model.comparing, !waiting {
                    tools(own, below: max((geo.size.height - own.height) / 2, 0))
                        .modifier(Around(settled: settled))
                        .opacity(slide == 0 ? 1 : 0)
                }
            }
            .overlay(alignment: .bottom) {
                if !model.comparing, !waiting {
                    Group {
                        if shape.wide, model.tone.active {
                            ToneChannels(tone: model.tone, model: model, onPhoto: true)
                                .fixedSize(horizontal: own.width > 420, vertical: false)
                                .frame(maxWidth: min(max(own.width, 360), geo.size.width))
                                .padding(.bottom, max((geo.size.height - own.height) / 2, 0) + 8)
                                .disabled(!model.canTurn)
                        }
                    }
                    .modifier(Around(settled: settled))
                    .opacity(slide == 0 ? 1 : 0)
                }
            }
            .overlay(alignment: .bottom) { pasteButton(shape).modifier(Around(settled: settled)) }
            .overlay {
                cards
                .frame(width: max(min(own.width - 16, 356), 0))
                .padding(.bottom, cardsBottom(shape, 8))
                .frame(width: own.width, height: own.height, alignment: .bottom)
                .modifier(Around(settled: settled))
                .opacity(slide == 0 && !waiting ? 1 : 0)
            }
            .overlay {
                // Over all that takes fingers on the photo.
                corners(shape, own)
                    // A narrow photo is no reason to cut the switch.
                    .frame(width: switched ? max(own.width, min(geo.size.width, 352)) : own.width, height: own.height)
                    .modifier(Around(settled: settled))
                    .opacity(slide == 0 ? 1 : 0)
            }
            .overlay { if waiting { waitCard.modifier(Around(settled: settled)) } }
            .scaleEffect(still || own.width <= 0 ? 1 : there.width / own.width)
            .offset(x: still ? 0 : screen.width / 2 - room.midX, y: still ? 0 : screen.height / 2 - room.midY)
            .opacity(reduceMotion && !settled ? 0 : 1)
            .onAppear {
                roomWidth = geo.size.width
                model.setViewSize(Int(geo.size.width * scale), Int(geo.size.height * scale))
            }
            .onChange(of: geo.size) { _, s in
                roomWidth = s.width
                model.setViewSize(Int(s.width * scale), Int(s.height * scale))
            }
        }
    }

    private func pastedCard(_ title: String, _ text: String?) -> PastedCard {
        let layers = model.layers
        var choose: (() -> Void)?, move: (() -> Void)?, match: (on: Bool, set: (Bool) -> Void)?
        if layers.pasted != nil, model.pastedParts != nil { choose = { choosingParts = true } }
        if (layers.pasted ?? 0) > 0 { move = { layers.moveAll() } }
        if model.match != nil { match = (model.matchOn, { model.setMatch($0) }) }
        return PastedCard(title: title, text: text, choose: choose, move: move, match: match, close: model.closePasted)
    }

    /** What a card over the photo's lower edge says, one at a time. */
    @ViewBuilder private var cards: some View {
        if model.color.isOpen {
            // The chips and the dropper's words stand there.
            EmptyView()
        } else if let words = model.pastedWords, !model.offersPaste, model.tab != .crop {
            pastedCard(words.title, words.text)
                .opacity(model.comparing ? 0 : 1)
                .transition(.opacity)
        } else if model.retouch.noFaces {
            NoFaces()
        } else if showsTips, model.compareHint {
            EditorTip(icon: "hand.tap", title: tr("Touch and hold to compare"), text: tr("Hold the photo to see it before your edits."), id: "editor.compareHint.close", close: model.closeHint)
        } else if showsTips, model.partsTip, model.tab == .adjust, model.layers.onPhoto {
            EditorTip(icon: "square.3.layers.3d", title: tr("Change only a part"), text: tr("The sky, a face, a spot: this button adds a local edit."), id: "editor.partsTip.close", close: model.closePartsTip)
        }
    }

    /** What the Crop and Retouch tabs have on the photo; [below]: the empty room under it. */
    @ViewBuilder private func tools(_ own: CGSize, below: CGFloat) -> some View {
        if model.tab == .crop {
            CropFrame(crop: model.crop, model: model).frame(width: own.width, height: own.height)
        }
        if model.color.isOpen {
            ColorTools(color: model.color, model: model, width: max(own.width - 16, 200), below: below)
        }
        if model.retouch.active {
            ZStack(alignment: .bottom) {
                RetouchMarks(retouch: model.retouch, model: model)
                RetouchPills(retouch: model.retouch, model: model, width: max(own.width - 16, 200)).padding(.bottom, below + 6)
            }
        }
    }

    /** The colour under the finger of the Color Editor's dropper; nil: another dropper's loupe. */
    private var loupeRing: Color? {
        guard model.color.isOpen else { return nil }
        return model.color.under.map { model.color.color($0) } ?? .gray
    }

    // MARK: - From photo to photo

    private static let gap: CGFloat = 24

    private func neighbour(_ item: GalleryItemGroup) -> some View {
        ZStack {
            if let picture = model.pictures[item.id] {
                Image(uiImage: picture).resizable().scaledToFit()
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /** A finger across the photo: it follows, and past a third of the way, or with a flick, the next one takes its place. */
    private func swipe(_ dx: CGFloat, _ velocity: CGFloat?) {
        jump?.cancel()
        if sliding != nil { arrive() }
        guard model.layers.onPhoto else {
            // A finger that missed a handle must not take the photo away.
            if velocity != nil, abs(dx) > 40 { model.notices.post(Notice(tr("The photo stays: a local edit is selected"), key: "stay")) }
            return
        }
        guard let velocity else {
            // Nothing there: it gives a little and comes back.
            slide = model.neighbour(dx < 0 ? 1 : -1) == nil ? dx / 4 : dx
            return
        }
        let side = dx < 0 ? 1 : -1
        let flick = abs(velocity) > 350 && (velocity < 0) == (dx < 0)
        guard flick || abs(dx) > roomWidth / 3, let next = model.neighbour(side) else {
            withAnimation(Self.slideMove) { slide = 0 }
            return
        }
        sliding = next
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : Self.slideMove) { slide = -CGFloat(side) * (roomWidth + Self.gap) } completion: {
            if sliding?.id == next.id { arrive() }
        }
    }

    private static let slideMove = Animation.smooth(duration: 0.28)

    /** The neighbour stands where the photo was: from here on it is the photo. */
    private func arrive() {
        guard let next = sliding else { return }
        var plain = Transaction()
        plain.disablesAnimations = true
        withTransaction(plain) {
            sliding = nil
            slide = 0
            show(next)
        }
    }

    private func show(_ next: GalleryItemGroup) {
        guard model.go(to: next) else { return }
        drawn = false
        covered = false
    }

    private var waiting: Bool {
        switch model.stage {
        case .opening, .ready: false
        case .downloading, .offline, .deleted, .failed: true
        }
    }

    /** Why there is nothing to edit yet, and what can be done about it. */
    @ViewBuilder private var waitCard: some View {
        switch model.stage {
        case let .downloading(done):
            card("icloud.and.arrow.down", tr("Downloading from iCloud"), tr("%s of the original", "\(Int(done * 100))%"), progress: done,
                 button: tr("Cancel"), action: leave)
        case .offline:
            card("icloud.slash", tr("No connection"), tr("The original is in iCloud. Connect to the internet to edit it."),
                 button: tr("Try again"), action: model.tryAgain)
        case .deleted:
            card("photo.badge.exclamationmark", tr("Photo was deleted"), tr(model.item.inApp ? "It is no longer in RawBoy." : "It is no longer in Photos. Your edits are kept."),
                 button: model.afterDeleted() == nil ? tr("Back") : tr("Next photo")) {
                if let next = model.afterDeleted() { show(next) } else { leave() }
            }
        case .failed:
            card("exclamationmark.triangle", tr("Couldn't open the photo"), nil, button: tr("Try again"), action: model.tryAgain)
        case .opening, .ready: EmptyView()
        }
    }

    private func card(_ icon: String, _ title: String, _ text: String?, progress: Double? = nil, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.white.opacity(0.72)).frame(height: 32)
                Text(title).font(.system(size: 17, weight: .semibold))
                if let text { Text(text).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8)).monospacedDigit() }
                if let progress {
                    ProgressView(value: progress).tint(.white).frame(maxWidth: 240).padding(.top, 6)
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: 320)
            .background(Color(red: 0x24 / 255, green: 0x24 / 255, blue: 0x24 / 255), in: RoundedRectangle(cornerRadius: 20))
            .accessibilityElement(children: .combine)
            Button(action: action) {
                Text(button).font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 24)
                    .frame(minWidth: 128, minHeight: 32)
                    .background(EditorStyle.bar, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("editor.wait")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
    }

    /** How high the cards stand over the photo's lower edge: above the graph, the faces' row, or the counter. */
    private func cardsBottom(_ shape: EditorShape, _ least: CGFloat) -> CGFloat {
        if model.tone.active { return ToneGraph.height(model.tone.section) + (shape.wide ? 72 : 20) }
        return model.retouch.active || shape.wide ? 56 : least
    }

    @ViewBuilder private func pasteButton(_ shape: EditorShape) -> some View {
        // In Crop the frame's corners are there.
        if model.offersPaste, model.tab != .crop, slide == 0, !waiting {
            Button(action: model.paste) {
                Label(tr("Paste edits"), systemImage: "doc.on.clipboard")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 44)
                    .background(Color(red: 0xD1 / 255, green: 0xD1 / 255, blue: 0xD1 / 255), in: Capsule())
            }
            .accessibilityIdentifier("editor.paste")
            .padding(.bottom, cardsBottom(shape, 12))
            .transition(.opacity)
        }
    }

    private func strip() -> some View {
        Filmstrip(gallery: gallery, photos: model.photos, current: model.item.id) { next in
            jump?.cancel()
            jump = Task {
                await model.bringPicture(of: next)
                if !Task.isCancelled, sliding == nil, !leaving { show(next) }
            }
        }
        .equatable()
    }

    /** What stands on the photo's upper corners, or in the middle of its lower edge beside the controls. */
    private func corners(_ shape: EditorShape, _ own: CGSize) -> some View {
        let below = shape.wide && counterBelow
        return ZStack {
            VStack(alignment: .leading, spacing: 0) {
                if !below {
                    HStack(spacing: 8) {
                        // The switches need the room on a small phone.
                        ViewThatFits(in: .horizontal) {
                            countAndFile
                            counter
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if switched {
                            Group {
                                if model.tone.active {
                                    if model.tone.section == .curve { CurveSwitch(tone: model.tone, model: model) }
                                    if !model.tone.inFinish { ToneSwitch(tone: model.tone) }
                                } else if model.retouch.active {
                                    RetouchSwitch(retouch: model.retouch, model: model)
                                } else {
                                    PartSwitch(layers: model.layers)
                                }
                            }
                            .frame(height: 24)
                        }
                    }
                    .padding(.horizontal, 12)
                        // On the edge of the dark that the strip brings.
                        .background { if stripUp { Color.black.opacity(0.7).transition(.opacity) } }
                    if stripUp, model.photos.count > 1 { others }
                }
                Spacer(minLength: 0)
            }
            .clipped()
            if below {
                VStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if stripUp, model.photos.count > 1 { others.frame(maxWidth: 460).clipShape(RoundedRectangle(cornerRadius: 10)) }
                    countAndFile
                }
                .padding(.bottom, 6)
            }
        }
    }

    private var others: some View {
        strip().padding(.bottom, 8).frame(maxWidth: .infinity).background(.black.opacity(0.7))
            .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    /** A switch stands on the photo's upper right corner: between curves, the parts of Retouch, or a local edit's values and mask. */
    private var switched: Bool {
        guard model.photo != nil, !model.comparing else { return false }
        if model.tone.active { return true }
        // Zoomed in to heal or to shape a mask, the photo has its corner back: it would always stay under the switch.
        if model.zoomCenter != nil, model.retouch.active ? model.retouch.healing : !model.layers.onPhoto { return false }
        return model.retouch.active || !model.layers.onPhoto && !model.layers.brushing && model.layers.panel == nil
    }

    /** Beside the photo the counter stands low, where nothing else is. */
    private var counterBelow: Bool {
        [.adjust, .look, .crop].contains(model.tab) && !model.tone.active && !model.color.isOpen && !model.layers.busy && !model.pickingWhite
    }

    /** Which photo this is, and which file of it is edited. */
    private var countAndFile: some View {
        HStack(spacing: 6) {
            counter
            Text(model.fileName).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                .allowsHitTesting(false)
                .accessibilityLabel(tr("File"))
                .accessibilityValue(model.fileName)
                .accessibilityIdentifier("editor.file")
        }
    }

    /** A tap brings the other photos. */
    @ViewBuilder private var counter: some View {
        let count = model.photos.count
        if count > 1, let i = model.index {
            Button { withAnimation(LayerEditor.rise) { stripUp.toggle() } } label: {
                HStack(spacing: 6) {
                    Text(tr("%s of %s", "\(i + 1)", "\(count)")).font(.system(size: 11, weight: .semibold).monospacedDigit()).fixedSize()
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(stripUp ? 180 : 0))
                }
                .modifier(CounterLook())
            }
            .accessibilityLabel(tr("Photo %s of %s", "\(i + 1)", "\(count)"))
            .accessibilityHint(tr("Shows the other photos"))
            .accessibilityAddTraits(stripUp ? .isSelected : [])
            .accessibilityIdentifier("editor.strip")
        }
    }

    private var showsTips: Bool {
        model.stage == .ready && !model.offersPaste && !model.tone.active && !model.color.isOpen && !model.layers.busy && !model.pickingWhite && !model.comparing && (model.tab == .look || model.tab == .adjust)
    }

    /** Beside the photo: what is edited, the values in a list, the ruler and the buttons under it. */
    private var side: some View {
        VStack(spacing: 4) {
            ZStack { if let back = model.sideBack { RowPill(item: back).frame(maxWidth: .infinity, alignment: .leading) } else { name } }
                .frame(height: 32)
                .modifier(Covered(covered: overValues))
            controls.frame(maxHeight: .infinity, alignment: .bottom)
        }
        .padding(.vertical, 14)
    }

    private var controls: some View {
        EditorControls(model: model)
            .opacity(model.canTurn ? 1 : 0.4)
            .disabled(!model.canTurn)
    }

    /** The layers need the photo, the presets wait for the next one. */
    private var shownPanel: LayerEditor.Panel? { model.photo != nil || model.layers.panel == .presets ? model.layers.panel : nil }
    private var panelOpen: Bool { model.layers.movingAll || shownPanel != nil }
    /** The panel leaves the ruler and what is beside it in sight. */
    private var overValues: Bool { !model.layers.movingAll && shownPanel?.aboveRuler == true }

    /** The layers, in place of the controls: partly over the photo, or all of the side beside it. */
    @ViewBuilder private func panel(least: CGFloat, most: CGFloat) -> some View {
        if model.layers.movingAll {
            MoveMasksControls(layers: model.layers, model: model).frame(height: least)
        } else {
            // Up from where its button is, as a sheet.
            let rise = AnyTransition.move(edge: .bottom)
            switch shownPanel {
            case .add: AddLayerPanel(layers: model.layers, least: least, most: most).transition(reduceMotion ? .opacity : rise)
            case .list: LayersPanel(layers: model.layers, model: model, least: least, most: most).transition(reduceMotion ? .opacity : rise)
            case .presets: PresetsPanel(model: model, height: max(least, min(most, PresetsPanel.height))).transition(.opacity)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder private var pills: some View {
        if model.comparing {
            pill(tr("Before"))
        } else if model.layers.movingAll {
            pill(tr("Drag to move them all")).opacity(model.dragging ? 0.25 : 1)
        } else if model.restored {
            pill(tr("Your edits are here")).transition(.opacity)
        } else if model.pickingWhite {
            if model.loupe == nil { pill(tr("Tap something grey or white")) }
        } else if let text = model.retouch.message {
            pill(text)
        } else if model.tab == .look, model.film.page == .tone, !model.params.finish.on, !model.params.finish.isEmpty {
            pill(tr("Tone is off"))
        } else if hintShown, let text = hint {
            pill(tr(text, model.fileName)).transition(.opacity)
        } else if model.slow, model.stage == .opening {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(.white)
                Text(tr("Opening %s", model.fileName)).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 36)
            .background(.black.opacity(0.8), in: Capsule())
            .padding(.top, 8)
        }
    }

    /** What to know about the part of the editor that is open. */
    private var hint: String? {
        guard model.photo != nil else { return nil }
        guard model.tab == .look else { return nil }
        if model.film.page == .tone { return "On top of the look" }
        return model.film.page == .looks && model.film.look == nil ? "The film look is already in this %s" : nil
    }

    private var hintShown: Bool { hinted && hint != nil && !model.comparing }

    /** Said once for each photo and part. */
    private var hintKey: String? { hint.map { "\(model.item.id) \($0)" } }

    @ViewBuilder private var histogram: some View {
        if model.histogramShown, !model.tone.active, !model.color.isOpen, !model.layers.movingAll, model.tab != .crop, !hintShown, !model.comparing, !model.restored, model.photo != nil, model.histogram != nil {
            HistogramView(histogram: model.histogram, cornerRadius: 12, background: 0.6, shares: false, onTap: model.toggleClipping)
                .frame(width: 80, height: 36)
                .overlay { if model.clipping { RoundedRectangle(cornerRadius: 12).strokeBorder(NoticeColors.lock, lineWidth: 2) } }
                .padding(8)
                .padding(.top, switched ? 36 : 0)
                // With the marks on, the frame says how to get rid of them.
                .opacity(model.dragging && !model.clipping ? 0.25 : 1)
                .contentShape(Rectangle())
                .onTapGesture(perform: model.toggleClipping)
                .overlay(alignment: .bottomTrailing) {
                    if let lost {
                        Text(lost).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(.black.opacity(0.72), in: Capsule())
                            .fixedSize()
                            .offset(x: -8, y: 12)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tr("Histogram"))
                .accessibilityValue([lost, model.clipping ? tr("Lost light and shadows are marked") : nil].compactMap { $0 }.joined(separator: ", "))
                .accessibilityAddTraits(model.clipping ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("editor.histogram")
        }
    }

    /** What the histogram's red dot stands for. */
    private var lost: String? {
        guard let part = model.histogram?.highlights, part > HistogramView.clipShown else { return nil }
        return tr("%s clipped", (Double(part)).formatted(.percent.precision(.fractionLength(1)).locale(Locale(identifier: Strings.effective()))))
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(minHeight: 32)
            .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
            .padding(.top, 8)
            .allowsHitTesting(false)
    }

    // MARK: - Tabs

    private static func item(_ t: EditTab) -> (title: String, icon: String) {
        switch t {
        case .look: ("Look", "camera.filters")
        case .adjust: ("Adjust", "slider.horizontal.3")
        case .retouch: ("Retouch", "face.smiling")
        case .crop: ("Crop", "crop")
        }
    }

    private func tabs(column: Bool, _ shape: EditorShape) -> some View {
        let line = column ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return line {
            ForEach(EditTab.allCases, id: \.self) { tab in
                let (title, icon) = Self.item(tab), on = tab == model.tab, off = model.tabsOff, edited = model.isEdited(tab)
                Button { model.pick(tab) } label: {
                    VStack(spacing: shape.small ? 3 : 6) {
                        Image(systemName: icon).font(.system(size: 18))
                            .frame(height: 22)
                            .overlay(alignment: .topTrailing) { Circle().fill(NoticeColors.lock).frame(width: 6, height: 6).offset(x: 8, y: -2).opacity(edited ? 1 : 0) }
                        Text(tr(title)).font(.system(size: 11, weight: on ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(.white.opacity(off ? 0.3 : on ? 1 : 0.72))
                    .frame(maxWidth: .infinity, minHeight: shape.tab)
                    .background(on ? EditorStyle.bar : .clear, in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                    .frame(maxHeight: column ? .infinity : nil)
                }
                // It says why it does nothing.
                .accessibilityLabel(tr(title))
                .accessibilityValue(edited ? tr("Edited") : "")
                .accessibilityHint(off ? tr("Only for the whole photo") : "")
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("editor.tab.\(tab.rawValue)")
            }
        }
        .padding(.horizontal, column ? 0 : 10)
        .padding(.vertical, column ? 14 : 0)
    }
}

/** The controls around the photo: in once the gallery's have gone under the black, out before those come back. */
private struct Around: ViewModifier {
    let settled: Bool

    func body(content: Content) -> some View {
        content.opacity(settled ? 1 : 0)
            .animation(settled ? .easeOut(duration: 0.2).delay(0.14) : .easeOut(duration: 0.12), value: settled)
    }
}

/** The counter on the photo: small to look at, large enough for a finger. */
private struct CounterLook: ViewModifier {
    func body(content: Content) -> some View {
        content.foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/**
 * The value's ruler: ticks that follow the finger under a yellow pointer with the value on it. It holds the exact place the
 * finger turned it to, between two steps of the value, and lets the value go to the nearest step.
 */
struct EditRuler: View {
    /** Before the value in the bubble. */
    var name: String?
    let scale: any RulerScale
    let value: Float
    /** The value of the photo as it was shot. */
    let home: Float
    let range: ClosedRange<Float>
    let enabled: Bool
    let begin: () -> Void
    let move: (Float) -> Void
    let end: () -> Void
    let reset: () -> Void
    /** A thin line under the ticks in the colours of their values. */
    var strip: ((Float) -> Color?)?

    @State private var from: Float?
    @State private var at: Float?
    /** Resets itself when a drag ends or is cancelled (a system gesture), which `onEnded` doesn't hear of. */
    @GestureState private var held = false

    private static let line: CGFloat = 38
    /** A small screen's ruler has no room for the numbers. */
    @Environment(\.editorRuler) private var height

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                let middle = size.width / 2
                if let strip {
                    // In short pieces, each of the value that stands there; past the ruler's ends there is none.
                    let piece: CGFloat = 4, anywhere: ClosedRange<Float> = -100_000...100_000
                    let start: Float = at ?? value
                    let top: CGFloat = Self.line + 9
                    var x: CGFloat = 0
                    while x < size.width {
                        let travel: CGFloat = x + piece / 2 - middle
                        let v: Float = scale.dragged(from: start, travel: Float(travel), in: anywhere)
                        if range.contains(v), let color = strip(v) {
                            let bar = CGRect(x: x, y: top, width: piece + 0.5, height: 3)
                            context.fill(Path(bar), with: .color(color))
                        }
                        x += piece
                    }
                }
                for t in scale.ticks(at: at ?? value, reach: Float(middle) + 24, in: range) {
                    let x = middle + CGFloat(t.x)
                    let h: CGFloat = t.label != nil ? 16 : 8
                    context.fill(Path(CGRect(x: x - 0.75, y: Self.line - h / 2, width: 1.5, height: h)),
                                 with: .color(.white.opacity(t.label != nil ? 0.9 : 0.55)))
                    if height > 60, let label = t.label {
                        context.draw(Text(label).font(.system(size: 11).monospacedDigit()).foregroundColor(.white),
                                     at: CGPoint(x: x, y: Self.line + 22))
                    }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
            VStack(spacing: 0) {
                Text([name, scale.text(value, turning: from != nil)].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .frame(minWidth: 64)
                    .frame(height: 22)
                    .background(Capsule().fill(NoticeColors.lock))
                Rectangle().fill(NoticeColors.lock).frame(width: 2, height: 28)
            }
        }
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if enabled { reset() } }
        .gesture(
            DragGesture(minimumDistance: 2)
                .updating($held) { _, s, _ in s = true }
                .onChanged { drag in
                    guard enabled else { return }
                    if from == nil {
                        from = value
                        begin()
                    }
                    let to = scale.dragged(from: from ?? value, travel: Float(-drag.translation.width), in: range)
                    let was = at ?? value
                    at = to
                    // A tick in the finger where the photo is as it was shot, and at the ends.
                    if (was < home) != (to < home) || (to != was && (to == range.lowerBound || to == range.upperBound)) {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                    move(to)
                }
        )
        .onChange(of: held) { _, on in
            guard !on, from != nil else { return }
            from = nil
            at = nil
            end()
        }
        // Gone under the finger (the phone was turned): the drag must end all the same.
        .onDisappear {
            guard from != nil else { return }
            from = nil
            end()
        }
    }
}

/**
 * Fingers on the photo: hold = as shot, double tap = 100%, two-finger tap = histogram, pinch and drag = zoom and move.
 * UIKit's recognizers: SwiftUI has no two-finger tap.
 */
private struct PictureTouches: UIViewRepresentable {
    let zoomed: Bool
    /** Fingers across it don't bring the next photo: in Crop they are for the frame. */
    let still: Bool
    /** The curve's dropper is on: a tap picks the tone there. */
    let picking: Bool
    /** The white balance's or a colour's dropper is on: a finger held or moved picks too, with a loupe, and zooming takes two. */
    let white: Bool
    /** The Color Editor is open: a finger on the ring of the colour in hand takes it along. */
    let rings: Bool
    /** One finger paints, two move the photo. */
    let healing: Bool
    let model: PhotoEditorModel
    let scale: CGFloat
    /** A finger across the whole photo: how far, and how fast once it is let go. */
    let swipe: (CGFloat, CGFloat?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(model, scale) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let c = context.coordinator
        c.hold.addTarget(c, action: #selector(Coordinator.held))
        c.hold.minimumPressDuration = 0.25
        c.double.addTarget(c, action: #selector(Coordinator.doubleTapped))
        c.double.numberOfTapsRequired = 2
        c.dropper.addTarget(c, action: #selector(Coordinator.dropperMoved))
        // Long enough to tell it from the first finger of a pinch; a shorter touch is a tap.
        c.dropper.minimumPressDuration = 0.1
        c.dropper.allowableMovement = .greatestFiniteMagnitude
        let two = UITapGestureRecognizer(target: c, action: #selector(Coordinator.twoFingers))
        two.numberOfTouchesRequired = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch)), twist = UIRotationGestureRecognizer(target: c, action: #selector(Coordinator.twist))
        c.pan.addTarget(c, action: #selector(Coordinator.drag))
        c.across.addTarget(c, action: #selector(Coordinator.swipe))
        c.across.maximumNumberOfTouches = 1
        c.pick.addTarget(c, action: #selector(Coordinator.pickTone))
        for g in [c.hold, c.double, two, pinch, twist, c.pan, c.across, c.pick, c.dropper, c.retouch.paint] {
            g.delegate = c
            view.addGestureRecognizer(g)
        }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let c = context.coordinator
        c.onSwipe = swipe
        if c.pan.isEnabled != zoomed { c.pan.isEnabled = zoomed }
        let across = !zoomed && !still && !white
        if c.across.isEnabled != across { c.across.isEnabled = across }
        if c.pick.isEnabled != picking { c.pick.isEnabled = picking }
        if c.dropper.isEnabled != (white || rings) { c.dropper.isEnabled = white || rings }
        if c.double.isEnabled == white {
            c.hold.isEnabled = !white
            c.double.isEnabled = !white
        }
        if c.retouch.paint.isEnabled != healing { c.retouch.paint.isEnabled = healing }
        let fingers = healing || white ? 2 : 1
        if c.pan.minimumNumberOfTouches != fingers { c.pan.minimumNumberOfTouches = fingers }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let pan = UIPanGestureRecognizer()
        /** To the next photo; only while the whole one is shown. */
        let across = UIPanGestureRecognizer()
        var onSwipe: (CGFloat, CGFloat?) -> Void = { _, _ in }
        let pick = UITapGestureRecognizer()
        let hold = UILongPressGestureRecognizer()
        let double = UITapGestureRecognizer()
        let dropper = UILongPressGestureRecognizer()
        let retouch: RetouchTouches
        private let model: PhotoEditorModel
        private let scale: CGFloat

        init(_ model: PhotoEditorModel, _ scale: CGFloat) {
            self.model = model
            self.scale = scale
            retouch = RetouchTouches(model)
            super.init()
            // A finger that rested before it painted had brought the photo as shot.
            retouch.onStart = { [weak self] in
                guard let self, hold.state == .began || hold.state == .changed else { return }
                hold.isEnabled = false
                hold.isEnabled = true
                self.model.compare(false)
            }
        }

        private func at(_ g: UIGestureRecognizer) -> (Float, Float) {
            let p = g.location(in: g.view)
            return (Float(p.x * scale), Float(p.y * scale))
        }

        @objc func swipe(_ g: UIPanGestureRecognizer) {
            let x = g.translation(in: g.view).x
            switch g.state {
            case .changed: onSwipe(x, nil)
            case .ended: onSwipe(x, g.velocity(in: g.view).x)
            case .cancelled, .failed: onSwipe(0, 0)
            default: break
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard g === across else { return true }
            let v = across.velocity(in: g.view)
            return abs(v.x) > abs(v.y)
        }

        /** With the Color Editor's dropper off, its recognizer is for the ring alone, and the ring is for nothing else. */
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard model.color.isOpen, !model.color.picking else { return true }
            let p = touch.location(in: g.view)
            let onRing = model.colorRing.map { hypot(p.x - $0.x, p.y - $0.y) <= 22 } ?? false
            if g === dropper { return onRing }
            return !(onRing && (g === pan || g === hold || g === double || g === pick))
        }

        /** In Retouch a tap picks and two zoom: the first waits for the second. */
        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRequireFailureOf b: UIGestureRecognizer) -> Bool {
            a === pick && model.retouch.active && (b as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
        }

        @objc func held(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began: model.compare(true)
            case .ended, .cancelled, .failed: model.compare(false)
            default: break
            }
        }

        @objc func doubleTapped(_ g: UITapGestureRecognizer) {
            let p = at(g)
            model.toggleZoom(p.0, p.1)
        }

        @objc func pickTone(_ g: UITapGestureRecognizer) {
            let p = at(g)
            model.pickTone(p.0, p.1)
        }

        @objc func dropperMoved(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                let p = at(g)
                if model.color.isOpen { model.holdColor(p.0, p.1) } else { model.holdDropper(p.0, p.1) }
            case .ended: if model.color.isOpen { model.letGoOfColor() } else { model.letGoOfDropper() }
            case .cancelled, .failed: if model.color.isOpen { model.letGoOfColor(take: false) } else { model.letGoOfDropper(take: false) }
            default: break
            }
        }

        /** A second finger came: it was a zoom, not a pick. */
        private func dropDropper() {
            guard dropper.state == .began || dropper.state == .changed else { return }
            dropper.isEnabled = false
            dropper.isEnabled = true
        }

        @objc func twoFingers() { model.toggleHistogram() }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            if g.state == .began { dropDropper() }
            if turnsMask(g) { return g.scale = 1 }
            guard g.state == .changed, g.numberOfTouches > 1 else { return }
            let p = at(g)
            model.pinch(p.0, p.1, factor: Float(g.scale))
            g.scale = 1
        }

        /** Two fingers have the mask, whose values are open; elsewhere they zoom the photo. */
        private var hasMask = false

        @objc func twist(_ g: UIRotationGestureRecognizer) { _ = turnsMask(g) }

        private func turnsMask(_ g: UIGestureRecognizer) -> Bool {
            func finger(_ i: Int) -> SIMD2<Double> {
                let p = g.location(ofTouch: i, in: g.view)
                return SIMD2(p.x * scale, p.y * scale)
            }
            switch g.state {
            case .began where !hasMask && g.numberOfTouches > 1: hasMask = model.layers.touch(finger(0), finger(1))
            case .changed where hasMask && g.numberOfTouches > 1: model.layers.drag(finger(0), finger(1))
            case .ended, .cancelled, .failed:
                guard hasMask else { return false }
                hasMask = false
                model.layers.lift()
                return true
            default: break
            }
            return hasMask
        }

        @objc func drag(_ g: UIPanGestureRecognizer) {
            if g.state == .began { dropDropper() }
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            guard !hasMask else { return }
            model.pan(Float(t.x * scale), Float(t.y * scale))
        }

        private func zooms(_ g: UIGestureRecognizer) -> Bool { g is UIPinchGestureRecognizer || g is UIRotationGestureRecognizer || g is UIPanGestureRecognizer || g === dropper }

        func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            if [a, b].contains(hold), [a, b].contains(retouch.paint) { return true }
            return a !== across && b !== across && a.view === b.view && zooms(a) && zooms(b)
        }
    }
}
