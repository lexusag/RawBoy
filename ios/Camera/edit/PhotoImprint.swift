import CoreGraphics
import Foundation
import RawBoyEngine

extension CameraSettings {
    /** What a frame or stamp added now looks like. */
    var imprintStyle: ImprintStyle {
        ImprintStyle(dateFormat: dateStampFormat, dateStyle: dateStampStyle, timeFormat: timeStampFormat, fields: pentax645Fields,
                     order: pentax645Order, flipped: pentax645Flip, color: frameColor, autoColor: frameColorAuto, matchColor: frameColorMatch)
    }

    /** What the shot is called in a frame. */
    var imprintMode: String { monoMode ? "BW" : filmMode ? "FILM" : "LOOK" }
}

extension ImprintFacts {
    /** What only the camera knows of its shot. */
    mutating func add(_ shot: CapturedShot) {
        frameNumber = shot.frameNumber
        mode = shot.settings.imprintMode
        compensationEv = shot.settings.exposureEv
        spotMetered = shot.spotMetered
    }
}

/** Frames and stamps added in the photo editor. */
extension PhotoEditing {
    /**
     * A new frame or stamp for [photo] as it looks with [p], in the way the camera is set up now: `p.imprint = await …`. It says what is
     * known of the shot: from its record, else from its file. nil for `.none`, and for a stamp when nothing says when the photo was taken.
     */
    func imprint(_ kind: PhotoFrame, _ item: GalleryItemGroup, raw: Bool, _ photo: EditablePhoto, params p: DevelopParams) async -> Imprint? {
        guard kind != .none else { return nil }
        var facts = photo.facts
        if facts == nil, let (file, folder) = try? await file(item, raw: raw) {
            facts = await Task.detached(priority: .userInitiated) { ImprintFacts(file) }.value
            try? FileManager.default.removeItem(at: folder)
        }
        guard let made = CameraSettingsStore.load().imprintStyle.imprint(kind, facts ?? ImprintFacts()) else { return nil }
        return await settled(made, photo.copy, p)
    }

    /** [imprint] with its automatic colour picked from the photo as [p] develops it: once, so that it doesn't change with every edit. */
    func settled(_ imprint: Imprint, _ copy: WorkingCopy, _ p: DevelopParams) async -> Imprint {
        guard case let .frame(info) = imprint.content, info.autoColor, info.ledOverride == nil else { return imprint }
        var led: [Float]?
        if let looks = try? await passingLooks(for: p),
           let image = try? await copy.image(p, lut: looks.lut, film: looks.film, maxDimension: FrameColorPicker.side, imprint: false, renderer: renderer) {
            led = FrameColorPicker.pick(image, match: info.matchColor)
        }
        return Imprint(.frame(info.settled(led: led)), on: imprint.on)
    }
}
