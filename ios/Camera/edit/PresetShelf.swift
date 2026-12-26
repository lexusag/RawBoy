import Foundation
import RawBoyEngine
import UIKit

/** The user's presets, for the editor and the gallery. Read from disk when first asked for. */
@MainActor
final class PresetShelf: ObservableObject {
    /** The newest first. */
    @Published private(set) var presets: [EditPreset]
    private let store: EditPresetStore
    private var pictures: [String: UIImage] = [:]

    init(dir: URL) {
        store = EditPresetStore(dir: dir)
        presets = store.presets
    }

    /** The photo a preset was saved from, small. */
    func picture(_ preset: EditPreset) -> UIImage? {
        if let picture = pictures[preset.id] { return picture }
        let picture = UIImage(contentsOfFile: store.pictureURL(preset.id).path)
        pictures[preset.id] = picture
        return picture
    }

    /** What a new preset is called until it gets a name. */
    var freeName: String { EditPreset.freeName({ tr("Preset %s", $0) }, taken: presets) }

    func save(_ preset: EditPreset, picture: Data? = nil) throws {
        try store.save(preset, picture: picture)
        pictures[preset.id] = nil
        presets = store.presets
    }

    func rename(_ preset: EditPreset, _ name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != preset.name else { return }
        var p = preset
        p.name = name
        try save(p)
    }

    /** The result puts it back. */
    func remove(_ preset: EditPreset) -> () -> Void {
        let undo = store.remove(preset)
        pictures[preset.id] = nil
        presets = store.presets
        return { [weak self] in
            undo()
            guard let self else { return }
            presets = store.presets
        }
    }
}

extension PhotoEditorModel {
    /** The preset the photo has: putting it on would change nothing. The one tapped last comes first of several alike. */
    func presetOn(_ presets: [EditPreset]) -> String? {
        guard let photo, isEdited else { return nil }
        let fits = presets.filter { photo.isOn($0.edits, params, raw: raw) }
        return (fits.first { $0.id == pickedPreset } ?? fits.first)?.id
    }

    /** One step of undo, whatever is in the preset. */
    func put(_ preset: EditPreset) {
        guard let photo else { return }
        endDrag()
        pickedPreset = preset.id
        let edits = preset.edits, key = photo.key
        Task {
            await Task.detached(priority: .userInitiated) { edits.warm(photo.looks) }.value
            // Gone on to another photo, or another preset tapped, meanwhile.
            guard self.photo?.key == key, pickedPreset == preset.id, !dragging else { return }
            let result = photo.pasted(edits, on: params, raw: raw)
            apply(result.params)
            if result.whiteSkipped { notices.post(Notice(tr("Applied without the white balance: a JPEG keeps its own"), key: "copied")) }
        }
    }

    /** Saves [parts] of the photo's edits as a preset, with a small picture of it. */
    func savePreset(_ name: String, _ parts: Set<EditPart>) {
        guard let photo, !parts.isEmpty else { return }
        endDrag()
        let shelf = presetShelf, p = params
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var edits = CopiedEdits.forPreset(p, shot: photo.looks.base(p.lookPick), look: photo.looks.look(of: p)?.text, raw: raw, parts: parts)
        if parts.contains(.finish) { edits.extras = CopiedExtras(p, shot: photo.shot) }
        var preset = EditPreset(name: name.isEmpty ? shelf.freeName : name, edits: edits)
        Task {
            let image = await small(p)
            let picture = await Task.detached(priority: .userInitiated) { image.flatMap(Self.square) }.value
            do {
                // Named meanwhile by another save.
                if name.isEmpty { preset.name = shelf.freeName }
                try shelf.save(preset, picture: picture)
                pickedPreset = preset.id
                notices.post(Notice(tr("Preset saved"), key: "preset"))
            } catch {
                notices.post(Notice(tr("Couldn't save the preset. Free up some space on the phone."), level: .critical, key: "preset"))
            }
        }
    }

    func rename(_ preset: EditPreset, _ name: String) {
        do { try presetShelf.rename(preset, name) } catch {
            notices.post(Notice(tr("Couldn't save the preset. Free up some space on the phone."), level: .critical, key: "preset"))
        }
    }

    func delete(_ preset: EditPreset) {
        let undo = presetShelf.remove(preset)
        notices.post(Notice(tr("Preset deleted"), key: "preset", action: NoticeAction(tr("Undo")) { [weak self] in
            undo()
            self?.notices.clear(key: "preset")
        }))
    }

    /** The middle of [image] for a card, 64 points at 3x. */
    private nonisolated static func square(_ image: CGImage) -> Data? {
        let side = min(image.width, image.height)
        guard let middle = image.cropping(to: CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 192, height: 192)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            UIImage(cgImage: middle).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
