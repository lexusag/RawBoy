import CoreGraphics
import Foundation
import ImageIO
import Metal
import RawBoyNative

/**
 * A phone's finished photo (HEIC, JPEG) for the GPU: its display pixels as they are, taken back to light there (MosaicDevelop) as
 * decoder_display.cpp does on the CPU. For the frames of a video; a photo's HDR gain map is left out, it would make the clip flicker.
 */
public final class PictureFrame {
    /** What Rec.2020 light, in the tone mapper's 2.2 encoding from 0 to 1, was in the scene: log2, evenly spaced. */
    static let toScene: [Float]? = {
        let n = 1024
        var ramp: [UInt16] = []
        ramp.reserveCapacity(n * 4)
        for i in 0..<n {
            let v = Float16(powf(Float(i) / Float(n - 1), 2.2)).bitPattern
            ramp += [v, v, v, Float16(1).bitPattern]
        }
        // The decoder's own inverse, over a ramp of greys: grey stays grey in both primaries, so each channel shows the curve alone.
        guard let handle = ramp.withUnsafeBufferPointer({ rb_open_pixels($0.baseAddress, Int32(n), 1, n * 8, 1, nil, 0, nil, 0) }) else { return nil }
        let image = RawImage.withoutPicture(handle)
        defer { image.close() }
        var out = [UInt16](repeating: 0, count: n * 3)
        guard out.withUnsafeMutableBufferPointer({ image.copyTile(x: 0, y: 0, w: n, h: 1, out: $0.baseAddress!) }) else { return nil }
        return (0..<n).map { log2f(max(Float(Float16(bitPattern: out[$0 * 3 + 1])), 1e-7)) }
    }()

    /** Upright. */
    let width: Int
    let height: Int
    let defaults: DevelopParams
    let lens: LensInfo
    private let source: CGImageSource

    /** Nil for whatever isn't such a file. */
    init?(_ data: Data) {
        guard RawImage.isHeif(data) || data.starts(with: [0xFF, 0xD8, 0xFF]), Self.toScene != nil,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              w > 0, h > 0, w * h <= RawImage.maxImageIOPixels else { return nil }
        let orientation = (p[kCGImagePropertyOrientation] as? NSNumber)?.int32Value ?? 1
        // A pixel stands for the photo: everything but its size is the same for all of them.
        var error = [CChar](repeating: 0, count: 64)
        guard let handle = rb_open_pixels([0x3800, 0x3800, 0x3800, 0x3C00], 1, 1, 8, orientation, nil, 0, &error, error.count) else { return nil }
        let one = RawImage.withoutPicture(handle)
        defer { one.close() }
        let turned = one.lens.orientation >= 5
        self.source = source
        width = turned ? h : w
        height = turned ? w : h
        defaults = PhotoSession.asShotDefaults(one)
        lens = LensInfo(lensName: "", width: width, height: height, sensorWidth: w, sensorHeight: h, orientation: one.lens.orientation,
                        warp: nil, vignette: nil, shading: nil, gainMapsApplied: 0)
    }

    /**
     * How light a finished photo is, log2 of the scene's light (where the develop's exposure adds up): the mean of the middle tones and
     * lights over a coarse grid. Not the darkest 40%, where 8 bits are too few, nor the lightest 10%: a lamp or a car passing by is
     * no reason to change the frame. Nil when it can't be read.
     */
    public static func light(_ data: Data) -> Double? {
        guard let toScene, let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false, kCGImageSourceSubsampleFactor: 8] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = min(512, image.width), h = min(512, image.height), cell = 8, columns = w / cell, rows = h / cell
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard columns > 1, rows > 1, px.withUnsafeMutableBytes({ bytes in
            CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue).map { $0.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)) }
        }) != nil else { return nil }
        var cells = [Float](repeating: 0, count: columns * rows)
        for y in 0..<rows * cell {
            for x in 0..<columns * cell {
                let o = (y * w + x) * 4
                cells[y / cell * columns + x / cell] += 0.2126 * Float(px[o]) + 0.7152 * Float(px[o + 1]) + 0.0722 * Float(px[o + 2])
            }
        }
        cells.sort()
        let used = cells[(cells.count * 4 / 10)..<(cells.count * 9 / 10)]
        let sum = used.reduce(0.0) { sum, total in
            let v = total / Float(cell * cell * 255)
            let light = v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
            let at = powf(light, 1 / 2.2) * Float(toScene.count - 1), i = min(Int(at), toScene.count - 2)
            return sum + Double(toScene[i] + (toScene[i + 1] - toScene[i]) * (at - Float(i)))
        }
        return sum / Double(used.count)
    }

    /** The photo's sRGB pixels, 8-bit BGRA rows without gaps, not turned; at half the size when that is enough for [width] pixels across. */
    func pixels(across width: Int, _ pool: MetalPool) throws -> (buffer: MTLBuffer, width: Int, height: Int) {
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if width * 2 <= self.width { options[kCGImageSourceSubsampleFactor] = 2 }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else { throw RawImageError(message: "Cannot read the frame") }
        let w = image.width, h = image.height
        guard let buffer = pool.buffer(w * h * 4) else { throw MetalError(message: "not enough memory for a frame") }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: buffer.contents(), width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            pool.recycle(buffer)
            throw MetalError(message: "cannot read the frame")
        }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (buffer, w, h)
    }
}
