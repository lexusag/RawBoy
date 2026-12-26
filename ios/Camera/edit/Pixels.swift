import CoreGraphics

/** A small picture's pixels as they are displayed. */
struct Pixels {
    let width: Int
    let height: Int
    private let data: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { b in
            guard let c = CGContext(data: b.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { return nil }
        data = bytes
    }

    /** The mean colour, 0...1, each pixel counted by [weight] of its place in fractions of the picture; nil when none counts. */
    func mean(_ weight: (Double, Double) -> Double) -> SIMD3<Double>? {
        var sum = SIMD3<Double>(0, 0, 0), all = 0.0
        for y in 0..<height {
            for x in 0..<width {
                let w = weight((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height)), i = (y * width + x) * 4
                sum += w * SIMD3(Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
                all += w
            }
        }
        return all > 0.5 ? sum / all / 255 : nil
    }
}
