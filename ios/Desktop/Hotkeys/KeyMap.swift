import Foundation

/** Which keys each command has: those from the start, with the user's [changes] over them. Immutable. Port of the web's `hotkeys/KeyMap.ts`. */
struct KeyMap: Equatable, Sendable {
    /** What a key does now. */
    enum Decision: Equatable {
        /** As always. */
        case pass
        /** Nothing: its command has other keys. */
        case block
        /** What these keys did from the start. */
        case press(Chord, HotkeyCommand)
        /** A command that had no keys. */
        case run(HotkeyCommand)
    }

    /** Why a command can't have a key. */
    enum Refusal: Equatable { case reserved, needsModifier }

    let commands: [HotkeyCommand]
    /** By id, as written; also those of commands this version doesn't know, which are kept. */
    let changes: [String: [String]]

    init(commands: [HotkeyCommand] = HotkeyCommand.all, changes: [String: [String]] = [:]) {
        self.commands = commands
        self.changes = changes.filter { id, keys in
            guard let command = commands.first(where: { $0.id == id }) else { return true }
            return Set(command.keys.map(\.text)) != Set(keys)
        }
    }

    /** [json] as [json] wrote it; the keys from the start if it isn't that. */
    init(commands: [HotkeyCommand] = HotkeyCommand.all, json: String?) {
        let object = json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
        let keys = object?["keys"] as? [String: Any] ?? [:]
        self.init(commands: commands, changes: keys.compactMapValues { $0 as? [String] })
    }

    var json: String {
        let object: [String: Any] = ["version": 1, "keys": changes]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func command(_ id: String) -> HotkeyCommand? { commands.first { $0.id == id } }

    func keys(_ id: String) -> [Chord] {
        if let changed = changes[id] { return changed.compactMap(Chord.init(text:)) }
        return command(id)?.keys ?? []
    }

    func isChanged(_ id: String) -> Bool { changes[id] != nil }

    /** The commands with other keys than from the start, in the list's order. */
    var changed: [HotkeyCommand] { changes.isEmpty ? [] : commands.filter { isChanged($0.id) } }

    /** Esc and Return close what is open everywhere; macOS keeps the others. */
    private static let reserved: Set<String> = [
        "Escape", "Enter", "Mod+q", "Mod+w", "Mod+h", "Mod+m", "Mod+,", "Mod+Alt+h", "Mod+Tab", "Mod+Shift+Tab", "Mod+Space", "Mod+`", "Mod+Alt+Escape",
    ]

    func refusal(_ id: String, _ chord: Chord) -> Refusal? {
        if Self.reserved.contains(chord.text) { return .reserved }
        // Auto, Browse and Pack have plain keys of their own, which one that works everywhere would take.
        let plain = chord.modifiers.subtracting([.shift]).isEmpty && !chord.isFunctionKey
        return plain && command(id)?.scope == .app ? .needsModifier : nil
    }

    /** The other commands that [chord] stands for where [id] works too. */
    func conflicts(_ id: String, _ chord: Chord) -> [HotkeyCommand] {
        guard let scope = command(id)?.scope else { return [] }
        return commands.filter { $0.id != id && $0.scope.overlaps(scope) && keys($0.id).contains(chord) }
    }

    /** With [chord] for [id] too, taken from whatever had it there. */
    func adding(_ id: String, _ chord: Chord) -> KeyMap {
        taking(id, [chord]).with(id, keys(id).filter { $0 != chord } + [chord])
    }

    func removing(_ id: String, _ chord: Chord) -> KeyMap { with(id, keys(id).filter { $0 != chord }) }

    /** With [id]'s keys from the start, taken back from whatever got them meanwhile. */
    func resetting(_ id: String) -> KeyMap {
        let keys = command(id)?.keys ?? []
        return taking(id, keys).with(id, keys)
    }

    /** Every command with its keys from the start. What belongs to commands of other versions stays. */
    func reset() -> KeyMap { KeyMap(commands: commands, changes: changes.filter { command($0.key) == nil }) }

    private func taking(_ id: String, _ chords: [Chord]) -> KeyMap {
        chords.reduce(self) { map, chord in map.conflicts(id, chord).reduce(map) { $0.removing($1.id, chord) } }
    }

    private func with(_ id: String, _ keys: [Chord]) -> KeyMap {
        var next = changes
        next[id] = keys.map(\.text)
        return KeyMap(commands: commands, changes: next)
    }

    /** The command [chord] is for in [scopes], the innermost first. */
    func find(_ chord: Chord, in scopes: [HotkeyScope], fromTheStart: Bool = false) -> HotkeyCommand? {
        for scope in scopes {
            if let found = commands.first(where: { $0.scope == scope && (fromTheStart ? $0.keys : keys($0.id)).contains(chord) }) { return found }
        }
        return nil
    }

    /**
     * The handlers know only the keys from the start, so a command's other key is turned into one of those. That one may mean something else here
     * (To Auto's E is Masks' eraser): then the command isn't for here, whatever its key.
     */
    func decide(_ chord: Chord, in scopes: [HotkeyScope]) -> Decision {
        let before = find(chord, in: scopes, fromTheStart: true)
        guard let now = find(chord, in: scopes) else { return before == nil ? .pass : .block }
        if now == before { return .pass }
        if now.keys.isEmpty { return .run(now) }
        guard let first = now.keys.first(where: { find($0, in: scopes, fromTheStart: true) == now }) else { return .block }
        return .press(first, now)
    }
}
