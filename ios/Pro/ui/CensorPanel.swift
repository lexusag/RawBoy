#if os(macOS)
import AppKit
import RawBoyEngine
import SwiftUI

/** The last few brush colours, kept between sessions. */
enum CensorColours {
    private static let key = "censor.recentColours"
    private static let most = 8

    static func load() -> [String] {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).filter { Censor.parseColour($0) != nil }
    }

    static func remember(_ colour: String) {
        UserDefaults.standard.set(Array(([colour] + load().filter { $0 != colour }).prefix(most)), forKey: key)
    }
}

/** What the Censor panel can do; the layers live in the params, the selection, the tool and the brush are UI state. */
struct CensorPanelActions {
    let onSelect: (String) -> Void
    let onTool: (CensorTool) -> Void
    let onBrush: (CensorBrush) -> Void
    let onAdd: (CensorEffect) -> Void
    /** A slider ([force] false) or a button ([force] true). */
    let onUpdate: (String, Bool, (inout CensorLayer) -> Void) -> Void
    let onRemove: (String) -> Void
    /** Adds a shape in the middle of the view. */
    let onAddShape: (CensorShape.Kind) -> Void
    /** Puts stripes through the middle of the photo or along its sides. */
    let onPlaceStripes: (StripePlace) -> Void
    let onRemoveShape: (String) -> Void
    let onUndoStroke: (String) -> Void
    let onClear: (String) -> Void
    /** Whether a layer can take an effect now (the light looks share the Light tool's leaks and flares). */
    let hasRoom: (CensorEffect) -> Bool
    let onShowCover: (Bool) -> Void
    let onToggleZoom: () -> Void
    let onDone: () -> Void
}

/**
 * Censor (port of the web's CensorPanel): cover parts of the photo, before posting it, with a look that hides what is
 * under it: a lens blur, a light leak, a lens flare, flat stripes, sticky tape, or a painted, printed or drawn one. Each layer is one look over its
 * ellipses, rectangles, stripes and what is painted on it (CensorOverlay).
 */
struct CensorPanel: View {
    #if os(macOS)
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared
    #endif
    let layers: [CensorLayer]
    let selectedId: String?
    let shapeId: String?
    let tool: CensorTool
    let brush: CensorBrush
    let showCover: Bool
    let zoomed: Bool
    let actions: CensorPanelActions
    /** The hex field's text while it is being typed. */
    @State private var hex: String?
    /** A colour from the colour picker or the hex field that the recent ones don’t have yet. */
    @State private var picked: String?

    static let brushSize = LogSlider(lo: Censor.radiusMin, hi: Censor.radiusMax)
    private static let effectSize = LogSlider(lo: Censor.sizeMin, hi: Censor.sizeMax)
    private static let barWidth = LogSlider(lo: Censor.barMin, hi: Censor.barMax)
    private static let blurSize = LogSlider(lo: Censor.blurMin, hi: Censor.sizeMax)
    /** The looks, plainest first: optics and light, then textures, then painted and printed ones. */
    private static let groups: [(label: String, effects: [CensorEffect])] = [
        ("Light", [.blur, .leak, .flare]),
        ("Texture", [.wash, .smear, .glass, .mosaic]),
        ("Laid on top", [.bar, .tape]),
        ("Drawn", [.paint, .halftone, .hatching, .brush]),
    ]

    private var full: Bool { layers.count >= Censor.maxLayers }

    /** The light looks have a size, a pattern and colours of their own. */
    private func isLight(_ l: CensorLayer) -> Bool { l.effect == .leak || l.effect == .flare }

    private func set(_ l: CensorLayer, _ force: Bool = false, _ change: (inout CensorLayer) -> Void) {
        actions.onUpdate(l.id, force, change)
    }

