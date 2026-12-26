import CoreGraphics
import Foundation
import QuartzCore

/** The two colour spaces a finished picture is in: sRGB, or Display P3 for photos with DevelopParams.wideColor. */
public enum ColorProfiles {
    public static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    public static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    public static func space(p3: Bool) -> CGColorSpace { p3 ? displayP3 : srgb }

    /**
     * Tells [layer] what the numbers drawn into it are, so that the screen shows them right: Display P3, or as before there was a
     * choice (sRGB). Call before asking it for the drawable that gets them.
     */
    @MainActor static func tag(_ layer: CALayer, wide: Bool) {
        guard let layer = layer as? CAMetalLayer else { return }
        #if os(macOS)
        let space: CGColorSpace? = wide ? displayP3 : srgb
        #else
        let space: CGColorSpace? = wide ? displayP3 : nil  // nil is sRGB on iOS
        #endif
        if layer.colorspace != space { layer.colorspace = space }
    }

    /** The ICC profile written into files whose pixels are Display P3. */
    static let displayP3Icc: [UInt8] = (displayP3.copyICCData() as Data?).map { [UInt8]($0) } ?? []

    /** EXIF's ColorSpace: 1 = sRGB, 65535 = uncalibrated, i.e. what the file's profile says. */
    static func exifColorSpace(p3: Bool) -> Int { p3 ? 65535 : 1 }

    /** [icc] as a JPEG APP2 segment (one chunk: Display P3's profile is under 1 KB). */
    static func jpegSegment(_ icc: [UInt8]) -> [UInt8] {
        let name = [UInt8]("ICC_PROFILE\0".utf8)
        let length = 2 + name.count + 2 + icc.count
        guard !icc.isEmpty, length <= 0xffff else { return [] }
        return [0xff, 0xe2, UInt8(length >> 8), UInt8(length & 0xff)] + name + [1, 1] + icc
    }
}
