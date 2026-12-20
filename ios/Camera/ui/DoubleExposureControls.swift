import SwiftUI

/**
 Double exposure's capsule beside the film's name (while the PHOTO switch is on): the blend ("Mix" or "Lighten", a tap switches) and, once the first shot is
 held, "1/2" and a ✕ that lets it go so the next press takes a new first shot.
 */
struct DoubleExposurePill: View {
    /** How strongly the held first shot shows over the live picture. */
    static let ghostOpacity = 0.5

    @ObservedObject var vm: CameraViewModel
    let fill: Color

    var body: some View {
        let blend = vm.settings.doubleExposureBlend
        let held = vm.doubleFirstHeld
        HStack(spacing: 6) {
            Button(action: {
                UISelectionFeedbackGenerator().selectionChanged()
                vm.cycleDoubleExposureBlend()
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "square.on.square").font(.caption.weight(.semibold))
                    Text(held ? "\(tr(blend.titleKey)) · 1/2" : tr(blend.titleKey))
                        .font(.subheadline.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(Color.cameraAccent)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(Capsule().fill(fill))
                // The capsule is 32 pt; the touch target is 44.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel(tr("Double exposure"))
            .accessibilityValue(held ? tr("%s, first shot taken", tr(blend.titleKey)) : tr(blend.titleKey))
            .accessibilityHint(tr("Switches the blend"))
            .accessibilityIdentifier("cam.double.pill")
            if held {
                Button(action: vm.discardDoubleExposure) {
                    Image(systemName: "xmark").font(.caption.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(fill))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Discard the first shot"))
                .accessibilityIdentifier("cam.double.discard")
            }
        }
    }
}

/**
 Double exposure's switch in the stock tray, beside Film and B&W (two squares, filled while on): PHOTO's next two presses
 make one picture. Mirrors Android's DoubleExposureToggle.
 */
struct DoubleExposureToggle: View {
    let on: Bool
    let onChange: (Bool) -> Void

    var body: some View {
        Button { onChange(!on) } label: {
            Image(systemName: "square.on.square").font(.system(size: 16, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .frame(width: 36, height: 36)
                .background(RoundedRectangle(cornerRadius: 10).fill(on ? Color.white : Color(white: 0.16)))
                // 44 pt touch target, as the Film and B&W toggles.
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -4)
        .accessibilityLabel(tr("Double exposure"))
        .accessibilityValue(on ? tr("On") : tr("Off"))
        .accessibilityIdentifier("tray.double")
    }
}
