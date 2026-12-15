import RawBoyEngine
import SwiftUI

/**
 * The manual panel (the adjust button, design page 09): ISO, shutter speed, white balance and exposure compensation;
 * under them the selected one's dial, and under that a row of its usual values with its lock and AUTO, one stack at the
 * viewfinder's bottom, upright or sideways. The selected value's name and number are yellow;
 * the others are white while held by hand or locked, and gray with a small "A" while automatic. A tap on a name selects
 * it; a tap on the selected one's name puts it back to auto.
 *
 * The dial's pointer stands still and the ticks move under it with the finger. Every dial is dragged; white balance also
 * locks where it is (LOCK), and so does the exposure (the lock under EV). Dragging ISO or shutter speed takes both over
 * from auto exposure (EV is off meanwhile). Video has no ISO and shutter. With the flash on, or on a lens without RAW,
 * ISO and shutter only show: their dials move by themselves.
 */
struct ManualPanel: View {
    @ObservedObject var vm: CameraViewModel
    @Binding var selected: ManualControl

    private var controls: [ManualControl] { ManualControl.available(videoMode: vm.videoMode) }
    private var current: ManualControl { controls.contains(selected) ? selected : .ev }
    /** EV is off while ISO and shutter are set by hand (video stays digital); DR is off on video, flash, manual, or JPEG-only. */
    private func isOff(_ control: ManualControl) -> Bool {
        switch control {
        case .ev: return vm.manualExposure != nil && !vm.videoMode
        case .dr: return vm.videoMode || vm.manualExposure != nil || vm.flashFires || vm.isJpegOnly
        default: return false
        }
    }

