import CoreGraphics
import Foundation
import os
import RawBoyEngine

/**
 * The Retouch tab's work on one open photo: heals its spots in the preview's pixels and makes the map of its faces' retouch.
 * Nothing runs for a photo without either. What was learned of a face is kept, so a slider only puts it together anew.
 *
 * Models are loaded for the first face that needs them. Whoever is done with a photo calls PhotoRetouch.releaseModels.
 */
actor PhotoRetouch {
    /** What to draw and export the photo with. */
    struct Ready: Sendable {
        /** The photo with its spots healed; the very same copy while it has none. */
        let copy: WorkingCopy
        let faces: RetouchMap?
    }

    private static let log = Logger(subsystem: "app.rawboy.camera", category: "RawBoyRetouch")
    /** Larger cuts are worked on at this size: what is learned of a face takes some 100 bytes a pixel. */
    static let maxCut = 1024

    private let original: WorkingCopy
    private let finder: FaceFinder

    /** The preview's pixels while there are spots, and what is healed in them. */
    private var pixels: RawImage?
    private var healed: [HealSpot] = []
    private var copy: WorkingCopy

    private struct Learned {
        let area: PixelRect
        var basis: FaceBasis?
        /** Looked, and there is no skin to work on. */
        var noSkin = false
        var made: (values: FaceValues, gains: [RetouchGains])?
    }

    private var learned: [Int: Learned] = [:]
    private var ground: FaceRetouchMap?
    private var last: (faces: [Int: FaceValues], map: RetouchMap?)?

    /** [roster]: the faces saved with the photo's edits. */
    init(_ copy: WorkingCopy, roster: FaceRoster) {
        original = copy
        self.copy = copy
        finder = FaceFinder(preview: copy.preview, roster: roster)
    }

    static func needed(_ p: DevelopParams) -> Bool { p.faces.isActive || !p.healSpots.isEmpty }

    /** For a picture made without the editor's screen: the gallery's, or a copy to save. */
    static func ready(_ copy: WorkingCopy, _ p: DevelopParams) async throws -> Ready {
        guard needed(p) else { return Ready(copy: copy, faces: nil) }
        holdModels()
        defer { releaseModels() }
        return try await PhotoRetouch(copy, roster: p.faces.roster).ready(p)
    }

    // MARK: - Faces

    /** The faces of the photo, from left to right, and the roster that numbers them. */
    func find() async throws -> (faces: [FaceRecord], roster: FaceRoster) {
        let faces = try await finder.find()
        return (faces, await finder.roster)
    }

    /** A face the user tapped, in fractions of the picture; none when nothing there looks like one. */
    func add(at point: CGPoint) async throws -> (face: Int?, faces: [FaceRecord], roster: FaceRoster) {
        let before = try await finder.find()
        let face = try await finder.add(at: point)
        let now = try await find()
        if now.faces.count != before.count {
            // Its neighbours give up the skin that is this face's.
            learned = [:]
            last = nil
        }
        return (face?.id, now.faces, now.roster)
    }

    /** What the settings of face [id] act on. */
    func masks(_ id: Int) async throws -> FaceMasks? { try await finder.masks(id) }

    func forget() {
        learned = [:]
        ground = nil
    }

    // MARK: - Making

    /** One call at a time. */
    func ready(_ p: DevelopParams) async throws -> Ready {
        heal(p.healSpots)
        let copy = copy
        guard p.faces.isActive else { return Ready(copy: copy, faces: nil) }
        let faces = try await finder.find()
        var wanted: [Int: FaceValues] = [:]
        for f in faces where p.faces[f.id].isActive { wanted[f.id] = p.faces[f.id] }
        if let last, last.faces == wanted { return Ready(copy: copy, faces: last.map) }
        var parts: [RetouchGains] = []
        for f in faces {
            guard let values = wanted[f.id] else { continue }
            try Task.checkCancellation()
            parts += try await gains(f, values)
        }
        // Eyes and teeth lie on the skin of all.
        parts = parts.filter { !$0.adds } + parts.filter(\.adds)
        if ground == nil { ground = FaceRetouchMap(width: copy.preview.width, height: copy.preview.height, skin: original.snapshot.skin) }
        let map = ground?.map(parts)
        last = (wanted, map)
        return Ready(copy: copy, faces: map)
    }

    /**
     * Learns the skin of [faces], the first ones first, before a slider asks for it. Of many large faces only as many as fit in
     * the memory of one and a quarter; the rest wait for their first value.
     */
    func prepare(_ faces: [FaceRecord]) async throws {
        var room = Self.maxCut * Self.maxCut * 5 / 4
        for f in faces {
            var one = known(f)
            let side = min(one.area.width, Self.maxCut)
            room -= side * side
            guard room >= 0 else { return }
            guard one.basis == nil, !one.noSkin, let masks = try await finder.masks(f.id) else { continue }
            // It may have been learned while the masks were made.
            one = known(f)
            try learn(&one, masks)
            learned[f.id] = one
        }
    }

    private func known(_ face: FaceRecord) -> Learned {
        learned[face.id] ?? Learned(area: FaceCrop.square(face.place, copy.preview.width, copy.preview.height))
    }

    private func learn(_ known: inout Learned, _ masks: FaceMasks) throws {
        guard known.basis == nil, !known.noSkin else { return }
        try Task.checkCancellation()
        let start = Date(), area = known.area, side = min(area.width, Self.maxCut)
        known.basis = FaceBasis(FaceCrop.cut(copy.preview, area, width: side, height: side), masks.engineMask(),
                                rect: FaceCrop.fractions(area, copy.preview.width, copy.preview.height))
        // Broken off, it says nothing about the face.
        try Task.checkCancellation()
        known.noSkin = known.basis == nil
        Self.log.notice("face \(masks.id): learned in \(Int(Date().timeIntervalSince(start) * 1000)) ms at \(side) px")
    }

    private func gains(_ face: FaceRecord, _ values: FaceValues) async throws -> [RetouchGains] {
        if let made = learned[face.id]?.made, made.values == values { return made.gains }
        guard let masks = try await finder.masks(face.id) else { return [] }
        let skin = values.skin
        var known = known(face)
        if skin.isActive { try learn(&known, masks) }
        var gains = [known.basis?.gains(skin)].compactMap { $0 }
        for eye in masks.eyes {
            if let g = EyeRetouch.gains(eye, copy.preview, skin: masks.tone, whites: values[.whites] / 100, light: values[.irisLight] / 100,
                                        colour: values[.irisColor] / 100, sharp: values[.sharpness] / 100) { gains.append(g) }
        }
        if let teeth = masks.teeth, let g = EyeRetouch.teeth(teeth, copy.preview, skin: masks.tone, values[.teeth] / 100) { gains.append(g) }
        known.made = (values, gains)
        learned[face.id] = known
        return gains
    }

    // MARK: - Healing

    private func heal(_ spots: [HealSpot]) {
        guard HealSpots.key(spots) != HealSpots.key(healed) else { return }
        if pixels == nil { pixels = original.pixels() }
        guard let pixels else { return }
        let done = Self.sync(pixels, spots)
        healed = spots
        if spots.isEmpty {
            copy = original
        } else if let dirty = done.dirty {
            copy = copy.healed(pixels, dirty: dirty)
        }
        // A face is learned from its healed skin: a map made with a spot still there would leave its ghost.
        if let dirty = done.dirty {
            learned = learned.filter { !$0.value.area.intersects(dirty) }
            last = nil
        }
        if spots.isEmpty { self.pixels = nil }
    }

    /**
     * [spot] with the place the engine would take its new skin from, on top of [others]. Settled once, here, and kept with the
     * spot: worked out again on the full photo it could come out elsewhere, and the saved copy would differ from the screen.
     */
    func sourced(_ spot: HealSpot, over others: [HealSpot]) -> HealSpot {
        guard spot.source == nil, let pixels = pixels ?? original.pixels() else { return spot }
        self.pixels = pixels
        let done = Self.sync(pixels, others + [spot])
        // Back to what the copy shows: the next `ready` heals the spot for good.
        _ = Self.sync(pixels, healed)
        var out = spot
        out.source = done.resolvedSources.last.map { $0.map { min(max($0, 0), 1) } }
        return out
    }

    private static func sync(_ pixels: RawImage, _ spots: [HealSpot]) -> (dirty: PixelRect?, resolvedSources: [[Float]]) {
        pixels.syncHeal([], packedStrokes: HealSpots.packStrokes(spots, width: pixels.width, height: pixels.height), strokeCount: spots.count)
    }

    // MARK: - Models

    private static let users = OSAllocatedUnfairLock(initialState: 0)

    /** Keeps the models loaded until as many `releaseModels` calls: the tool is open, or a run of copies is being made. */
    static func holdModels() { users.withLock { $0 += 1 } }

    /** The last one to be done lets go of the models (over 100 MB with what they work in); the camera loads its own again. */
    static func releaseModels() {
        guard users.withLock({ $0 = max($0 - 1, 0); return $0 == 0 }) else { return }
        Task.detached(priority: .utility) {
            // The next photo of a run of copies wants them again at once.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if users.withLock({ $0 }) == 0 { SkinSegmenter.release() }
        }
    }
}

private extension PixelRect {
    func intersects(_ o: PixelRect) -> Bool { x < o.x + o.width && o.x < x + width && y < o.y + o.height && o.y < y + height }
}
