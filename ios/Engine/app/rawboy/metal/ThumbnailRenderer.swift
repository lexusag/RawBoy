import CoreGraphics
import Foundation

/**
 * Develops small whole-photo images (grid and look-strip thumbnails) off screen,
 * from a photo's downscaled preview, so no full-resolution data is needed.
 * Renders run one at a time on a private queue.
 */
public final class ThumbnailRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "RawBoy-thumbnails", qos: .userInitiated)
    private var developer: OffscreenDeveloper?

    /** See OffscreenDeveloper.keepsPreview. */
    private let keepsPreview: Bool

    public init(keepsPreview: Bool = false) { self.keepsPreview = keepsPreview }

    /** Lets go of the textures, after the renders asked for so far; the next render makes them again. */
    public func release() { queue.async { self.developer = nil } }

    /**
     * Develops [preview] with [params] into an image whose long edge is at most [maxDimension]
     * (and no larger than the preview, since upscaling adds nothing). [imprint]: with its film frame or date stamp.
     */
    public func render(_ params: ShaderParams, preview: PreviewImage, maxDimension: Int, imprint: Bool = false) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try self.renderNow(params, preview, maxDimension, imprint) })
            }
        }
    }

    private func renderNow(_ params: ShaderParams, _ preview: PreviewImage, _ maxDimension: Int, _ imprint: Bool) throws -> CGImage {
        let outW = params.lens.outputWidth
        let outH = params.lens.outputHeight
        let longEdge = min(maxDimension, max(preview.width, preview.height))
        let scale = Double(longEdge) / Double(max(outW, outH))
        let w = max(1, (Double(outW) * scale).roundToInt())
        let h = max(1, (Double(outH) * scale).roundToInt())

        let dev = developer ?? OffscreenDeveloper(imageWidth: preview.fullWidth, imageHeight: preview.fullHeight)
        developer = dev
        dev.keepsPreview = keepsPreview
        dev.setImageSize(preview.fullWidth, preview.fullHeight)
        var samples = [UInt16](repeating: 0, count: w * h * 4)
        try samples.withUnsafeMutableBufferPointer {
            try dev.renderPreview(params, preview: preview, width: w, height: h, output: $0.baseAddress!)
            if imprint, let key = params.imprintKey { ImprintOverlay.of(key).lay(over: $0.baseAddress!, w, h) }
        }
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            for c in 0..<3 { rgba[i * 4 + c] = UInt8((Int(samples[i * 4 + c]) * 255 + 32767) / 65535) }
        }
        return try Self.cgImage(rgba, w, h, space: params.outputSpace)
    }

    /**
     * A [w]x[h] CGImage in [space] whose 8-bit RGBA buffer (alpha ignored, preset to 255) [fill] writes in place: the image
     * takes the buffer over, so a full-size export holds it once (the array overload copies it, ~190 MB at 48 MP).
     */
    public static func cgImage(_ w: Int, _ h: Int, space: CGColorSpace = ColorProfiles.srgb,
                               fill: (UnsafeMutableBufferPointer<UInt8>) throws -> Void) throws -> CGImage {
        let count = w * h * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(count, 1), alignment: 16)
        var owned = true
        defer { if owned { raw.deallocate() } }
        let bytes = raw.initializeMemory(as: UInt8.self, repeating: 255, count: count)
        try fill(UnsafeMutableBufferPointer(start: bytes, count: count))
        guard let provider = CGDataProvider(
            dataInfo: nil, data: raw, size: count,
            releaseData: { _, data, _ in UnsafeMutableRawPointer(mutating: data).deallocate() })
        else { throw MetalError(message: "cannot make a \(w)x\(h) image") }
        owned = false  // the provider frees it now
        guard let image = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MetalError(message: "cannot make a \(w)x\(h) image") }
        return image
    }

    /** 8-bit RGBA (alpha ignored) as a CGImage in [space]. */
    public static func cgImage(_ rgba: [UInt8], _ w: Int, _ h: Int, space: CGColorSpace = ColorProfiles.srgb) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MetalError(message: "cannot make a \(w)x\(h) image") }
        return image
    }
}
