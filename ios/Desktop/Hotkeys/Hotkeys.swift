import AppKit
import RawBoyEngine
import SwiftUI

/**
 * The user's own keys (Settings › Shortcuts), kept as the web keeps them. `KeyboardShortcuts` turns a changed key into the one its handlers know;
 * the menus, tooltips and help ask here what to show.
 */
@MainActor
final class Hotkeys: ObservableObject {
    static let shared = Hotkeys()

    static let settingsKey = "hotkeys"

    @Published private(set) var map: KeyMap
    private let defaults: UserDefaults

    /** Gets the next keys instead of the app, while one is being chosen. */
    private var recorder: ((Chord) -> Void)?
    private var recordingWindow: NSWindow?
    private var onStop: (() -> Void)?

    /** The Settings window, whose keys are its own. */
    fileprivate(set) weak var settingsWindow: NSWindow?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        map = KeyMap(json: defaults.string(forKey: Self.settingsKey))
    }

    func set(_ map: KeyMap) {
        self.map = map
        if map.changes.isEmpty { defaults.removeObject(forKey: Self.settingsKey) } else { defaults.set(map.json, forKey: Self.settingsKey) }
    }

    /** " (B)" or " (F, Tab)" for a tooltip or a menu, nothing for a command without a key. */
    func hint(_ id: String) -> String {
        let keys = map.keys(id).map(\.label)
        return keys.isEmpty ? "" : " (\(keys.joined(separator: ", ")))"
    }

    /** The [index]th key of [id], for its menu item. */
    func shortcut(_ id: String, _ index: Int = 0) -> KeyboardShortcut? {
        let keys = map.keys(id)
        return index < keys.count ? keys[index].shortcut : nil
    }

    /** What to tell in the help, whose other lines have the keys from the start. */
    func help(_ scopes: Set<HotkeyScope>) -> [HelpSection] {
        let changed = map.changed.filter { scopes.contains($0.scope) }
        var items = changed.map { command -> HelpItem in
            let keys = map.keys(command.id).map(\.label)
            let before = command.keys.isEmpty ? "" : " (was \(command.keys.map(\.label).joined(separator: ", ")))"
            return HelpItem(keys.isEmpty ? "No key" : keys.joined(separator: ", "), "\(command.label)\(before).")
        }
        items.append(HelpItem("Settings › Shortcuts (⌘,)", "Give any command in Pro and Video your own keys."))
        return [HelpSection(changed.isEmpty ? "Your own keys" : "Keys you have changed", items)]
    }

    // MARK: - Choosing a key

    /** The next key pressed in this window goes to [recorder]. [onStop] runs if the user goes to another window instead. */
    func record(onStop: @escaping () -> Void, _ recorder: @escaping (Chord) -> Void) {
        self.recorder = recorder
        self.onStop = onStop
        recordingWindow = NSApp.keyWindow
    }

    func stopRecording() {
        recorder = nil
        onStop = nil
        recordingWindow = nil
    }

    /** True if [event] was for the key being chosen. */
    func take(_ event: NSEvent) -> Bool {
        guard let recorder else { return false }
        // The Settings window was left or closed meanwhile (it says nothing when it closes).
        guard let recordingWindow, event.window === recordingWindow, recordingWindow.isVisible else {
            let stopped = onStop
            stopRecording()
            stopped?()
            return false
        }
        if event.type == .keyDown, !event.isARepeat, let chord = Chord(event) { recorder(chord) }
        return true
    }
}

/** Tells [Hotkeys] which window is Settings (SwiftUI gives it no name of ours). */
struct SettingsWindowMark: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MarkView() }

    func updateNSView(_ view: NSView, context: Context) {}

    @MainActor
    final class MarkView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { Hotkeys.shared.settingsWindow = window }
        }
    }
}

/** " (B)": [id]'s keys for a tooltip or a menu, as they are now. */
@MainActor
func hotkey(_ id: String) -> String { Hotkeys.shared.hint(id) }

extension Chord {
    init?(_ event: NSEvent) {
        var modifiers: Set<Modifier> = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        self.init(keyCode: event.keyCode, modifiers: modifiers)
    }

    /** [event] as if these keys had been pressed. */
    func event(like event: NSEvent) -> NSEvent? {
        guard let keyCode else { return nil }
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        return NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: flags, timestamp: event.timestamp, windowNumber: event.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: event.isARepeat, keyCode: keyCode)
    }

    /** For a menu item. */
    var shortcut: KeyboardShortcut? {
        let special: [String: KeyEquivalent] = [
            "ArrowLeft": .leftArrow, "ArrowRight": .rightArrow, "ArrowUp": .upArrow, "ArrowDown": .downArrow, "Backspace": .delete,
            "Delete": .deleteForward, "Enter": .return, "Escape": .escape, "Space": .space, "Tab": .tab, "Home": .home, "End": .end,
            "PageUp": .pageUp, "PageDown": .pageDown,
        ]
        var equivalent = special[key]
        if equivalent == nil, isFunctionKey, let n = UInt32(key.dropFirst()), let scalar = Unicode.Scalar(UInt32(NSF1FunctionKey) + n - 1) {
            equivalent = KeyEquivalent(Character(scalar))
        }
        if equivalent == nil, key.count == 1, let character = key.first { equivalent = KeyEquivalent(character) }
        guard let equivalent else { return nil }
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        return KeyboardShortcut(equivalent, modifiers: flags)
    }
}
