import CoreGraphics
import Foundation
import ImageIO
import RawBoyNative

/** Thrown when a raw file can't be read or decoded. */
public struct RawImageError: LocalizedError {
    public let message: String
    public init(message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/**
 * The portrait depth map of a RawBoy Camera DNG (its `"RBDP"` trailer): upright, 8 bits, 0 = near and 255 = far.
 * A class so a texture upload and the lens blur's cache can tell one map from another by identity.
 */
public final class DepthMap: @unchecked Sendable {
    public let width: Int
    public let height: Int
    /** From a depth sensor, not an estimate. */
    public let hardware: Bool
    public let subjectDetected: Bool
    /** The depth the camera focused on (0..1). */
    public let focusDepth: Float
    public let data: [UInt8]
    /** Distance per pixel in millimetres (0 unknown, 65535 farther), version 2 trailers only. */
    public let millimetres: [UInt16]?

    public init(width: Int, height: Int, hardware: Bool, subjectDetected: Bool, focusDepth: Float, data: [UInt8],
                millimetres: [UInt16]? = nil) {
        self.width = width
        self.height = height
        self.hardware = hardware
        self.subjectDetected = subjectDetected
        self.focusDepth = focusDepth
        self.data = data
        self.millimetres = millimetres
    }
}

/**
 * A decoded raw file held in native memory as linear Rec.2020 half floats,
 * white balanced for the as-shot illuminant and oriented for display.
 * (Kotlin's RawNative is the JNI surface; here the C API in rawboy_native.h is called directly.)
 */
public final class RawImage: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSLock()

    public let width: Int
    public let height: Int
    public let description: String

    /** Camera and exposure essentials for the editor's info line. */
    public let shotInfo: ShotInfo

    /** ISO speed from the file's metadata, 0 if unknown. */
    public let iso: Float

    /** DNG BaselineExposure in EV, already applied to the pixels; NaN if the file has none. */
    public let baselineExposure: Float

    /** Pixel value of blown highlights (clipped in every channel), 0 if unknown (see DevelopParams.clipLevel). */
    public let clipLevel: Float

    /** Camera maker from the file's metadata, empty if unknown. */
    public let make: String

    /** A JPEG/HEIC, not a raw: rendered with `uDisplaySource` (see DevelopParams.displaySource). */
    public let displayReferred: Bool

    /** As-shot white chromaticity, CIE 1931 xy. */
    public let asShotWhite: [Double]

    /** Lens name and embedded lens corrections. */
    public let lens: LensInfo

    /** The depth map RawBoy Camera saved in the DNG (Portrait blur), or nil. */
    public let depth: DepthMap?

    /** The photo's EXIF essentials, for exports (Android copies EXIF from the file instead). */
    public let metadata: PhotoMetadata

    private init(handle: OpaquePointer) {
        self.handle = handle
        width = Int(rb_width(handle))
        height = Int(rb_height(handle))
        let camera = String(cString: rb_camera(handle))
        description = "\(camera) · \(width)×\(height) · \(String(cString: rb_decoder(handle)))"
        iso = rb_iso(handle)
        baselineExposure = rb_baseline_exposure(handle)
        clipLevel = rb_clip_level(handle)
        var m = RBMetadata()
        rb_metadata(handle, &m)
        metadata = PhotoMetadata(m)
        make = metadata.make
        displayReferred = rb_display_referred(handle)
        shotInfo = ShotInfo(
            camera: camera, exposureTime: m.exposureTime, fNumber: m.fNumber, focalLength: m.focalLength,
            focalLength35mm: m.focalLength35mm, iso: Double(iso))
        var white = [Double](repeating: 0, count: 2)
        rb_as_shot_white(handle, &white)
        asShotWhite = white
        var info = [Double](repeating: 0, count: 41)
        rb_lens_info(handle, &info)
        var count = 0
        let gains = rb_lens_shading(handle, &count)
        let shading = gains.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? []
        lens = LensInfo.fromNative(
            name: String(cString: rb_lens_name(handle)), width: width, height: height, v: info, shadingGains: shading)
        var depthInfo = [Int32](repeating: 0, count: 5)
        var depthCount = 0
        if rb_depth_info(handle, &depthInfo), let bytes = rb_depth_data(handle, &depthCount), depthCount > 0 {
            var mmCount = 0
            let mm = rb_depth_millimetres(handle, &mmCount).map { Array(UnsafeBufferPointer(start: $0, count: mmCount)) }
            depth = DepthMap(
                width: Int(depthInfo[0]), height: Int(depthInfo[1]), hardware: depthInfo[2] != 0,
                subjectDetected: depthInfo[3] != 0, focusDepth: Float(depthInfo[4]) / 65535,
                data: Array(UnsafeBufferPointer(start: bytes, count: depthCount)), millimetres: mm)
        } else {
            depth = nil
        }
    }

    /** For MosaicFrame: an image without pixels. */
    static func withoutPicture(_ handle: OpaquePointer) -> RawImage { RawImage(handle: handle) }

    /** Holds [preview]'s pixels as if they were a whole photo's: something to heal without the raw. */
    static func of(_ preview: PreviewImage, displayReferred: Bool) -> RawImage? {
        preview.pixels.withUnsafeBufferPointer { rb_open_halves($0.baseAddress, Int32(preview.width), Int32(preview.height), displayReferred) }
            .map(RawImage.init(handle:))
    }

    deinit { close() }

    /** Downscaled copy; [boostHighlights] makes it a bloom source (see rawboy::downsample). */
    public func createPreview(maxDimension: Int, boostHighlights: Bool = false) -> PreviewImage {
        let scale = min(1.0, Double(maxDimension) / Double(max(width, height)))
        let w = max(1, Int((Double(width) * scale).rounded()))
        let h = max(1, Int((Double(height) * scale).rounded()))
        var pixels = [UInt16](repeating: 0, count: w * h * 3)
        // A closed image (the session moved on to another photo while a background task ran) gives a blank copy:
        // the caller checks it still owns the image before using the result.
        _ = withOpenHandle { rb_downsample($0, Int32(w), Int32(h), &pixels, boostHighlights) }
        return PreviewImage(width: w, height: h, pixels: pixels, fullWidth: width, fullHeight: height)
    }

    /** Nil when the image was closed meanwhile (a background tile racing a photo change): the caller drops it. */
    public func createTile(_ rect: PixelRect) -> DetailTile? {
        var pixels = [UInt16](repeating: 0, count: rect.width * rect.height * 3)
        guard copyTile(x: rect.x, y: rect.y, w: rect.width, h: rect.height, out: &pixels) else { return nil }
        let texture = pixels.withUnsafeBufferPointer {
            DevelopTextures.halfRgbTexture(rect.width, rect.height, $0.baseAddress!)
        }
        return DetailTile(rect: rect, pixels: pixels, texture: texture)
    }

    /**
     * Copies a full-resolution region as tightly packed RGB half floats. False (and [out] untouched) when the image
     * was closed meanwhile: a background task that outlived a photo change must not trap.
     */
    @discardableResult
    public func copyTile(x: Int, y: Int, w: Int, h: Int, out: UnsafeMutablePointer<UInt16>) -> Bool {
        guard let ok = withOpenHandle({ rb_copy_tile($0, Int32(x), Int32(y), Int32(w), Int32(h), out) }) else {
            return false
        }
        precondition(ok, "invalid tile")
        return true
    }

    /** Measures the photo's noise on the full-resolution pixels (~30 ms); NoiseLevel.none for JPEG/HEIC. */
    public func measureNoise() -> NoiseLevel {
        var v: [Float] = [0, 0]
        _ = withOpenHandle { rb_noise_level($0, &v) }
        return NoiseLevel(luma: v[0], chroma: v[1])
    }

    /** Blemish candidates on [mask]: (x, y, radius, score) per spot, most obvious first. */
    public func detectBlemishes(_ mask: SkinMask) -> [Float] {
        withOpenHandle { handle in
            var count = 0
            guard let spots = rb_detect_blemishes(
                handle, mask.data, Int32(mask.width), Int32(mask.height), mask.faceDiameterPx, &count)
            else { return [] }
            defer { rb_free_floats(spots) }
            return Array(UnsafeBufferPointer(start: spots, count: count))
        } ?? []
    }

    /** Patches only the sub-rectangle of [preview] covered by full-resolution [dirty], avoiding a full downsample. */
    public func patchPreview(_ preview: PreviewImage, dirty: PixelRect, boostHighlights: Bool = false) -> PreviewImage {
        let ox = max(0, (dirty.x * preview.width) / max(width, 1) - 1)
        let oy = max(0, (dirty.y * preview.height) / max(height, 1) - 1)
        let x1 = min(preview.width, ((dirty.x + dirty.width) * preview.width + width - 1) / max(width, 1) + 1)
        let y1 = min(preview.height, ((dirty.y + dirty.height) * preview.height + height - 1) / max(height, 1) + 1)
        let ow = x1 - ox, oh = y1 - oy
        guard ow > 0, oh > 0 else { return preview }
        var sub = [UInt16](repeating: 0, count: ow * oh * 3)
        let ok = withOpenHandle { handle in
            sub.withUnsafeMutableBufferPointer { buf in
                rb_downsample_region(handle, Int32(preview.width), Int32(preview.height),
                                     Int32(ox), Int32(oy), Int32(ow), Int32(oh), buf.baseAddress!, boostHighlights)
            }
        } ?? false
        guard ok else { return preview }
        var pixels = preview.pixels
        for y in 0..<oh {
            let dst = ((oy + y) * preview.width + ox) * 3
            let src = y * ow * 3
            pixels.replaceSubrange(dst..<(dst + ow * 3), with: sub[src..<(src + ow * 3)])
        }
        return PreviewImage(width: preview.width, height: preview.height, pixels: pixels,
                            fullWidth: preview.fullWidth, fullHeight: preview.fullHeight)
    }

    /**
     * Incremental unified polyline healing/cloning. Returns the dirty full-res rectangle (nil if nothing changed)
     * and resolved source anchors (image fractions) for each input stroke.
     */
    public func syncHeal(_ spots: [Float], packedStrokes: [Float], strokeCount: Int, skin: SkinMask? = nil)
        -> (dirty: PixelRect?, resolvedSources: [[Float]]) {
        var dirty = [Int32](repeating: 0, count: 4)
        var resolved = [Float](repeating: 0, count: max(strokeCount * 2, 1))
        let written: Int = withOpenHandle { handle in
            let run: (UnsafePointer<Float>?, Int32, Int32) -> Int = { maskPtr, mw, mh in
                resolved.withUnsafeMutableBufferPointer { resBuf in
                    dirty.withUnsafeMutableBufferPointer { dirtyBuf in
                        rb_sync_heal(handle, spots, spots.count, packedStrokes, packedStrokes.count,
                                     maskPtr, mw, mh, dirtyBuf.baseAddress, resBuf.baseAddress, strokeCount * 2)
                    }
                }
            }
            if let skin, skin.width >= 2, skin.height >= 2 {
                return skin.data.withUnsafeBufferPointer { run($0.baseAddress, Int32(skin.width), Int32(skin.height)) }
            }
            return run(nil, 0, 0)
        } ?? 0
        let rect: PixelRect? = dirty[2] > 0 && dirty[3] > 0
            ? PixelRect(x: Int(dirty[0]), y: Int(dirty[1]), width: Int(dirty[2]), height: Int(dirty[3])) : nil
        let w = max(Float(width), 1), h = max(Float(height), 1)
        var sources: [[Float]] = []
        let n = min(written, strokeCount * 2)
        var i = 0
        while i + 1 < n {
            sources.append([resolved[i] / w, resolved[i + 1] / h])
            i += 2
        }
        return (rect, sources)
    }

    /** Fades colour to grey where the light is within the dark-area noise (shadows only). */
    public func desaturateShadows(low: Float = 0.5, high: Float = 4) { rb_shadow_desaturate(handle, low, high) }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        if let handle {
            rb_close(handle)
            self.handle = nil
        }
    }

