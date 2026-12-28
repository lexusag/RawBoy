import Foundation

/** The parts of a clip's settings, one at a time in the side panel. */
enum VideoClipTab: String, CaseIterable, Sendable {
    case look, light, frame, covers, speed, sound

    var label: String {
        switch self {
        case .look: "Look"
        case .light: "Light"
        case .frame: "Frame"
        case .covers: "Covers"
        case .speed: "Speed"
        case .sound: "Sound"
        }
    }

    var symbol: String {
        switch self {
        case .look: "camera.filters"
        case .light: "sun.max"
        case .frame: "crop"
        case .covers: "eye.slash"
        case .speed: "gauge.with.needle"
        case .sound: "speaker.wave.2"
        }
    }

    /** The parts [clip] has: a photo and a held frame have no sound. */
    static func of(_ clip: VideoClip) -> [VideoClipTab] {
        clip.isPhoto || clip.hold != nil ? [.look, .light, .frame, .covers, .speed] : allCases
    }

    /** Whether [clip] has settings of this part that aren't as they were at first. */
    func isChanged(in clip: VideoClip) -> Bool {
        switch self {
        case .look: clip.grade.kind != .original
        case .light: !clip.grade.isPlainLight || clip.retouch > 0 || clip.denoise.mode != .off
        case .frame: clip.crop != .full || clip.fill != .crop || clip.stabilise || clip.followOn || clip.turns != 0 || clip.flip || clip.motion != nil
        case .covers: !clip.covers.isEmpty
        case .speed: clip.speed != 1 || clip.ramp != nil || clip.between != .recorded || !clip.keepPitch || clip.patches
        case .sound: clip.volume != 1 || clip.fadeIn > 0 || clip.fadeOut > 0 || clip.voice != nil
        }
    }
}

extension VideoGrade {
    /** Everything but the look back to how it was recorded. */
    mutating func resetLight() {
        var plain = VideoGrade()
        plain.source = source
        plain.kind = kind
        plain.choice = choice
        plain.strength = strength
        self = plain
    }

    var isPlainLight: Bool {
        var g = self
        g.resetLight()
        return g == self
    }
}

// What is selected on the timeline, one thing or several.
extension VideoEditorModel {
    /** Everything selected. */
    var selection: Set<UUID> { selected.map { also.union([$0]) } ?? [] }

    /** The selected clips [clip]'s settings can go to: those of its kind, itself included. */
    func alike(_ clip: VideoClip) -> Set<UUID> {
        let ids = selection
        return Set(shown.clips.filter { ids.contains($0.id) && $0.isPhoto == clip.isPhoto && ($0.hold == nil) == (clip.hold == nil) }.map(\.id)).union([clip.id])
    }

    /** Takes [id] into what is selected, or out of it. */
    func toggleSelected(_ id: UUID) {
        var ids = selection
        if ids.contains(id) {
            ids.remove(id)
            let next = selected == id ? shown.clips.first { ids.contains($0.id) }?.id ?? ids.first : selected
            selected = next
            also = ids.subtracting([next].compactMap { $0 })
        } else {
            selected = id
            also = ids
        }
    }

    func selectAllClips() {
        let ids = shown.clips.map(\.id)
        guard !ids.isEmpty else { return }
        let first = selected.flatMap { ids.contains($0) ? $0 : nil } ?? ids[0]
        selected = first
        also = Set(ids).subtracting([first])
    }

    /** What an undo took away isn't selected any more. */
    func keepSelection() {
        guard !also.isEmpty else { return }
        let there = Set(project.clips.map(\.id) + project.titles.map(\.id) + project.overlays.map(\.id) + project.audio.map(\.id))
        let kept = also.intersection(there)
        if kept != also { also = kept }
    }

    /** There is nothing in the project yet. */
    var isEmpty: Bool { project.clips.isEmpty && project.titles.isEmpty && project.overlays.isEmpty && project.audio.isEmpty }

    /** The whole video's settings, at section [title]. */
    func showWholeVideo(_ title: String) {
        wholeVideo = true
        panelSection = title
    }

    /** Opens the text of the caption that starts at [from] in the side panel, ready to be typed over. */
    func typeCaption(at from: Double) {
        captionsListed = true
        captionWanted = from
        showWholeVideo("Captions")
    }
}
