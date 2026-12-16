import SwiftUI

/**
 * Compact Long Exposure mode bar (T4.4): Bayer-backed scene presets (`Water`, `Sky`, `Remove people`, `Night steady`),
 * duration selector (`3s`–`30s`), optional `-2 EV` static highlight protection toggle (`HL`), and live
 * `StabilityAdvisor` hint. Adapts cleanly to both portrait and landscape layouts.
 */
struct LongExposureBar: View {
    @ObservedObject var vm: CameraViewModel
    let landscape: Bool

    private var locked: Bool { vm.isMerging || vm.switchingLens }

    var body: some View {
        VStack(spacing: landscape ? 4 : 6) {
            presetRow
            controlsRow
        }
        .padding(.horizontal, landscape ? 8 : 10)
        .padding(.vertical, landscape ? 6 : 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black.opacity(0.62))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cam.longExposure.bar")
    }

    private var presetRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: landscape ? 4 : 6) {
                ForEach(LongExposurePreset.availablePresets) { preset in
                    let active = vm.settings.longExposurePreset == preset
                    Button {
                        vm.setLongExposurePreset(preset)
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: preset.systemImage)
                                .font(.caption2.weight(.semibold))
                            Text(tr(preset.shortTitleKey))
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(active ? Color.black : Color.white.opacity(0.85))
                        .padding(.horizontal, landscape ? 7 : 9)
                        .frame(minHeight: 28)
                        .background(
                            Capsule().fill(active ? Color.cameraAccent : Color.white.opacity(0.12))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr(preset.titleKey))
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("cam.longExposure.preset.\(preset.rawValue)")
                }
            }
        }
    }

    private var controlsRow: some View {
        HStack(spacing: landscape ? 4 : 6) {
            ForEach(LongExposurePreset.durationOptions, id: \.self) { seconds in
                let active = vm.settings.longExposureDuration == seconds
                Button {
                    vm.setLongExposureDuration(seconds)
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text("\(seconds)s")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(active ? Color.black : Color.white.opacity(0.82))
                        .padding(.horizontal, landscape ? 6 : 8)
                        .frame(minHeight: 24)
                        .background(
                            Capsule().fill(active ? Color.white : Color.white.opacity(0.10))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("%s seconds", seconds))
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityIdentifier("cam.longExposure.dur.\(seconds)")
            }

            if !vm.settings.longExposurePreset.usesVideoPipeline {
                let hlOn = vm.settings.longExposureHighlightBracket
                Button {
                    vm.setLongExposureHighlightBracket(!hlOn)
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text("−2 EV")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(hlOn ? Color.black : Color.white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .frame(minHeight: 24)
                        .background(
                            Capsule().fill(hlOn ? Color.cameraAccent : Color.white.opacity(0.10))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Highlight protection"))
                .accessibilityValue(hlOn ? tr("Turned on") : tr("Turned off"))
                .accessibilityIdentifier("cam.longExposure.hl")
            }

            if vm.stabilityAvailable {
                let advice = vm.stabilityAdvice
                HStack(spacing: 3) {
                    Image(systemName: advice.state.systemImage)
                        .font(.caption2)
                    Text(tr(advice.state.labelKey))
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(advice.state == .handheld ? Color.white.opacity(0.75) : Color.cameraAccent)
                .padding(.horizontal, 6)
                .frame(minHeight: 24)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .accessibilityLabel(tr("%s, up to %s", tr(advice.state.labelKey), advice.maxShutterLabel))
                .accessibilityIdentifier("cam.longExposure.stability")
            }
        }
    }
}
