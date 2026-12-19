import CoreGraphics
import XCTest
@testable import RawBoyEngine

/**
 * A/B harness for the blue cast in the deepest shadows of dark iPhone shots. Set RAWBOY_DARK_DNG to a camera DNG (a dark
 * scene, no people needed: only the darkest 20% of 32 px blocks are measured) and run it on the Mac:
 * `xcodebuild test -scheme RawBoyEngineTestsMac -destination 'platform=macOS' -only-testing:RawBoyEngineTestsMac/DarkShadowBlueTests`.
 * It follows CameraViewModel.developShot (auto develop with the phone's AE, the backlight shadows lift) and prints, per
 * variant, the mean and std of R/G/B in those blocks and B-R, so a step that adds blue shows up as a jump between rows.
 */
final class DarkShadowBlueTests: XCTestCase {
    // Copies of CameraViewModel's helpers (Camera/ is not in the Mac test target): keep in step.
    private static func backlightShadows(_ s: SceneStats) -> Float {
        let lift = min(max((s.p98 - s.p5 - 5) * 37.5, 0), 80)
        let t = min(max((s.iso - 800) / 2400, 0), 1)
        return (lift * (1 - t * t * (3 - 2 * t))).rounded()
    }
    private static func darkSceneColorDenoise(key: Float) -> Float {
        guard key > 0, key < 0.02 else { return 0 }
        return (50 * (1 - key / 0.02)).rounded()
    }
    private static func neutralStrength(iso: Float) -> Float { iso > 0 ? min(max(log2f(iso / 200) / 3, 0), 1) : 0 }

    private struct Stats { var mean = [Double](repeating: 0, count: 3); var std = [Double](repeating: 0, count: 3); var midSat = 0.0 }

    private func darkStats(_ image: CGImage) -> Stats {
        let w = image.width, h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let block = 32
        var blocks: [(luma: Double, x: Int, y: Int)] = []
        var y = 0
        while y + block <= h {
            var x = 0
            while x + block <= w {
                var sum = 0.0
                for yy in stride(from: y, to: y + block, by: 4) {
                    for xx in stride(from: x, to: x + block, by: 4) {
                        let i = (yy * w + xx) * 4
                        sum += 0.2126 * Double(data[i]) + 0.7152 * Double(data[i + 1]) + 0.0722 * Double(data[i + 2])
                    }
                }
                blocks.append((sum, x, y))
                x += block
            }
            y += block
        }
        blocks.sort { $0.luma < $1.luma }
        var s = Stats(), sq = [Double](repeating: 0, count: 3), n = 0.0
        for b in blocks.prefix(max(1, blocks.count / 5)) {
            for yy in b.y..<(b.y + block) {
                for xx in b.x..<(b.x + block) {
                    let i = (yy * w + xx) * 4
                    for c in 0..<3 { let v = Double(data[i + c]); s.mean[c] += v; sq[c] += v * v }
                    n += 1
                }
            }
        }
        for c in 0..<3 { s.mean[c] /= n; s.std[c] = max(0, sq[c] / n - s.mean[c] * s.mean[c]).squareRoot() }
        // Mid-tone colour: mean (max-min)/max over sampled pixels with luma 80...180 (shows a grey look if it falls).
        var satSum = 0.0, satN = 0.0
        for i in stride(from: 0, to: w * h * 4, by: 16) {
            let r = Double(data[i]), g = Double(data[i + 1]), b = Double(data[i + 2])
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if l >= 80, l <= 180 { let mx = max(r, g, b), mn = min(r, g, b); satSum += (mx - mn) / max(mx, 1); satN += 1 }
        }
        s.midSat = satN > 0 ? satSum / satN : 0
        return s
    }

    /** One variant: [fixBlack] exact black + pedestal, [neutral] shadow colour fade, [floorDenoise] the dark-scene colour denoise floor. */
    private func render(_ url: URL, fixBlack: Bool, neutralDiv: Float, floorDenoise: Bool, shadowLift: Bool = true, extraBlack: Float = 0) throws -> Stats {
        let img = try RawImage.open(data: try Data(contentsOf: url, options: .mappedIfSafe), extraBlack: extraBlack)  // fixBlack unavailable here (357b996e not in this build)
        defer { img.close() }
        let a = AutoAnalysis.analyze(img, label: "dark", noiseIsoScale: 4, fallbackIso: Float(img.iso), detectSkin: false,
                                     meter: nil, phoneAe: true, captureEv: 0, splitLuma: false, skinFeatures: false)
        var params = a.autoBase
        if floorDenoise {
            params.colorDenoise = max(params.colorDenoise ?? 0, Self.darkSceneColorDenoise(key: a.stats.key))
        }
        if shadowLift { params.shadows = max(params.shadows, Self.backlightShadows(a.stats)) }
        if neutralDiv > 0 {
            let strength = Self.neutralStrength(iso: a.stats.iso * 4)
            if strength > 0, a.stats.key > 0 { img.neutralizeShadows(knee: a.stats.key / neutralDiv, strength: strength) }
        }
        let shader = ShaderParams.from(params, asShot: a.defaults, lut: nil, lens: LensTransform(info: img.lens, params: params),
                                       base: a.base, bloomSources: a.bloom, skinMask: a.skin)
        let cg = try Exporter().renderCGImage(img, params: shader, maxLongSide: 1000, gpu: ExportGpu())
        return darkStats(cg)
    }

    func testBlueInDarkestBlocksByStep() throws {
        guard let path = ProcessInfo.processInfo.environment["RAWBOY_DARK_DNG"] else { throw XCTSkip("RAWBOY_DARK_DNG not set") }
        let url = URL(fileURLWithPath: path)
        let rows: [(String, Float)] = [("base", 0), ("extraBlack 0.0005", 0.0005), ("extraBlack 0.001", 0.001),
                                       ("extraBlack 0.002", 0.002), ("extraBlack 0.004", 0.004)]
        for (name, eb) in rows {
            let s = try render(url, fixBlack: false, neutralDiv: 0, floorDenoise: false, shadowLift: true, extraBlack: eb)
            let line = String(format: "%@ | %@ | mean R %.1f G %.1f B %.1f | std R %.2f G %.2f B %.2f | B-R %.2f | midSat %.3f",
                              url.lastPathComponent, name, s.mean[0], s.mean[1], s.mean[2], s.std[0], s.std[1], s.std[2],
                              s.mean[2] - s.mean[0], s.midSat)
            print("DARKBLUE", line)
        }
    }
}
