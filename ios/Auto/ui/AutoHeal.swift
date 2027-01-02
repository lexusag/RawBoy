#if os(macOS)
import RawBoyEngine
import SwiftUI

/**
 * The healing brush in Auto's photo view (RawBoy Desktop; web's `AutoHeal.tsx`): Pro's panel and overlay over Auto's photo. The
 * strokes are the photo's (`AutoPhoto.healStrokes`, changed by AutoViewModel so they undo and go into the sidecar); this is the tool's
 * own state. There is one for the app, so the brush stays as it was left from photo to photo until the app quits.
 */
@MainActor
final class AutoHealTool: ObservableObject {
    static let shared = AutoHealTool()

    @Published var brush = HealBrush()
    /** The stroke the panel edits; it may be gone by now (Undo), so use [selected]. */
    @Published var selectedId: String?
    @Published var pins = HealPinVisibility.auto
    @Published var check = RetouchCheckMode.off
    @Published var sensitivity: Float = 55
    /** The photo before healing is showing (`\`). */
    @Published var before = false

    /** Space held: a drag pans the zoomed photo instead of painting. */
    var spaceHeld = false
    /** Where the pointer is over the photo and the photo's view, in points (Z and the panel's 100%), and its frame in pixels. */
    var pointer: CGPoint?
    var viewSize = CGSize.zero
    var scale: CGFloat = 1
    var framePx = 0

    func selected(_ photo: AutoPhoto) -> HealSpot? { photo.healStrokes.first { $0.id == selectedId } }

    private func spot(_ vm: AutoViewModel, _ id: String) -> HealSpot? {
        guard let photo = vm.photo(id) else { return nil }
        return selected(photo)
    }

    /** The check view the shader draws over the photo, 0 for none. */
    var checkView: Int { before ? 0 : check.shaderCode(spotSensitivity: sensitivity) }

    /**
     * The tool opens, closes or comes to another photo: what belongs to one photo or one look at it goes, the brush stays, with the size
     * last chosen here or in Pro.
     */
    func rest() {
        selectedId = nil
        brush.radius = HealBrush.sessionRadius
        brush.pickedSource = nil
        check = .off
        before = false
        spaceHeld = false
    }

    // MARK: - What the keys do (KeyboardShortcuts)

    func changeSize(_ vm: AutoViewModel, _ id: String, larger: Bool) {
        let current = spot(vm, id)
        let size = (HealSpots.sizeValue(current?.radius ?? brush.radius) + (larger ? 5 : -5)).clamped(0, 100)
        let radius = HealSpots.sizeRadius(size).clamped(HealSpots.radiusMin, HealSpots.radiusMax)
        HealBrush.sessionRadius = radius
        brush.radius = radius
        if let current { vm.updateHeal(id, current.id) { $0.radius = radius } }
    }

    func changeFeather(_ vm: AutoViewModel, _ id: String, softer: Bool) {
        let current = spot(vm, id)
        let feather = ((current?.feather ?? brush.feather) + (softer ? 10 : -10)).clamped(0, 100)
        brush.feather = feather
        if let current { vm.updateHeal(id, current.id) { $0.feather = feather } }
    }

    func setMode(_ vm: AutoViewModel, _ id: String, _ mode: HealMode) {
        brush.mode = mode
        if mode == .clone { brush.chooseSource = true }
        if let current = spot(vm, id) { vm.updateHeal(id, current.id, force: true) { $0.mode = mode } }
    }

    func cyclePins() { pins = pins == .auto ? .always : pins == .always ? .hidden : .auto }

    func toggleSpots() { check = check == .spots ? .off : .spots }

    func removeSelected(_ vm: AutoViewModel, _ id: String) {
        guard let current = spot(vm, id) else { return }
        vm.removeHeal(id, current.id)
        selectedId = nil
    }

    /** Esc: the stroke is put down first, then the brush. */
    func escape(_ vm: AutoViewModel, _ id: String) {
        if spot(vm, id) != nil { selectedId = nil } else { vm.healing = false }
    }

    /** 100% at the pointer (Z) or in the middle (the panel's button), or back to the whole photo. */
    func toggleZoom(_ session: PhotoSession, atPointer: Bool) {
        let at = (atPointer ? pointer : nil) ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        session.toggleZoom(Float(at.x * scale), Float(at.y * scale), frameWidth: framePx)
    }
}

