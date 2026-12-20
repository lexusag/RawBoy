import Foundation
import RawBoyEngine
import enum RawBoyBrowseKit.XmpSidecar
import typealias RawBoyBrowseKit.ExifOrientation

/**
 * What a photo in Auto's batch opens with in Pro (pure; `DesktopModel.open` reads the sidecar and the file's orientation).
 * Pro's sidecar always wins: with `rawboy:Develop` saved there, nil, and the editor restores it. Without one, Auto's
 * develop is the start, but a turn RawBoy Viewer saved (`tiff:Orientation`, relative to the file's own) still applies,
 * so a photo rotated in the Viewer doesn't open upright in Pro.
 */
enum AutoToPro {
    static func initial(auto: DevelopParams, sidecarText: String?, fileOrientation: Int) -> DevelopParams? {
        guard let text = sidecarText else { return auto }
        if XmpSidecar.readDevelop(text) != nil { return nil }
        guard let orientation = XmpSidecar.readOrientation(text) else { return auto }
        let delta = ExifOrientation.delta(file: fileOrientation, sidecar: orientation)
        var p = auto
        p.rotation = delta.quarterTurns
        p.flipHorizontal = delta.mirrored
        return p
    }
}
