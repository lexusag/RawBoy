import RawBoyEngine
import SwiftUI

/** Colours of the local edits' controls (design page 40). */
private enum LayerStyle {
    static let panel = Color(red: 0x12 / 255, green: 0x12 / 255, blue: 0x13 / 255)
    static let row = Color(red: 0x1C / 255, green: 0x1C / 255, blue: 0x1D / 255)
    static let marked = Color(red: 0x33 / 255, green: 0x33 / 255, blue: 0x34 / 255)
    static let button = Color(red: 0x2A / 255, green: 0x2A / 255, blue: 0x2C / 255)
    static let on = Color(red: 0xD1 / 255, green: 0xD1 / 255, blue: 0xD1 / 255)
}

/** Left of the ruler in every tab: the local edits. Yellow while one of them is being edited. */
struct LayersButton: View {
    @ObservedObject var layers: LayerEditor

    var body: some View {
        let on = !layers.onPhoto
        Button(action: layers.tapButton) {
            Image(systemName: "square.3.layers.3d").font(.system(size: 15, weight: .medium))
                .foregroundStyle(on ? .black : .white)
                .frame(width: 36, height: 36)
                .background(on ? NoticeColors.lock : LayerStyle.button, in: Circle())
                .overlay(alignment: .topTrailing) {
                    // How many there are, which nothing else says while the whole photo is edited.
                    if !on, !layers.layers.isEmpty {
                        Text("\(layers.layers.count)").font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(NoticeColors.lock, in: Capsule())
                            .offset(x: 5, y: -4)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("Local edits"))
        .accessibilityValue("\(layers.layers.count)")
        .accessibilityIdentifier("editor.layers")
    }
}

// MARK: - Panels

/** What a panel stands on: over the photo's lower part, down to the tabs. */
struct PanelBox<Bar: View, Content: View>: View {
    let title: String
    /** After the title: how many there are. */
    var note: String?
    let height: CGFloat
    /** It ends above the ruler, not at the tabs. */
    var floats = false
    @ViewBuilder let bar: Bar
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                    .accessibilityAddTraits(.isHeader)
                if let note {
                    Text(note).font(.system(size: 13).monospacedDigit()).foregroundStyle(.white.opacity(0.72)).lineLimit(1).padding(.leading, 8)
                }
                Spacer(minLength: 8)
                bar
            }
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .frame(height: 48)
            content.clipped()
        }
        .frame(height: height, alignment: .top)
        .foregroundStyle(.white)
        .background(LayerStyle.panel, in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: floats ? 14 : 0, bottomTrailingRadius: floats ? 14 : 0, topTrailingRadius: 14))
    }
}

struct PanelButton: View {
    let icon: String
    let label: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/** What to change? The kinds of local edits by what they are for, and a face found in the photo. */
struct AddLayerPanel: View {
    @ObservedObject var layers: LayerEditor
    /** The room under the photo without the tabs: a panel is never lower. */
    let least: CGFloat
    let most: CGFloat

    private static let count = CGFloat(LayerWay.allCases.count + 1)
    private var height: CGFloat { min(max(48 + 58 * Self.count + 8, least), most) }
    /** A phone on its side has room for all the kinds only without their hints. */
    private var row: CGFloat { min(max((height - 52) / Self.count - 1, 40), 57) }

    var body: some View {
        PanelBox(title: tr("What to change?"), note: tr("%s of %s", "\(layers.layers.count)", "\(Masks.maxLayers)"), height: height) {
            PanelButton(icon: "xmark", label: tr("Close"), id: "editor.layers.close") { layers.open(nil) }
        } content: {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(LayerWay.allCases, id: \.self) { w in
                        way(w.rawValue, w.icon, w.title, w.hint) { layers.add(w) }
                        Divider().overlay(.white.opacity(0.12)).padding(.leading, 64)
                    }
                    way("face", "face.dashed", "A face", "A soft circle around the face", action: layers.addFace)
                        .overlay(alignment: .trailing) { if layers.findingFace { ProgressView().tint(.white).padding(.trailing, 20) } }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func way(_ id: String, _ icon: String, _ title: String, _ hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 18)).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr(title)).font(.system(size: 15, weight: .semibold))
                    if row > 50 { Text(tr(hint)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)) }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .frame(height: row)
            .contentShape(Rectangle())
        }
        .disabled(layers.isFull)
        .opacity(layers.isFull ? 0.4 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("editor.layers.add.\(id)")
    }
}

