import AppKit
import XCTest

/** The user's own keys (`Desktop/Hotkeys`): the command list, the key map and the keys as macOS sends them. The web's are in `hotkeys.test.ts`. */
@MainActor
final class HotkeysTests: XCTestCase {
    private let map = KeyMap()

    private func around(_ scope: HotkeyScope) -> [HotkeyScope] {
        switch scope {
        case .app: return [.app]
        case .pro: return [.pro, .app]
        case .tools: return [.censor, .tools, .pro, .app]
        case .video: return [.video, .app]
        case .masks, .heal, .censor, .looks: return [scope, .tools, .pro, .app]
        }
    }

    func testTheListHasNoClashes() {
        XCTAssertEqual(Set(map.commands.map(\.id)).count, map.commands.count)
        for c in map.commands {
            for k in c.keys {
                XCTAssertEqual(map.conflicts(c.id, k), [], "\(c.id) \(k.text)")
                XCTAssertNil(map.refusal(c.id, k), c.id)
                XCTAssertEqual(Chord(text: k.text), k)
                XCTAssertNotNil(k.shortcut, "\(c.id) in a menu")
                XCTAssertEqual(map.decide(k, in: around(c.scope)), .pass, c.id)
            }
        }
    }

    func testEveryCommandTakesAnotherKey() throws {
        let chord = try XCTUnwrap(Chord(text: "Mod+Alt+9"))
        for c in map.commands {
            let mine = c.keys.reduce(map) { $0.removing(c.id, $1) }.adding(c.id, chord)
            switch mine.decide(chord, in: around(c.scope)) {
            case let .press(before, command):
                XCTAssertEqual(command, c)
                XCTAssertTrue(c.keys.contains(before), c.id)
            case let .run(command):
                XCTAssertEqual(command, c)
                XCTAssertTrue(c.keys.isEmpty, c.id)
            default: XCTFail(c.id)
            }
            for k in c.keys where !around(c.scope).dropFirst().contains(where: { map.find(k, in: [$0]) != nil }) {
                XCTAssertEqual(mine.decide(k, in: around(c.scope)), .block, c.id)
            }
        }
    }

    func testTakingAKeyAndGivingItBack() {
        let c = Chord("c")
        let taken = map.adding("pro.presets", c)
        XCTAssertEqual(taken.keys("pro.crop"), [])
        XCTAssertEqual(taken.changed.map(\.id), ["pro.crop", "pro.presets"])
        XCTAssertEqual(taken.resetting("pro.crop"), map)
        // Masks' own E may stay beside Pro's.
        XCTAssertEqual(map.conflicts("pro.looks", Chord("e")).map(\.id), ["pro.toAuto"])
        XCTAssertEqual(map.refusal("app.help", c), .needsModifier)
        XCTAssertEqual(map.refusal("pro.looks", Chord("Escape")), .reserved)
    }

    func testIsSavedAndKeepsWhatItDoesNotKnow() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HotkeysTests"))
        defer { defaults.removePersistentDomain(forName: "HotkeysTests") }
        defaults.set(#"{"version":1,"keys":{"script.contact-sheet":["Mod+Alt+1"],"pro.crop":["k"]}}"#, forKey: Hotkeys.settingsKey)
        let hotkeys = Hotkeys(defaults: defaults)
        XCTAssertEqual(hotkeys.hint("pro.crop"), " (K)")
        XCTAssertEqual(hotkeys.hint("pro.photoOnly"), " (F, Tab)")
        XCTAssertEqual(hotkeys.hint("pro.presets"), "")
        XCTAssertEqual(hotkeys.help([.pro]).first?.items.first?.how, "K")
        hotkeys.set(hotkeys.map.reset())
        XCTAssertEqual(Hotkeys(defaults: defaults).map.changes, ["script.contact-sheet": ["Mod+Alt+1"]])
        defaults.set("{", forKey: Hotkeys.settingsKey)
        XCTAssertEqual(Hotkeys(defaults: defaults).map, map)
    }

    func testKeysAsEvents() throws {
        let pressed = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.command, .option, .capsLock], timestamp: 0, windowNumber: 0, context: nil,
            characters: "м", charactersIgnoringModifiers: "м", isARepeat: true, keyCode: 9))
        let chord = try XCTUnwrap(Chord(pressed))
        XCTAssertEqual(chord.text, "Mod+Alt+v")
        XCTAssertEqual(chord.label, "⌥⌘V")
        let other = try XCTUnwrap(Chord(text: "Shift+ArrowLeft")?.event(like: pressed))
        XCTAssertEqual(other.keyCode, 123)
        XCTAssertEqual(other.modifierFlags.intersection([.command, .option, .shift, .control]), .shift)
        XCTAssertTrue(other.isARepeat)
    }
}
