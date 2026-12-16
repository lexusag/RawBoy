import Foundation
import RawBoyNative

/**
 * Writes a 16-bit 3-channel LinearRaw DNG (`PhotometricInterpretation = 34892`) in linear Rec.2020 (D65) via the
 * Adobe DNG SDK (`dng_linear_write.cpp`), with exact XYZ D65 -> Rec.2020 `ColorMatrix1/2`, `AsShotNeutral = (1, 1, 1)`,
 * `BaselineExposure`, TIFF/EXIF `Orientation`, EXIF/GPS metadata, and optional embedded JPEG preview (Wave 6 / T5.1).
 */
public enum LinearDngWriter {
    public struct Error: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /** Optional EXIF and GPS metadata embedded into the written Linear RGB DNG. */
    public struct Metadata: Sendable {
        public var make: String = ""
        public var model: String = ""
        public var lensMake: String = ""
        public var lensModel: String = ""
        public var artist: String = ""
        public var copyright: String = ""
        /** EXIF timestamp formatted as `"YYYY:MM:DD HH:MM:SS"`. */
        public var dateTimeOriginal: String = ""
        public var exposureTime: Double = .nan
        public var fNumber: Double = .nan
        public var exposureBias: Double = .nan
        public var focalLength: Double = .nan
        public var focalLength35mm: Double = .nan
        public var iso: Float = 0
        public var hasGps: Bool = false
        /** Degrees, minutes, seconds (non-negative). */
        public var gpsLatitude: (Double, Double, Double) = (0, 0, 0)
        public var gpsLongitude: (Double, Double, Double) = (0, 0, 0)
        /** `'N'` or `'S'`. */
        public var gpsLatitudeRef: CChar = CChar(UnicodeScalar("N").value)
        /** `'E'` or `'W'`. */
        public var gpsLongitudeRef: CChar = CChar(UnicodeScalar("E").value)
        public var gpsAltitude: Double = .nan
        public var gpsBelowSeaLevel: Bool = false
        public var gpsTimeStamp: (Double, Double, Double) = (.nan, .nan, .nan)
        /** UTC date formatted as `"YYYY:MM:DD"`. */
        public var gpsDateStamp: String = ""

        public init() {}

        /** Convenience helper to populate GPS fields from decimal latitude/longitude (and optional UTC date). */
        public mutating func setGps(latitude: Double, longitude: Double, date: Date? = nil) {
            hasGps = true
            gpsLatitudeRef = CChar(UnicodeScalar(latitude < 0 ? "S" : "N").value)
            gpsLongitudeRef = CChar(UnicodeScalar(longitude < 0 ? "W" : "E").value)
            gpsLatitude = Self.dms(abs(latitude))
            gpsLongitude = Self.dms(abs(longitude))
            if let date {
                var cal = Calendar(identifier: .gregorian)
                cal.timeZone = TimeZone(secondsFromGMT: 0)!
                let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
                if let h = c.hour, let m = c.minute, let s = c.second {
                    gpsTimeStamp = (Double(h), Double(m), Double(s))
                }
                if let y = c.year, let mo = c.month, let d = c.day {
                    gpsDateStamp = String(format: "%04d:%02d:%02d", y, mo, d)
                }
            }
        }

        private static func dms(_ degrees: Double) -> (Double, Double, Double) {
            let d = floor(degrees)
            let remMin = (degrees - d) * 60.0
            let m = floor(remMin)
            let s = (remMin - m) * 60.0
            return (d, m, s)
        }
    }

