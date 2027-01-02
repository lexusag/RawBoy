import RawBoyEngine
import SwiftUI

enum HealPinVisibility: String, Equatable, CaseIterable {
    case auto, always, hidden
}

enum RetouchCheckMode: String, Equatable, CaseIterable {
    case off, spots, tone, chroma

    func shaderCode(spotSensitivity: Float) -> Int {
        switch self {
        case .off: return 0
        case .spots: return -10 - Int(spotSensitivity.clamped(0, 100).rounded())
        case .tone: return -2
        case .chroma: return -3
        }
    }
}

/** What new healing strokes start with when no existing spot is selected. */
struct HealBrush: Equatable {
    /** The size last chosen, for as long as the app runs. */
    static var sessionRadius = HealSpots.defaultRadius

    var radius: Float = HealBrush.sessionRadius
    var feather: Float = HealSpots.defaultFeather
    var opacity: Float = HealSpots.defaultOpacity
    var mode: HealMode = HealSpots.defaultMode
    /** New strokes sample from a manual source (Option+click or remembered offset) instead of smart auto-source. */
    var chooseSource = false
    /** Where a new stroke's source lies relative to its start (image fractions), when [chooseSource]. */
    var offset: [Float] = [0.04, 0]
    /** Absolute source point picked via Option+click (used to derive offset on the next stroke start). */
    var pickedSource: [Float]?
}

/** What the healing panel can do; the strokes live in the params, the selection and the brush are UI state. */
struct HealPanelActions {
    let onSelect: (String?) -> Void
    let onBrush: (HealBrush) -> Void
    let onPinVisibility: (HealPinVisibility) -> Void
    let onCheckMode: (RetouchCheckMode) -> Void
    let onSpotSensitivity: (Float) -> Void
    var onTogglePickSource: () -> Void = {}
    /** A slider ([force] false) or a button ([force] true) changing one stroke. */
    let onUpdate: (String, Bool, (inout HealSpot) -> Void) -> Void
    let onRemove: (String) -> Void
    let onClear: () -> Void
    let onToggleZoom: () -> Void
    let onDone: () -> Void
}

/**
 * Professional Healing & Clone panel (port of web's HealPanel): supports Heal (seamless Poisson), Clone Stamp
 * (edge-safe feathered copy), and Spot modes, opacity, live selected-spot editing, Option+click / touch source sampling,
 * pin visibility (H), and visual check overlays (Visualize Spots, Tone Check, Colour Check; V).
 */
struct HealPanel: View {
    let spots: [HealSpot]
    let selectedId: String?
    let brush: HealBrush
    let resolvedSources: [String: [Float]]
    let pinVisibility: HealPinVisibility
    let checkMode: RetouchCheckMode
    let spotSensitivity: Float
    var pickingSource: Bool = false
    let working: Bool
    let zoomed: Bool
    /** Where automatic healing is, at the end of the Mac's first note; nil where there is none (Auto). */
    var autoHint: String? = "For automatic spots and bumps, use Auto healing in Portrait."
    let actions: HealPanelActions

