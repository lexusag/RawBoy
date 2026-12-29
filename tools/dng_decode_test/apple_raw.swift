// Compares raws as Apple's raw decoder (Core Image: Photos, Preview) renders them, not RawBoy's own decoders:
//   apple_raw a.dng b.dng     one pair
//   apple_raw folder          every x.dng with its x-jxl.dng
// RawBoy opened its compressed mosaics right while Photos showed them dark and green, so the engine's checks alone don't do.
// Every channel's mean has to agree within 2 of 255, over the whole picture and over its dark, middle and bright thirds.
import CoreImage
import Foundation

let context = CIContext()

/** sRGB, 0...255, three values a pixel, 1200 px on the long side. */
func render(_ path: String) -> (pixels: [Float], width: Int)? {
    guard let image = CIRAWFilter(imageURL: URL(fileURLWithPath: path))?.outputImage, !image.extent.isEmpty else { return nil }
    let k = 1200 / max(image.extent.width, image.extent.height)
    let small = image.transformed(by: CGAffineTransform(scaleX: k, y: k))
    let width = Int(small.extent.width), height = Int(small.extent.height)
    var rgba = [UInt8](repeating: 0, count: width * height * 4)
    context.render(small, toBitmap: &rgba, rowBytes: width * 4,
                   bounds: CGRect(x: small.extent.minX, y: small.extent.minY, width: CGFloat(width), height: CGFloat(height)),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return (rgba.enumerated().filter { $0.offset % 4 != 3 }.map { Float($0.element) }, width)
}

func same(_ a: String, _ b: String) -> Bool {
    let name = URL(fileURLWithPath: a).lastPathComponent
    guard let x = render(a), let y = render(b), x.width == y.width, x.pixels.count == y.pixels.count else {
        print("FAIL Apple's decoder, \(name): can't open both, or their sizes differ")
        return false
    }
    let count = x.pixels.count / 3
    let light = (0..<count).map { x.pixels[$0 * 3] + x.pixels[$0 * 3 + 1] + x.pixels[$0 * 3 + 2] }
    let sorted = light.sorted()
    let low = sorted[count / 3], high = sorted[count * 2 / 3]
    var ok = true
    var line = ""
    for (what, takes) in [("all", { _ in true }), ("dark", { $0 <= low }), ("middle", { $0 > low && $0 <= high }),
                          ("bright", { $0 > high })] as [(String, (Float) -> Bool)] {
        var sums = [Double](repeating: 0, count: 6), n = 0.0
        for i in 0..<count where takes(light[i]) {
            for c in 0..<3 {
                sums[c] += Double(x.pixels[i * 3 + c])
                sums[c + 3] += Double(y.pixels[i * 3 + c])
            }
            n += 1
        }
        guard n > 0 else { continue }
        let means = sums.map { $0 / n }
        if (0..<3).contains(where: { abs(means[$0] - means[$0 + 3]) > 2 }) { ok = false }
        let text = means.map { String(format: "%.1f", $0) }
        line += "  \(what) \(text[0]) \(text[1]) \(text[2]) / \(text[3]) \(text[4]) \(text[5])"
    }
    print("\(ok ? "ok  " : "FAIL") Apple's decoder, \(name):\(line)")
    return ok
}

let arguments = CommandLine.arguments
var pairs: [(String, String)] = []
if arguments.count == 3 {
    pairs = [(arguments[1], arguments[2])]
} else if arguments.count == 2 {
    let names = try FileManager.default.contentsOfDirectory(atPath: arguments[1]).sorted()
    for name in names where name.hasSuffix("-jxl.dng") {
        let original = name.replacingOccurrences(of: "-jxl.dng", with: ".dng")
        if names.contains(original) { pairs.append((arguments[1] + "/" + original, arguments[1] + "/" + name)) }
    }
}
if pairs.isEmpty {
    print("FAIL nothing to compare: apple_raw a.dng b.dng | apple_raw folder")
    exit(2)
}
let failed = pairs.filter { !same($0.0, $0.1) }.count
exit(failed == 0 ? 0 : 1)
