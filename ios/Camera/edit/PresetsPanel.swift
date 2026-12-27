import RawBoyEngine
import SwiftUI

/** The user's presets over the controls, after "Save new", from the menu. A tap puts one on, holding it renames or deletes. */
struct PresetsPanel: View {
    @ObservedObject var model: PhotoEditorModel
    @ObservedObject private var shelf: PresetShelf
    @State private var renaming: EditPreset?
    @State private var deleting: EditPreset?
    @State private var name = ""
    private let height: CGFloat
    @Environment(\.editorWide) private var wide

    init(model: PhotoEditorModel, height: CGFloat) {
        self.model = model
        self.height = height
        shelf = model.presetShelf
    }

    var body: some View {
        let on = model.presetOn(shelf.presets)
        PanelBox(title: tr("Presets"), height: height, floats: true) {
            PanelButton(icon: "xmark", label: tr("Close"), id: "presets.close") { model.layers.open(nil) }
        } content: {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    Group {
                        if wide {
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 8) { cards(on) }
                            }
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 12) { cards(on) }.padding(.horizontal, 16)
                            }
                            .frame(height: 88)
                        }
                    }
                    .onAppear { if let on { scroll.scrollTo(on, anchor: .center) } }
                }
            }
            .frame(maxHeight: .infinity, alignment: wide ? .top : .center)
            // Close is always there.
            .disabled(model.photo == nil)
        }
        .buttonStyle(.plain)
        .alert(tr("Rename preset"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { preset in
            TextField(tr("Name"), text: $name)
            Button(tr("Save")) { model.rename(preset, name) }
            Button(tr("Cancel"), role: .cancel) {}
        }
        // Asked first: the notice with Undo is soon gone.
        .alert(tr("Delete preset “%s”?", deleting?.name ?? ""), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { preset in
            Button(tr("Delete"), role: .destructive) { model.delete(preset) }
            Button(tr("Cancel"), role: .cancel) {}
        }
    }

    /** What the panel needs held upright. */
    static let height: CGFloat = 48 + 88 + 16

    @ViewBuilder private func cards(_ on: String?) -> some View {
        Button { model.savingPreset = true } label: {
            card(tr("Save new"), on: false) {
                Image(systemName: "plus").font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 64, height: 64)
                    .background(Color(white: 0.17))
            }
        }
        .accessibilityIdentifier("presets.new")
        ForEach(shelf.presets) { preset in
            Button { model.put(preset) } label: {
                card(preset.name, on: preset.id == on) { picture(preset) }
            }
            .contextMenu {
                Button {
                    name = preset.name
                    renaming = preset
                } label: { Label(tr("Rename"), systemImage: "pencil") }
                    .accessibilityIdentifier("presets.rename")
                Button(role: .destructive) { deleting = preset } label: { Label(tr("Delete preset"), systemImage: "trash") }
                    .accessibilityIdentifier("presets.delete")
            }
            .accessibilityAddTraits(preset.id == on ? .isSelected : [])
            .accessibilityIdentifier("presets.card")
            .id(preset.id)
        }
        if shelf.presets.isEmpty, !wide {
            Text(tr("Save the edits of a photo to put them on others with one tap."))
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.72))
                .frame(width: 220, height: 64, alignment: .leading)
        }
    }

    private func card(_ title: String, on: Bool, @ViewBuilder _ picture: () -> some View) -> some View {
        VStack(spacing: 4) {
            picture()
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay { if on { RoundedRectangle(cornerRadius: 8).strokeBorder(NoticeColors.lock, lineWidth: 2.5) } }
            Text(title).font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? NoticeColors.lock : .white.opacity(0.8))
                .lineLimit(1)
                .frame(width: 72, height: 16)
        }
        .frame(width: 64)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func picture(_ preset: EditPreset) -> some View {
        if let image = shelf.picture(preset) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 64, height: 64)
        } else {
            Image(systemName: "slider.horizontal.3").foregroundStyle(.white.opacity(0.72))
                .frame(width: 64, height: 64)
                .background(Color(white: 0.25))
        }
    }
}

/** What goes into a new preset, and its name. */
struct SavePresetSheet: View {
    let suggested: String
    let onSave: (String, Set<EditPart>) -> Void
    @State private var name = ""
    @State private var parts = Set(EditPart.allCases.filter { $0.inPresets && $0.inNewPreset })
    @FocusState private var typing: Bool

    private static let all = EditPart.allCases.filter(\.inPresets)

    var body: some View {
        VStack(spacing: 16) {
            Text(tr("Save preset")).font(.system(size: 17, weight: .semibold)).padding(.top, 28)
            HStack(spacing: 16) {
                Text(tr("Name")).foregroundStyle(.white.opacity(0.72))
                TextField(suggested, text: $name)
                    .focused($typing)
                    .submitLabel(.done)
                    .accessibilityLabel(tr("Name"))
                    .accessibilityIdentifier("preset.name")
            }
            .font(.system(size: 17))
            .padding(.horizontal, 20)
            .frame(height: 52)
            .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .onTapGesture { typing = true }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Self.all, id: \.self) { part in
                        let on = parts.contains(part)
                        Button { parts.formSymmetricDifference([part]) } label: {
                            HStack {
                                Text(part.name).font(.system(size: 17))
                                Spacer()
                                Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(NoticeColors.lock).opacity(on ? 1 : 0)
                            }
                            .padding(.horizontal, 20)
                            .frame(height: 52)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("preset.\(part.rawValue)")
                        if part != Self.all.last { Divider().overlay(.white.opacity(0.12)).padding(.horizontal, 20) }
                    }
                }
                .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
            }
            .scrollBounceBehavior(.basedOnSize)
            Button { onSave(name, parts) } label: {
                Text(tr("Save preset"))
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color(red: 0.1, green: 0.07, blue: 0.02))
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(NoticeColors.lock, in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(parts.isEmpty)
            .opacity(parts.isEmpty ? 0.4 : 1)
            .accessibilityIdentifier("preset.save")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .modifier(SheetClose())
        .presentationDetents([.height(CGFloat(236 + Self.all.count * 53))])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(white: 0.11))
        .preferredColorScheme(.dark)
    }
}
