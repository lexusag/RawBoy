import Foundation

/** Edits saved under a name, to go on any photo. */
struct EditPreset: Identifiable, Equatable {
    static let format = "rawboy-camera-preset"

    let id: String
    var name: String
    let date: Date
    let edits: CopiedEdits
    /** The develop's functions when it was saved (CaptureRecipe.functions): one that later renders differently can tell. */
    var functions: [String: Int]

    init(id: String = UUID().uuidString, name: String, date: Date = Date(), edits: CopiedEdits) {
        self.id = id
        self.name = name
        self.date = date
        self.edits = edits
        functions = CaptureRecipe.functions(withLab: edits.hasLab, withColors: edits.hasColors)
    }

    func json() throws -> Data {
        try JSONSerialization.data(withJSONObject: ["format": Self.format, "version": 1, "id": id, "name": name,
                                                    "date": date.timeIntervalSince1970, "functions": functions, "edits": edits.toJson()],
                                   options: [.sortedKeys])
    }

    static func parse(_ data: Data) -> EditPreset? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["format"] as? String == format,
              let id = o["id"] as? String, let name = o["name"] as? String, let edits = CopiedEdits.parse(o["edits"]) else { return nil }
        var p = EditPreset(id: id, name: name, date: Date(timeIntervalSince1970: (o["date"] as? NSNumber)?.doubleValue ?? 0), edits: edits)
        p.functions = o["functions"] as? [String: Int] ?? [:]
        return p
    }

    /** "Preset 3": the first number no preset has yet. [word] is "Preset %s" in the app's language. */
    static func freeName(_ word: (String) -> String, taken: [EditPreset]) -> String {
        let names = Set(taken.map(\.name))
        return (1...taken.count + 1).map { word("\($0)") }.first { !names.contains($0) } ?? word("\(taken.count + 1)")
    }
}

/**
 * The presets on disk: a small JSON each and a little picture of the photo it was saved from. Pictures are made once, when a
 * preset is saved: showing the open photo with every preset would develop it over and over. Not thread-safe.
 */
final class EditPresetStore {
    private let dir: URL
    /** The newest first. */
    private(set) var presets: [EditPreset]

    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        presets = files.filter { $0.pathExtension == "json" }.compactMap { (try? Data(contentsOf: $0)).flatMap(EditPreset.parse) }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /** A new preset, or a changed one in its place. */
    func save(_ preset: EditPreset, picture: Data? = nil) throws {
        try preset.json().write(to: file(preset.id, "json"), options: .atomic)
        if let picture { try? picture.write(to: file(preset.id, "jpg"), options: .atomic) }
        if let i = presets.firstIndex(where: { $0.id == preset.id }) { presets[i] = preset } else { presets.insert(preset, at: 0) }
    }

    /** The result puts it back. */
    func remove(_ preset: EditPreset) -> () -> Void {
        let at = presets.firstIndex { $0.id == preset.id }
        let picture = try? Data(contentsOf: pictureURL(preset.id))
        for e in ["json", "jpg"] { try? FileManager.default.removeItem(at: file(preset.id, e)) }
        presets.removeAll { $0.id == preset.id }
        return { [self] in
            guard let at, !presets.contains(where: { $0.id == preset.id }), (try? save(preset, picture: picture)) != nil else { return }
            presets.removeAll { $0.id == preset.id }
            presets.insert(preset, at: min(at, presets.count))
        }
    }

    func pictureURL(_ id: String) -> URL { file(id, "jpg") }

    /** Ids are ours (a UUID), but a file from elsewhere mustn't lead out of the folder. */
    private func file(_ id: String, _ ext: String) -> URL {
        dir.appendingPathComponent(id.filter { $0.isLetter || $0.isNumber || $0 == "-" } + "." + ext)
    }
}
