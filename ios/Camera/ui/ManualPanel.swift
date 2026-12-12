import RawBoyEngine
import SwiftUI

/** The values of the manual panel, in the order they stand in it. */
enum ManualControl: CaseIterable { case iso, shutter, wb, ev }

/**
 * The manual panel (the adjust button): ISO, shutter speed, white balance and exposure compensation, and under them one
 * tick scale for the selected value with AUTO. `vertical` is the landscape column: the values one under another and the
 * scale standing beside them. A value in yellow is held by hand or locked; a gray one with a small "A" is automatic.
 *
 * Every scale is dragged; white balance also locks where it is (LOCK), and so does the exposure (the lock under EV). Dragging ISO or shutter speed takes both over
 * from auto exposure (EV is off meanwhile). Video has no ISO and shutter. With the flash on, or on a lens without RAW,
 * ISO and shutter only show: their scales move by themselves.
 */
struct ManualPanel: View {
    @ObservedObject var vm: CameraViewModel
    @Binding var selected: ManualControl
    var vertical = false

    private var controls: [ManualControl] { vm.videoMode ? [.wb, .ev] : ManualControl.allCases }
    /** The selected value, or EV where the selected one isn't offered (ISO and shutter in video). */
    private var current: ManualControl { controls.contains(selected) ? selected : .ev }
    /** EV does nothing while ISO and shutter are set by hand. */
    private func isOff(_ control: ManualControl) -> Bool { control == .ev && vm.manualExposure != nil }

