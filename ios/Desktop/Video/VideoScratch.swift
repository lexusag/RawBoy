import AppKit
import SwiftUI

/**
 * A folder of one's own for the large files Video mode can make again: frame copies, patches, cleaned voices and proxies.
 * Without one, or while it can't be written (its disk is unplugged), they go into `RawBoy Proxies` beside each clip.
 */
enum VideoScratch {
    static let key = "desktop.video.scratch"

    static var chosen: URL? {
        guard let path = UserDefaults.standard.string(forKey: key), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /** Whether [folder] is there and can be written; it is never made, so that nothing stands in for an unplugged disk. */
    static func isUsable(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
            && FileManager.default.isWritableFile(atPath: folder.path)
    }

    /** Where the files made from [source] go in [chosen], made now; nil when it can't be used. */
    static func folder(for source: URL, in chosen: URL) -> URL? {
        guard isUsable(chosen) else { return nil }
        // Cameras number their files alike on every card, so each source folder gets one of its own.
        let parent = source.deletingLastPathComponent()
        let folder = chosen.appendingPathComponent("RawBoy Proxies", isDirectory: true)
            .appendingPathComponent("\(parent.lastPathComponent) \(VideoCache.mark(parent.standardizedFileURL.path))", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        return folder
    }
}

/** Settings › Video. */
struct VideoScratchSettings: View {
    @AppStorage(VideoScratch.key) private var path = ""

    var body: some View {
        Form {
            Section("Scratch folder") {
                LabeledContent("Frame copies and proxies") {
                    Text(path.isEmpty ? "Beside each clip" : (path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Choose…") { choose() }
                    Button("Use Default") { path = "" }.disabled(path.isEmpty)
                }
                if let chosen = VideoScratch.chosen, !path.isEmpty, !VideoScratch.isUsable(chosen) {
                    Text("This folder isn't there or can't be written. Until it can, copies go beside the clips.")
                        .foregroundStyle(.red)
                }
                Text("Copies already made stay where they are. Converted RAW takes stay beside the take.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { path = url.path }
    }
}
