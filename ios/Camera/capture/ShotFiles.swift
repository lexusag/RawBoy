import Foundation
import RawBoyEngine

/**
 * What a shot's develop writes, from the RAW / JPEG switches alone. The photo (JPEG or HEIC) is rendered with the same
 * look and the same export settings whether a RAW goes with it or not: a RAW+JPEG pair's photo, which Photos shows,
 * the gallery reads and the shutter thumbnail is made from, is exactly the JPEG-only photo. Only the DNG's embedded
 * preview has its own size and quality.
 */
struct ShotFiles: Equatable {
    /** Where the DNG's embedded preview comes from. */
    enum Preview: Equatable {
        /** None (no DNG, or Pure RAW's preview off). */
        case none
        /** Re-encoded from the saved photo. */
        case fromPhoto
        /** Rendered on its own (no photo, or the photo is smaller than the preview). */
        case ownRender
    }

    /** The photo's export settings; nil when the shot saves no photo (RAW only). */
    let photo: ExportSettings?
    let preview: Preview
    /** The embedded preview's settings when it is rendered or re-encoded. */
    let previewSettings: ExportSettings?

    /**
     * [export]: the photo's settings, made from the photo controls only. [keepDng]: RAW on; [rawWithJpeg]: Save JPEG
     * with it; [previewOn]: the DNG gets a developed preview ([previewMaxLongSide] px, nil = full size, at [previewQuality]).
     */
    static func plan(export: ExportSettings, keepDng: Bool, rawWithJpeg: Bool, previewOn: Bool,
                     previewMaxLongSide: Int?, previewQuality: Int) -> ShotFiles {
        let savesPhoto = !keepDng || rawWithJpeg
        let embeds = keepDng && previewOn
        var previewSettings = export
        previewSettings.jpegQuality = previewQuality
        previewSettings.maxLongSide = previewMaxLongSide
        let preview: Preview
        if !embeds {
            preview = .none
        } else if !savesPhoto {
            preview = .ownRender
        } else if let photoSide = export.maxLongSide, let previewSide = previewMaxLongSide, previewSide > photoSide {
            preview = .ownRender  // a small photo would make a soft preview
        } else {
            preview = .fromPhoto
        }
        return ShotFiles(photo: savesPhoto ? export : nil, preview: preview,
                         previewSettings: preview == .none ? nil : previewSettings)
    }
}
