import Foundation
import ImageIO

/** The EXIF UserComment of a photo, where RawBoy Camera says what is in the picture (ExportSettings.comment). */
public enum ExifComment {
    public static func read(_ file: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        return exif[kCGImagePropertyExifUserComment] as? String
    }
}
