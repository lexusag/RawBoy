import CoreGraphics
import Foundation
import ImageIO
import os
import RawBoyJpeg

/**
 * A GPU developer for exports, kept between exports made one after another (the camera develops shot after
 * shot): saves allocating render targets each time. Not thread-safe: use it from one queue.
 */
public final class ExportGpu: @unchecked Sendable {
    private var developer: OffscreenDeveloper?

    public init() {}

    func developer(_ imageWidth: Int, _ imageHeight: Int) -> OffscreenDeveloper {
        let d = developer ?? OffscreenDeveloper(imageWidth: imageWidth, imageHeight: imageHeight)
        developer = d
        d.setImageSize(imageWidth, imageHeight)
        return d
    }

    /** Drops the developer (and its GPU textures); the next `developer` call makes a new one. Call on the queue that develops. */
    public func release() { developer = nil }
}

/** Where exports go and how they are named: <original>-<suffix>.<ext>, in the Photos album [folder]. */
public struct OutputNaming: Sendable {
    public var folder: String = "RawBoy"
    public var suffix: String = "rawboy"

    public init(folder: String = "RawBoy", suffix: String = "rawboy") {
        self.folder = folder
        self.suffix = suffix
    }

    public func fileName(_ baseName: String, _ ext: String) -> String {
        suffix.isEmpty ? "\(baseName).\(ext)" : "\(baseName)-\(suffix).\(ext)"
    }

    /** Strips the extension and characters file systems won't accept. */
    public static func baseNameOf(_ displayName: String) -> String {
        let stem = (displayName as NSString).deletingPathExtension
        let base = stem.trimmingCharacters(in: .whitespaces).isEmpty ? displayName : stem
        let cleaned = base.replacingOccurrences(of: "[/\\\\:*?\"<>|]", with: "_", options: .regularExpression)
        return cleaned.trimmingCharacters(in: .whitespaces).isEmpty ? "image" : cleaned
    }
}

/**
 * Develops the full-resolution image on the GPU in tiles and writes JPEG or TIFF to a file (the app then adds it
 * to Photos, see PhotoLibraryOutput). Blocking: call from a background queue.
 */
public final class Exporter {
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoy")
    private static let tileWidth = 1024
    private static let tileHeight = 512

    private var gpu: ExportGpu?
    /** The export in progress is a film scan (see ExportSettings.filmScan). */
    private var scanExport = false

    public init() {}

