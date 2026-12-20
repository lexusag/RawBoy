import SwiftUI

/**
 The double exposure's status beside the film's name while it is on (FX): the blend ("Mix" or "Lighten"; a tap opens FX,
 where it is picked) and, once the first shot is held, "1/2" and a ✕ that lets it go so the next press takes a new first
 shot.
 */
struct DoubleExposurePill: View {
    /** How strongly the held first shot shows over the live picture. */
    static let ghostOpacity = 0.5

    @ObservedObject var vm: CameraViewModel
    let fill: Color
    /** Opens the FX panel, where the blend is picked or the double exposure turned off. */
    let onOpen: () -> Void

    var body: some View {
        let blend = vm.settings.doubleExposureBlend
        let held = vm.doubleFirstHeld
        HStack(spacing: 6) {
            Button(action: onOpen) {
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
            .accessibilityHint(tr("Opens the film effects"))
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