    var body: some View {
        let layer = layers.first { $0.id == selectedId }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Censor").font(.headline)
                Spacer()
                Button(zoomed ? "Fit" : "100%", action: actions.onToggleZoom).controlSize(.small)
                Button("Done", action: actions.onDone).fontWeight(.semibold).controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    tools
                    layerList(layer)
                    if let l = layer {
                        Divider()
                        look(l)
                        Divider()
                        cover(l)
                        Divider()
                        brushSection(l)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var tools: some View {
        // Five words are wider than the panel as a segmented Picker, whose segments all take the widest one's width.
        FittedSegments("Tool", [CensorTool.ellipse, .rect, .stripe, .paint, .erase].map { ($0, $0.label) }, selection: tool,
                       onPick: actions.onTool)
        .help("Ellipse\(hotkey("censor.ellipse")) and Rectangle\(hotkey("censor.rectangle")): drag one out on the photo, ⇧ for a circle or a square. Stripe\(hotkey("censor.stripe")): drag it from end to end, ⇧ for steps of 15°. Paint\(hotkey("censor.paint")) and Erase\(hotkey("censor.erase")), or hold ⌥ to erase")
    }

    // MARK: - Layers

    private func layerList(_ layer: CensorLayer?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if layers.isEmpty {
                Note("Cover parts of the photo before you post it: drag out an ellipse, a rectangle or a stripe on the photo, or paint over the area, then choose a look. What is underneath is averaged away before any other edit, so nothing (sharpening, clarity, bloom) can bring it back. It changes only what you export; the original file is untouched.")
            } else {
                LayerCount(title: "Layers", count: layers.count, most: Censor.maxLayers)
                VStack(spacing: 3) {
                    ForEach(layers) { l in
                        LayerRow(noun: "layer", title: l.name, subtitle: summary(l), enabled: l.enabled, selected: l.id == selectedId,
                                 onSelect: { actions.onSelect(l.id) },
                                 onToggle: { set(l, true) { $0.enabled.toggle() } },
                                 onDelete: { actions.onRemove(l.id) })
                    }
                }
            }
            HStack {
                Button("+ Layer") { actions.onAdd(layer.map(\.effect).flatMap { actions.hasRoom($0) ? $0 : nil } ?? .blur) }
                    .disabled(full)
                    .help(full ? "Up to \(Censor.maxLayers) layers" : "Add a layer with a look of its own")
                Spacer()
                Toggle("Show cover", isOn: Binding(get: { showCover }, set: actions.onShowCover))
                    .toggleStyle(.checkbox)
                    .disabled(layers.isEmpty)
                    .help("Mark the covered area on the photo\(hotkey("censor.cover")): red is fully covered, yellow is the soft edge")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func summary(_ l: CensorLayer) -> String {
        func counted(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
        var parts = [l.effect.label]
        if !l.shapes.isEmpty { parts.append(counted(l.shapes.count, "shape")) }
        if !l.strokes.isEmpty || l.shapes.isEmpty { parts.append(counted(l.strokes.count, "stroke")) }
        if l.strength < 100 { parts.append("\(Int(l.strength.rounded()))%") }
        return parts.joined(separator: " · ")
    }

    // MARK: - The look

    @ViewBuilder
    private func look(_ l: CensorLayer) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.groups, id: \.label) { g in
                // Rows of two or three: the panel is too narrow for the four drawn looks side by side.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: g.effects.count == 3 ? 3 : 2), spacing: 6) {
                    ForEach(g.effects, id: \.self) { e in effectChip(l, e) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(g.label) looks")
            }
            VStack(alignment: .leading, spacing: 0) {
                if l.effect == .leak, let leak = l.light { leakLook(l, leak) }
                if l.effect == .flare, let flare = l.flare { flareLook(l, flare) }
                if l.effect == .blur {
                    segments("Iris", l.blades, Censor.blades, { $0 == 0 ? "Round" : "\($0)" }) { n in set(l, true) { $0.blades = n } }
                        .help("The blur discs’ shape: round, or an iris with this many blades")
                }
                if l.effect == .mosaic {
                    segments("Pieces", l.mosaicShape, MosaicShape.allCases, { s in
                        switch s {
                        case .square: "Squares"
                        case .hex: "Hexagons"
                        case .shards: "Shards"
                        }
                    }) { s in set(l, true) { $0.mosaicShape = s } }
                }
                if l.effect == .tape {
                    segments("Tape", l.tapeKind, TapeKind.allCases, { k in
                        switch k {
                        case .masking: "Masking"
                        case .clear: "Clear"
                        case .duct: "Duct"
                        }
                    }) { k in set(l, true) { $0.tapeKind = k } }
                }
                if l.effect.isInk { stripes(l) }
                if l.effect == .blur {
                    let cover = Censor.coverRadius(l) * 10000
                    ParamSlider(label: "Blur", value: Self.blurSize.to(l.size), range: 0...100,
                                defaultValue: Self.blurSize.to(l.effect.defaultSize),
                                format: { v in
                                    // The disc it really has on this cover.
                                    String(format: "%.1f%%", Censor.blurRadius(Self.blurSize.from(v), cover: cover, long: 10000) / 100)
                                }) { v in
                        set(l) { $0.size = Self.blurSize.from(v) }
                    }
                    if l.size < Censor.sizeMin * 0.999 {
                        Note("A blur this light leaves what is underneath recognisable. Raise Blur for a cover that hides it.")
                    }
                }
                if hasSize(l) {
                    ParamSlider(label: l.effect == .tape ? "Tape width" : "Effect size", value: Self.effectSize.to(l.size), range: 0...100,
                                defaultValue: Self.effectSize.to(l.effect.defaultSize),
                                format: { String(format: "%.1f%%", Self.effectSize.from($0) * 100) }) { v in
                        set(l) { $0.size = Self.effectSize.from(v) }
                    }
                }
                if let stripe = l.shapes.first(where: { $0.id == shapeId && $0.kind == .stripe }) {
                    ParamSlider(label: "Bend", value: stripe.bend, range: -100...100, defaultValue: 0, format: formatPlain) { v in
                        set(l) { l in
                            if let i = l.shapes.firstIndex(where: { $0.id == stripe.id }) { l.shapes[i].bend = v }
                        }
                    }
                }
                if !l.shapes.isEmpty && !l.effect.isInk {
                    ParamSlider(label: "Edge softness", value: l.softness, range: 0...100, defaultValue: l.startSoftness,
                                format: formatPlain) { v in set(l) { $0.softness = v } }
                }
                ParamSlider(label: "Strength", value: l.strength, range: 0...100, defaultValue: 100, format: formatPlain) { v in
                    set(l) { $0.strength = v }
                }
                if l.strength < 100 {
                    Note("Below 100 some of what is underneath shows through. Keep Strength at 100 for a cover that hides it.")
                }
                if l.effect == .mosaic {
                    ParamSlider(label: "Glass colour", value: l.glassColour, range: 0...100, defaultValue: 0, format: formatPlain) { v in
                        set(l) { $0.glassColour = v }
                    }
                }
                if l.effect == .halftone || l.effect == .hatching {
                    ParamSlider(label: "Contrast", value: l.contrast, range: 0...100, defaultValue: l.effect.defaultContrast,
                                format: formatPlain) { v in set(l) { $0.contrast = v } }
                }
                if l.effect == .hatching {
                    ParamSlider(label: "Keep colour", value: l.keepColour, range: 0...100, defaultValue: 60, format: formatPlain) { v in
                        set(l) { $0.keepColour = v }
                    }
                }
            }
            if l.effect != .blur && l.effect != .wash && l.effect != .bar && !isLight(l) {
                Button("New pattern") { set(l, true) { $0.seed = Censor.newSeed() } }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("The same look laid out anew")
            }
            if isLight(l) && l.shapes.count > 1 {
                Note("One light covers all of the layer’s shapes. Put shapes far apart on layers of their own.")
            }
        }
    }

    /** Whether the look has a size: not the plainest ones, nor tape that is all single strips. */
    private func hasSize(_ l: CensorLayer) -> Bool {
        if isLight(l) || l.effect == .wash || l.effect == .blur || l.effect == .bar { return false }
        return l.effect != .tape || !l.onlyStripes
    }

    private static let places: [(place: StripePlace, name: String, help: String)] = [
        (.across, "Across", "From side to side through the middle"),
        (.down, "Down", "From top to bottom through the middle"),
        (.frame, "Frame", "Along all four sides"),
        (.top, "Top", "Along the top"),
        (.bottom, "Bottom", "Along the bottom"),
        (.left, "Left", "Along the left side"),
        (.right, "Right", "Along the right side"),
    ]

    /** Comic stripes' and tape's own controls: where stripes go, their width, and the selected one's angle. */
    @ViewBuilder
    private func stripes(_ l: CensorLayer) -> some View {
        VStack(spacing: 6) {
            placeButtons(l, Array(Self.places.prefix(3)))
            placeButtons(l, Array(Self.places.dropFirst(3)))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Put stripes on the photo")
        let selected = l.shapes.first { $0.id == shapeId && $0.kind == .stripe }
        if let any = selected ?? l.shapes.first(where: { $0.kind == .stripe }) {
            ParamSlider(label: l.effect == .tape ? "Strip width" : "Stripe width", value: Self.barWidth.to(any.ry), range: 0...100,
                        defaultValue: Self.barWidth.to(Censor.barWidth),
                        format: { String(format: "%.1f%%", Self.barWidth.from($0) * 200) }) { v in
                set(l) { l in
                    for i in l.shapes.indices where l.shapes[i].kind == .stripe { l.shapes[i].ry = Self.barWidth.from(v) }
                }
            }
        }
        if let stripe = selected {
            ParamSlider(label: "Angle", value: stripe.angle.remainder(dividingBy: 360), range: -180...180, defaultValue: 0,
                        format: { "\(Int($0.rounded()))°" }) { v in
                set(l) { l in
                    if let i = l.shapes.firstIndex(where: { $0.id == stripe.id }) { l.shapes[i].angle = v }
                }
            }
        }
        if l.effect == .bar {
            ParamSlider(label: "Outline", value: l.outline, range: 0...100, defaultValue: 0, format: formatPlain) { v in
                set(l) { $0.outline = v }
            }
        }
    }

    private func placeButtons(_ l: CensorLayer, _ places: [(place: StripePlace, name: String, help: String)]) -> some View {
        HStack(spacing: 6) {
            ForEach(places, id: \.place) { p in
                let noRoom = l.shapes.count + (p.place == .frame ? 4 : 1) > Censor.maxShapes
                Text(p.name)
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity)
                    .chipStyle(selected: false)
                    .tapButton(selected: false, hint: p.help) { if !noRoom { actions.onPlaceStripes(p.place) } }
                    .opacity(noRoom ? 0.4 : 1)
                    .disabled(noRoom)
                    .help(noRoom ? "Up to \(Censor.maxShapes) shapes on a layer" : p.help)
            }
        }
    }

    private func effectChip(_ l: CensorLayer, _ e: CensorEffect) -> some View {
        let on = l.effect == e
        let blocked = !on && !actions.hasRoom(e)
        return Text(e.label)
            .font(.caption)
            .lineLimit(1)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .chipStyle(selected: on)
            .tapButton(selected: on, hint: "Uses this look") { if !blocked { set(l, true) { $0 = $0.with(effect: e) } } }
            .opacity(blocked ? 0.4 : 1)
            .disabled(blocked)
            .help(blocked ? "The photo already has as many \(e == .leak ? "generated light leaks" : "lens flares") as it takes" : e.label)
    }

    private func segments<T: Hashable>(_ title: String, _ value: T, _ all: [T], _ name: @escaping (T) -> String,
                                       _ onPick: @escaping (T) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline)
            Picker(title, selection: Binding(get: { value }, set: onPick)) {
                ForEach(all, id: \.self) { Text(name($0)).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .neutralSegments()
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    /** The light leak a cover is made of: its place and size follow the cover. */
    @ViewBuilder
    private func leakLook(_ l: CensorLayer, _ leak: FilmLeak) -> some View {
        let change = { (force: Bool, f: (inout FilmLeak) -> Void) in
            set(l, force) { if var x = $0.light { f(&x); $0.light = x } }
        }
        HStack(spacing: 6) {
            Picker("Light leak type", selection: Binding(get: { leak.type }, set: { t in
                change(true) { x in
                    let (palette, angle) = (x.palette, x.angle)
                    x = Censor.leak(t, seed: Double(x.seed))
                    (x.palette, x.angle) = (palette, angle)
                }
            })) {
                ForEach(Censor.leakTypes, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Light leak colours", selection: Binding(get: { leak.palette }, set: { p in change(true) { $0.palette = p } })) {
                ForEach(FilmPalette.allCases, id: \.self) { Text($0.label).tag($0) }
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .padding(.vertical, 4)
        again(random: { change(true) { $0 = Censor.leak() } },
              variation: { change(true) { $0 = FilmLeaks.newVariation($0, seed: Float(FilmLeaks.newSeed())) } })
        // Along a stripe the light turns with it.
        if leak.type != .streak || l.loneStripe == nil {
            ParamSlider(label: "Rotation", value: leak.angle, range: -180...180, defaultValue: 0,
                        format: { "\(Int($0.rounded()))°" }) { v in change(false) { $0.angle = v } }
        }
        ParamSlider(label: "Brightness", value: leak.intensity, range: 0...100, defaultValue: 90,
                    format: { "\(Int($0.rounded()))%" }) { v in change(false) { $0.intensity = v } }
        ParamSlider(label: "Softness", value: leak.softness, range: 0...100, defaultValue: 50, format: formatPlain) { v in
            change(false) { $0.softness = v }
        }
        ParamSlider(label: "Texture", value: leak.texture, range: 0...100, defaultValue: 65, format: formatPlain) { v in
            change(false) { $0.texture = v }
        }
    }

    /** The lens flare a cover is made of: its light (or its ghost) lies on the cover. */
    @ViewBuilder
    private func flareLook(_ l: CensorLayer, _ flare: LensFlare) -> some View {
        let change = { (force: Bool, f: (inout LensFlare) -> Void) in
            set(l, force) { if var x = $0.flare { f(&x); $0.flare = x } }
        }
        Picker("Lens flare type", selection: Binding(get: { flare.type }, set: { t in
            change(true) { x in
                let old = x
                x = Censor.flare(t, seed: old.seed)
                (x.hue, x.tint, x.angle) = (old.hue, old.tint, old.angle)
            }
        })) {
            ForEach(Censor.flareTypes, id: \.self) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .padding(.vertical, 4)
        again(random: { change(true) { $0 = Censor.flare() } }, variation: { change(true) { $0 = LensFlares.newVariation($0) } })
        if flare.type.hasDirection {
            ParamSlider(label: "Direction", value: flare.angle, range: -180...180, defaultValue: 0,
                        format: { "\(Int($0.rounded()))°" }) { v in change(false) { $0.angle = v } }
        }
        ParamSlider(label: "Brightness", value: flare.intensity, range: 0...100, defaultValue: LensFlares.defaultIntensity,
                    format: { "\(Int($0.rounded()))%" }) { v in change(false) { $0.intensity = v } }
        FlareLookSliders(flare: flare, set: change)
    }

    private func again(random: @escaping () -> Void, variation: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Button("Random", systemImage: "dice", action: random).help("Another one, of any type")
            Button("New variation", action: variation).help("The same type and colours, drawn anew")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.bottom, 4)
    }

    // MARK: - The cover

    private func cover(_ l: CensorLayer) -> some View {
        let shapesFull = l.shapes.count >= Censor.maxShapes
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach([CensorTool.ellipse, .rect, .stripe], id: \.self) { t in
                    Button("+ \(t.label)") { if let kind = t.shape { actions.onAddShape(kind) } }
                        .disabled(shapesFull)
                        .help(shapesFull ? "Up to \(Censor.maxShapes) shapes on a layer" : "Put one in the middle of the view")
                }
            }
            if let shapeId, l.shapes.contains(where: { $0.id == shapeId }) {
                Button("Remove shape") { actions.onRemoveShape(shapeId) }.help("Remove the selected shape\(hotkey("tools.delete"))")
            }
            HStack(spacing: 6) {
                Button("Undo stroke") { actions.onUndoStroke(l.id) }.disabled(l.strokes.isEmpty)
                Button("Clear") { actions.onClear(l.id) }.disabled(l.strokes.isEmpty && l.shapes.isEmpty)
                    .help("Remove the layer’s shapes and strokes")
            }
            if l.strokes.count >= Censor.maxStrokes {
                Note("That is the most strokes a layer takes; add another layer to paint more.")
            }
            Note("Drag a shape by its middle, pull its dots to size it and its round knob to turn it (⇧: steps of 15°). A stripe’s square bends it; widen one over the photo’s side and it fades in from there like a gradient.")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    // MARK: - The brush

    private func brushSection(_ l: CensorLayer) -> some View {
        func change(_ f: (inout CensorBrush) -> Void) {
            var b = brush
            f(&b)
            actions.onBrush(b)
        }
        let start = CensorBrush()
        return VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Brush")
            ParamSlider(label: "Brush size", value: Self.brushSize.to(brush.radius), range: 0...100,
                        defaultValue: Self.brushSize.to(start.radius),
                        format: { String(format: "%.1f%%", Self.brushSize.from($0) * 200) }) { v in change { $0.radius = Self.brushSize.from(v) } }
            ParamSlider(label: "Hardness", value: brush.hardness, range: 0...100, defaultValue: start.hardness, format: formatPlain) { v in
                change { $0.hardness = v }
            }
            ParamSlider(label: "Smoothing", value: brush.smoothing, range: 0...100, defaultValue: start.smoothing, format: formatPlain) { v in
                change { $0.smoothing = v }
            }
            if !isLight(l) { colour(l, change) }
            Note("Brush settings and colour apply to new strokes. A tablet pen’s pressure changes the brush size. Space pans the zoomed photo.")
        }
    }

    @ViewBuilder
    private func colour(_ l: CensorLayer, _ change: @escaping ((inout CensorBrush) -> Void) -> Void) -> some View {
        let recent = CensorColours.load()
        // Stripes and tape have one colour, the layer's; the other looks take the brush's for each stroke.
        let ink = l.effect.isInk
        let current: String? = l.effect == .bar ? l.inkColour : ink ? l.ink : brush.colour
        let pick = { (c: String?, force: Bool) -> Void in
            if force, let c { CensorColours.remember(c) }
            if ink { set(l, force) { $0.ink = c } } else { change { $0.colour = c } }
        }
        HStack(spacing: 6) {
            Text("Colour").font(.subheadline)
            if l.effect != .bar {
                let own = ink ? "The tape’s own colour" : "The area’s own colours"
                Text("Auto")
                    .font(.caption)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .chipStyle(selected: current == nil)
                    .tapButton(selected: current == nil, hint: own) { pick(nil, true) }
                    .help(own)
            }
            ColorPicker(ink ? "Colour of the stripes" : "Brush colour", selection: Binding(get: { Self.color(current ?? (ink ? l.inkColour : "#c8a088")) }, set: { c in
                if let c = Self.hex(c) { pick(c, false); picked = c }
            }), supportsOpacity: false)
            .labelsHidden()
            TextField("#rrggbb", text: Binding(get: { hex ?? current ?? "" }, set: { text in
                hex = text
                let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
                let c = typed.hasPrefix("#") ? typed : "#" + typed
                if Censor.parseColour(c) != nil { pick(c, false); picked = c }
            }))
            .textFieldStyle(.roundedBorder)
            .font(.caption.monospaced())
            .frame(width: 76)
            .onSubmit { hex = nil }
            .onChange(of: current) { _, c in if c != hex { hex = nil } }
            .accessibilityLabel("Colour as hex")
            Text("Pick")
                .font(.caption)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .chipStyle(selected: tool == .pick)
                .tapButton(selected: tool == .pick, hint: "Picks the colour from the photo") { actions.onTool(tool != .pick ? .pick : ink ? .stripe : .paint) }
                .help("Pick the colour from the photo\(hotkey("censor.pick"))")
        }
        .padding(.vertical, 4)
        // A colour being dragged or typed joins the recent ones once it rests.
        .task(id: picked) {
            guard let c = picked else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            CensorColours.remember(c)
            picked = nil
        }
        if !recent.isEmpty {
            HStack(spacing: 6) {
                ForEach(recent, id: \.self) { c in
                    Button { pick(c, true) } label: {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Self.color(c))
                            .frame(width: 20, height: 20)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(current == c ? Color.accentColor : .white.opacity(0.2),
                                                                             lineWidth: current == c ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(c)
                    .accessibilityLabel("Recent colour \(c)")
                }
            }
            .padding(.vertical, 2)
        }
        if brush.colour != nil && !ink {
            ParamSlider(label: "Colour mix", value: brush.colourMix, range: 0...100, defaultValue: 100, format: formatPlain) { v in
                change { $0.colourMix = v }
            }
        }
    }

    private static func color(_ hex: String) -> Color {
        let c = Censor.parseColour(hex) ?? [0, 0, 0]
        return Color(.sRGB, red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
    }

    private static func hex(_ c: Color) -> String? {
        guard let s = NSColor(c).usingColorSpace(.sRGB) else { return nil }
        return Censor.colourHex([Float(s.redComponent), Float(s.greenComponent), Float(s.blueComponent)])
    }
}
#endif