/** The local edits, the newest on top, and the whole photo under them all, always in sight. A tap edits one, hold and drag moves it in the list. */
struct LayersPanel: View {
    @ObservedObject var layers: LayerEditor
    @ObservedObject var model: PhotoEditorModel
    let least: CGFloat
    let most: CGFloat
    @State private var renaming: MaskLayer?
    @State private var name = ""

    private static let row: CGFloat = 54
    /** Beside the photo, on a phone on its side: the panel is narrow. */
    @Environment(\.editorWide) private var tight

    var body: some View {
        let count = layers.layers.count
        PanelBox(title: tr("Local edits"), note: tr("%s of %s", "\(count)", "\(Masks.maxLayers)"), height: min(max(48 + Self.row * CGFloat(count == 0 ? 3 : min(count, 6) + 1) + 8, least), most)) {
            PanelButton(icon: "plus", label: tr("Add a local edit"), id: "editor.layers.new") { layers.open(.add) }
            PanelButton(icon: "xmark", label: tr("Close"), id: "editor.layers.close") { layers.open(nil) }
        } content: {
            VStack(spacing: 0) {
                if count > 0 {
                    List {
                        ForEach(layers.layers.reversed(), id: \.id) { l in
                            row(l)
                                .listRowInsets(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                        }
                        .onMove(perform: layers.reorder)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .environment(\.defaultMinListRowHeight, Self.row)
                    .frame(maxHeight: Self.row * CGFloat(count))
                } else {
                    VStack(spacing: 4) {
                        Text(tr("No local edits yet")).font(.system(size: 15, weight: .semibold))
                        Text(tr("Tap + to change only a part of the photo: the sky, a face, a spot.")).font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, tight ? 16 : 44)
                    .frame(maxHeight: .infinity)
                }
                photo.padding(.horizontal, 12).padding(.vertical, 3)
                if count > 0 { Spacer(minLength: 0) }
            }
        }
        .alert(tr("Rename local edit"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(tr("Name"), text: $name)
            Button(tr("Save")) { if let renaming { layers.rename(renaming.id, name) } }
            Button(tr("Cancel"), role: .cancel) {}
        }
    }

    private var photo: some View {
        line(on: layers.onPhoto) {
            Color.clear.frame(width: tight ? 40 : 48, height: 1)
            pick("editor.layers.photo", on: layers.onPhoto, layers.leave) {
                Color.clear.frame(width: tight ? 24 : 36, height: 1)
                word(tr("Whole photo"), on: layers.onPhoto)
                Spacer(minLength: 4)
            }
        }
    }

    private func row(_ l: MaskLayer) -> some View {
        let on = l.id == layers.layer?.id
        return line(on: on) {
            eye(l.enabled, tr("Show"), "editor.layers.eye") { layers.toggle(l.id) }
            pick("editor.layers.row", on: on, { layers.edit(l.id) }) {
                Image(systemName: LayerKind.icon(l, model.maskPlace)).font(.system(size: 16))
                    .frame(width: tight ? 24 : 36, height: 36)
                    .background { if !tight { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.35)) } }
                word(l.name, on: on)
                Spacer(minLength: 4)
                if layers.unchecked.contains(l.id) {
                    Text(tr("Check")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.black).lineLimit(1)
                        .padding(.horizontal, 8).frame(height: 20).background(NoticeColors.lock, in: Capsule())
                }
                Text(MaskDial.strength.text(l.opacity)).font(.system(size: 13).monospacedDigit())
            }
            .opacity(l.enabled ? 1 : 0.55)
            Menu {
                Button { layers.edit(l.id, mask: true) } label: { Label(tr("Edit mask"), systemImage: "circle.dashed") }
                    .accessibilityIdentifier("editor.layers.editMask")
                Button { layers.invert(l.id) } label: { Label(tr("Invert mask"), systemImage: "circle.righthalf.filled.inverse") }
                Button { name = l.name; renaming = l } label: { Label(tr("Rename"), systemImage: "pencil") }
                Button { layers.duplicate(l.id) } label: { Label(tr("Duplicate"), systemImage: "plus.square.on.square") }
                Button { model.copy(layer: l) } label: { Label(tr("Copy"), systemImage: "doc.on.doc") }
                Button { layers.resetAdjustments(l.id) } label: { Label(tr("Reset adjustments"), systemImage: "arrow.counterclockwise") }
                    .disabled(l.adjust.isZero)
                Button(role: .destructive) { layers.delete(l.id) } label: { Label(tr("Delete"), systemImage: "trash") }
            } label: { dots }
            .accessibilityLabel(tr("More"))
            .accessibilityIdentifier("editor.layers.more")
        }
    }

    private func line(on: Bool, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0) { content() }
            .frame(height: 48)
            .background(LayerStyle.row, in: RoundedRectangle(cornerRadius: 10))
            .overlay { if on { RoundedRectangle(cornerRadius: 10).strokeBorder(NoticeColors.lock, lineWidth: 2).allowsHitTesting(false) } }
            // Each button of a row by itself: a List would press them all.
            .buttonStyle(.borderless)
            .tint(.white)
            .foregroundStyle(.white)
    }

