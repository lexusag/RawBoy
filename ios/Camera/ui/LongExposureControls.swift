import SwiftUI

/**
 * The Long Exposure choices, off the picture: upright a second capsule beside the film's name opens the presets and then
 * the durations in that row's place; sideways the LONG capsule opens a card with both rows. The Bayer presets end the
 * durations with `−2 EV` (static highlight protection).
 */
enum LongExposureStep {
    case presets, durations
}

/** The height of the portrait row and of the card's rows: a 44 pt target. */
private let longRowHeight: CGFloat = 44

/** Where the sideways LONG capsule is, for the card that opens beside it. */
struct LongCapsuleAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/** A capsule in a 44 pt target, sharing the row's width: white while picked. */
private struct LongChip: View {
    let title: String
    var selected = false
    /** The visible capsule's height, in the 44 pt target. */
    var capsule: CGFloat
    var fill = Color(white: 0.16)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(selected ? Color.black : Color.white)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity, minHeight: capsule, maxHeight: capsule)
                .background(Capsule().fill(selected ? Color.white : fill))
                .frame(minHeight: longRowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/** The collapsed choice beside the film's name, upright: "≈ Water · 5s". */
struct LongExposurePill: View {
    @ObservedObject var vm: CameraViewModel
    let fill: Color
    let open: () -> Void

    var body: some View {
        let preset = vm.settings.longExposurePreset
        let seconds = vm.settings.longExposureDuration
        let locked = vm.isMerging || vm.switchingLens
        Button(action: open) {
            HStack(spacing: 4) {
                Image(systemName: preset.systemImage).font(.caption.weight(.semibold))
                Text("\(tr(preset.shortTitleKey)) · \(tr("%ss", seconds))")
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.85))
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Capsule().fill(fill))
            .frame(minHeight: longRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .accessibilityLabel(tr("Long exposure"))
        .accessibilityValue("\(tr(preset.titleKey)), \(tr("%s seconds", seconds))")
        .accessibilityHint(tr("Opens presets and durations"))
        .accessibilityIdentifier("cam.longExposure.pill")
    }
}

/** The scene presets in one row. `picked` follows every tap, on the preset in force too. */
struct LongExposurePresetRow: View {
    @ObservedObject var vm: CameraViewModel
    var spacing: CGFloat = 6
    var capsule: CGFloat = 37
    var fill = Color(white: 0.16)
    var picked: () -> Void = {}

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(LongExposurePreset.availablePresets) { preset in
                let active = vm.settings.longExposurePreset == preset
                LongChip(title: tr(preset.shortTitleKey), selected: active, capsule: capsule, fill: fill) {
                    // The preset in force again keeps its duration: a new one brings its own.
                    if !active { vm.setLongExposurePreset(preset) }
                    UISelectionFeedbackGenerator().selectionChanged()
                    picked()
                }
                .accessibilityLabel(tr(preset.titleKey))
                .accessibilityIdentifier("cam.longExposure.preset.\(preset.rawValue)")
            }
        }
    }
}

/** The durations in one row, after the ‹ back to the presets (upright), before the Bayer presets' −2 EV. */
struct LongExposureDurationRow: View {
    @ObservedObject var vm: CameraViewModel
    var spacing: CGFloat = 6
    var capsule: CGFloat = 37
    var fill = Color(white: 0.16)
    var back: (() -> Void)? = nil
    let picked: () -> Void

    var body: some View {
        HStack(spacing: spacing) {
            if let back {
                LongChip(title: "‹", capsule: capsule, fill: fill, action: back)
                    .accessibilityLabel(tr("Back"))
                    .accessibilityIdentifier("cam.longExposure.back")
            }
            ForEach(LongExposurePreset.durationOptions, id: \.self) { seconds in
                LongChip(title: tr("%ss", seconds), selected: vm.settings.longExposureDuration == seconds, capsule: capsule,
                         fill: fill) {
                    vm.setLongExposureDuration(seconds)
                    UISelectionFeedbackGenerator().selectionChanged()
                    picked()
                }
                .accessibilityLabel(tr("%s seconds", seconds))
                .accessibilityIdentifier("cam.longExposure.dur.\(seconds)")
            }
            if !vm.settings.longExposurePreset.usesVideoPipeline {
                let on = vm.settings.longExposureHighlightBracket
                LongChip(title: "−2 EV", selected: on, capsule: capsule, fill: fill) {
                    vm.setLongExposureHighlightBracket(!on)
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                .accessibilityLabel(tr("Highlight protection"))
                .accessibilityValue(on ? tr("Turned on") : tr("Turned off"))
                .accessibilityIdentifier("cam.longExposure.hl")
            }
        }
    }
}

/** Sideways: both rows in a card beside the LONG capsule, over the picture's edge until a duration is picked. */
struct LongExposureCard: View {
    static let size = CGSize(width: 304, height: 112)

    @ObservedObject var vm: CameraViewModel
    let close: () -> Void

    var body: some View {
        let locked = vm.isMerging || vm.switchingLens
        VStack(spacing: 8) {
            LongExposurePresetRow(vm: vm, spacing: 4, capsule: longRowHeight)
            LongExposureDurationRow(vm: vm, spacing: 4, capsule: longRowHeight, picked: close)
        }
        .padding(8)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.75)))
        // A tap between the chips must not reach the viewfinder.
        .contentShape(Rectangle())
        .onTapGesture {}
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, close)
        .accessibilityIdentifier("cam.longExposure.card")
    }
}
