import RawBoyEngine
import SwiftUI

/** Settings › Shortcuts: every command with its keys. Add one, take one away, or go back to those from the start; applied as they are chosen. */
struct HotkeysSettings: View {
    @ObservedObject var hotkeys = Hotkeys.shared
    @State private var search = ""
    @State private var choosing: Choosing?

    /** What is being chosen: keys for [id], or what to do with [chord] now that it was pressed. */
    private struct Choosing {
        let id: String
        /** Why the last key can't be used. */
        var refused: String?
        var chord: Chord?
        /** Who has it. */
        var taken: [HotkeyCommand] = []

        var waiting: Bool { chord == nil }
    }

    private var groups: [(scope: HotkeyScope, commands: [HotkeyCommand])] {
        let wanted = search.trimmingCharacters(in: .whitespaces).lowercased()
        return HotkeyScope.allCases.compactMap { scope in
            let commands = hotkeys.map.commands.filter { c in
                guard c.scope == scope else { return false }
                return wanted.isEmpty || "\(scope.title) \(c.label)".lowercased().contains(wanted)
                    || hotkeys.map.keys(c.id).contains { $0.label.lowercased() == wanted }
            }
            return commands.isEmpty ? nil : (scope, commands)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search by name or key", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(groups, id: \.scope) { group in
                    Section(group.scope.title) { ForEach(group.commands) { row($0) } }
                }
                if groups.isEmpty { Text("Nothing has that name or key.").foregroundStyle(.secondary) }
            }
            HStack(alignment: .firstTextBaseline) {
                Text("Esc and Return always close what is open. Auto, Browse and Pack keep their own keys.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reset All") {
                    stop()
                    hotkeys.set(hotkeys.map.reset())
                }
                .disabled(hotkeys.map.changed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 560, height: 560)
        .onDisappear { stop() }
    }

    private func row(_ command: HotkeyCommand) -> some View {
        let mine = choosing?.id == command.id ? choosing : nil
        let waiting = mine?.waiting == true
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(command.label)
                Spacer(minLength: 12)
                if waiting {
                    Text([mine?.refused, "Press the keys, or Esc"].compactMap { $0 }.joined(separator: " ")).foregroundStyle(RawBoyColors.amber)
                } else {
                    ForEach(hotkeys.map.keys(command.id), id: \.self) { chip($0, command) }
                }
                Button(waiting ? "Cancel" : "Add") { if waiting { stop() } else { wait(command.id) } }
                    .accessibilityLabel(waiting ? "Cancel" : "Add a key for \(command.label)")
                if hotkeys.map.isChanged(command.id) {
                    Button("Reset") { hotkeys.set(hotkeys.map.resetting(command.id)) }.accessibilityLabel("Reset the keys for \(command.label)")
                }
            }
            if let mine, let chord = mine.chord {
                HStack(spacing: 8) {
                    Text("\(chord.label) is already \(mine.taken.map { "“\($0.label)”" }.joined(separator: " and ")).").foregroundStyle(.secondary)
                    Button("Use It Here Instead") {
                        hotkeys.set(hotkeys.map.adding(command.id, chord))
                        stop()
                    }
                    Button("Cancel") { stop() }
                }
            }
        }
        .controlSize(.small)
        .padding(.vertical, 2)
    }

    private func chip(_ chord: Chord, _ command: HotkeyCommand) -> some View {
        Button { hotkeys.set(hotkeys.map.removing(command.id, chord)) } label: {
            HStack(spacing: 4) {
                Text(chord.label).monospaced()
                Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
        .help("Remove this key")
        .accessibilityLabel("Remove \(chord.label) from \(command.label)")
    }

    private func stop() {
        hotkeys.stopRecording()
        choosing = nil
    }

    private func wait(_ id: String, refused: String? = nil) {
        choosing = Choosing(id: id, refused: refused)
        hotkeys.record(onStop: { choosing = nil }) { chord in
            if chord.key == "Escape" { return stop() }
            let map = hotkeys.map
            switch map.refusal(id, chord) {
            case .reserved: return wait(id, refused: "\(chord.label) is kept for the system or for closing things.")
            case .needsModifier: return wait(id, refused: "\(chord.label) needs ⌘, ⌃ or ⌥ with it here.")
            case nil: break
            }
            let taken = map.conflicts(id, chord)
            stop()
            if taken.isEmpty { hotkeys.set(map.adding(id, chord)) } else { choosing = Choosing(id: id, chord: chord, taken: taken) }
        }
    }
}
