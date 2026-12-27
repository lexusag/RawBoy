#if os(macOS)
import AppKit
import SwiftUI

/**
 * A segmented control whose segments are as wide as their words. SwiftUI's segmented Picker gives every segment the widest
 * one's width and never less, so five of them asked for more than the side panel has, and the whole panel grew past both its
 * edges with them. This one takes the width it is given.
 */
public struct FittedSegments<T: Hashable>: NSViewRepresentable {
    let title: String
    let items: [(value: T, label: String)]
    /** None is marked while this isn't one of the items. */
    let selection: T
    let onPick: (T) -> Void

    public init(_ title: String, _ items: [(value: T, label: String)], selection: T, onPick: @escaping (T) -> Void) {
        self.title = title
        self.items = items
        self.selection = selection
        self.onPick = onPick
    }

    public final class Coordinator: NSObject {
        var pick: (Int) -> Void = { _ in }

        @objc func picked(_ sender: NSSegmentedControl) { pick(sender.selectedSegment) }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeNSView(context: Context) -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: items.map(\.label), trackingMode: .selectOne, target: context.coordinator,
                                   action: #selector(Coordinator.picked(_:)))
        c.controlSize = .small
        c.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        c.segmentDistribution = .fillProportionally
        // Graphite, as neutralSegments: amber is for values and the one main action.
        c.selectedSegmentBezelColor = NSColor(srgbRed: 0x4A / 255, green: 0x4A / 255, blue: 0x52 / 255, alpha: 1)
        c.setContentHuggingPriority(.defaultLow, for: .horizontal)
        c.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        c.setAccessibilityLabel(title)
        return c
    }

    public func updateNSView(_ c: NSSegmentedControl, context: Context) {
        let values = items.map(\.value)
        context.coordinator.pick = { [onPick] i in if values.indices.contains(i) { onPick(values[i]) } }
        for (i, item) in items.enumerated() where c.label(forSegment: i) != item.label { c.setLabel(item.label, forSegment: i) }
        let selected = values.firstIndex(of: selection) ?? -1
        if c.selectedSegment != selected { c.selectedSegment = selected }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context: Context) -> CGSize? {
        let own = nsView.intrinsicContentSize
        return CGSize(width: proposal.replacingUnspecifiedDimensions(by: own).width, height: own.height)
    }
}
#else
import SwiftUI
import UIKit

/**
 * A segmented control whose segments are as wide as their words (UIKit counterpart of the macOS FittedSegments).
 * SwiftUI's segmented Picker gives every segment the widest one's width, which pushes a narrow panel wide when one
 * label is longer (e.g. "Film stock"); `apportionsSegmentWidthsByContent` fits each segment to its own label, and
 * `sizeThatFits` takes the width it is given.
 */
public struct FittedSegments<T: Hashable>: UIViewRepresentable {
    let title: String
    let items: [(value: T, label: String)]
    /** None is marked while this isn't one of the items. */
    let selection: T
    let onPick: (T) -> Void

    public init(_ title: String, _ items: [(value: T, label: String)], selection: T, onPick: @escaping (T) -> Void) {
        self.title = title
        self.items = items
        self.selection = selection
        self.onPick = onPick
    }

    public final class Coordinator: NSObject {
        var pick: (Int) -> Void = { _ in }

        @objc func picked(_ sender: UISegmentedControl) { pick(sender.selectedSegmentIndex) }
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> UISegmentedControl {
        let c = UISegmentedControl(items: items.map(\.label))
        c.apportionsSegmentWidthsByContent = true
        c.addTarget(context.coordinator, action: #selector(Coordinator.picked(_:)), for: .valueChanged)
        c.setContentHuggingPriority(.defaultLow, for: .horizontal)
        c.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        c.accessibilityLabel = title
        return c
    }

    public func updateUIView(_ c: UISegmentedControl, context: Context) {
        let values = items.map(\.value)
        context.coordinator.pick = { [onPick] i in if values.indices.contains(i) { onPick(values[i]) } }
        if c.numberOfSegments != items.count {
            c.removeAllSegments()
            for (i, item) in items.enumerated() { c.insertSegment(withTitle: item.label, at: i, animated: false) }
        } else {
            for (i, item) in items.enumerated() where c.titleForSegment(at: i) != item.label {
                c.setTitle(item.label, forSegmentAt: i)
            }
        }
        let selected = values.firstIndex(of: selection) ?? UISegmentedControl.noSegment
        if c.selectedSegmentIndex != selected { c.selectedSegmentIndex = selected }
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        let own = uiView.intrinsicContentSize
        return CGSize(width: proposal.replacingUnspecifiedDimensions(by: own).width, height: own.height)
    }
}
#endif
