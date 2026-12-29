import AppKit
import SwiftUI

/** Builds the Claude Code and Claude Desktop setup snippets for the running app's real helper path. */
enum AssistantSetupSnippets {
    static func helperPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("rawboy-mcp")
            .path
    }

    static func claudeCodeCommand(helperPath: String = helperPath()) -> String {
        let escaped = helperPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "claude mcp add --scope user rawboy -- \"\(escaped)\""
    }

    static func claudeDesktopConfig(helperPath: String = helperPath()) -> String {
        let payload: [String: Any] = [
            "mcpServers": [
                "rawboy": [
                    "command": helperPath,
                ],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes]),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{\"mcpServers\": {\"rawboy\": {\"command\": \"\(helperPath)\"}}}"
        }
        return json
    }
}

/** Settings › Claude (hidden in Release builds during PRs 1–3). */
struct AssistantSettingsView: View {
    @AppStorage(AssistantPreferences.enabledKey) private var enabled = false
    let listening: Bool
    let statusError: String?
    let onToggle: (Bool) -> Void

    @State private var copiedCode = false
    @State private var copiedDesktop = false

    private var helperPath: String { AssistantSetupSnippets.helperPath() }
    private var codeCommand: String { AssistantSetupSnippets.claudeCodeCommand(helperPath: helperPath) }
    private var desktopConfig: String { AssistantSetupSnippets.claudeDesktopConfig(helperPath: helperPath) }

    var body: some View {
        Form {
            Section {
                Toggle("Let Claude edit", isOn: $enabled)
                    .onChange(of: enabled) { _, next in onToggle(next) }
                Text("Claude reads the project, what is said in your clips and descriptions of the picture. These go to Anthropic. Pictures are sent only from clips you mark OK for Claude.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let statusError {
                    Text(statusError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if enabled {
                    Text(listening ? "Listening for Claude on this Mac." : "Starting assistant socket…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Set up") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Claude Code")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button(copiedCode ? "Copied" : "Copy") {
                            copy(codeCommand)
                            copiedCode = true
                            copiedDesktop = false
                        }
                        .controlSize(.small)
                    }
                    Text(codeCommand)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Claude Desktop")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button(copiedDesktop ? "Copied" : "Copy") {
                            copy(desktopConfig)
                            copiedDesktop = true
                            copiedCode = false
                        }
                        .controlSize(.small)
                    }
                    Text(desktopConfig)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}