    var body: some View {
        // The camera's exposure and white balance aren't published: the panel looks at them a few times a second, as
        // the focus ring does, and nothing else redraws with it.
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            content(vm.manualReadout())
        }
    }

    @ViewBuilder private func content(_ readout: CameraViewModel.ManualReadout) -> some View {
        if vertical {
            HStack(spacing: 4) {
                VStack(spacing: 0) {
                    ForEach(controls, id: \.self) { value($0, readout) }
                }
                .frame(width: 80)
                VStack(spacing: 0) {
                    scale(readout)
                    actions
                }
                .frame(width: 64)
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(controls, id: \.self) { value($0, readout) }
                }
                HStack(spacing: 4) {
                    scale(readout)
                    actions
                }
                .frame(height: 56)
            }
            .padding(.horizontal, 16)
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
        case .wb: return readout.kelvin.map { "\(Int(($0 / 50).rounded()) * 50)K" } ?? Self.none
        case .ev: return CameraScreen.formatExposure(vm.settings.exposureEv)
        }
    }

    /** A value the camera hasn't given yet. */
    private static let none = "—"

    /** Held by hand or locked, against automatic. */
    private func isManual(_ control: ManualControl) -> Bool {
        switch control {
        case .iso, .shutter: return vm.manualExposure != nil || vm.aeLock.isOn || vm.settings.exposureEv != 0
        case .wb: return vm.whiteBalanceLocked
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
            guard current != control else { return }
            UISelectionFeedbackGenerator().selectionChanged()
            selected = control
        } label: {
            VStack(spacing: 2) {
                Text(name(control))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? Color.white : .white.opacity(0.6))
                HStack(alignment: .top, spacing: 1) {
                    Text(text).font(.body.weight(isSelected ? .semibold : .regular).monospacedDigit())
                    if !manual && !off { Text(verbatim: "A").font(.system(size: 9, weight: .semibold)) }
                }
                .foregroundStyle(!known ? Color(white: 0.65)
                                 : manual ? NoticeColors.lock : (isSelected ? Color.white : Color(white: 0.65)))
            }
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
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Scale

    /** Full-stop shutter speeds as cameras name them; index 0 is 1 s. */
    private static let shutterStops = ["1/8000", "1/4000", "1/2000", "1/1000", "1/500", "1/250", "1/125", "1/60",
                                       "1/30", "1/15", "1/8", "1/4", "1/2", "1\"", "2\""]

    @ViewBuilder private func scale(_ readout: CameraViewModel.ManualReadout) -> some View {
        // Yellow cursor only for a value that is there.
        let manual = isManual(current) && text(current, readout) != Self.none
        let spoken = "\(text(current, readout)), \(state(current))"
        switch current {
        case .iso:
            // Thirds of a stop; tick 0 is ISO 100.
            let stops = ManualExposure.isoStops
            let range = readout.isoRange.upperBound > 0
                ? ManualExposure.indices(of: stops.map(Float.init), in: readout.isoRange) : 0...(stops.count - 1)
            stopScale(position: readout.exposure.map { 3 * log2(Double(max($0.iso, 1)) / 100) } ?? 0,
                      stops: range, zero: 6, label: { "\(stops[$0 + 6])" }, set: { vm.setManualIso(stops[$0]) },
                      manual: manual, spoken: spoken)
        case .shutter:
            // Thirds of a stop; tick 0 is 1 s.
            let stops = ManualExposure.shutterStopsNs
            let range = readout.exposureRangeNs.upperBound > 0
                ? ManualExposure.indices(of: stops, in: readout.exposureRangeNs) : 0...(stops.count - 1)
            stopScale(position: readout.exposure.map { 3 * log2(max(Double($0.exposureNs), 1) / 1e9) } ?? -18,
                      stops: range, zero: 39,
                      label: { Self.shutterStops[min(max($0 / 3 + 13, 0), Self.shutterStops.count - 1)] },
                      set: { vm.setManualShutter(stops[$0]) }, manual: manual, spoken: spoken)
        case .wb:
            // A tick every 100 K, a number every 500 K.
            let step = ManualWhite.step
            let kelvin = readout.kelvin ?? 5000
            TickScale(position: kelvin / step,
                      ticks: Int(ManualWhite.minKelvin / step)...Int(ManualWhite.maxKelvin / step), major: 5,
                      vertical: vertical, manual: manual, label: { "\($0 * Int(step))" },
                      onMove: readout.kelvin == nil ? nil : { setKelvin(Double($0) * step) },
                      onReset: { vm.setWhiteBalanceLock(false) })
                .accessibilityElement()
                .accessibilityLabel(spokenName(current))
                .accessibilityValue(spoken)
                .accessibilityAdjustableAction { direction in
                    setKelvin(ManualWhite.snap(kelvin) + (direction == .increment ? step : -step))
                }
                .accessibilityAction(named: tr("Reset")) { vm.setWhiteBalanceLock(false) }
        case .ev:
            let thirds = Int(ExposureProgram.stepsPerEv)
            let range = Int(ExposureProgram.rangeEv) * thirds
            let off = isOff(.ev)
            TickScale(position: Double(vm.settings.exposureEv) * Double(thirds),
                      ticks: -range...range, major: thirds, vertical: vertical, manual: manual,
                      label: { $0 == 0 ? "0" : ($0 > 0 ? "+\($0 / thirds)" : "−\(-$0 / thirds)") },
                      onMove: off ? nil : { setExposure(Float($0) / Float(thirds)) },
                      onReset: { setExposure(0) })
                .opacity(off ? 0.35 : 1)
                .accessibilityElement()
                .accessibilityLabel(spokenName(current))
                .accessibilityValue(off ? state(.ev) : CameraScreen.formatExposure(vm.settings.exposureEv) + " EV")
                .accessibilityAdjustableAction { direction in
                    let third = 1 / ExposureProgram.stepsPerEv
                    let ev = vm.settings.exposureEv
                    setExposure(direction == .increment ? ev + third : ev - third)
                }
                .accessibilityAction(named: tr("Reset")) { setExposure(0) }
        }
    }

    /**
     * The ISO or shutter ruler over third-stop values: `stops` are the indices the sensor reaches, `zero` the index at
     * tick 0, `set` takes an index.
     */
    private func stopScale(position: Double, stops: ClosedRange<Int>, zero: Int, label: @escaping (Int) -> String,
                           set: @escaping (Int) -> Void, manual: Bool, spoken: String) -> some View {
        let ticks = (stops.lowerBound - zero)...(stops.upperBound - zero)
        let move: (Int) -> Void = { tick in
            let before = vm.manualExposure
            set(min(max(tick, ticks.lowerBound), ticks.upperBound) + zero)
            if vm.manualExposure != before { UISelectionFeedbackGenerator().selectionChanged() }
        }
        return TickScale(position: position, ticks: ticks, major: 3, vertical: vertical, manual: manual, label: label,
                         onMove: vm.canSetExposure ? move : nil, onReset: { vm.releaseManualExposure() })
            .accessibilityElement()
            .accessibilityLabel(spokenName(current))
            .accessibilityValue(spoken)
            .accessibilityAdjustableAction { direction in
                guard vm.canSetExposure else { return }
                move(Int(position.rounded()) + (direction == .increment ? 1 : -1))
            }
            .accessibilityAction(named: tr("Reset")) { vm.releaseManualExposure() }
    }

    private func setExposure(_ ev: Float) {
        let before = vm.settings.exposureEv
        vm.setExposure(ev)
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
            // A second tap releases, as the lock button under EV does.
            action("LOCK", on: vm.whiteBalanceLocked, color: NoticeColors.lock,
                   label: vm.whiteBalanceLocked ? tr("Unlock white balance") : tr("Lock white balance")) {
                vm.setWhiteBalanceLock(!vm.whiteBalanceLocked)
            }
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
               label: tr("Automatic %s", spokenName(current))) {
            switch current {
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
                .foregroundStyle(on ? color : .white.opacity(0.55))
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
 * A ruler sliding under a fixed cursor: `position` (in ticks) is at the centre, a number stands under every `major`th
 * tick. Horizontal grows to the right, vertical upwards. With `onMove` a drag slides the ruler (a double tap resets);
 * without it the scale only shows.
 */
private struct TickScale: View {
    let position: Double
    let ticks: ClosedRange<Int>
    let major: Int
    let vertical: Bool
    let manual: Bool
    let label: (Int) -> String
    var onMove: ((Int) -> Void)?
    var onReset: (() -> Void)?
    /** The position when the drag began. */
    @State private var dragFrom: Double?
    /** Resets itself when a drag ends or is cancelled (a system gesture), which `onEnded` doesn't hear of. */
    @GestureState private var dragging = false

    private static let spacing: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            let length = vertical ? size.height : size.width
            let centre = length / 2
            let at = min(max(position, Double(ticks.lowerBound)), Double(ticks.upperBound))
            /** The ticks' line: across the scale, leaving room for the numbers. */
            let line: CGFloat = vertical ? size.width - 10 : 16
            func segment(_ along: CGFloat, _ half: CGFloat, _ color: Color, _ width: CGFloat) {
                var path = Path()
                if vertical {
                    path.move(to: CGPoint(x: line - half, y: along))
                    path.addLine(to: CGPoint(x: line + half, y: along))
                } else {
                    path.move(to: CGPoint(x: along, y: line - half))
                    path.addLine(to: CGPoint(x: along, y: line + half))
                }
                context.stroke(path, with: .color(color), lineWidth: width)
            }
            for i in ticks {
                let offset = CGFloat(Double(i) - at) * Self.spacing
                let along = vertical ? centre - offset : centre + offset
                guard along >= -24 && along <= length + 24 else { continue }
                // Fades towards the ends.
                let distance = min(abs(offset) / max(centre, 1), 1)
                let opacity = 1 - 0.8 * Double(distance * distance)
                let isMajor = i % major == 0
                segment(along, isMajor ? 9 : 5, .white.opacity((isMajor ? 0.9 : 0.45) * opacity), 1)
                if isMajor {
                    let text = Text(label(i)).font(.caption2.monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.65 * opacity))
                    context.draw(text, at: vertical ? CGPoint(x: line - 11, y: along) : CGPoint(x: along, y: line + 22),
                                 anchor: vertical ? .trailing : .center)
                }
            }
            segment(centre, 13, manual ? NoticeColors.lock : .white, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onReset?() }
        .gesture(
            DragGesture(minimumDistance: 4)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag in
                    guard let onMove else { return }
                    let start = dragFrom ?? min(max(position, Double(ticks.lowerBound)), Double(ticks.upperBound))
                    if dragFrom == nil { dragFrom = start }
                    // The ruler follows the finger, so the value under the cursor moves against it.
                    let moved = vertical ? drag.translation.height : -drag.translation.width
                    let to = (start + Double(moved / Self.spacing)).rounded()
                    onMove(min(max(Int(to), ticks.lowerBound), ticks.upperBound))
                }
                .onEnded { _ in dragFrom = nil }
        )
        .onChange(of: dragging) { _, on in if !on { dragFrom = nil } }
    }
}
