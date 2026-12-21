import RawBoyEngine
import SwiftUI

/** RawBoy Packer's tab (Pack mode, ⌘5; the window's title is `DesktopRoot`'s): files on the left, settings and what they do on the right. */
struct PackerView: View {
    @ObservedObject var model: PackerModel
    /** Folders folded to their header line (nil's key is `looseKey`); for this window's life, as on the web. */
    @State private var collapsed: Set<String> = []
    /** The rows selected in the list (item ids), for the context menu, Space, ⌘⌫ and the Delete key. */
    @State private var selection: Set<String> = []
    private static let looseKey = ":loose:"

    @Environment(\.interfaceScale) private var interfaceScale

    /**
     * Files and settings side by side in plain SwiftUI. Not an `HSplitView`: its panes are AppKit hosting views, which
     * the interface size's `scaleEffect` scales on screen but not for clicks (clicks in the settings landed beside the
     * buttons), and whose Auto Layout fed back into the window until AppKit gave up and crashed. Scaled the way Browse
     * is: laid out in the window's size divided by the scale, then scaled to fill it, never reporting a size back.
     */
    var body: some View {
        let scale = min(max(interfaceScale, 0.5), 2)
        GeometryReader { geo in
            let width = geo.size.width / scale
            HStack(spacing: 0) {
                fileList.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                // At most 45 % of the width, as Pro's panel, so a narrow window at a large interface size keeps the list.
                settingsPanel.frame(width: min(360, width * 0.45))
            }
            .frame(width: width, height: geo.size.height / scale)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipped()
        }
        .background(shortcuts)
    }

    // MARK: Files