    /** Like `withHandle`, but nil instead of a trap when the image was closed meanwhile (background work racing a photo change). */
    private func withOpenHandle<T>(_ body: (OpaquePointer) -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return nil }
        return body(handle)
    }

    private func withHandle<T>(_ body: (OpaquePointer) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { preconditionFailure("image closed") }
        return body(handle)
    }

    public static let bytesPerPixel = 6  // RGB, half float

    /** True when the Adobe DNG SDK (DNG 1.7 / JPEG XL) is built in. */
    public static var hasDngSdk: Bool { rb_has_dng_sdk() }

    /**
     * [extraBlack]: black to take off beyond the file's black level, as a fraction of the white range (LibRaw
     * path only). RawBoy Camera uses it to match the phone's own rendering.
     */
    public static func open(url: URL, extraBlack: Float = 0, exactBlack: Bool = false, blackPedestal: Float = 0) throws -> RawImage {
        // Memory-mapped: phone raws are up to ~130 MB and the decoder only reads them.
        var data: Data
        do {
            data = try Data(contentsOf: url, options: .alwaysMapped)
            // A mapped read of a file the system keeps elsewhere (a not yet downloaded iCloud file) can come back empty.
            if data.isEmpty { data = try Data(contentsOf: url) }
        } catch {
            throw RawImageError(message: "Cannot open \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return try open(data: data, extraBlack: extraBlack, exactBlack: exactBlack, blackPedestal: blackPedestal)
    }

    /**
     * [exactBlack] / [blackPedestal]: for Bayer DNGs with a per-site BlackLevel, take the file's fractional black off
     * exactly and keep that many DN of noise below black (< 0: sized from the file's range) instead of clipping it at
     * zero, which lifts and tints the deepest shadows (see rawboy::BlackFix). Ignored for other files.
     */
    public static func open(
        data: Data, extraBlack: Float = 0, exactBlack: Bool = false, blackPedestal: Float = 0, priority: QualityOfService = .userInitiated
    ) throws -> RawImage {
        if isHeif(data) || isPng(data) { return try openWithImageIO(data: data) }
        guard !data.isEmpty else { throw RawImageError(message: "The file is empty (or still downloading from iCloud)") }
        var error = [CChar](repeating: 0, count: 512)
        // The decoders (LibRaw's steps especially) can need more stack than the 512 KB of a Swift concurrency or
        // dispatch thread: a raw opened from a Task crashed RawBoy Desktop on the stack's guard page. So decode on a
        // thread of our own with 64 MB.
        let handle = Self.onLargeStack(priority: priority) { () -> OpaquePointer? in
            data.withUnsafeBytes { bytes in
                rb_open_black(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, extraBlack, exactBlack, blackPedestal, &error, error.count)
            }
        }
        guard let handle else {
            throw RawImageError(message: String(cString: error))
        }
        return RawImage(handle: handle)
    }

    private final class Box<V>: @unchecked Sendable { var value: V?; init() {} }

    /** Runs [body] on a new thread with a 64 MB stack and returns its result (the caller waits). */
    static func onLargeStack<T>(priority: QualityOfService = .userInitiated, _ body: @escaping () -> T) -> T {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = body()
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = priority
        thread.start()
        done.wait()
        return box.value!
    }

    private static let heifBrands: Set<String> = ["heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1"]

    /** An ISO base media file with a HEIF brand ("ftyp" box first). */
    static func isHeif(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let head = data.prefix(12)
        let ftyp = String(decoding: head.dropFirst(4).prefix(4), as: UTF8.self)
        let brand = String(decoding: head.dropFirst(8).prefix(4), as: UTF8.self)
        return ftyp == "ftyp" && heifBrands.contains(brand)
    }

    /** The PNG signature. */
    static func isPng(_ data: Data) -> Bool {
        data.prefix(8).elementsEqual([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /** Largest HEIC/PNG opened through ImageIO: 250 MP, far above any camera's. */
    static let maxImageIOPixels = 250_000_000

    /**
     * HEIC and PNG through ImageIO (no HEVC decoder of our own), drawn into half-float extended linear sRGB (colour
     * managed). SDR only: with iOS 18's kCGImageSourceDecodeToHDR, an iPhone 16 HEIC with a gain map drew as all black
     * (Simulator).
     */
    private static func openWithImageIO(data: Data) throws -> RawImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw RawImageError(message: "Cannot decode file: not an image")
        }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RawImageError(message: "Cannot decode file: ImageIO could not read it")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        return try openDisplay(image: image, orientation: orientation, file: data)
    }

    /**
     * An already decoded display-referred [image] (a video frame, say) as a display source: the same open as a HEIC or
     * PNG, with no file behind it (so no EXIF). Blocking, one frame at a time: it holds the picture as half floats.
     */
    public static func open(displayImage image: CGImage) throws -> RawImage {
        try openDisplay(image: image, orientation: 1, file: nil)
    }

    private static func openDisplay(image: CGImage, orientation: Int32, file: Data?) throws -> RawImage {
        let w = image.width, h = image.height
        // Half-float RGBA is 8 bytes a pixel: a hostile or broken file claiming a huge size would ask for gigabytes.
        guard w > 0, h > 0, w * h <= maxImageIOPixels else {
            throw RawImageError(message: "Cannot decode file: the image is too large (\(w)×\(h))")
        }
        let rowBytes = w * 8
        var pixels = [UInt16](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
                  let context = CGContext(
                    data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: rowBytes,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                        | CGBitmapInfo.byteOrder16Little.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw RawImageError(message: "Cannot decode file: no float bitmap context") }
        var error = [CChar](repeating: 0, count: 512)
        let handle = pixels.withUnsafeBufferPointer { px -> OpaquePointer? in
            if let file {
                return file.withUnsafeBytes { bytes in
                    rb_open_pixels(px.baseAddress, Int32(w), Int32(h), rowBytes, orientation,
                                   bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &error, error.count)
                }
            }
            return rb_open_pixels(px.baseAddress, Int32(w), Int32(h), rowBytes, orientation, nil, 0, &error, error.count)
        }
        guard let handle else { throw RawImageError(message: String(cString: error)) }
        return RawImage(handle: handle)
    }
}

/** The photo's EXIF essentials (rawboy::PhotoMetadata); unknown numbers are NaN (iso 0), unknown strings empty. */
public struct PhotoMetadata: Sendable {
    public struct Gps: Sendable {
        public let latitude: [Double], longitude: [Double]  // degrees, minutes, seconds
        public let latitudeRef: String, longitudeRef: String
        public let altitude: Double  // metres, NaN if unknown
        public let belowSeaLevel: Bool
        public let timeStamp: [Double]?  // the fix's UTC hours, minutes, seconds; nil if unknown
        public let dateStamp: String  // the fix's UTC date, "YYYY:MM:DD"; empty if unknown
    }

    public let make, model, lensMake, lensModel, artist, copyright: String
    public let dateTimeOriginal: String  // "YYYY:MM:DD HH:MM:SS"
    public let subSecTimeOriginal, offsetTimeOriginal: String
    public let exposureTime, fNumber, exposureBias, focalLength, focalLength35mm: Double
    public let iso: Float
    public private(set) var gps: Gps?
    /** The UserComment to write; what a photo's own says isn't read here (ExifComment). */
    public private(set) var comment = ""

    public func commented(_ text: String) -> PhotoMetadata {
        var m = self
        m.comment = text
        return m
    }

    /** The same without where the photo was taken. */
    public var withoutGps: PhotoMetadata {
        var m = self
        m.gps = nil
        return m
    }

    init(_ m: RBMetadata) {
        make = String(cString: m.make)
        model = String(cString: m.model)
        lensMake = String(cString: m.lensMake)
        lensModel = String(cString: m.lensModel)
        artist = String(cString: m.artist)
        copyright = String(cString: m.copyright)
        dateTimeOriginal = String(cString: m.dateTimeOriginal)
        subSecTimeOriginal = String(cString: m.subSecTimeOriginal)
        offsetTimeOriginal = String(cString: m.offsetTimeOriginal)
        exposureTime = m.exposureTime
        fNumber = m.fNumber
        exposureBias = m.exposureBias
        focalLength = m.focalLength
        focalLength35mm = m.focalLength35mm
        iso = m.iso
        if m.hasGps {
            gps = Gps(
                latitude: [m.gpsLatitude.0, m.gpsLatitude.1, m.gpsLatitude.2],
                longitude: [m.gpsLongitude.0, m.gpsLongitude.1, m.gpsLongitude.2],
                latitudeRef: String(UnicodeScalar(UInt8(bitPattern: m.gpsLatitudeRef))),
                longitudeRef: String(UnicodeScalar(UInt8(bitPattern: m.gpsLongitudeRef))),
                altitude: m.gpsAltitude, belowSeaLevel: m.gpsBelowSeaLevel,
                timeStamp: [m.gpsTimeStamp.0, m.gpsTimeStamp.1, m.gpsTimeStamp.2].allSatisfy(\.isFinite)
                    ? [m.gpsTimeStamp.0, m.gpsTimeStamp.1, m.gpsTimeStamp.2] : nil,
                dateStamp: String(cString: m.gpsDateStamp))
        } else {
            gps = nil
        }
    }
}
