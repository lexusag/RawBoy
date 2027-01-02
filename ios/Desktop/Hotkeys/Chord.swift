import Foundation

/**
 * A key combination, written as in the web's `hotkeys/chord.ts`: modifiers in the order Mod (⌘), Ctrl (⌃), Alt (⌥), Shift, then the key
 * ("Mod+Shift+z", "[", "ArrowLeft", "Space"). Keys are positions on an ANSI keyboard, so they work on any layout.
 */
struct Chord: Hashable, Sendable {
    enum Modifier: String, CaseIterable, Sendable {
        case command = "Mod", control = "Ctrl", option = "Alt", shift = "Shift"
    }

    let modifiers: Set<Modifier>
    let key: String

    init(_ key: String, _ modifiers: Set<Modifier> = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /** nil when [text] names no key of a keyboard. */
    init?(text: String) {
        var parts = text.components(separatedBy: "+")
        guard let key = parts.popLast(), Self.codes[key] != nil else { return nil }
        let modifiers = parts.compactMap(Modifier.init(rawValue:))
        guard modifiers.count == parts.count else { return nil }
        self.init(key, Set(modifiers))
    }

    /** The key at [keyCode] (Carbon's kVK_*); nil for keys without a name here. */
    init?(keyCode: UInt16, modifiers: Set<Modifier>) {
        guard let key = Self.names[keyCode] else { return nil }
        self.init(key, modifiers)
    }

    var text: String { (Modifier.allCases.filter(modifiers.contains).map(\.rawValue) + [key]).joined(separator: "+") }

    var keyCode: UInt16? { Self.codes[key] }

    /** "⌥⌘V", in the order of macOS's menus. */
    var label: String {
        let order: [(Modifier, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return order.filter { modifiers.contains($0.0) }.map(\.1).joined() + (Self.labels[key] ?? key.uppercased())
    }

    var isFunctionKey: Bool { key.count > 1 && key.hasPrefix("F") }

    private static let labels = [
        "ArrowLeft": "←", "ArrowRight": "→", "ArrowUp": "↑", "ArrowDown": "↓", "Backspace": "⌫", "Delete": "⌦", "Enter": "↩", "Escape": "Esc",
        "Space": "Space", "Tab": "Tab", "Home": "Home", "End": "End", "PageUp": "Page Up", "PageDown": "Page Down",
    ]

    private static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
        "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47, "`": 50,
        "Enter": 36, "Tab": 48, "Space": 49, "Backspace": 51, "Escape": 53, "Delete": 117, "Home": 115, "End": 119, "PageUp": 116, "PageDown": 121,
        "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
        "F1": 122, "F2": 120, "F3": 99, "F4": 118, "F5": 96, "F6": 97, "F7": 98, "F8": 100, "F9": 101, "F10": 109, "F11": 103, "F12": 111,
        "F13": 105, "F14": 107, "F15": 113, "F16": 106, "F17": 64, "F18": 79, "F19": 80,
    ]

    private static let names: [UInt16: String] = {
        var names = Dictionary(uniqueKeysWithValues: codes.map { ($0.value, $0.key) })
        names[76] = "Enter" // the keypad's
        return names
    }()
}
