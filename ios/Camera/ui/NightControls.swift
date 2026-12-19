import SwiftUI

/**
 * Night (PHOTO mode), off the picture: upright a capsule beside the film's name, offered when the scene is dark; a tap
 * opens Off · Auto · 2 · 4 · 8 s in that row's place. It is the user's choice alone: the app never turns Night on.
 */
private let nightRowHeight: CGFloat = 44

/** The capsule beside the film's name: "☾ Night" (dim, offered), "☾ Night · Auto" (yellow, chosen). */
struct NightPill: View {
    @ObservedObject var vm: CameraViewModel
    let fill: Color
    let open: () -> Void

    var body: some View {
        let mode = vm.nightMode
        let locked = vm.isMerging || vm.switchingLens
        Button(action: open) {
            HStack(spacing: 4) {
                Image(systemName: "moon.fill").font(.caption.weight(.semibold))
                Text(mode.isOn ? "\(tr("Night")) · \(tr(mode.shortLabel))" : tr("Night"))
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(mode.isOn ? Color.cameraAccent : Color.white.opacity(0.85))
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Capsule().fill(fill))
            // The capsule is 32 pt; the touch target is 44.
            .frame(minHeight: nightRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(locked)
        .opacity(locked ? 0.5 : 1)
        .accessibilityLabel(tr("Night"))
        .accessibilityValue(tr(mode.shortLabel))
        .accessibilityHint(tr("Opens the Night choices"))
        .accessibilityAddTraits(mode.isOn ? .isSelected : [])
        .accessibilityIdentifier("cam.night.pill")
    }
}

/** Off · Auto · 2s · 4s · 8s in one row of 44 pt targets; `picked` follows every tap, on the choice in force too. */
struct NightChoiceRow: View {
    @ObservedObject var vm: CameraViewModel
    var fill = Color(white: 0.16)
    let picked: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(NightMode.choices, id: \.self) { mode in
                let selected = vm.nightMode == mode
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    vm.setNightMode(mode)
                    picked()
                } label: {
                    Text(tr(mode.shortLabel))
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(selected ? Color.black : Color.white)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, minHeight: 37, maxHeight: 37)
                        .background(Capsule().fill(selected ? Color.white : fill))
                        .frame(minHeight: nightRowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode == .off || mode == .auto ? tr(mode.shortLabel)
                                    : tr("%s seconds", Int(mode.seconds ?? 0)))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("cam.night.choice.\(mode.rawValue)")
            }
        }
    }
}