    private var spotIndex: Int? { spots.firstIndex { $0.id == selectedId } }
    private var spot: HealSpot? { spotIndex.map { spots[$0] } }
    private var rawMode: HealMode { spot?.mode ?? brush.mode }
    private var uiMode: HealMode { rawMode == .clone ? .clone : .heal }
    private var radius: Float { spot?.radius ?? brush.radius }
    private var feather: Float { spot?.feather ?? brush.feather }
    private var opacity: Float { spot?.opacity ?? brush.opacity }
    private var chooseSource: Bool { spot.map { $0.source != nil } ?? brush.chooseSource }
    private var resolved: [Float]? { spot.flatMap { resolvedSources[$0.id] } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Healing brush").font(.headline)
                Spacer()
                Button(zoomed ? "Fit" : "100%", action: actions.onToggleZoom)
                Button("Done", action: actions.onDone).fontWeight(.semibold)
            }
            .padding(.horizontal, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Picker("Mode", selection: Binding(get: { uiMode }, set: setMode)) {
                        Text("Heal").tag(HealMode.heal)
                        Text("Clone").tag(HealMode.clone)
                    }
                    .pickerStyle(.segmented)
                    .neutralSegments()
                    .padding(.vertical, 4)

                    if let idx = spotIndex, let s = spot {
                        HStack {
                            Text("Editing \(s.path.isEmpty ? "Spot" : "Stroke") \(idx + 1)")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("New stroke") { actions.onSelect(nil) }
                                .font(.caption)
                        }
                        .padding(.vertical, 2)
                    }

                    ParamSlider(label: "Size", value: HealSpots.sizeValue(radius), range: 0...100,
                                defaultValue: HealSpots.sizeValue(HealSpots.defaultRadius),
                                format: { String(format: "%.1f%%", HealSpots.sizeRadius($0) * 200) }) { v in
                        let r = HealSpots.sizeRadius(v)
                        HealBrush.sessionRadius = r
                        var b = brush
                        b.radius = r
                        actions.onBrush(b)
                        if let s = spot { actions.onUpdate(s.id, false) { $0.radius = r } }
                    }
                    ParamSlider(label: "Feather", value: feather, range: 0...100, defaultValue: HealSpots.defaultFeather,
                                format: formatPlain) { v in
                        var b = brush
                        b.feather = v
                        actions.onBrush(b)
                        if let s = spot { actions.onUpdate(s.id, false) { $0.feather = v } }
                    }
                    ParamSlider(label: "Opacity", value: opacity, range: 5...100, defaultValue: HealSpots.defaultOpacity,
                                format: { "\(Int($0.rounded()))%" }) { v in
                        var b = brush
                        b.opacity = v
                        actions.onBrush(b)
                        if let s = spot { actions.onUpdate(s.id, false) { $0.opacity = v } }
                    }

                    Picker("Texture source", selection: Binding(get: { chooseSource }, set: setChoose)) {
                        Text("Auto source").tag(false)
                        Text("Manual source").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .neutralSegments()
                    .padding(.vertical, 4)

                    #if !os(macOS)
                    HStack(spacing: 8) {
                        Button(pickingSource ? "Tap photo to pick source" : "Pick source") {
                            actions.onTogglePickSource()
                        }
                        .buttonStyle(.bordered)
                        .tint(pickingSource ? .accentColor : .secondary)
                        .font(.subheadline)
                        if let s = spot, s.source == nil, let res = resolved, res.count >= 2 {
                            Button("Nudge auto source") {
                                var b = brush
                                b.chooseSource = true
                                b.offset = [res[0] - s.x, res[1] - s.y]
                                b.pickedSource = nil
                                actions.onBrush(b)
                                actions.onUpdate(s.id, true) { $0.source = [res[0], res[1]] }
                            }
                            .buttonStyle(.bordered)
                            .font(.subheadline)
                        }
                    }
                    .padding(.vertical, 2)
                    #else
                    if let s = spot, s.source == nil, let res = resolved, res.count >= 2 {
                        Button("Nudge auto source") {
                            var b = brush
                            b.chooseSource = true
                            b.offset = [res[0] - s.x, res[1] - s.y]
                            b.pickedSource = nil
                            actions.onBrush(b)
                            actions.onUpdate(s.id, true) { $0.source = [res[0], res[1]] }
                        }
                        .padding(.vertical, 2)
                    }
                    #endif

                    HStack(spacing: 8) {
                        #if os(macOS)
                        Button("Visualize spots (V)") {
                            actions.onCheckMode(checkMode == .spots ? .off : .spots)
                        }
                        .buttonStyle(.bordered)
                        .tint(checkMode == .spots ? .accentColor : .secondary)
                        #else
                        Button("Visualize spots") {
                            actions.onCheckMode(checkMode == .spots ? .off : .spots)
                        }
                        .buttonStyle(.bordered)
                        .tint(checkMode == .spots ? .accentColor : .secondary)
                        .font(.subheadline)
                        #endif

                        let nextPins: HealPinVisibility = pinVisibility == .auto ? .always : pinVisibility == .always ? .hidden : .auto
                        let pinsLabel = pinVisibility == .hidden ? "Pins: Off" : pinVisibility == .always ? "Pins: All" : "Pins: Auto"
                        Button(pinsLabel) { actions.onPinVisibility(nextPins) }
                            .buttonStyle(.bordered)
                            .tint(pinVisibility != .auto ? .accentColor : .secondary)
                            #if !os(macOS)
                            .font(.subheadline)
                            #endif
                    }
                    .padding(.vertical, 4)

                    if checkMode == .spots {
                        ParamSlider(label: "Spot sensitivity", value: spotSensitivity, range: 0...100, defaultValue: 55,
                                    format: formatPlain, onChange: actions.onSpotSensitivity)
                    }

                    if working { Note("Healing…") }
                    if spots.count >= HealSpots.maxSpots {
                        Note("Limit of \(HealSpots.maxSpots) strokes reached; delete one to add another.")
                    }

                    if spots.isEmpty {
                        #if os(macOS)
                        Note(modeHint(uiMode) + " Option-click on the photo to sample a source. Keys: 1 Heal, 2 Clone, [ ] size, Shift-[ ] feather, \\ compare, V visualize spots, H pins." + (autoHint.map { " " + $0 } ?? ""))
                        #else
                        Note(modeHint(uiMode) + " Tap or drag on the photo to heal. Use Pick source to sample a donor point, and pinch to zoom in.")
                        #endif
                    } else {
                        HStack {
                            Text("\(spots.count) \(spots.count == 1 ? "stroke" : "strokes")")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Clear all", action: actions.onClear).font(.caption)
                        }
                        .padding(.vertical, 4)
                        ForEach(Array(spots.enumerated()), id: \.element.id) { i, s in row(s, i) }
                        #if os(macOS)
                        Note("Click any pin on the photo to select or drag it; Option-click samples a source; Delete removes the selected stroke; \\ compares unhealed original.")
                        #else
                        Note("Tap any pin to select or drag it, drag its dashed source circle to adjust the donor, or use Pick source to sample a new donor point.")
                        #endif
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 6)
    }

    private func modeLabel(_ m: HealMode) -> String {
        switch m {
        case .heal, .spot: return "Heal"
        case .clone: return "Clone"
        case .relief: return "Bump"
        }
    }

    private func modeHint(_ m: HealMode) -> String {
        switch m {
        case .heal, .spot: return "Fills tone from the surroundings and borrows fine texture from a nearby clean area."
        case .clone: return "Direct feathered copy: exact pixels, zero edge bleed near eyelids, jawlines, or collars."
        case .relief: return "Flattens a raised bump's highlight and shadow under side light, keeping colour and fine texture."
        }
    }

    private func setMode(_ m: HealMode) {
        var b = brush
        b.mode = m
        if m == .clone { b.chooseSource = true }
        actions.onBrush(b)
        if let s = spot { actions.onUpdate(s.id, true) { $0.mode = m } }
    }

    private func setChoose(_ choose: Bool) {
        var b = brush
        b.chooseSource = choose
        actions.onBrush(b)
        guard let s = spot else { return }
        let fallback = resolved ?? [(s.x + brush.offset[0]).clamped(0, 1), (s.y + brush.offset[1]).clamped(0, 1)]
        actions.onUpdate(s.id, true) { $0.source = choose ? fallback : nil }
    }

    private func row(_ s: HealSpot, _ i: Int) -> some View {
        let selected = s.id == selectedId
        let op = s.opacity < 99.5 ? " · \(Int(s.opacity.rounded()))%" : ""
        return HStack {
            Button { actions.onSelect(selected ? nil : s.id) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(modeLabel(s.mode)) · \(s.path.isEmpty ? "Spot" : "Stroke") \(i + 1)").font(.subheadline)
                    Text("\(s.source != nil ? "Manual" : "Auto") · \(String(format: "%.1f%%", s.radius * 200))\(op)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { actions.onRemove(s.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.3) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color.secondary.opacity(0.4)))
        .padding(.vertical, 2)
    }
}
