import SwiftUI

/**
 * licenses/THIRD_PARTY_NOTICES.txt (bundled with the engine, the same in every app), including the DNG patent notice.
 */
public struct LicensesView: View {
    // Always pushed from a NavigationLink (Camera Settings, Help): no NavigationStack of its own, or the nested
    // stack popped the page straight back and left the parent unusable. The back button replaces Done.
    public init() {}

    public var body: some View {
        ScrollView {
            // One 140 KB Text with selection hung the layout; blank-line paragraphs in a lazy stack stay light.
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Array(Self.paragraphs.enumerated()), id: \.offset) { _, part in
                    Text(part)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .navigationTitle("Open-source licences")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    static let paragraphs: [String] = {
        notices.components(separatedBy: "\n\n").filter { !$0.isEmpty }
    }()

    static var notices: String {
        guard let url = LutRepository.resourceBundle.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "Licences not found." }
        return text
    }
}
