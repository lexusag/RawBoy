import RawBoyEngine
import SwiftUI

/**
 * Light leaks, lens flares and light effects share one top-bar button; each panel has this switch to the others. The
 * phones have no lens flares panel yet (a photo's flares are drawn there all the same).
 */
struct LightToolPicker: View {
    let tool: EditorMode
    let onTool: (EditorMode) -> Void

    var body: some View {
        Picker("Light tool", selection: Binding(get: { tool }, set: { if $0 != tool { onTool($0) } })) {
            #if os(macOS)
            Text("Leaks").tag(EditorMode.leaks)
            Text("Flares").tag(EditorMode.flares)
            #else
            Text("Light leaks").tag(EditorMode.leaks)
            #endif
            Text("Effects").tag(EditorMode.fx)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .neutralSegments()
    }
}

#if os(macOS)
/** A 0..100 slider over a logarithmic range, so small sizes are easy to set. */
struct LogSlider {
    let lo: Float
    let hi: Float

    func to(_ v: Float) -> Float { 100 * logf(v.clamped(lo, hi) / lo) / logf(hi / lo) }
    func from(_ s: Float) -> Float { lo * powf(hi / lo, s / 100) }
}

/** One layer in a panel's list: show or hide, its name (select), delete. */
struct LayerRow: View {
    /** What a layer is called in the tooltips ("flare", "layer"). */
    let noun: String
    var colour: Color?
    let title: String
    let subtitle: String
    let enabled: Bool
    let selected: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggle) {
                Image(systemName: enabled ? "eye" : "eye.slash")
                    .font(.caption)
                    .foregroundStyle(enabled ? Color.secondary : Color.secondary.opacity(0.45))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help(enabled ? "Hide \(noun)" : "Show \(noun)")
            .accessibilityLabel(enabled ? "Hide \(title)" : "Show \(title)")

            HStack(spacing: 6) {
                if let colour { Circle().fill(colour).frame(width: 9, height: 9).opacity(enabled ? 1 : 0.4) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(selected ? .medium : .regular))
                        .foregroundStyle(enabled ? .primary : .secondary)
                        .lineLimit(1)
                    Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .tapButton(selected: selected, hint: "Selects this \(noun)", action: onSelect)

            Button(action: onDelete) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help("Delete \(noun)")
            .accessibilityLabel("Delete \(title)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.primary.opacity(0.09) : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1))
    }
}

/** The heading over a panel's list of layers, with how many there are. */
struct LayerCount: View {
    let title: String
    let count: Int
    let most: Int

    var body: some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("\(count) / \(most)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/** The sliders every flare has, here and under the Censor: brightness, softness, colour. */
struct FlareLookSliders: View {
    let flare: LensFlare
    /** A slider's change ([force] false). */
    let set: (Bool, (inout LensFlare) -> Void) -> Void

    var body: some View {
        ParamSlider(label: "Softness", value: flare.softness, range: 0...100, defaultValue: LensFlares.defaultSoftness,
                    format: formatPlain) { v in set(false) { $0.softness = v } }
        ParamSlider(label: "Colour", value: flare.hue, range: 0...360, defaultValue: LensFlares.defaultHue,
                    format: hueWheelName, trackGradient: hueWheelTrack) { v in
            set(false) {
                $0.hue = v
                if $0.tint == 0 { $0.tint = 60 }  // the colour would do nothing yet
            }
        }
        ParamSlider(label: "Colour mix", value: flare.tint, range: 0...100, defaultValue: 0, format: formatPlain) { v in
            set(false) { $0.tint = v }
        }
    }
}

/** What the lens flares panel can do; the flares live in the params, the selection is UI state. */
struct FlarePanelActions {
    let onSelect: (String) -> Void
    /** Adds a random flare of a type, or of any (nil). */
    let onAdd: (FlareType?) -> Void
    /** A slider ([force] false) or a button ([force] true). */
    let onUpdate: (String, Bool, (inout LensFlare) -> Void) -> Void
    let onRemove: (String) -> Void
    let onTool: (EditorMode) -> Void
    let onToggleZoom: () -> Void
    let onDone: () -> Void
}

/**
 * Lens flares (port of the web's FlaresPanel): the light a lens scatters when the sun or a lamp shines into it, generated,
 * and placed by its light on the photo (FlareOverlay) or with these sliders.
 */
struct FlaresPanel: View {
    let flares: [LensFlare]
    /** Flares the photo's Censor layers draw: they take places from these. */
    let taken: Int
    let selectedId: String?
    let zoomed: Bool
    let actions: FlarePanelActions
    @State private var newType: FlareType?

    private static let size = LogSlider(lo: LensFlares.sizeMin, hi: LensFlares.sizeMax)
    private var full: Bool { flares.count + taken >= LensFlares.maxFlares }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LightToolPicker(tool: .flares, onTool: actions.onTool)
                Button(zoomed ? "Fit" : "100%", action: actions.onToggleZoom).controlSize(.small)
                Button("Done", action: actions.onDone).fontWeight(.semibold).controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    addRow
                    Divider()
                    list
                    if let f = flares.first(where: { $0.id == selectedId }) {
                        Divider()
                        inspector(f)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var addRow: some View {
        HStack(spacing: 6) {
            Picker("Lens flare type to add", selection: $newType) {
                Text("Any lens flare").tag(FlareType?.none)
                ForEach(FlareType.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            Button("+ Add") { actions.onAdd(newType) }
                .buttonStyle(.rawboyPrimary)
                .controlSize(.small)
                .disabled(full)
                .help(full ? "Up to \(LensFlares.maxFlares)\(taken > 0 ? ", the Censor’s included" : "")" : "Add a random flare of this type")
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 6) {
            if flares.isEmpty {
                Note("Add a sun star, a chain of ghosts, a hoop, veiling glare, a streak, a rainbow arc and more: each one is a new random flare. Drag its light onto a lamp or the sun, or out of the frame. Up to \(LensFlares.maxFlares); flares stay on this photo and aren’t saved in presets.")
            } else {
                LayerCount(title: "Flares", count: flares.count + taken, most: LensFlares.maxFlares)
                VStack(spacing: 3) {
                    ForEach(Array(flares.enumerated()), id: \.element.id) { i, f in
                        LayerRow(noun: "flare", colour: colour(f), title: "\(f.type.label) \(i + 1)",
                                 subtitle: "\(Int(f.intensity.rounded()))%\(f.hide ? " · hides" : "")",
                                 enabled: f.enabled, selected: f.id == selectedId,
                                 onSelect: { actions.onSelect(f.id) },
                                 onToggle: { actions.onUpdate(f.id, true) { $0.enabled.toggle() } },
                                 onDelete: { actions.onRemove(f.id) })
                    }
                }
            }
            if taken > 0 { Note("\(taken == 1 ? "One place is" : "\(taken) places are") taken by the Censor’s lens flares.") }
        }
    }

    private func colour(_ f: LensFlare) -> Color {
        let c = LensFlares.tint(f.hue)
        return Color(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
    }

    @ViewBuilder
    private func inspector(_ f: LensFlare) -> some View {
        let set = { (force: Bool, change: (inout LensFlare) -> Void) in actions.onUpdate(f.id, force, change) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Picker("Selected flare type", selection: Binding(get: { f.type }, set: { t in set(true) { $0.type = t } })) {
                    ForEach(FlareType.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                Button("New variation") { set(true) { $0 = LensFlares.newVariation($0) } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("The same flare drawn anew")
            }
            VStack(alignment: .leading, spacing: 0) {
                ParamSlider(label: "Brightness", value: f.intensity, range: 0...100, defaultValue: LensFlares.defaultIntensity,
                            format: { "\(Int($0.rounded()))%" }) { v in set(false) { $0.intensity = v } }
                ParamSlider(label: "Size", value: Self.size.to(f.size), range: 0...100,
                            defaultValue: Self.size.to(LensFlares.defaultSize),
                            format: { "\(Int((Self.size.from($0) * 100).rounded()))%" }) { v in set(false) { $0.size = Self.size.from(v) } }
                if f.type.hasDirection {
                    ParamSlider(label: "Direction", value: f.angle, range: -180...180, defaultValue: 0,
                                format: { "\(Int($0.rounded()))°" }) { v in set(false) { $0.angle = v } }
                }
                FlareLookSliders(flare: f, set: set)
            }
            Toggle("Hide what’s under", isOn: Binding(get: { f.hide }, set: { v in set(true) { $0.hide = v } }))
                .toggleStyle(.checkbox)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("What lies under the flare’s bright parts is averaged away, so nothing shows through them")
            Note("Drag the white dot to place the light, the round knob to point and size the flare (Shift: steps of 15°). Colour mix moves the flare’s own colours towards Colour.")
        }
    }
}
#endif
