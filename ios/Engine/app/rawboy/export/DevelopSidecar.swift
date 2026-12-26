import Foundation
import struct RawBoyBrowseKit.PhotoSidecar

/** A photo's edits as the XMP file beside it that RawBoy Desktop and the web open (`rawboy:Develop`). */
public enum DevelopSidecar {
    /**
     * Writes the sidecar of [photo] (a copy of the original in a folder of its own) and returns it. nil: [params] change nothing.
     * What only RawBoy Camera knows goes along as extra values, which the others keep.
     */
    public static func write(beside photo: URL, params: DevelopParams, defaults: DevelopParams) throws -> URL? {
        var extras: [String: Any] = [:]
        if params.monoFx { extras["monoFx"] = true }
        if params.bwFilter != .off { extras["bwFilter"] = params.bwFilter.key }
        if params.wideColor { extras["wideColor"] = true }
        if params.wideFilm { extras["wideFilm"] = true }
        if params.labSaturation { extras["labSaturation"] = true }
        guard let json = Edits.encode(params, defaults: defaults, extras: extras) else { return nil }
        let before = try names(photo)
        try PhotoSidecar(photo: photo).writeDevelop(json)
        return try names(photo).subtracting(before).first.map { photo.deletingLastPathComponent().appendingPathComponent($0) }
    }

    private static func names(_ photo: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: photo.deletingLastPathComponent().path))
    }
}
