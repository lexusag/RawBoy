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
    /** The export in progress gives sRGB even from a photo developed in Display P3 (ExportSettings.color). */
    private var srgbExport = false
    /** Asked between the tiles: true ends the export with a CancellationError, and its unfinished file is removed. */
    public var stopped: () -> Bool = { false }

    /** Takes finished rows, top to bottom: (first row, row count, RGB samples as unsigned 16-bit). */
    typealias RowSink = (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void

    public init() {}

    /**
     * Writes [image] developed with [params] into [directory] as "<source>-<suffix>.<ext>" and returns the file.
     * [gpu] reuses a developer across exports made one after another.
     */
    public func export(_ image: RawImage, sourceName: String, params: ShaderParams, settings: ExportSettings,
                       naming: OutputNaming = OutputNaming(), directory: URL = ProcessScratch.temporary,
                       gpu: ExportGpu? = nil, onProgress: (Float) -> Void = { _ in }) throws -> URL {
        self.gpu = gpu
        srgbExport = settings.color == .srgb
        let p3 = params.wide > 0 && !srgbExport
        let name = naming.fileName(OutputNaming.baseNameOf(sourceName), settings.format.fileExtension)
        let url = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        // Film scan: Film mode rendered 1.5x larger (the size setting doesn't apply to it).
        let scan = settings.filmScan && ScanScale.applies(params)
        scanExport = scan
        let size = scan
            ? ScanScale.size(params.lens.outputWidth, params.lens.outputHeight)
            : BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: settings.maxLongSide)
        let resolved = settings.resolveFrame(image: image, exifDate: settings.captureDate ?? image.metadata.dateTimeOriginal,
                                             monochrome: params.isMonochrome)
        let metadata = (settings.includeLocation ? image.metadata : image.metadata.withoutGps).commented(settings.comment)
        func render(_ consume: @escaping RowSink) throws {
            try renderOutput(image, params, size, resolved.downscaleSharpen, resolved, onProgress, consume)
        }
        do {
            // A film frame covers the photo's edges: the file has the photo's size.
            try Self.encode(to: url, size, resolved, metadata: metadata, p3: p3, render)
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
        srgbExport = true  // DNG previews are sRGB
        let scan = settings.filmScan && ScanScale.applies(params)
        scanExport = scan
        let size = scan
            ? ScanScale.size(params.lens.outputWidth, params.lens.outputHeight)
            : BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: settings.maxLongSide)
        let resolved = settings.resolveFrame(image: image, exifDate: settings.captureDate ?? image.metadata.dateTimeOriginal,
                                             monochrome: params.isMonochrome)
        let inv = PreviewOrientation.inverse(dngOrientation)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("rb-preview-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: tmp) }
        if inv == 1 {
            try Self.writeJpegli(tmp, size, resolved.jpegQuality) { consume in
                try renderOutput(image, params, size, resolved.downscaleSharpen, resolved, onProgress, consume)
            }
        } else {
            let (outW, outH) = PreviewOrientation.outputSize(width: size.0, height: size.1, orientation: inv)
            var rgb8 = [UInt8](repeating: 0, count: outW * outH * 3)
            try rgb8.withUnsafeMutableBufferPointer { dst in
                guard let base = dst.baseAddress else { return }
                try renderOutput(image, params, size, resolved.downscaleSharpen, resolved, onProgress) { y, rows, band in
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
     * [image] developed with [params] as an 8-bit image whose long side is at most [maxLongSide] (nil: full size): the
     * pixels the system JPEG export writes (full-resolution bands, area-downscaled as they stream), without the file. For
     * viewers that show the develop at screen size (RawBoy Desktop's Browse real preview). Blocking: call from a background
     * queue; [gpu] reuses a developer across calls.
     */
    public func renderCGImage(_ image: RawImage, params: ShaderParams, maxLongSide: Int?, gpu: ExportGpu? = nil,
                              srgb: Bool = false) throws -> CGImage {
        self.gpu = gpu
        srgbExport = srgb
        scanExport = false
        let p3 = params.wide > 0 && !srgb
        let size = BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: maxLongSide)
        return try Self.cgImage(size, p3: p3) { consume in
            try renderOutput(image, params, size, 0, nil, { _ in }, consume)
        }
    }

    /**
     * Part of the picture [export] would write with [settings] (its size and colour; format and quality may change later): whole
     * for a small one, else evenly spread tiles of it, [budget] pixels or a little less. ExportSample.bytes weighs the file from it.
     */
    public func sample(_ image: RawImage, params: ShaderParams, settings: ExportSettings, budget: Int = 4_000_000,
                       gpu: ExportGpu? = nil) throws -> ExportSample {
        self.gpu = gpu
        srgbExport = settings.color == .srgb
        scanExport = false
        let size = BandDownscaler.outputSize(params.lens.outputWidth, params.lens.outputHeight, maxLongSide: settings.maxLongSide)
        // A smaller picture is made of all of the photo's rows; of one at its own size only the tiles that are looked at are developed.
        let own = size.0 == params.lens.outputWidth && size.1 == params.lens.outputHeight
        let sampler = ExportSampler(width: size.0, height: size.1, budget: budget, tile: own ? (Self.tileWidth, Self.tileHeight) : nil)
        try renderOutput(image, params, size, settings.downscaleSharpen, nil, { _ in }, only: sampler.reads) { y, rows, band in
            sampler.take(y, rows, band)
        }
        return sampler.sample(p3: params.wide > 0 && !srgbExport, metadata: image.metadata)
    }

    /** Writes the rows [render] makes into [url] as [settings]' format, with [metadata]; [p3]: they are Display P3, else sRGB. */
    static func encode(to url: URL, _ size: (Int, Int), _ settings: ExportSettings, metadata: PhotoMetadata, p3: Bool,
                       _ render: (@escaping RowSink) throws -> Void) throws {
        let exifColor = ColorProfiles.exifColorSpace(p3: p3)
        switch settings.format {
        case .jpeg:
            let jpegli = settings.jpegEncoder == .jpegli
            if jpegli {
                try writeJpegli(url, size, settings.jpegQuality, render)
            } else {
                try writeImageIO(url, size, .jpeg, p3: p3, [kCGImageDestinationLossyCompressionQuality: Double(settings.jpegQuality) / 100], render)
            }
            // ImageIO writes the profile itself.
            try ExifWriter.addExif(to: url, metadata: metadata, p3: p3, icc: p3 && jpegli ? ColorProfiles.displayP3Icc : [])
        case .heic:
            // Apple's HEVC encoder, in hardware on iPhones and Apple silicon. EXIF: the same tags as a JPEG's.
            var options = ExifWriter.imageIOProperties(metadata, colorSpace: exifColor)
            options[kCGImageDestinationLossyCompressionQuality] = Double(settings.jpegQuality) / 100
            try writeImageIO(url, size, .heic, p3: p3, options, render)
        case .png:
            try writeImageIO(url, size, .png, p3: p3, [:], render)
            try ExifWriter.addPngExif(to: url, metadata: metadata, colorSpace: exifColor)
        case .tiff:
            try writeTiff(url, size, settings.tiffBits, metadata, p3: p3, render)
        }
    }

    /** The rows as an 8-bit image, rendered straight into its buffer: no second full-size copy. */
    private static func cgImage(_ size: (Int, Int), p3: Bool, _ render: (@escaping RowSink) throws -> Void) throws -> CGImage {
        let (w, h) = size
        return try ThumbnailRenderer.cgImage(w, h, space: ColorProfiles.space(p3: p3)) { dst in
            try render { y, rows, band in
                for i in 0..<(w * rows) {
                    let o = (y * w + i) * 4
                    dst[o] = to8(band[i * 3])
                    dst[o + 1] = to8(band[i * 3 + 1])
                    dst[o + 2] = to8(band[i * 3 + 2])
                }
            }
        }
    }

    /** Through ImageIO: 8-bit input, so the whole image is held as 8-bit RGBA. */
    private static func writeImageIO(_ url: URL, _ size: (Int, Int), _ format: ExportFormat, p3: Bool, _ options: [CFString: Any],
                                     _ render: (@escaping RowSink) throws -> Void) throws {
        let image = try cgImage(size, p3: p3, render)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.uti as CFString, 1, nil) else {
            throw MetalError(message: "Cannot write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        if !CGImageDestinationFinalize(dest) { throw MetalError(message: "\(format.rawValue) encoding failed") }
    }

    /** jpegli streams each band as it is developed, at full 16-bit precision, so no full-size image is held. */
    private static func writeJpegli(_ url: URL, _ size: (Int, Int), _ quality: Int, _ render: (@escaping RowSink) throws -> Void) throws {
        var error = [CChar](repeating: 0, count: 256)
        guard let encoder = rb_jpeg_begin(url.path, Int32(size.0), Int32(size.1), Int32(quality), &error, error.count)
        else { throw MetalError(message: String(cString: error)) }
        do {
            try render { _, rows, band in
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

    private static func writeTiff(_ url: URL, _ size: (Int, Int), _ bits: Int, _ metadata: PhotoMetadata, p3: Bool,
                                  _ render: (@escaping RowSink) throws -> Void) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let writer = try TiffWriter(handle, width: size.0, height: size.1, bitsPerSample: bits, metadata: metadata, p3: p3)
        try render { _, rows, band in try writer.writeRows(band, rows: rows) }
        try writer.finish()
    }

    /**
     * Renders the image at [size] (the full output size, or smaller: then the full-resolution bands are
     * area-downscaled as they stream, then sharpened by [sharpen], and the grain is sized to the smaller output).
     * Same callback as renderBands. The photo's own frame or date stamp ([params]) is drawn over it, else the one [settings] ask for.
     */
    private func renderOutput(_ image: RawImage, _ params: ShaderParams, _ size: (Int, Int), _ sharpen: Float,
                              _ settings: ExportSettings?,
                              _ onProgress: (Float) -> Void, only: ((Int, Int) -> Bool)? = nil,
                              _ consume: @escaping (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void) throws {
        let monochrome = settings?.monochromeImprint ?? params.isMonochrome
        var imprint = params.imprint ?? settings?.imprint
        if let asked = imprint, !monochrome { imprint = settled(asked, image, params, gpu: gpu) }
        let w = params.lens.outputWidth
        let h = params.lens.outputHeight
        var scratch: [UInt16] = []
        let stamped: (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void
        if let imprint {
            stamped = { y, rows, band in
                imprint.draw(band, width: size.0, height: size.1, y: y, rows: rows, monochrome: monochrome, scratch: &scratch)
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
            try renderBands(image, params, 1, onProgress, stamped, only: only)
            if stopped() { throw CancellationError() }
            return
        }
        let scaler = BandDownscaler(inWidth: w, inHeight: h, outWidth: size.0, outHeight: size.1,
                                    maxRowsPerPush: Self.tileHeight, sharpen: sharpen, emit: stamped)
        // A grain cell at least one output pixel, as a full-size render of the smaller image would have.
        let minGrain = Float(max(w, h)) / Float(max(size.0, size.1))
        try renderBands(image, params, minGrain, onProgress) { _, rows, band in try scaler.push(rows, band) }
        try scaler.finish()
        if stopped() { throw CancellationError() }
    }

    /** [imprint] with its automatic colour picked from the photo as [params] develop it, if it has one to pick. */
    public func settled(_ imprint: Imprint, _ image: RawImage, _ params: ShaderParams, gpu: ExportGpu?) -> Imprint {
        guard case let .frame(info) = imprint.content, info.autoColor, info.ledOverride == nil else { return imprint }
        self.gpu = gpu
        return Imprint(.frame(info.settled(led: autoLed(image, params, match: info.matchColor))), on: imprint.on)
    }

    /// Auto frame colour: develops a 128 px copy with `params` and lets `FrameColorPicker` choose (nil: no clear colour).
    private func autoLed(_ image: RawImage, _ params: ShaderParams, match: Bool) -> [Float]? {
        let outW = params.lens.outputWidth
        let outH = params.lens.outputHeight
        let scale = Double(FrameColorPicker.side) / Double(max(outW, outH))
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
     * [consume] receives (firstRow, rowCount, RGB samples as unsigned 16-bit). [only]: the tiles (column, row) that are wanted;
     * where the others are, a band holds whatever was there before.
     */
    private func renderBands(_ image: RawImage, _ params: ShaderParams, _ minGrainPx: Float,
                             _ onProgress: (Float) -> Void,
                             _ consume: (Int, Int, UnsafeMutablePointer<UInt16>) throws -> Void,
                             scale: Float = 1, only: ((Int, Int) -> Bool)? = nil) throws {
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
        developer.srgbOutput = srgbExport
        let start = Date()
        var renderTime = 0.0
        for ty in 0..<tilesY {
            let y = ty * Self.tileHeight
            let rows = min(Self.tileHeight, h - y)
            for tx in 0..<tilesX where only?(tx, ty) ?? true {
                if stopped() { throw CancellationError() }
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