    private func pick(_ id: String, on: Bool, _ action: @escaping () -> Void, @ViewBuilder _ content: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: tight ? 8 : 12) { content() }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(id)
    }

    private func eye(_ on: Bool, _ label: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: on ? "eye" : "eye.slash").font(.system(size: 15))
                .frame(width: tight ? 40 : 48, height: 48).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(tr(on ? "On" : "Off"))
        .accessibilityIdentifier(id)
    }

    private func word(_ text: String, on: Bool) -> some View {
        Text(text).font(.system(size: 15, weight: on ? .semibold : .regular)).foregroundStyle(on ? NoticeColors.lock : .white).lineLimit(1).minimumScaleFactor(0.75)
    }

    private var dots: some View {
        Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).frame(width: 48, height: 48).contentShape(Rectangle())
    }
}

// MARK: - After a paste

/** What came with a paste and what can still be done about it: other parts, moving the local edits, and the exposure evened out with the series. */
struct PastedCard: View {
    let title: String
    let text: String?
    /** nil: there is nothing to choose from. */
    let choose: (() -> Void)?
    let move: (() -> Void)?
    /** Whether the photo has its match now, and the switch; nil: there is none. */
    let match: (on: Bool, set: (Bool) -> Void)?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if let text { Text(text).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8)).monospacedDigit() }
                }
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.top, 11)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                CardClose(id: "editor.pasted.close", close: close).padding(.trailing, -10)
            }
            // All three don't fit in one row of a small phone.
            if move != nil, let match { evened(match.on, match.set, wide: true).frame(height: 38) }
            if choose != nil || move != nil || match != nil {
                HStack(spacing: 16) {
                    if let choose { button(tr("Choose parts"), "editor.pasted.parts", choose) }
                    Spacer(minLength: 0)
                    if let move { button(tr("Move"), "editor.layers.move", move) }
                    if move == nil, let match { evened(match.on, match.set) }
                }
                .frame(height: 44)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.bottom, choose == nil && move == nil && match == nil ? 11 : 0)
        .background(NoticeColors.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func evened(_ on: Bool, _ set: @escaping (Bool) -> Void, wide: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(tr("Match exposure")).font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.7).accessibilityHidden(true)
            if wide { Spacer(minLength: 0) }
            Toggle(tr("Match exposure"), isOn: Binding(get: { on }, set: set)).labelsHidden().tint(NoticeColors.lock)
                .accessibilityIdentifier("editor.match")
        }
    }

    private func button(_ title: String, _ id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(NoticeColors.lock)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier(id)
    }
}

/** In place of the values while all the masks are moved. The layers' button stays where it was: it ends the moving too. */
struct MoveMasksControls: View {
    @ObservedObject var layers: LayerEditor
    /** The masks are the model's. */
    @ObservedObject var model: PhotoEditorModel
    @Environment(\.editorWide) private var wide
    @Environment(\.editorNames) private var names
    @Environment(\.editorRuler) private var ruler

    /** Too low for the button under the two others: they stand beside it. */
    private var low: Bool { !wide && names < 70 }

    var body: some View {
        words
            .padding(.leading, low ? 64 : 24)
            .padding(.trailing, 24)
            .padding(.top, wide ? 0 : 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: wide ? .center : .top)
            .overlay(alignment: .bottomLeading) {
                LayersButton(layers: layers).frame(width: wide ? 44 : 60).padding(.bottom, wide ? 14 : (ruler - 44) / 2)
            }
            .foregroundStyle(.white)
    }

    private var words: some View {
        VStack(spacing: 10) {
            VStack(spacing: 4) {
                Text(tr("Move local edits")).font(.system(size: 17, weight: .semibold))
                Text(tr("Pinch to resize, twist to rotate")).font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
            }
            .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                button(tr("Reset place"), "reset", dark: true, action: layers.resetPlace)
                    .disabled(!layers.isMoved)
                    .opacity(layers.isMoved ? 1 : 0.4)
                button(tr("Done"), "done", dark: false, action: layers.doneMoving)
            }
        }
    }

    private func button(_ title: String, _ id: String, dark: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(dark ? .white : .black)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(dark ? LayerStyle.button : LayerStyle.on, in: Capsule())
        }
        .accessibilityIdentifier("editor.move.\(id)")
    }
}