/** The strokes over the photo, and the brush that paints them. */
struct AutoHealOverlay: View {
    @ObservedObject var vm: AutoViewModel
    @ObservedObject var session: PhotoSession
    @ObservedObject var tool: AutoHealTool
    let photo: AutoPhoto
    let lens: LensTransform
    let framePx: Int

    var body: some View {
        HealOverlay(
            lens: lens, spots: photo.healStrokes, selectedId: tool.selected(photo)?.id, resolvedSources: session.resolvedHealSources,
            brush: tool.brush, pinVisibility: tool.pins, frame: framePx,
            zoomCenter: session.zoomCenter, zoomScale: session.zoomScale, zoomFrame: framePx,
            actions: HealOverlayActions(
                onSelect: { tool.selectedId = $0 },
                onPickSource: { x, y in
                    tool.brush.chooseSource = true
                    tool.brush.pickedSource = [x, y]
                },
                onBegin: begin,
                onExtend: { spot, points in vm.extendHeal(photo.id, spot, points) },
                onEnd: {},
                onSource: { spot, x, y in
                    if let s = vm.photo(photo.id)?.healStrokes.first(where: { $0.id == spot }) {
                        tool.brush.offset = [x - s.x, y - s.y]
                        tool.brush.pickedSource = nil
                    }
                    vm.updateHeal(photo.id, spot) { $0.source = [x, y] }
                },
                onMove: { spot, dx, dy in
                    vm.updateHeal(photo.id, spot) { s in
                        s.x = (s.x + dx).clamped(0, 1)
                        s.y = (s.y + dy).clamped(0, 1)
                        s.path = s.path.enumerated().map { i, v in (v + (i % 2 == 0 ? dx : dy)).clamped(0, 1) }
                    }
                },
                onPan: { dx, dy in if session.zoomCenter != nil { session.pan(dx, dy) } },
                onZoom: { x, y, factor in session.zoomBy(x, y, factor: factor, frameWidth: framePx) },
                onCancel: { vm.cancelHeal(photo.id, $0) }),
            panning: { tool.spaceHeld })
    }

    private func begin(_ x: Float, _ y: Float) -> String? {
        let brush = tool.brush
        var source: [Float]?
        if brush.chooseSource {
            if let picked = brush.pickedSource, picked.count >= 2 {
                source = [picked[0].clamped(0, 1), picked[1].clamped(0, 1)]
                tool.brush.offset = [picked[0] - x, picked[1] - y]
                tool.brush.pickedSource = nil
            } else {
                source = [(x + brush.offset[0]).clamped(0, 1), (y + brush.offset[1]).clamped(0, 1)]
            }
        }
        let spot = HealSpot(x: x, y: y, radius: brush.radius, source: source, feather: brush.feather, opacity: brush.opacity,
                            mode: brush.mode)
        guard let id = vm.addHeal(photo.id, spot) else { return nil }
        tool.selectedId = id
        return id
    }
}

/** Pro's healing panel in place of Auto's sections while the brush is open. */
struct AutoHealPanel: View {
    @ObservedObject var vm: AutoViewModel
    @ObservedObject var session: PhotoSession
    @ObservedObject var tool: AutoHealTool
    let photo: AutoPhoto

    var body: some View {
        HealPanel(
            spots: photo.healStrokes, selectedId: tool.selected(photo)?.id, brush: tool.brush,
            resolvedSources: session.resolvedHealSources, pinVisibility: tool.pins, checkMode: tool.check,
            spotSensitivity: tool.sensitivity, working: session.blemish.working, zoomed: session.zoomCenter != nil,
            // Auto has no Auto healing slider to point to.
            autoHint: nil,
            actions: HealPanelActions(
                onSelect: { tool.selectedId = $0 },
                onBrush: { tool.brush = $0 },
                onPinVisibility: { tool.pins = $0 },
                onCheckMode: { tool.check = $0 },
                onSpotSensitivity: { tool.sensitivity = $0 },
                onUpdate: { spot, force, change in vm.updateHeal(photo.id, spot, force: force, change) },
                onRemove: { spot in
                    vm.removeHeal(photo.id, spot)
                    if spot == tool.selectedId { tool.selectedId = nil }
                },
                onClear: {
                    vm.clearHeal(photo.id)
                    tool.selectedId = nil
                },
                onToggleZoom: { tool.toggleZoom(session, atPointer: false) },
                onDone: { vm.healing = false }))
            .disabled(vm.export != nil)
    }
}
#endif