    private var fileList: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Add Files or Folders…", systemImage: "plus") { model.addFilesPanel() }
                    .help("Add raws, DNGs or folders (⌘O). Files added during a run join it.")
                Spacer()
                if !model.items.isEmpty {
                    Button("Sort: \(model.sort == .date ? "Shoot date" : "File name")") { model.setSort(model.sort == .date ? .name : .date) }
                        .buttonStyle(.link)
                        .disabled(model.running)
                        .help(model.sort == .date ? "Photos in the order they were shot. Click to sort by file name." : "Photos by file name. Click to sort by shoot date.")
                    Button(allCollapsed ? "Expand all" : "Collapse all") {
                        collapsed = allCollapsed ? [] : Set(groups.map { key($0.folder) })
                    }
                    .buttonStyle(.link)
                    .help(allCollapsed ? "Expand all folders" : "Collapse all folders")
                    Button("Clear Done", action: model.clearDone)
                        .buttonStyle(.link)
                        .disabled(!model.hasDone)
                        .help("Remove packed and failed files from the list")
                    Button("Clear", action: model.clear).disabled(model.running)
                }
            }
            .padding(10)
            Divider()
            if model.items.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "shippingbox").font(.system(size: 38)).foregroundStyle(.secondary)
                    Text("Drop raws, DNGs or folders here").font(.headline)
                    Text("Each is saved as a DNG, usually a quarter to a half of the raw's size. Originals are never changed.")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 30)
                    Spacer()
                }
            } else {
                List(selection: $selection) {
                    ForEach(groups, id: \.folder) { group in
                        Section {
                            if !collapsed.contains(key(group.folder)) {
                                ForEach(group.items) { item in
                                    PackerRow(item: item, details: rawDetails(item), onShow: { model.showInFinder(item) },
                                              onRemove: { model.remove(item.id) })
                                }
                            }
                        } header: {
                            folderHeader(group)
                        }
                    }
                }
                .listStyle(.inset)
                .contextMenu(forSelectionType: String.self) { ids in
                    rowMenu(ids)
                } primaryAction: { ids in
                    model.showInFinder(ids)
                }
                .onDeleteCommand { model.remove(selection) }
                .onKeyPress(.space) {
                    guard !selection.isEmpty else { return .ignored }
                    model.quickLook(selection)
                    return .handled
                }
            }
            Divider()
            runBar
        }
    }

    private struct Group { let folder: String?; let items: [PackItem] }

    /** Items by the folder they came from, folders in order of first appearance, each in the chosen order. */
    private var groups: [Group] { model.groups.map { Group(folder: $0.folder, items: $0.items) } }

    private func key(_ folder: String?) -> String { folder ?? Self.looseKey }

    private var allCollapsed: Bool {
        let keys = groups.map { key($0.folder) }
        return !keys.isEmpty && keys.allSatisfy { collapsed.contains($0) }
    }

    private func folderStatus(_ items: [PackItem]) -> (text: String, kind: PackerInfo.FolderStatusKind)? {
        var packing = 0, done = 0, failed = 0
        for item in items {
            switch item.status {
            case .packing: packing += 1
            case .done: done += 1
            case .failed: failed += 1
            default: break
            }
        }
        return PackerInfo.folderStatus(total: items.count, packing: packing, done: done, failed: failed)
    }

    private func statusColor(_ kind: PackerInfo.FolderStatusKind) -> Color {
        switch kind {
        case .error: DesktopTheme.danger
        case .busy: .accentColor
        case .done: .secondary
        }
    }

    /** A folder's line: click to fold or unfold it; folded, it shows how its files are getting on. */
    private func folderHeader(_ group: Group) -> some View {
        let k = key(group.folder)
        let isCollapsed = collapsed.contains(k)
        let name = group.folder ?? "Other files"
        let status = isCollapsed ? folderStatus(group.items) : nil
        return HStack(spacing: 6) {
            Button {
                if isCollapsed { collapsed.remove(k) } else { collapsed.insert(k) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down").font(.caption.weight(.semibold)).frame(width: 12)
                    Image(systemName: group.folder == nil ? "doc.on.doc" : "folder").foregroundStyle(.secondary)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Text("(\(group.items.count))").foregroundStyle(.secondary)
                    if let status {
                        Text(status.text).font(.caption)
                            .foregroundStyle(statusColor(status.kind))
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel("\(isCollapsed ? "Expand" : "Collapse") folder \(name)")
            if !model.running {
                Button { model.removeFolder(group.folder); collapsed.remove(k) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove \(name)")
                    .accessibilityLabel("Remove folder \(name)")
            }
        }
    }

    @ViewBuilder private func rowMenu(_ ids: Set<String>) -> some View {
        let chosen = model.items.filter { ids.contains($0.id) }
        if !chosen.isEmpty {
            Button("Show in Finder") { model.showInFinder(ids) }
            Button("Quick Look") { model.quickLook(ids) }
            if chosen.contains(where: { $0.status == .failed }) {
                Button("Retry") { model.retry(ids) }
            }
            if chosen.contains(where: { $0.status == .done }) {
                Button("Pack Again") { model.packAgain(ids) }
            }
            Divider()
            Button("Remove") { model.remove(ids) }.disabled(chosen.allSatisfy { $0.status == .packing })
        }
    }

    /** The raw's line for the row's tooltip: format, bit depth, compression, sensor, size in megapixels, lens data. */
    private func rawDetails(_ item: PackItem) -> String {
        guard let i = item.info else { return "" }
        var raw = ["\(i.dng ? "DNG \(i.dngVersion)" : i.format)"]
        if i.bits > 0 { raw.append("\(i.bits)-bit") }
        if !i.compression.isEmpty { raw.append(i.compression) }
        raw.append(i.mosaic ? (i.bayer ? "Bayer" : "X-Trans") : "linear")
        raw.append(String(format: "%.0f MP", Double(i.width * i.height) / 1e6))
        var line = raw.joined(separator: ", ")
        if !i.lensData.isEmpty { line += " · lens corrections in the file" }
        if item.status == .done, let r = item.result {
            line += "\nWritten: \(PackFormat.label(r.modeUsed, linear: r.linear)) · \(String(format: "%.1f", r.seconds)) s · \(item.output?.lastPathComponent ?? "")"
        }
        return line
    }

    /** Keys that act on the window: Stop (⎋, ⌘.), remove the selection (⌘⌫), show the output in Finder (⇧⌘R). */
    private var shortcuts: some View {
        VStack(spacing: 0) {
            Button("Stop") { model.stop() }.keyboardShortcut(.cancelAction).disabled(!model.running)
            Button("Stop") { model.stop() }.keyboardShortcut(".", modifiers: .command).disabled(!model.running)
            Button("Remove Selected") { model.remove(selection) }.keyboardShortcut(.delete, modifiers: .command).disabled(selection.isEmpty)
            Button("Show Output in Finder") { model.showOutputInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!model.canShowOutput)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func timeLeftText(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes <= 1 { return "less than a minute left" }
        if minutes < 90 { return "about \(minutes) min left" }
        return "about \(minutes / 60) h \(minutes % 60) min left"
    }

    private var runBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.running {
                ProgressView(value: Double(model.runFinished), total: Double(max(model.runTotal, 1)))
                Text(runLine).font(.caption).foregroundStyle(.secondary)
            } else if let f = model.finished {
                Text(f.title).font(.subheadline.weight(.semibold))
                Text(f.body).font(.caption).foregroundStyle(.secondary)
                if model.canShowOutput {
                    Button("Show in Finder") { model.showOutputInFinder() }.buttonStyle(.link).font(.caption)
                }
            }
            HStack {
                Text(model.items.isEmpty ? "" : "\(model.items.count) \(model.items.count == 1 ? "file" : "files") · \(megabytes(model.items.reduce(0) { $0 + $1.size }))")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.running {
                    Button("Stop", action: model.stop).disabled(model.stopping).help("Stop packing (⎋ or ⌘.): files being packed are cancelled")
                } else {
                    Button(packLabel, action: model.start).buttonStyle(.rawboyPrimary).disabled(!model.canStart).keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(10)
    }

    private var packLabel: String {
        let n = model.pendingCount
        return n > 0 ? "Pack \(n) \(n == 1 ? "file" : "files")" : "Pack"
    }

    /** "3 of 12 · 2 at once · 41 MB saved · about 6 min left". */
    private var runLine: String {
        if model.stopping { return "Stopping: cancelling the files being packed…" }
        var parts = ["\(model.runFinished) of \(model.runTotal)", "\(model.effectiveFilesAtOnce) at once"]
        if model.runSaved > 0 { parts.append("\(megabytes(model.runSaved)) saved") }
        if let left = model.timeLeft { parts.append(timeLeftText(left)) }
        return parts.joined(separator: " · ")
    }

    // MARK: Settings

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Pack as").font(.headline)
                Text(PackerInfo.headline(model.settings)).font(.callout.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Picker("", selection: Binding(get: { model.settings.preset }, set: { if $0 != .custom { model.settings.apply($0) } })) {
                    ForEach([PackPreset.small, .lossless, .micro], id: \.self) { Text(presetLabel($0)).tag($0) }
                    if model.settings.preset == .custom { Text("Custom").tag(PackPreset.custom) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(model.settings.preset.hint).font(.caption).foregroundStyle(.secondary)
                if model.settings.format.usesQuality {
                    VStack(alignment: .leading, spacing: 3) {
                        Picker("Quality", selection: $model.settings.quality) {
                            ForEach(PackQuality.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if model.settings.format == .small, let range = PackerInfo.smallSize[model.settings.quality] {
                            Text("About \(range) of the camera raw's size.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(model.running)
                }
                if model.settings.format == .micro {
                    Picker("Longest side", selection: $model.settings.maxSize) {
                        ForEach(PackSettings.maxSizes, id: \.self) { Text("\($0) px").tag($0) }
                    }
                }
                toggle("Lens corrections", isOn: $model.settings.lensCorrections,
                       hint: model.settings.lensCorrections ? "Sony and Fujifilm corrections stored in the raw are written into the DNG." : "Dropped: the DNG opens uncorrected unless the app has its own profile.")
                toggle("Keep location (GPS)", isOn: $model.settings.keepGps, hint: model.settings.keepGps ? "GPS tags kept." : "GPS tags removed.")
                toggle("Settings in the file name", isOn: $model.settings.nameSuffix,
                       hint: model.settings.nameSuffix ? "Example: DSC001-\(model.settings.suffix).dng" : "Off: DSC001.ARW becomes DSC001-packed.dng.")
                toggle("Copy sidecars", isOn: $model.settings.copySidecars,
                       hint: "A raw's XMP sidecar (ratings, labels) is copied beside the DNG with its name. Never over an existing file.")
                outputSection
                DisclosureGroup("Advanced settings", isExpanded: $model.settings.advanced) { advanced.padding(.top, 6) }
                Divider()
                Text("What this does").font(.headline)
                ForEach(Array(model.summary.enumerated()), id: \.offset) { _, line in
                    line.reduce(Text("")) { $0 + ($1.bold ? Text($1.text).bold() : Text($1.text)) }
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text("After packing, the file opens in").font(.headline).padding(.top, 4)
                opensIn
                Text("This product includes DNG technology under license by Adobe.").font(.caption2).foregroundStyle(.secondary).padding(.top, 6)
            }
            .padding(14)
        }
    }

    /** The preset's name with its format, so what each one makes is clear before reading the hint. */
    private func presetLabel(_ preset: PackPreset) -> String {
        switch preset {
        case .small: "Smallest files (Small raw)"
        case .lossless: "Maximum compatibility (Lossless DNG)"
        case .micro: "Tiny copies for sharing (Micro)"
        case .custom: "Custom"
        }
    }

    /** A switch with its state explained under it (and as a tooltip). */
    private func toggle(_ title: String, isOn: Binding<Bool>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Toggle(title, isOn: isOn).help(hint)
            Text(hint).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.leading, 20)
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Save to").font(.subheadline)
            Picker("", selection: Binding(get: { model.outputFolder == nil }, set: { besides in
                if besides { model.setOutputFolder(nil) } else if model.outputFolder == nil { model.chooseOutputPanel() }
            })) {
                Text("Next to each file").tag(true)
                Text("A folder…").tag(false)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let folder = model.outputFolder {
                HStack {
                    Text(folder.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { model.chooseOutputPanel() }.controlSize(.small)
                }
            }
            HStack {
                Text("Subfolder").font(.caption)
                TextField("none", text: $model.settings.subfolder).textFieldStyle(.roundedBorder).controlSize(.small)
                    .onSubmit { model.settings.subfolder = PackerInfo.cleanSubfolder(model.settings.subfolder) }
            }
            .help("Created inside each raw's folder (or inside the chosen folder's copy of it), e.g. packed. Remembered.")
            Text("Originals are never changed; a file that exists is never overwritten (-1, -2… is added). Into a folder, the folders the files came from are kept under it. The subfolder is relative to where each file would go, so beside the raw it is a folder inside the raw's own folder.").font(.caption2).foregroundStyle(.secondary)
            toggle("Move source raws to the Trash", isOn: $model.settings.trashSources,
                   hint: model.settings.trashSources ? "Each raw goes to the Trash once its DNG is written. Its XMP sidecar stays; the Trash can be emptied only by you." : "Off: the originals stay where they are.")
        }
        .disabled(model.running)
    }

    private var advanced: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("File type", selection: $model.settings.format) {
                ForEach(PackFormat.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            if model.settings.format.usesSpeed {
                Picker("Compression effort", selection: $model.settings.speed) {
                    ForEach(PackSpeed.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            }
            Picker("Preview", selection: $model.settings.preview) {
                ForEach(PackPreview.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Files at once", selection: $model.settings.filesAtOnce) {
                Text("Auto (\(autoFilesAtOnce()))").tag(0)
                ForEach(1...PackSettings.maxFilesAtOnce, id: \.self) { Text("\($0)").tag($0) }
            }
        }
        .disabled(model.running)
    }

    private var opensIn: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(PackerInfo.appSupport(model.settings.format), id: \.app) { s in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: icon(s.support)).foregroundStyle(color(s.support)).frame(width: 16)
                    Text(s.app).font(.callout.weight(.medium)).frame(width: 92, alignment: .leading)
                    Text(s.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func icon(_ s: PackSupport) -> String {
        switch s {
        case .yes: "checkmark.circle.fill"
        case .no: "xmark.circle.fill"
        case .likely: "checkmark.circle"
        case .untested: "questionmark.circle"
        }
    }

    private func color(_ s: PackSupport) -> Color {
        switch s {
        case .yes: DesktopTheme.ok
        case .no: DesktopTheme.danger
        case .likely: DesktopTheme.ok.opacity(0.7)
        case .untested: .secondary
        }
    }
}

extension PackFormat {
    /** The format of a finished file, for the list ("Small raw", "Micro", "full-size linear" when a Small raw had to be demosaiced). */
    static func label(_ f: PackFormat, linear: Bool) -> String {
        f == .small && linear ? "Small raw (demosaiced)" : f.label
    }
}

private func megabytes(_ n: Int) -> String { String(format: "%.1f MB", Double(n) / 1e6) }

/**
 * One file's rows: its name and size (after packing, "23.6 → 7.9 MB (33%)") over the camera and lens, or the error, or
 * the progress while it is packed. The remove button shows while the pointer is over the row; the raw's details are the
 * tooltip.
 */
private struct PackerRow: View {
    let item: PackItem
    let details: String
    let onShow: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIcon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(sizeText).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if item.status == .packing {
                    ProgressView(value: item.progress).controlSize(.small)
                } else {
                    Text(secondLine).font(.caption).foregroundStyle(item.status == .failed ? DesktopTheme.danger : Color.secondary).lineLimit(2)
                }
            }
            if item.status == .done {
                Button("Show", action: onShow).buttonStyle(.link).font(.caption)
            }
            Button(action: onRemove) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove from the list")
                .accessibilityLabel("Remove \(item.url.lastPathComponent)")
                .opacity(hovering && item.status != .packing ? 1 : 0)
                .disabled(item.status == .packing)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help(details.isEmpty ? item.url.path : details)
    }

    @ViewBuilder private var statusIcon: some View {
        switch item.status {
        case .inspecting: ProgressView().controlSize(.small).accessibilityLabel("Reading")
        case .packing: ProgressView().controlSize(.small).accessibilityLabel("Packing")
        case .ready: Image(systemName: "circle").foregroundStyle(.secondary).accessibilityLabel("Waiting")
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(DesktopTheme.ok).accessibilityLabel("Packed")
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DesktopTheme.danger).accessibilityLabel("Failed")
        }
    }

    /** The size, and after packing what it became. */
    private var sizeText: String {
        guard item.status == .done else { return megabytes(item.size) }
        let pct = item.size > 0 ? item.outputSize * 100 / item.size : 0
        return String(format: "%.1f → %.1f MB (%d%%)", Double(item.size) / 1e6, Double(item.outputSize) / 1e6, pct)
    }

    /** Camera · lens; the error for a failed file. */
    private var secondLine: String {
        if item.status == .failed, let e = item.error { return e }
        guard let i = item.info else { return item.status == .inspecting ? "Reading…" : "" }
        var parts = ["\(i.make) \(i.model)".trimmingCharacters(in: .whitespaces)]
        if !i.lens.isEmpty { parts.append(i.lens) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