    var body: some View {
        // The camera's exposure and white balance aren't published: the panel looks at them a few times a second, as
        // the focus ring does, and nothing else redraws with it.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            content(vm.manualReadout())
        }
    }

    private func content(_ readout: CameraViewModel.ManualReadout) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(controls, id: \.self) { value($0, readout) }
            }
            .padding(.horizontal, 8)
            dial(readout)
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
        // A light shade, fading out sideways, so it has no card edges over the picture.
        .background(LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black.opacity(0.45), location: 0.22),
                                           .init(color: .black.opacity(0.45), location: 0.78),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing))
    }

    /** The dial, with the lock at its left end and AUTO at its right, on the ticks' line (or the 3-step DR selector). */
    @ViewBuilder
    private func dial(_ readout: CameraViewModel.ManualReadout) -> some View {
        if current == .dr {
            drPicker
        } else {
            HStack(alignment: .top, spacing: 0) {
                lock
                    .frame(width: Self.side, height: 44)
                    .padding(.top, DialScale.line - 22)
                // A dial of its own for each value, so a drag never carries over to the next one.
                dialView(scale(readout), readout).id(current)
                auto
                    .frame(width: Self.side, height: 44)
                    .padding(.top, DialScale.line - 22)
            }
            .padding(.horizontal, 4)
        }
    }

    /** 3-option Off / +1 / +2 selector for Highlight Protection (`DR`), matching `DialScale.height` so the panel doesn't jump. */
    private var drPicker: some View {
        let off = isOff(.dr)
        return HStack(spacing: 12) {
            ForEach(HighlightProtection.allCases, id: \.self) { option in
                let isSelected = vm.settings.highlightProtection == option
                Button {
                    UISelectionFeedbackGenerator().selectionChanged()
                    vm.setHighlightProtection(option)
                } label: {
                    Text(option.shortLabel)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isSelected ? Color.black : Color.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(isSelected ? NoticeColors.lock : Color.white.opacity(0.16)))
                        .frame(minWidth: 64, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(off)
                .accessibilityLabel("\(tr("Highlight protection")) \(option.spokenLabel)")
                .accessibilityIdentifier("cam.dr.\(option.rawValue)")
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .opacity(off ? 0.35 : 1)
        .frame(maxWidth: .infinity)
        .frame(height: DialScale.height)
    }

    /** The lock's and AUTO's width; the same on both sides, so the dial's pointer stays at the middle. */
    private static let side: CGFloat = 56

    // MARK: - Values

    private func name(_ control: ManualControl) -> String {
        switch control {
        case .iso: return "ISO"
        case .shutter: return tr("SHUTTER")
        case .wb: return tr("WB")
        case .ev: return "EV"
        case .dr: return "DR"
        }
    }

    private func spokenName(_ control: ManualControl) -> String {
        switch control {
        case .iso: return "ISO"
        case .shutter: return tr("Shutter speed")
        case .wb: return tr("White balance")
        case .ev: return tr("Exposure")
        case .dr: return tr("Highlight protection")
        }
    }

    private func text(_ control: ManualControl, _ readout: CameraViewModel.ManualReadout) -> String {
        switch control {
        case .iso: return readout.exposure.map { "\($0.iso)" } ?? Self.none
        case .shutter:
            guard let exposure = readout.exposure else { return Self.none }
            if !vm.videoMode { return CameraScreen.formatShutter(exposure.exposureNs) }
            return ShutterAngle.label(vm.manualExposure?.angle
                ?? ShutterAngle.angle(ns: exposure.exposureNs, fps: vm.videoFps))
        case .wb: return readout.kelvin.map(InfoReadout.kelvinText) ?? Self.none
        case .ev: return CameraScreen.formatExposure(vm.settings.exposureEv)
        case .dr: return vm.settings.highlightProtection.shortLabel
        }
    }

    /** Names, automatic values and AUTO while off: lighter than a plain gray, still apart from the white of held ones. */
    private static let autoGray = Color.white.opacity(0.8)

    /** A value the camera hasn't given yet. */
    private static let none = "—"

    /** Held by hand or locked, against automatic. */
    private func isManual(_ control: ManualControl) -> Bool {
        switch control {
        case .iso: return vm.manualExposure.map { !$0.autoIso } ?? vm.aeLock.isOn
        case .shutter: return vm.manualExposure != nil || vm.aeLock.isOn
        case .wb: return vm.whiteBalanceShownLocked
        case .ev: return vm.settings.exposureEv != 0 || vm.aeLock.isOn
        case .dr: return vm.settings.highlightProtection != .off
        }
    }

    private func state(_ control: ManualControl) -> String {
        if isOff(control) {
            if control == .dr {
                if vm.manualExposure != nil { return tr("Off while ISO and shutter are set by hand") }
                if vm.flashFires { return tr("Off while flash is on") }
                if vm.isJpegOnly { return tr("RAW lenses only") }
            }
            return tr("Off while ISO and shutter are set by hand")
        }
        if control == .dr {
            return isManual(.dr) ? tr("Set by hand") : tr("Off")
        }
        if !isManual(control) { return tr("Auto") }
        let byHand: Bool
        switch control {
        case .iso, .shutter: byHand = vm.manualExposure != nil
        case .wb: byHand = vm.manualWhite != nil
        case .ev: byHand = vm.settings.exposureEv != 0
        case .dr: byHand = vm.settings.highlightProtection != .off
        }
        return byHand ? tr("Set by hand") : tr("Locked")
    }

    private func value(_ control: ManualControl, _ readout: CameraViewModel.ManualReadout) -> some View {
        let manual = isManual(control)
        let isSelected = control == current
        let off = isOff(control)
        let text = text(control, readout)
        // Nothing to show yet: gray, whatever holds it.
        let known = text != Self.none
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if ManualControl.tapReturnsToAuto(control, selected: selected) {
                returnToAuto(control)
            } else {
                selected = control
            }
        } label: {
            VStack(spacing: 2) {
                Text(name(control))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? NoticeColors.lock : Self.autoGray)
                HStack(alignment: .top, spacing: 1) {
                    Text(text).font(.body.weight(isSelected ? .semibold : .regular).monospacedDigit())
                    if !manual && !off && control != .dr {
                        Text(verbatim: "A").font(.system(size: 9, weight: .semibold))
                    }
                }
                .foregroundStyle(isSelected ? NoticeColors.lock
                                 : known && manual ? Color.white : Self.autoGray)
            }
            // Over a bright scene the plate under the panel isn't enough.
            .shadow(color: .black.opacity(0.9), radius: 2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(off)
        .opacity(off ? 0.35 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(control))
        .accessibilityValue("\(control == .dr ? vm.settings.highlightProtection.spokenLabel : text), \(state(control))")
        .accessibilityIdentifier("cam.value.\(control)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isSelected ? (control == .dr ? tr("Turns it off") : tr("Goes back to auto")) : tr("Selects it"))
        .accessibilityActions {
            if !off {
                let actionLabel = control == .dr
                    ? tr("Turn off %s", spokenName(control))
                    : tr("Automatic %s", spokenName(control))
                Button(actionLabel) { returnToAuto(control) }
            }
        }
    }

    /** `control` back to auto (or Off for DR): the AUTO button and a second tap on its name. ISO and shutter go together, with EV. */
    private func returnToAuto(_ control: ManualControl) {
        switch control {
        // In video ISO alone goes back to auto, under the held shutter.
        case .iso where vm.videoMode && vm.manualExposure != nil: vm.setAutoIso()
        case .iso, .shutter:
            vm.releaseManualExposure()
            if !vm.videoMode { vm.setExposure(0) }
            vm.releaseExposure()
        case .wb: vm.setWhiteBalanceLock(false)
        case .ev:
            vm.setExposure(0)
            vm.releaseExposure()
        case .dr:
            vm.setHighlightProtection(.off)
        }
    }

    // MARK: - Dial

    /** Full-stop shutter speeds as cameras name them; index 0 is 1/8000 s. */
    private static let shutterStops = ["1/8000", "1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60",
                                       "1/30", "1/15", "1/8", "1/4", "1/2", "1\"", "2\""]

    /** One value's scale: steps are its ticks, and `set` takes one. */
    private struct Scale {
        /** Where the pointer stands now. */
        var position: Double
        var steps: ClosedRange<Int>
        /** A number stands under every `major`th tick. */
        var major: Int
        var label: (Int) -> String
        /** nil where the value can't be set now: the dial only shows. */
        var set: ((Int) -> Void)?
        var reset: () -> Void
    }

    private func scale(_ readout: CameraViewModel.ManualReadout) -> Scale {
        switch current {
        case .iso:
            // Thirds of a stop; steps index `isoStops`.
            let stops = ManualExposure.isoStops
            let range = readout.isoRange.upperBound > 0
                ? ManualExposure.indices(of: stops.map(Float.init), in: readout.isoRange) : 0...(stops.count - 1)
            // By hand the pointer is on the value's tick; automatic it goes where the camera's own value lies.
            let iso = readout.exposure?.iso
            let position = vm.manualExposure != nil
                ? Double(ViewfinderSwipe.nearestStop(Int64(iso ?? 100), in: stops.map(Int64.init)))
                : 3 * log2(Double(max(iso ?? 100, 1)) / 100) + 6
            return exposureScale(position: position, steps: range, label: { "\(stops[$0])" },
                                 set: { vm.setManualIso(stops[$0]) })
        case .shutter where vm.videoMode:
            let angles = ShutterAngle.stops(fps: vm.videoFps,
                                            mainsHz: ShutterAngle.mainsHz(region: Locale.current.region?.identifier))
            let now = vm.manualExposure?.angle
                ?? ShutterAngle.angle(ns: readout.exposure?.exposureNs ?? 0, fps: vm.videoFps)
            let nearest = angles.indices.min { abs(angles[$0] - now) < abs(angles[$1] - now) } ?? 0
            return exposureScale(position: Double(nearest), steps: 0...(angles.count - 1),
                                 label: { ShutterAngle.label(angles[min(max($0, 0), angles.count - 1)]) },
                                 set: { vm.setShutterAngle(angles[$0]) })
        case .shutter:
            // Thirds of a stop; steps index `shutterStopsNs`, of which 39 is 1 s.
            let stops = ManualExposure.shutterStopsNs
            let range = readout.exposureRangeNs.upperBound > 0
                ? ManualExposure.indices(of: stops, in: readout.exposureRangeNs) : 0...(stops.count - 1)
            let ns = readout.exposure?.exposureNs ?? 15_625_000
            let position = vm.manualExposure != nil
                ? Double(ViewfinderSwipe.nearestStop(ns, in: stops)) : 3 * log2(max(Double(ns), 1) / 1e9) + 39
            return exposureScale(position: position, steps: range,
                                 label: { Self.shutterStops[min(max($0 / 3, 0), Self.shutterStops.count - 1)] },
                                 set: { vm.setManualShutter(stops[$0]) })
        case .wb:
            // A tick every 100 K, a number every 500 K.
            let step = Int(ManualWhite.step)
            let range = Int(ManualWhite.minKelvin) / step...Int(ManualWhite.maxKelvin) / step
            return Scale(position: (readout.kelvin ?? 5000) / Double(step), steps: range, major: 5,
                         label: { "\($0 * step)" },
                         set: readout.kelvin == nil || !vm.canSetWhiteBalance ? nil : { setKelvin(Double($0 * step)) },
                         reset: { vm.setWhiteBalanceLock(false) })
        case .ev:
            let thirds = Int(ExposureProgram.stepsPerEv)
            let range = -Int(ExposureProgram.rangeEv) * thirds...Int(ExposureProgram.rangeEv) * thirds
            let label = InfoReadout.evText(thirds:)
            return Scale(position: Double(vm.settings.exposureEv) * Double(thirds), steps: range, major: thirds,
                         label: label,
                         set: isOff(.ev) ? nil : { setExposure(Float($0) / Float(thirds)) },
                         reset: { setExposure(0) })
        case .dr:
            let all = HighlightProtection.allCases
            return Scale(position: Double(vm.settings.highlightProtection.rawValue), steps: 0...(all.count - 1), major: 1,
                         label: { (HighlightProtection(rawValue: $0) ?? .off).shortLabel },
                         set: isOff(.dr) ? nil : { vm.setHighlightProtection(HighlightProtection(rawValue: $0) ?? .off) },
                         reset: { vm.setHighlightProtection(.off) })
        }
    }

    /** The ISO's or the shutter's scale. */
    private func exposureScale(position: Double, steps: ClosedRange<Int>, label: @escaping (Int) -> String,
                               set: @escaping (Int) -> Void) -> Scale {
        return Scale(position: position, steps: steps, major: 3, label: label,
                     set: !vm.canSetExposure ? nil : { step in
                         let before = vm.manualExposure
                         set(min(max(step, steps.lowerBound), steps.upperBound))
                         if vm.manualExposure != before { UISelectionFeedbackGenerator().selectionChanged() }
                     },
                     reset: { vm.releaseManualExposure() })
    }

    private func dialView(_ scale: Scale, _ readout: CameraViewModel.ManualReadout) -> some View {
        let text = text(current, readout)
        let off = isOff(current)
        return DialScale(position: scale.position, steps: scale.steps, major: scale.major, text: text,
                         label: scale.label, onMove: scale.set, onReset: scale.set == nil ? nil : scale.reset)
            .opacity(off ? 0.35 : 1)
            .accessibilityElement()
            .accessibilityLabel(spokenName(current))
            .accessibilityValue(off ? state(.ev) : current == .ev
                                ? CameraScreen.formatExposure(vm.settings.exposureEv) + " EV" : "\(text), \(state(current))")
            // A dial that only shows offers VoiceOver nothing to do.
            .modifier(DialActions(move: scale.set.map { set in
                { by in set(DialMath.snap(scale.position, range: scale.steps) + by) }
            }, reset: scale.reset))
    }

    private func setExposure(_ ev: Float) {
        let before = vm.settings.exposureEv
        // EV's scale stops at its ends.
        vm.setExposure(min(max(ev, -ExposureProgram.rangeEv), ExposureProgram.rangeEv))
        if vm.settings.exposureEv != before { UISelectionFeedbackGenerator().selectionChanged() }
    }

    private func setKelvin(_ kelvin: Double) {
        let before = vm.manualWhite
        vm.setWhiteBalanceKelvin(kelvin)
        if vm.manualWhite != before { UISelectionFeedbackGenerator().selectionChanged() }
    }

    // MARK: - Locks and AUTO

    @ViewBuilder private var lock: some View {
        if current == .wb {
            // The same round button as the exposure lock under EV (design system: one lock component).
            LockToggleButton(locked: vm.whiteBalanceShownLocked, lockLabel: tr("Lock white balance"),
                             unlockLabel: tr("Unlock white balance"),
                             onToggle: { on in vm.setWhiteBalanceLock(on) })
                .disabled(!vm.canSetWhiteBalance)
                .opacity(vm.canSetWhiteBalance ? 1 : 0.35)
        }
        // AE LOCK at the exposure as it is, as a press and hold does; off with ISO and shutter by hand, as EV is.
        if current == .ev {
            LockToggleButton(locked: vm.aeLock.isShown, lockLabel: tr("Lock exposure"), unlockLabel: tr("Unlock exposure"),
                             onToggle: { on in if on { vm.lockExposure() } else { vm.releaseExposure() } })
                .disabled(isOff(.ev))
                .opacity(isOff(.ev) ? 0.35 : 1)
        }
    }

    private var auto: some View {
        // Filled while automatic holds (as ZoomSelector marks the active lens); yellow stays for held values.
        action("AUTO", on: !isManual(current) && !isOff(current), color: .black, filled: true,
               label: tr("Automatic %s", spokenName(current))) { returnToAuto(current) }
        .disabled(isOff(current))
        .opacity(isOff(current) ? 0.35 : 1)
    }

    /**
     * A text button: `on` = that is what holds now, in `color`; `filled` puts it on a light capsule then (ZoomSelector's selected fill). Off, it is plain
     * gray text.
     */
    private func action(_ title: String, on: Bool, color: Color, filled: Bool = false, label: String,
                        perform: @escaping () -> Void) -> some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            perform()
        } label: {
            Text(tr(title))
                .font(.caption.weight(.semibold))
                .foregroundStyle(on ? color : Self.autoGray)
                // The black title on its light capsule needs none.
                .shadow(color: on && filled ? .clear : .black.opacity(0.9), radius: 2)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(on && filled ? Color(white: 0.82) : .clear))
                .frame(minWidth: 48, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/** A round lock button in its own 44 pt hit area: yellow only while locked. */
private struct LockToggleButton: View {
    let locked: Bool
    let lockLabel: String
    let unlockLabel: String
    let onToggle: (Bool) -> Void

    var body: some View {
        Button {
            UISelectionFeedbackGenerator().selectionChanged()
            onToggle(!locked)
        } label: {
            Image(systemName: locked ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(locked ? Color.black : .white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(locked ? NoticeColors.lock : Color.white.opacity(0.14)))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(locked ? unlockLabel : lockLabel)
        .accessibilityAddTraits(locked ? .isSelected : [])
    }
}

/**
 * The dial: a yellow pointer that stands at the middle with the value in a yellow bubble on it, and ticks (a number
 * under every `major`th) that move under it with the finger, fading to nothing towards both ends. With `onMove` a drag turns
 * it (a double tap resets); without it the dial only shows.
 */
private struct DialScale: View {
    let position: Double
    let steps: ClosedRange<Int>
    let major: Int
    /** The value as the bubble writes it. */
    let text: String
    let label: (Int) -> String
    var onMove: ((Int) -> Void)?
    var onReset: (() -> Void)?
    /** The position when the drag began, and where the finger has turned the dial to, between two ticks too. */
    @State private var dragFrom: Double?
    @State private var dragTo: Double?
    /** Resets itself when a drag ends or is cancelled (a system gesture), which `onEnded` doesn't hear of. */
    @GestureState private var dragging = false

    private static let bubble = CGSize(width: 64, height: 22)
    /** The ticks' and numbers' 56 pt under the bubble. */
    static let height: CGFloat = bubble.height + 56
    private static let spacing: CGFloat = 16
    /** The ticks' middle line, from the top. */
    static let line: CGFloat = bubble.height + 16

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { context, size in
                let at = dragTo ?? DialMath.clamp(position, to: steps)
                let middle = size.width / 2
                guard let shown = DialMath.visible(position: at, spacing: Self.spacing, reach: middle + 24,
                                                   range: steps) else { return }
                for i in shown {
                    let x = middle + CGFloat(DialMath.offset(of: i, position: at, spacing: Self.spacing))
                    let isMajor = i % major == 0
                    let length: CGFloat = isMajor ? 16 : 8
                    let tick = CGRect(x: x - 0.75, y: Self.line - length / 2, width: 1.5, height: length)
                    context.fill(Path(tick), with: .color(.white.opacity(isMajor ? 0.9 : 0.55)))
                    if isMajor {
                        context.draw(Text(label(i)).font(.caption2.monospacedDigit()).foregroundColor(.white),
                                     at: CGPoint(x: x, y: Self.line + 19))
                    }
                }
            }
            // Over the whole width: full only at the middle.
            .mask(LinearGradient(colors: [.clear, .black, .clear], startPoint: .leading, endPoint: .trailing))
            .shadow(color: .black.opacity(0.9), radius: 1)
            .shadow(color: .black.opacity(0.6), radius: 3)
            // The bubble and the pointer under it, down to the ticks' foot.
            VStack(spacing: 0) {
                Text(text)
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 4)
                    .frame(width: Self.bubble.width, height: Self.bubble.height)
                    .background(Capsule().fill(NoticeColors.lock))
                Rectangle().fill(NoticeColors.lock)
                    .frame(width: 2.5, height: Self.line + 12 - Self.bubble.height)
            }
            .shadow(color: .black.opacity(0.6), radius: 2)
            .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onReset?() }
        .gesture(
            DragGesture(minimumDistance: 4)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag in
                    guard let onMove else { return }
                    // A drag that starts downwards closes the panel: it must not nudge the value on its way.
                    if dragFrom == nil && abs(drag.translation.height) > abs(drag.translation.width) { return }
                    let start = dragFrom ?? DialMath.clamp(position, to: steps)
                    if dragFrom == nil { dragFrom = start }
                    let to = DialMath.position(from: start, travel: -drag.translation.width, spacing: Self.spacing,
                                               range: steps)
                    dragTo = to
                    onMove(DialMath.snap(to, range: steps))
                }
        )
        .onChange(of: dragging) { _, on in
            guard !on else { return }
            dragFrom = nil
            dragTo = nil
        }
    }
}

/** VoiceOver's swipes and Reset on a dial; neither where it can't be set (`move` nil). */
private struct DialActions: ViewModifier {
    let move: ((Int) -> Void)?
    let reset: () -> Void

    func body(content: Content) -> some View {
        if let move {
            content
                .accessibilityAdjustableAction { move($0 == .increment ? 1 : -1) }
                .accessibilityAction(named: tr("Reset")) { reset() }
        } else {
            content
        }
    }
}