    /**
     * Writes interleaved 16-bit linear Rec.2020 RGB samples (`width * height * 3` `UInt16` values) into a LinearRaw DNG.
     */
    public static func write(
        pixels: UnsafePointer<UInt16>,
        width: Int,
        height: Int,
        baselineExposure: Float = 0,
        orientation: Int = 1,
        metadata: Metadata? = nil,
        previewJpeg: Data? = nil
    ) throws -> Data {
        guard width >= 2, height >= 2 else {
            throw Error(message: "invalid linear RGB DNG dimensions")
        }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outSize: Int = 0
        var errBuf = [CChar](repeating: 0, count: 256)

        var ownedStrings: [UnsafeMutablePointer<CChar>] = []
        defer { for p in ownedStrings { free(p) } }
        func cstr(_ s: String) -> UnsafePointer<CChar>? {
            guard !s.isEmpty else { return nil }
            guard let dup = strdup(s) else { return nil }
            ownedStrings.append(dup)
            return UnsafePointer(dup)
        }

        var cMeta = RBMetadata()
        var hasMeta = false
        if let m = metadata {
            hasMeta = true
            cMeta.make = cstr(m.make)
            cMeta.model = cstr(m.model)
            cMeta.lensMake = cstr(m.lensMake)
            cMeta.lensModel = cstr(m.lensModel)
            cMeta.artist = cstr(m.artist)
            cMeta.copyright = cstr(m.copyright)
            cMeta.dateTimeOriginal = cstr(m.dateTimeOriginal)
            cMeta.subSecTimeOriginal = nil
            cMeta.offsetTimeOriginal = nil
            cMeta.exposureTime = m.exposureTime
            cMeta.fNumber = m.fNumber
            cMeta.exposureBias = m.exposureBias
            cMeta.focalLength = m.focalLength
            cMeta.focalLength35mm = m.focalLength35mm
            cMeta.iso = m.iso
            cMeta.hasGps = m.hasGps
            cMeta.gpsLatitude = m.gpsLatitude
            cMeta.gpsLongitude = m.gpsLongitude
            cMeta.gpsLatitudeRef = m.gpsLatitudeRef
            cMeta.gpsLongitudeRef = m.gpsLongitudeRef
            cMeta.gpsAltitude = m.gpsAltitude
            cMeta.gpsBelowSeaLevel = m.gpsBelowSeaLevel
            cMeta.gpsTimeStamp = m.gpsTimeStamp
            cMeta.gpsDateStamp = cstr(m.gpsDateStamp)
        }

        func invoke(metaPtr: UnsafePointer<RBMetadata>?, jpgPtr: UnsafePointer<UInt8>?, jpgSize: Int) -> Int32 {
            rb_dng_write_linear_rgb(
                pixels, Int32(width), Int32(height),
                baselineExposure, Int32(orientation),
                metaPtr, jpgPtr, jpgSize,
                &outPtr, &outSize, &errBuf, errBuf.count
            )
        }

        let validPreview = (previewJpeg?.isEmpty == false) ? previewJpeg : nil
        let rc: Int32
        switch (hasMeta, validPreview) {
        case let (true, .some(jpg)):
            rc = withUnsafePointer(to: &cMeta) { mp in
                jpg.withUnsafeBytes { jp in
                    invoke(metaPtr: mp, jpgPtr: jp.bindMemory(to: UInt8.self).baseAddress, jpgSize: jpg.count)
                }
            }
        case (true, .none):
            rc = withUnsafePointer(to: &cMeta) { mp in
                invoke(metaPtr: mp, jpgPtr: nil, jpgSize: 0)
            }
        case let (false, .some(jpg)):
            rc = jpg.withUnsafeBytes { jp in
                invoke(metaPtr: nil, jpgPtr: jp.bindMemory(to: UInt8.self).baseAddress, jpgSize: jpg.count)
            }
        case (false, .none):
            rc = invoke(metaPtr: nil, jpgPtr: nil, jpgSize: 0)
        }

        if rc == 2 {
            throw Error(message: "built without Adobe DNG SDK")
        }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw Error(message: msg.isEmpty ? "failed to write linear RGB DNG" : msg)
        }
        guard let ptr = outPtr, outSize > 0 else {
            throw Error(message: "linear RGB DNG output was empty")
        }
        defer { rb_dng_free(ptr) }
        return Data(bytes: ptr, count: outSize)
    }

    /** Convenience overload accepting an owned `[UInt16]` array of `width * height * 3` samples. */
    public static func write(
        pixels: [UInt16],
        width: Int,
        height: Int,
        baselineExposure: Float = 0,
        orientation: Int = 1,
        metadata: Metadata? = nil,
        previewJpeg: Data? = nil
    ) throws -> Data {
        guard pixels.count >= width * height * 3 else {
            throw Error(message: "pixel buffer smaller than width * height * 3")
        }
        return try pixels.withUnsafeBufferPointer { buf in
            try write(
                pixels: buf.baseAddress!,
                width: width,
                height: height,
                baselineExposure: baselineExposure,
                orientation: orientation,
                metadata: metadata,
                previewJpeg: previewJpeg
            )
        }
    }
}
