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

    private var controls: [ManualControl] { ManualControl.offered(video: vm.videoMode) }
    /** The selected value, or EV where the selected one isn't offered (ISO and shutter in video). */
    private var current: ManualControl { ManualControl.current(selected, video: vm.videoMode) }
    /** EV does nothing while ISO and shutter are set by hand. */
    private func isOff(_ control: ManualControl) -> Bool { control == .ev && vm.manualExposure != nil }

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
            .padding(.horizontal, 16)
            dial(readout)
        }
    }

    /** The dial, and under it the row of usual values with the lock and AUTO at its right. */
    private func dial(_ readout: CameraViewModel.ManualReadout) -> some View {
        // Read once for the dial and its presets.
        let scale = scale(readout)
        return VStack(spacing: 0) {
            // A dial of its own for each value, so a drag never carries over to the next one.
            dialView(scale, readout).id(current)
            HStack(spacing: 0) {
                presetRow(scale)
                actions
            }
            .frame(height: 28)
            .padding(.horizontal, 8)
            // Room under the 28 pt row for the lower half of its 44 pt hit areas.
            .padding(.bottom, 8)
        }
    }

    // MARK: - Values

    private func name(_ control: ManualControl) -> String {
        switch control {
        case .iso: return "ISO"
        case .shutter: return tr("SHUTTER")
        case .wb: return tr("WB")
        case .ev: return "EV"
        }
    }

    private func spokenName(_ control: ManualControl) -> String {
        switch control {
        case .iso: return "ISO"
        case .shutter: return tr("Shutter speed")
        case .wb: return tr("White balance")
        case .ev: return tr("Exposure")
        }
    }

    private func text(_ control: ManualControl, _ readout: CameraViewModel.ManualReadout) -> String {
        switch control {
        case .iso: return readout.exposure.map { "\($0.iso)" } ?? Self.none
        case .shutter: return readout.exposure.map { CameraScreen.formatShutter($0.exposureNs) } ?? Self.none
        case .wb: return readout.kelvin.map(InfoReadout.kelvinText) ?? Self.none
        case .ev: return CameraScreen.formatExposure(vm.settings.exposureEv)
        }
    }

    /** Names, automatic values and AUTO while off: lighter than a plain gray, still apart from the white of held ones. */
    private static let autoGray = Color.white.opacity(0.8)

    /** A value the camera hasn't given yet. */
    private static let none = "—"

    /** Held by hand or locked, against automatic. */
    private func isManual(_ control: ManualControl) -> Bool {
        switch control {
        case .iso, .shutter: return vm.manualExposure != nil || vm.aeLock.isOn || vm.settings.exposureEv != 0
        case .wb: return vm.whiteBalanceShownLocked
        case .ev: return vm.settings.exposureEv != 0 || vm.aeLock.isOn
        }
    }

    private func state(_ control: ManualControl) -> String {
        if isOff(control) { return tr("Off while ISO and shutter are set by hand") }
        if !isManual(control) { return tr("Auto") }
        let byHand: Bool
        switch control {
        case .iso, .shutter: byHand = vm.manualExposure != nil
        case .wb: byHand = vm.manualWhite != nil
        case .ev: byHand = vm.settings.exposureEv != 0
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
            if ManualControl.tapReturnsToAuto(control, selected: selected, video: vm.videoMode) {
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
                    if !manual && !off { Text(verbatim: "A").font(.system(size: 9, weight: .semibold)) }
                }
                .foregroundStyle(isSelected ? NoticeColors.lock
                                 : known && manual ? Color.white : Self.autoGray)
            }
            // Over a bright scene the plate under the panel isn't enough.
            .shadow(color: .black.opacity(0.9), radius: 2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(off)
        .opacity(off ? 0.35 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenName(control))
        .accessibilityValue("\(text), \(state(control))")
        .accessibilityIdentifier("cam.value.\(control)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isSelected ? tr("Goes back to auto") : tr("Selects it"))
        .accessibilityActions {
            if !off { Button(tr("Automatic %s", spokenName(control))) { returnToAuto(control) } }
        }
    }

    /** `control` back to auto: the AUTO button and a second tap on its name. ISO and shutter go together, with EV. */
    private func returnToAuto(_ control: ManualControl) {
        switch control {
        case .iso, .shutter:
            vm.releaseManualExposure()
            vm.setExposure(0)
            vm.releaseExposure()
        case .wb: vm.setWhiteBalanceLock(false)
        case .ev:
            vm.setExposure(0)
            vm.releaseExposure()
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
        /** The steps of the usual values, with what the row writes for each. */
        var presets: [(step: Int, title: String)]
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
                                 set: { vm.setManualIso(stops[$0]) },
                                 presets: DialMath.presets(DialMath.isoPresets, range: range) { stops.firstIndex(of: $0) })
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
                                 set: { vm.setManualShutter(stops[$0]) },
                                 presets: DialMath.presets(DialMath.shutterPresets, range: range) {
                                     ViewfinderSwipe.nearestStop(1_000_000_000 / Int64($0), in: stops)
                                 })
        case .wb:
            // A tick every 100 K, a number every 500 K.
            let step = Int(ManualWhite.step)
            let range = Int(ManualWhite.minKelvin) / step...Int(ManualWhite.maxKelvin) / step
            return Scale(position: (readout.kelvin ?? 5000) / Double(step), steps: range, major: 5,
                         label: { "\($0 * step)" },
                         set: readout.kelvin == nil || !vm.canSetWhiteBalance ? nil : { setKelvin(Double($0 * step)) },
                         reset: { vm.setWhiteBalanceLock(false) },
                         presets: DialMath.presets(DialMath.kelvinPresets, range: range) { $0 / step }
                             .map { ($0, "\($0 * step)K") })
        case .ev:
            let thirds = Int(ExposureProgram.stepsPerEv)
            let range = -Int(ExposureProgram.rangeEv) * thirds...Int(ExposureProgram.rangeEv) * thirds
            let label = InfoReadout.evText(thirds:)
            return Scale(position: Double(vm.settings.exposureEv) * Double(thirds), steps: range, major: thirds,
                         label: label,
                         set: isOff(.ev) ? nil : { setExposure(Float($0) / Float(thirds)) },
                         reset: { setExposure(0) },
                         presets: DialMath.presets(DialMath.evPresets, range: range) { $0 * thirds }
                             .map { ($0, label($0)) })
        }
    }

    /** The ISO's or the shutter's scale; `presets` are steps, written as the dial labels them. */
    private func exposureScale(position: Double, steps: ClosedRange<Int>, label: @escaping (Int) -> String,
                               set: @escaping (Int) -> Void, presets: [Int]) -> Scale {
        let shutter = current == .shutter
        return Scale(position: position, steps: steps, major: 3, label: label,
                     set: !vm.canSetExposure ? nil : { step in
                         let before = vm.manualExposure
                         set(min(max(step, steps.lowerBound), steps.upperBound))
                         if vm.manualExposure != before { UISelectionFeedbackGenerator().selectionChanged() }
                     },
                     reset: { vm.releaseManualExposure() },
                     presets: presets.map { step in
                         // A preset is always a stop with its own camera name.
                         (step, shutter ? CameraScreen.formatShutter(ManualExposure.shutterStopsNs[step]) : label(step))
                     })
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

    /** The usual values: a tap jumps to one; the one that holds is on a plate, yellow when held. */
    private func presetRow(_ scale: Scale) -> some View {
        let held = isManual(current)
        // Automatic values aren't marked, but for EV, whose 0 is a setting like the others.
        let now = held || current == .ev
            ? scale.presets.first { abs(Double($0.step) - scale.position) < 0.5 }?.step : nil
        return HStack(spacing: 0) {
            ForEach(scale.presets, id: \.step) { preset in
                Button { scale.set?(preset.step) } label: {
                    Text(preset.title)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(preset.step == now && held ? NoticeColors.lock : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.9), radius: 2)
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(Capsule().fill(preset.step == now ? Color.white.opacity(0.18) : .clear))
                        // 44 pt to the finger, 28 pt to the eye.
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(spokenName(current)) \(preset.title)")
                .accessibilityAddTraits(preset.step == now ? .isSelected : [])
            }
        }
        .disabled(scale.set == nil)
        .opacity(scale.set == nil ? 0.35 : 1)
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

    @ViewBuilder private var actions: some View {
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
            LockToggleButton(locked: vm.aeLock.isOn, lockLabel: tr("Lock exposure"), unlockLabel: tr("Unlock exposure"),
                             onToggle: { on in if on { vm.lockExposure() } else { vm.releaseExposure() } })
                .disabled(isOff(.ev))
                .opacity(isOff(.ev) ? 0.35 : 1)
        }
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
    private static let height: CGFloat = bubble.height + 56
    private static let spacing: CGFloat = 16
    /** The ticks' middle line, from the top. */
    private static let line: CGFloat = bubble.height + 16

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