    /**
     * Writes [image] developed with [params] into [directory] as "<source>-<suffix>.<ext>" and returns the file.
     * [gpu] reuses a developer across exports made one after another.
     */
    public func export(_ image: RawImage, sourceName: String, params: ShaderParams, settings: ExportSettings,
                       naming: OutputNaming = OutputNaming(), directory: URL = FileManager.default.temporaryDirectory,
                       gpu: ExportGpu? = nil, onProgress: (Float) -> Void = { _ in }) throws -> URL {
        self.gpu = gpu
        let name = naming.fileName(OutputNaming.baseNameOf(sourceName), settings.format.fileExtension)
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        // Film scan: Film mode rendered 1.5x larger (the size setting doesn't apply to it).
        let scan = settings.filmScan && ScanScale.applies(params)
        scanExport = scan
        let size = scan
            ? ScanScale.size(params.lens.outputWidth, params.lens.outputHeight)
            : BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: settings.maxLongSide)
        let isMono = params.saturation <= -100 || (params.lutAmount >= 100 && Looks.isMonochromeLut(params.lut?.id))
        let resolved = settings.resolveFrame(image: image, exifDate: settings.captureDate ?? image.metadata.dateTimeOriginal, monochrome: isMono)
        // The frame covers the photo's edges: the file has the photo's size.
        let outSize = size
        let dateStamp = resolved.pentax645 == nil ? resolved.dateStamp : ""
        let dateStampStyle = resolved.dateStampStyle
        let mono = resolved.monochromeImprint
        do {
            switch resolved.format {
            case .jpeg:
                if resolved.jpegEncoder == .jpegli {
                    try writeJpegli(image, url, params, size, outSize, resolved.jpegQuality, resolved.downscaleSharpen, dateStamp, dateStampStyle, resolved.pentax645, mono, onProgress)
                } else {
                    try writeSystemJpeg(image, url, params, size, outSize, resolved.jpegQuality, resolved.downscaleSharpen, dateStamp, dateStampStyle, resolved.pentax645, mono, onProgress)
                }
                ExifWriter.addExif(to: url, metadata: image.metadata)
            case .heic:
                try writeHeic(image, url, params, size, outSize, resolved.jpegQuality, resolved.downscaleSharpen, dateStamp, dateStampStyle, resolved.pentax645, mono, onProgress)
            case .tiff:
                try writeTiff(image, url, params, size, outSize, resolved.tiffBits, resolved.downscaleSharpen, dateStamp, dateStampStyle, resolved.pentax645, mono, onProgress)
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /**
     * Develops [image] with [params] as a plain sRGB JPEG (jpegli, no EXIF) into [Data], without saving to Photos.
     * Used to build the embedded preview JPEG for DNG files.
     *
     * When [dngOrientation] is in `2...8` (the destination DNG's IFD0 Orientation tag, `image.lens.orientation`), the
     * rendered upright pixels are inverse-oriented back into sensor orientation before encoding so viewers applying
     * IFD0's Orientation display the preview upright.
     */
    public func exportJpegData(_ image: RawImage, params: ShaderParams, settings: ExportSettings,
                               gpu: ExportGpu? = nil, dngOrientation: Int = 1,
                               onProgress: (Float) -> Void = { _ in }) throws -> Data {
        self.gpu = gpu
        let scan = settings.filmScan && ScanScale.applies(params)
        scanExport = scan
        let size = scan
            ? ScanScale.size(params.lens.outputWidth, params.lens.outputHeight)
            : BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: settings.maxLongSide)
        let isMono = params.saturation <= -100 || (params.lutAmount >= 100 && Looks.isMonochromeLut(params.lut?.id))
        let resolved = settings.resolveFrame(image: image, exifDate: settings.captureDate ?? image.metadata.dateTimeOriginal, monochrome: isMono)
        let dateStamp = resolved.pentax645 == nil ? resolved.dateStamp : ""
        let inv = PreviewOrientation.inverse(dngOrientation)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rb-preview-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if inv == 1 {
            try writeJpegli(image, tmp, params, size, size, resolved.jpegQuality, resolved.downscaleSharpen,
                            dateStamp, resolved.dateStampStyle, resolved.pentax645, resolved.monochromeImprint, onProgress)
        } else {
            let (outW, outH) = PreviewOrientation.outputSize(width: size.0, height: size.1, orientation: inv)
            var rgb8 = [UInt8](repeating: 0, count: outW * outH * 3)
            try rgb8.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                try renderOutput(image, params, size, resolved.downscaleSharpen, dateStamp, resolved.dateStampStyle,
                                 resolved.pentax645, resolved.monochromeImprint, onProgress) { y, rows, band in
                    PreviewOrientation.scatterBandToRgb8(band: band, y: y, rows: rows, srcWidth: size.0, srcHeight: size.1,
                                                         orientation: inv, dst: base)
                }
            }
            var error = [CChar](repeating: 0, count: 256)
            guard let encoder = rb_jpeg_begin(tmp.path, Int32(outW), Int32(outH), Int32(resolved.jpegQuality), &error, error.count)
            else { throw MetalError(message: String(cString: error)) }
            do {
                let stripRows = 64
                var strip = [UInt16](repeating: 0, count: outW * stripRows * 3)
                var y = 0
                while y < outH {
                    let rows = min(stripRows, outH - y)
                    let count = outW * rows * 3
                    let base = y * outW * 3
                    for i in 0..<count {
                        strip[i] = UInt16(rgb8[base + i]) * 257
                    }
                    let ok = strip.withUnsafeBufferPointer { buf in
                        rb_jpeg_write_rows(encoder, buf.baseAddress, Int32(rows), &error, error.count)
                    }
                    if !ok { throw MetalError(message: String(cString: error)) }
                    y += rows
                }
            } catch {
                rb_jpeg_abort(encoder)
                throw error
            }
            if !rb_jpeg_finish(encoder, &error, error.count) { throw MetalError(message: String(cString: error)) }
        }
        return try Data(contentsOf: tmp)
    }

