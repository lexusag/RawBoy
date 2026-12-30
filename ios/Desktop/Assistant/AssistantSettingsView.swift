import AppKit
import RawBoyEngine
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

/** Settings › Claude. */
struct AssistantSettingsView: View {
    @AppStorage(AssistantPreferences.enabledKey) private var enabled = false
    @AppStorage(AssistantPreferences.describeFreelyKey) private var describeFreely = false
    let listening: Bool
    let stoppedByUser: Bool
    let statusError: String?
    let approvedFolders: [String]
    let modelInstalled: Bool
    let modelDownloading: Bool
    let modelDownloadProgress: Double
    let modelUnavailableReason: String?
    let modelError: String?
    var picturesMode: AssistantPicturesMode = .never
    let onToggle: (Bool) -> Void
    var onPicturesMode: (AssistantPicturesMode) -> Void = { _ in }
    let onAllowAgain: () -> Void
    let onRemoveApprovedFolder: (String) -> Void
    let onDownloadModel: () -> Void
    let onCancelDownload: () -> Void
    let onRemoveModel: () -> Void

    @State private var copiedCode = false
    @State private var copiedDesktop = false
    @State private var confirmingRemove = false

    private var helperPath: String { AssistantSetupSnippets.helperPath() }
    private var codeCommand: String { AssistantSetupSnippets.claudeCodeCommand(helperPath: helperPath) }
    private var desktopConfig: String { AssistantSetupSnippets.claudeDesktopConfig(helperPath: helperPath) }
    private var modelSizeText: String { ModelDownload.text(DescribeModelSpec.standard.size) }

    var body: some View {
        Form {
            Section {
                Toggle("Let Claude edit", isOn: $enabled)
                    .onChange(of: enabled) { _, next in onToggle(next) }
                Text(privacySummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Picker("Pictures", selection: Binding(get: { picturesMode }, set: { onPicturesMode($0) })) {
                    ForEach(AssistantPicturesMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Text(picturesMode == .marked
                     ? "Claude may look at frames of your video where every clip that shows is marked (in Video's Cover panel), or a photo you mark OK for Claude in Pro or Auto."
                     : "RawBoy sends Claude no pictures, marked or not.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let statusError {
                    Text(statusError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if enabled && stoppedByUser {
                    HStack {
                        Text("Claude was stopped in RawBoy Desktop. Calls are refused until you allow them again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Allow Again") { onAllowAgain() }
                            .controlSize(.small)
                    }
                } else if enabled {
                    Text(listening ? "Listening for Claude on this Mac." : "Starting assistant socket…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Approved folders") {
                if approvedFolders.isEmpty {
                    Text("No folders approved yet. When Claude asks to read or export to a folder, RawBoy Desktop asks you in the window.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(approvedFolders, id: \.self) { folder in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((folder as NSString).lastPathComponent)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text((folder as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .help(folder)
                            Spacer()
                            Button("Remove") { onRemoveApprovedFolder(folder) }
                                .controlSize(.small)
                        }
                    }
                }
            }

            Section("Frame descriptions (local model)") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DescribeModelSpec.displayName)
                                .font(.subheadline.weight(.medium))
                            Text("\(modelSizeText) · Apache 2.0 · runs on this Mac")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if modelDownloading {
                            Button("Cancel") { onCancelDownload() }
                                .controlSize(.small)
                        } else if modelInstalled {
                            Button("Remove Model") { confirmingRemove = true }
                                .controlSize(.small)
                        } else {
                            Button("Download Model") { onDownloadModel() }
                                .controlSize(.small)
                                .disabled(modelUnavailableReason != nil)
                        }
                    }
                    if modelDownloading {
                        ProgressView(value: modelDownloadProgress)
                        Text("Downloading \(Int((modelDownloadProgress * 100).rounded())) %")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let modelUnavailableReason {
                        Text(modelUnavailableReason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if modelInstalled {
                        Text("Installed on this Mac. It gives Claude only short descriptions in words, no pictures.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Optional. Lets Claude understand shots in words without receiving pictures. Downloaded from Hugging Face on request and checked by SHA-256.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let modelError {
                        Text(modelError)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Toggle("Describe freely", isOn: $describeFreely)
                Text("Off by default: leaves out the free-text note whenever Auto Cover is on, a clip has covers, or a photo has Censor (or an unreadable sidecar). Switch on to allow notes there too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
        .confirmationDialog("Remove the description model?", isPresented: $confirmingRemove) {
            Button("Remove Model", role: .destructive) { onRemoveModel() }
        } message: {
            Text("Frees \(modelSizeText). Describing frames again requires downloading it again.")
        }
    }

    private var privacySummary: String {
        let picturesPart = picturesMode == .marked
            ? "Pictures are sent only from clips and photos you mark OK for Claude."
            : "Pictures are set to Never, so RawBoy sends no pictures."
        return "Claude reads the open photo's name and settings, Auto's batch, the video project, the names, dates and ratings of photos and names of files in folders you allow, what is said in your clips and descriptions of the picture. These go to Anthropic. \(picturesPart) A Claude that can run commands or read files on this Mac, such as Claude Code, can still open your photos and videos itself: RawBoy asks it not to, but can't prevent it."
    }

    private func copy(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

/**
 * Shared Claude status line ("Claude: …" + Stop, or "Claude is stopped." + Allow Again) and folder approval
 * requests shown across every mode of RawBoy Desktop (Pro, Auto, Browse, Video, Pack).
 */
struct AssistantNoticeBanner: View {
    let status: VideoAssistantStatus?
    let folderRequests: [VideoFolderRequest]
    let onStop: () -> Void
    let onAllowAgain: () -> Void
    let onAnswerFolder: (UUID, Bool) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let status {
                switch status {
                case .working(let text):
                    VideoNotice {
                        ProgressView().controlSize(.small)
                        Text(text).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Button("Stop", action: onStop)
                    }
                case .stopped:
                    VideoNotice {
                        Image(systemName: "hand.raised.fill").foregroundStyle(RawBoyColors.amber)
                        Text("Claude is stopped.").lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Allow Again", action: onAllowAgain)
                    }
                }
            }
            ForEach(folderRequests) { req in
                VideoNotice {
                    Image(systemName: "folder.badge.questionmark").foregroundStyle(RawBoyColors.amber)
                    Text(req.promptText).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Don't Allow") { onAnswerFolder(req.id, false) }
                    Button("Allow") { onAnswerFolder(req.id, true) }
                        .buttonStyle(.rawboyPrimary)
                }
                .help(req.folderPath)
            }
        }
    }
}
