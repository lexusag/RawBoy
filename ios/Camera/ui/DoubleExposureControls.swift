import SwiftUI

extension View {
    /**
     A medium tap when a press-and-hold has lasted long enough for its menu to open, as the focus lock gives. The
     system menus (Menu with a primary action, contextMenu) give no feedback of their own; the gesture runs beside them.
     */
    func hapticOnHold() -> some View {
        simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        })
    }
}

/**
 The double exposure's chip: beside the lens row (portrait, on its right, the quick DR pill's mirror) and in landscape's
 chip row after FX. Off it is a quiet outlined icon; on it is amber with the blend ("Mix", "Lighten", "Screen", or
 "Darken"), and "1/2" once the first shot is held. A tap switches it on (the last blend) or off; a hold picks the blend
 or turns it off.
 */
struct DoubleExposureChip: View {
    @ObservedObject var vm: CameraViewModel
    /** Landscape's 24 pt chip, as the film, B&W and FX chips, instead of portrait's 44 pt capsule. */
    var compact = false

    var body: some View {
        let on = vm.doubleExposureMode
        let blend = vm.settings.doubleExposureBlend
        let held = vm.doubleFirstHeld
        let text = on ? (held ? "1/2" : tr(blend.titleKey)) : nil
        return Menu {
            ForEach(DoubleExposureBlend.allCases, id: \.self) { b in
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    vm.setDoubleExposure(b)
                } label: {
                    Text(tr(b.titleKey))
                    Text(tr(b.subtitleKey))
                    if on && b == blend { Image(systemName: "checkmark") }
                }
            }
            if on {
                // Not destructive: nothing saved is lost, and the menu's red is under 4.5:1 on its dark grey.
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    vm.setDoubleExposure(nil)
                } label: { Text(tr("Turn off")) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square").font(.system(size: compact ? 11 : 13, weight: .semibold))
                if let text {
                    Text(text).font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                        .monospacedDigit().lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(on ? Color.cameraAccent : Color(white: 0.7))
            .padding(.horizontal, compact ? 10 : 12)
            .frame(minWidth: compact ? 0 : 44, minHeight: compact ? 24 : 44)
            .background(Capsule().fill(compact ? Color(white: 0.16).opacity(0.9) : Color.black.opacity(0.65)))
            // The landscape chip is 24 pt tall, so its hit area reaches past it.
            .padding(.vertical, compact ? 10 : 0)
            .contentShape(Rectangle())
            .padding(.vertical, compact ? -10 : 0)
        } primaryAction: {
            UISelectionFeedbackGenerator().selectionChanged()
            vm.setDoubleExposure(on ? nil : blend)
        }
        .buttonStyle(.plain)
        .hapticOnHold()
        // Not while a shot merges, the lens switches or the camera isn't ready: the mode change would be ignored.
        .disabled(vm.isMerging || vm.switchingLens || vm.status != .ready)
        .accessibilityLabel(tr("Double exposure"))
        .accessibilityValue(on ? (held ? tr("%s, first shot taken", tr(blend.titleKey)) : tr(blend.titleKey)) : tr("Off"))
        .accessibilityHint(tr("Double tap to switch on or off. Hold for more choices"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("cam.double.chip")
    }
}

/**
 Beside the film's name once the first shot is held: "Mix · 1/2" (what the chip's blend is) and a ✕ that lets the shot
 go, so the next press takes a new first shot.
 */
struct DoubleExposurePill: View {
    @ObservedObject var vm: CameraViewModel
    let fill: Color

    var body: some View {
        let blend = vm.settings.doubleExposureBlend
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "square.on.square").font(.caption.weight(.semibold))
                Text("\(tr(blend.titleKey)) · 1/2")
                    .font(.subheadline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(Color.cameraAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: 32)
            .background(Capsule().fill(fill))
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tr("Double exposure"))
            .accessibilityValue(tr("%s, first shot taken", tr(blend.titleKey)))
            .accessibilityIdentifier("cam.double.pill")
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
