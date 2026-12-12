import SwiftUI

/** One line of a help sheet: the gesture or control (`how`) and what it does. */
public struct HelpItem: Hashable, Sendable {
    public let how: String
    public let text: String

    public init(_ how: String, _ text: String) {
        self.how = how
        self.text = text
    }
}

/** A titled group of `HelpItem`s. */
public struct HelpSection: Hashable, Sendable {
    public let title: String
    public let items: [HelpItem]

    public init(_ title: String, _ items: [HelpItem]) {
        self.title = title
        self.items = items
    }
}

/**
 * The top bars' "?" button (Android's HelpButton): a sheet with the app's basics and gestures, as RawBoy Web's
 * Ctrl+/ sheet. With `licences` the sheet ends with the open-source licences (Pro and Auto keep them here; Camera
 * has them in Settings). Pass `isPresented` to know when the sheet is open (Camera's hardware shutter pauses), and
 * `hitSize` to give the glyph a square hit area of that side (Camera's 44 pt); nil keeps the glyph alone. With
 * `rowTitle` the button is a list row with that title (Camera's Settings).
 */
public struct HelpButton: View {
    private let title: String
    private let sections: [HelpSection]
    private let licences: Bool
    private let external: Binding<Bool>?
    private let hitSize: CGFloat?
    private let rowTitle: String?
    @State private var shown = false

    public init(_ title: String, sections: [HelpSection], licences: Bool = false, isPresented: Binding<Bool>? = nil,
                hitSize: CGFloat? = nil, rowTitle: String? = nil) {
        self.title = title
        self.sections = sections
        self.licences = licences
        self.external = isPresented
        self.hitSize = hitSize
        self.rowTitle = rowTitle
    }

    private var presented: Binding<Bool> { external ?? $shown }

    public var body: some View {
        Button { presented.wrappedValue = true } label: {
            if let rowTitle {
                Label(rowTitle, systemImage: "questionmark.circle")
            } else if let hitSize {
                Image(systemName: "questionmark.circle")
                    .frame(width: hitSize, height: hitSize)
                    .contentShape(Rectangle())
            } else {
                Image(systemName: "questionmark.circle")
            }
        }
            .accessibilityLabel(rowTitle ?? "Help")
            .sheet(isPresented: presented) { HelpView(title: title, sections: sections, licences: licences) }
    }
}

/** The running app's name and version, as its bundle declares them (RawBoy Desktop: the release tag and the build run). */
public enum AppVersion {
    /** "1.2.3 (45)". */
    public static var text: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /** "RawBoy Desktop", else the bundle's name. */
    public static var name: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String ?? "RawBoy"
    }

    /** "RawBoy Desktop 1.2.3 (45)". */
    public static var line: String { "\(name) \(text)" }
}

private struct HelpView: View {
    let title: String
    let sections: [HelpSection]
    let licences: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                // The version first, where it is seen: the Help sheet is where people look when they report something.
                Section {
                    Text(AppVersion.line).font(.headline)
                        .textSelection(.enabled)
                        .accessibilityLabel("Version: \(AppVersion.line)")
                }
                ForEach(sections, id: \.self) { section in
                    Section(section.title) {
                        ForEach(section.items, id: \.self) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.how).font(.subheadline.weight(.semibold))
                                Text(item.text).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if licences {
                    Section { NavigationLink("Open-source licences") { LicensesView() } }
                }
                Section { Link("Support me on Ko-fi", destination: URL(string: "https://ko-fi.com/U7U011XOE")!) }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        // A Mac sheet takes the size of its content, and a list has none: without this it collapsed to its title and Done.
        .frame(minWidth: 540, idealWidth: 560, minHeight: 520, idealHeight: 680)
        #endif
    }
}
