#if DEBUG
import Foundation
import ImageIO
import RawBoyEngine
import UniformTypeIdentifiers

/**
 * Debug builds: for each shot, a 1024 px copy of the photo and the viewfinder's 512 px frame at the shutter (linear,
 * shown with a plain sRGB curve) in Documents/debug, to compare orientation and exposure off the phone:
 * `xcrun devicectl device copy from --device <id> --domain-type appDataContainer --domain-identifier
 * app.rawboy.camera --source Documents/debug --destination <dir>`.
 */
enum DebugSnapshots {
    static func save(_ name: String, jpeg: URL, viewfinder: PreviewImage?, dng: Data) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? dng.write(to: dir.appendingPathComponent("\(name).dng"))
        // Text only (no picture): what the saved DNG says about itself, to check a shot without looking at it.
        if let src = CGImageSourceCreateWithData(dng as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let w = props[kCGImagePropertyPixelWidth] ?? "?"
            let h = props[kCGImagePropertyPixelHeight] ?? "?"
            let o = props[kCGImagePropertyOrientation] ?? "none"
            let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let t = exif?[kCGImagePropertyExifExposureTime] ?? "?"
            log("\(name) dng \(w)x\(h) orientation=\(o) exposure=\(t) bytes=\(dng.count)")
        }
        if let src = CGImageSourceCreateWithURL(jpeg as CFURL, nil),
           let small = CGImageSourceCreateThumbnailAtIndex(src, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1024,
               kCGImageSourceCreateThumbnailWithTransform: true,
           ] as CFDictionary) {
            write(small, dir.appendingPathComponent("\(name)-photo.jpg"), UTType.jpeg)
        }
        if let src = CGImageSourceCreateWithURL(jpeg as CFURL, nil), let full = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let side = min(1024, full.width, full.height)
            if let crop = full.cropping(to: CGRect(x: (full.width - side) / 2, y: (full.height - side) / 2, width: side, height: side)) {
                log("\(name) jpeg \(full.width)x\(full.height) \(noiseText(crop))")
            }
        }
        guard let v = viewfinder else { return }
        var rgba = [UInt8](repeating: 255, count: v.width * v.height * 4)
        for i in 0..<(v.width * v.height) {
            for c in 0..<3 {
                let x = max(0, Float(Float16(bitPattern: v.pixels[i * 3 + c])))
                let e = x <= 0.0031308 ? x * 12.92 : 1.055 * powf(x, 1 / 2.4) - 0.055
                rgba[i * 4 + c] = UInt8(min(max(e, 0), 1) * 255)
            }
        }
        if let provider = CGDataProvider(data: Data(rgba) as CFData),
           let img = CGImage(width: v.width, height: v.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: v.width * 4,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
            write(img, dir.appendingPathComponent("\(name)-viewfinder.png"), UTType.png)
        }
    }

    /**
     * Noise of a picture without looking at it: Immerkaer's estimate (robust to edges, the 3x3 Laplacian-of-Laplacian's
     * mean absolute response) on luma and on the two chroma differences, in 8-bit levels, plus the mean luma.
     */
    static func noiseText(_ image: CGImage) -> String {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return "noise n/a" }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var y = [Float](repeating: 0, count: w * h), cb = y, cr = y
        var sum: Double = 0
        for i in 0..<(w * h) {
            let r = Float(px[i * 4]), g = Float(px[i * 4 + 1]), b = Float(px[i * 4 + 2])
            y[i] = 0.299 * r + 0.587 * g + 0.114 * b
            cb[i] = b - y[i]
            cr[i] = r - y[i]
            sum += Double(y[i])
        }
        func sigma(_ a: [Float]) -> Double {
            var total: Double = 0
            for yy in 1..<(h - 1) {
                for xx in 1..<(w - 1) {
                    let i = yy * w + xx
                    let v = a[i - w - 1] - 2 * a[i - w] + a[i - w + 1] - 2 * a[i - 1] + 4 * a[i] - 2 * a[i + 1]
                        + a[i + w - 1] - 2 * a[i + w] + a[i + w + 1]
                    total += Double(abs(v))
                }
            }
            return (Double.pi / 2).squareRoot() * total / (6 * Double(w - 2) * Double(h - 2))
        }
        return String(format: "noise luma=%.2f cb=%.2f cr=%.2f meanY=%.1f", sigma(y), sigma(cb), sigma(cr), sum / Double(w * h))
    }

    /** One line in Documents/debug/shots.txt. */
    static func log(_ line: String) {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("debug")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("shots.txt")
        let data = Data((ISO8601DateFormatter().string(from: Date()) + " " + line + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(data)
            try? h.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func write(_ image: CGImage, _ url: URL, _ type: UTType) {
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(d, image, nil)
        CGImageDestinationFinalize(d)
    }
}
#endif