    /**
     * [image] developed with [params] as an 8-bit sRGB image whose long side is at most [maxLongSide] (nil: full size): the
     * pixels the system JPEG export writes (full-resolution bands, area-downscaled as they stream), without the file. For
     * viewers that show the develop at screen size (RawBoy Desktop's Browse real preview). Blocking: call from a background
     * queue; [gpu] reuses a developer across calls.
     */
    public func renderCGImage(_ image: RawImage, params: ShaderParams, maxLongSide: Int?, gpu: ExportGpu? = nil) throws -> CGImage {
        self.gpu = gpu
        scanExport = false
        let size = BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: maxLongSide)
        let (w, h) = size
        // Rendered straight into the CGImage's buffer: no second full-size copy.
        return try ThumbnailRenderer.cgImage(w, h) { dst in
            try self.renderOutput(image, params, size, 0, "", .classic, nil, false, { _ in }) { y, rows, band in
                for i in 0..<(w * rows) {
                    let o = (y * w + i) * 4
                    dst[o] = Self.to8(band[i * 3])
                    dst[o + 1] = Self.to8(band[i * 3 + 1])
                    dst[o + 2] = Self.to8(band[i * 3 + 2])
                }
            }
        }
    }

    /** ImageIO's JPEG: 8-bit input, so the whole image is held as 8-bit RGBA. */
    private func writeSystemJpeg(_ image: RawImage, _ url: URL, _ params: ShaderParams, _ size: (Int, Int), _ outSize: (Int, Int),
                                 _ quality: Int, _ sharpen: Float, _ dateStamp: String, _ dateStampStyle: DateStampStyle,
                                 _ pentax645: Pentax645Info?, _ monochrome: Bool, _ onProgress: (Float) -> Void) throws {
        let (w, h) = outSize
        // Rendered straight into the CGImage's buffer: no second full-size copy.
        let cg = try ThumbnailRenderer.cgImage(w, h) { dst in
            try self.renderOutput(image, params, size, sharpen, dateStamp, dateStampStyle, pentax645, monochrome,
                                  onProgress) { y, rows, band in
                for i in 0..<(w * rows) {
                    let o = (y * w + i) * 4
                    dst[o] = Self.to8(band[i * 3])
                    dst[o + 1] = Self.to8(band[i * 3 + 1])
                    dst[o + 2] = Self.to8(band[i * 3 + 2])
                }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw MetalError(message: "Cannot write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary)
        if !CGImageDestinationFinalize(dest) { throw MetalError(message: "JPEG encoding failed") }
    }

    /**
     * HEIC through ImageIO (Apple's HEVC encoder, in hardware on iPhones and Apple silicon): 8-bit input, so the whole
     * image is held as 8-bit RGBA, as for the system JPEG. EXIF: the same tags as a JPEG's (ExifWriter.imageIOProperties).
     */
    private func writeHeic(_ image: RawImage, _ url: URL, _ params: ShaderParams, _ size: (Int, Int), _ outSize: (Int, Int),
                           _ quality: Int, _ sharpen: Float, _ dateStamp: String, _ dateStampStyle: DateStampStyle,
                           _ pentax645: Pentax645Info?, _ monochrome: Bool, _ onProgress: (Float) -> Void) throws {
        let (w, h) = outSize
        // Rendered straight into the CGImage's buffer: no second full-size copy.
        let cg = try ThumbnailRenderer.cgImage(w, h) { dst in
            try self.renderOutput(image, params, size, sharpen, dateStamp, dateStampStyle, pentax645, monochrome,
                                  onProgress) { y, rows, band in
                for i in 0..<(w * rows) {
                    let o = (y * w + i) * 4
                    dst[o] = Self.to8(band[i * 3])
                    dst[o + 1] = Self.to8(band[i * 3 + 1])
                    dst[o + 2] = Self.to8(band[i * 3 + 2])
                }
            }
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.heic" as CFString, 1, nil) else {
            throw MetalError(message: "HEIC isn't supported here")
        }
        var options = ExifWriter.imageIOProperties(image.metadata)
        options[kCGImageDestinationLossyCompressionQuality] = Double(quality) / 100
        CGImageDestinationAddImage(dest, cg, options as CFDictionary)
        if !CGImageDestinationFinalize(dest) { throw MetalError(message: "HEIC encoding failed") }
    }

    /** jpegli streams each band as it is developed, at full 16-bit precision, so no full-size image is held. */
    private func writeJpegli(_ image: RawImage, _ url: URL, _ params: ShaderParams, _ size: (Int, Int), _ outSize: (Int, Int),
                             _ quality: Int, _ sharpen: Float, _ dateStamp: String, _ dateStampStyle: DateStampStyle,
                             _ pentax645: Pentax645Info?, _ monochrome: Bool, _ onProgress: (Float) -> Void) throws {
        var error = [CChar](repeating: 0, count: 256)
        guard let encoder = rb_jpeg_begin(url.path, Int32(outSize.0), Int32(outSize.1), Int32(quality), &error, error.count)
        else { throw MetalError(message: String(cString: error)) }
        do {
            try renderOutput(image, params, size, sharpen, dateStamp, dateStampStyle, pentax645, monochrome, onProgress) { _, rows, band in
                if !rb_jpeg_write_rows(encoder, band, Int32(rows), &error, error.count) {
                    throw MetalError(message: String(cString: error))
                }
            }
        } catch {
            rb_jpeg_abort(encoder)
            throw error
        }
        if !rb_jpeg_finish(encoder, &error, error.count) { throw MetalError(message: String(cString: error)) }
    }

    private func writeTiff(_ image: RawImage, _ url: URL, _ params: ShaderParams, _ size: (Int, Int), _ outSize: (Int, Int),
                           _ bits: Int, _ sharpen: Float, _ dateStamp: String, _ dateStampStyle: DateStampStyle,
                           _ pentax645: Pentax645Info?, _ monochrome: Bool, _ onProgress: (Float) -> Void) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let writer = try TiffWriter(handle, width: outSize.0, height: outSize.1, bitsPerSample: bits,
                                   metadata: image.metadata)
        try renderOutput(image, params, size, sharpen, dateStamp, dateStampStyle, pentax645, monochrome, onProgress) { _, rows, band in try writer.writeRows(band, rows: rows) }
        try writer.finish()
    }

    /**
     * Renders the image at [size] (the full output size, or smaller: then the full-resolution bands are
     * area-downscaled as they stream, then sharpened by [sharpen], and the grain is sized to the smaller output).
     * Same callback as renderBands.
     */
    private func renderOutput(_ image: RawImage, _ params: ShaderParams, _ size: (Int, Int), _ sharpen: Float,
                              _ dateStamp: String = "", _ dateStampStyle: DateStampStyle = .classic,
                              _ pentax645Requested: Pentax645Info? = nil, _ monochrome: Bool = false,
                              _ onProgress: (Float) -> Void,
                              _ consume: @escaping (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void) throws {
        var pentax645 = pentax645Requested
        if let info = pentax645Requested, info.autoColor, info.ledOverride == nil, !monochrome {
            pentax645 = info.with(led: autoLed(image, params, match: info.matchColor))
        }
        let w = params.lens.outputWidth
        let h = params.lens.outputHeight
        let layout = pentax645.map { Pentax645Frame.layout(photoWidth: size.0, photoHeight: size.1, style: $0.style) }
        var framedBand: [UInt16] = []
        let stamped: (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void
        if let layout, let pentax645 {
            stamped = { y, rows, band in
                let need = layout.outWidth * rows * 3
                if framedBand.count < need { framedBand = [UInt16](repeating: 0, count: need) }
                try framedBand.withUnsafeMutableBufferPointer { dst in
                    guard let base = dst.baseAddress else { return }
                    Pentax645Frame.coverBand(src: band, dst: base, layout: layout, y: y, rows: rows, monochrome: monochrome, info: pentax645)
                    try consume(y, rows, base)
                }
            }
        } else if !dateStamp.isEmpty {
            stamped = { y, rows, band in
                DateStamp.imprint(band: band, width: size.0, height: size.1, bandY: y, bandRows: rows, text: dateStamp, monochrome: monochrome, style: dateStampStyle)
                try consume(y, rows, band)
            }
        } else {
            stamped = consume
        }
        if scanExport {
            try renderBands(image, params, 1, onProgress, stamped, scale: ScanScale.scale)
            return
        }
        if size.0 == w && size.1 == h {
            try renderBands(image, params, 1, onProgress, stamped)
            return
        }
        let scaler = BandDownscaler(inWidth: w, inHeight: h, outWidth: size.0, outHeight: size.1,
                                    maxRowsPerPush: Self.tileHeight, sharpen: sharpen, emit: stamped)
        // A grain cell at least one output pixel, as a full-size render of the smaller image would have.
        let minGrain = Float(max(w, h)) / Float(max(size.0, size.1))
        try renderBands(image, params, minGrain, onProgress) { _, rows, band in try scaler.push(rows, band) }
        try scaler.finish()
    }

    static let frameColorDimension = 128

    /// Auto frame colour: develops a 128 px copy with `params` and lets `FrameColorPicker` choose (nil: no clear colour).
    private func autoLed(_ image: RawImage, _ params: ShaderParams, match: Bool) -> [Float]? {
        let outW = params.lens.outputWidth
        let outH = params.lens.outputHeight
        let scale = Double(Self.frameColorDimension) / Double(max(outW, outH))
        let w = max(1, Int((Double(outW) * scale).rounded()))
        let h = max(1, Int((Double(outH) * scale).rounded()))
        let preview = image.createPreview(maxDimension: 512)
        let developer = gpu?.developer(image.width, image.height)
            ?? OffscreenDeveloper(imageWidth: image.width, imageHeight: image.height)
        developer.setImageSize(image.width, image.height)
        var samples = [UInt16](repeating: 0, count: w * h * 4)
        do {
            try samples.withUnsafeMutableBufferPointer {
                try developer.renderPreview(params, preview: preview, width: w, height: h, output: $0.baseAddress!)
            }
        } catch {
            return nil
        }
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            for c in 0..<3 { rgb[i * 3 + c] = Float(samples[i * 4 + c]) / 65535 }
        }
        return FrameColorPicker.pick(rgb: rgb, width: w, height: h, match: match)
    }

    /**
     * Renders the image top to bottom in bands of tileHeight rows. [minGrainPx]: smallest grain cell
     * in full-resolution pixels (see renderOutput).
     * [consume] receives (firstRow, rowCount, RGB samples as unsigned 16-bit).
     */
    private func renderBands(_ image: RawImage, _ params: ShaderParams, _ minGrainPx: Float,
                             _ onProgress: (Float) -> Void,
                             _ consume: (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void,
                             scale: Float = 1) throws {
        // Output size: rotation by 90 degrees swaps width and height. [scale] > 1 (film scan): the tiles are in output
        // pixels, [scale] times the photo's; each one's source region is upscaled first.
        let (w, h) = scale > 1 ? ScanScale.size(params.lens.outputWidth, params.lens.outputHeight)
            : (params.lens.outputWidth, params.lens.outputHeight)
        let tilesX = (w + Self.tileWidth - 1) / Self.tileWidth
        let tilesY = (h + Self.tileHeight - 1) / Self.tileHeight
        var input = [UInt16]()
        var output = [UInt16](repeating: 0, count: Self.tileWidth * Self.tileHeight * 4)
        var band = [UInt16](repeating: 0, count: w * Self.tileHeight * 3)
        var done = 0

        // The shader's image size is the source image's (display orientation), not the output's:
        // whole-image textures (high-pass base, bloom, skin mask) are sampled in source pixels.
        let developer = gpu?.developer(image.width, image.height)
            ?? OffscreenDeveloper(imageWidth: image.width, imageHeight: image.height)
        developer.minGrainPx = minGrainPx
        let start = Date()
        var renderTime = 0.0
        for ty in 0..<tilesY {
            let y = ty * Self.tileHeight
            let rows = min(Self.tileHeight, h - y)
            for tx in 0..<tilesX {
                let x = tx * Self.tileWidth
                let cols = min(Self.tileWidth, w - x)
                // Source pixels this tile needs: lens geometry plus the spatial effects' neighbourhood.
                let out = PixelRect(x: x, y: y, width: cols, height: rows)
                var src: PixelRect
                if scale > 1 {
                    // The photo's pixels under this tile; a scan upscales them whole, so their edges are even (see render).
                    let fx = Int((Float(x) / scale).rounded(.down)), fy = Int((Float(y) / scale).rounded(.down))
                    let base = PixelRect(x: fx, y: fy, width: Int((Float(x + cols) / scale).rounded(.up)) - fx,
                                         height: Int((Float(y + rows) / scale).rounded(.up)) - fy)
                    src = Self.evenRect(params.lens.sourceBounds(base, margin: params.spatialMargin + ScanScale.margin),
                                        image.width, image.height)
                } else {
                    src = params.lens.sourceBounds(out, margin: params.spatialMargin)
                }
                let count = src.width * src.height * 3
                if input.count < count { input = [UInt16](repeating: 0, count: count) }
                let t0 = Date()
                try input.withUnsafeMutableBufferPointer { inBuf in
                    // A photo closed under a running export fails it instead of writing blank tiles.
                    guard image.copyTile(x: src.x, y: src.y, w: src.width, h: src.height, out: inBuf.baseAddress!)
                    else { throw MetalError(message: "The photo was closed during export") }
                    try output.withUnsafeMutableBufferPointer { outBuf in
                        try developer.render(params, input: inBuf.baseAddress!, inRect: src, out: out,
                                             output: outBuf.baseAddress!, scale: scale)
                    }
                }
                renderTime += Date().timeIntervalSince(t0)
                output.withUnsafeBytes { tile in
                    band.withUnsafeMutableBufferPointer {
                        rb_pack_tile(tile.baseAddress, 2, Int32(cols), Int32(rows), $0.baseAddress, Int32(w), Int32(x))
                    }
                }
                done += 1
                onProgress(Float(done) / Float(tilesX * tilesY))
            }
            try band.withUnsafeMutableBufferPointer { try consume(y, rows, $0.baseAddress!) }
        }
        let total = Date().timeIntervalSince(start)
        Self.log.debug("export \(w)x\(h): develop \(Int(renderTime * 1000)) ms, encode/write \(Int((total - renderTime) * 1000)) ms")
    }

    /** [r] grown to even x, y, width and height inside a [maxW] x [maxH] image (an odd last column or row is dropped). */
    static func evenRect(_ r: PixelRect, _ maxW: Int, _ maxH: Int) -> PixelRect {
        let x0 = r.x - (r.x & 1), y0 = r.y - (r.y & 1)
        let x1 = min(r.x + r.width + ((r.x + r.width) & 1), maxW - (maxW & 1))
        let y1 = min(r.y + r.height + ((r.y + r.height) & 1), maxH - (maxH & 1))
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    static func to8(_ v: UInt16) -> UInt8 { UInt8((Int(v) * 255 + 32767) / 65535) }
}
