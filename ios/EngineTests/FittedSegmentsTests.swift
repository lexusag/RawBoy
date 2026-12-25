#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import RawBoyEngine

@MainActor
final class FittedSegmentsTests: XCTestCase {
    /** Censor's tools in the side panel: 360 pt less its margins. */
    private let room = sidePanelWidth - 28
    private let tools = ["Ellipse", "Rectangle", "Stripe", "Paint", "Erase"]

    private func shown(_ selection: String, onPick: @escaping (String) -> Void = { _ in }) throws -> (NSView, NSSegmentedControl) {
        let host = NSHostingView(rootView: FittedSegments("Tool", tools.map { ($0, $0) }, selection: selection, onPick: onPick)
            .frame(width: room))
        host.frame = CGRect(x: 0, y: 0, width: room, height: 40)
        host.layoutSubtreeIfNeeded()
        func find(_ v: NSView) -> NSSegmentedControl? {
            (v as? NSSegmentedControl) ?? v.subviews.lazy.compactMap(find).first
        }
        return (host, try XCTUnwrap(find(host)))
    }

    func testFiveToolsFitTheSidePanel() throws {
        let (_, c) = try shown("Stripe")
        XCTAssertEqual(c.frame.width, room, accuracy: 1)
        XCTAssertLessThanOrEqual(c.intrinsicContentSize.width, room)  // no word is cut
        XCTAssertEqual(c.selectedSegment, 2)
        // It never asks for more than it is given, so it can't widen the panel.
        let narrow = NSHostingController(rootView: FittedSegments("Tool", tools.map { ($0, $0) }, selection: "Paint") { _ in })
        XCTAssertLessThanOrEqual(narrow.sizeThatFits(in: CGSize(width: 200, height: 100)).width, 200)
    }

    func testPicksAndMarksNothingForAnotherTool() throws {
        var picked: [String] = []
        let (host, c) = try shown("Pick colour") { picked.append($0) }
        XCTAssertEqual(c.selectedSegment, -1)
        c.selectedSegment = 1
        XCTAssertTrue(c.sendAction(c.action, to: c.target))
        XCTAssertEqual(picked, ["Rectangle"])
        withExtendedLifetime(host) {}
    }
}
#endif
