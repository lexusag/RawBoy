import CoreImage
import CoreML
import Foundation
import RawBoyEngine
import Vision

/**
 * How far the private parts in one picture are dressed: MediaPipe's segmenter for skin, hair and clothes, which the phones
 * use for skin (tools/clothes_parsing makes the Core ML form), looks at the body round them. On this Mac, as everything here.
 *
 * It looks six times: at three sizes, because close up it takes white clothes before a white wall for the wall, and each as it
 * is and with the light of the place levelled, because at half the light, or in flat log footage, it doesn't see skin. What
 * comes of that is [VideoFabric.share]'s to say.
 */
struct VideoFabricFinder {
    private static let side = 256
    /** How much of the picture it looks at, in sizes of the part. */
    private static let sizes = [3.5, 5, 7]
    /** nil if the app came without it: then nothing counts as dressed, and everything is covered. */
    private nonisolated(unsafe) static let model: VNCoreMLModel? = {
        guard let url = LutRepository.resourceBundle.url(forResource: "SelfieMulticlass", withExtension: "mlmodelc") else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        return (try? MLModel(contentsOf: url, configuration: configuration)).flatMap { try? VNCoreMLModel(for: $0) }
    }()
    /** The picture's own values: nothing is converted. */
    private nonisolated(unsafe) static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])

    /** Upright, its corner at zero. */
    private let picture: CIImage
    private let flip: Bool

    private init(_ image: CIImage, turns: Int, flip: Bool) {
        let up = image.oriented(VideoFinder.orientation(turns))
        picture = up.transformed(by: CGAffineTransform(translationX: -up.extent.minX, y: -up.extent.minY))
        self.flip = flip
    }

    /** A stored frame that needs [turns] quarter turns to be upright. */
    init(_ frame: CVPixelBuffer, turns: Int, flip: Bool) { self.init(CIImage(cvPixelBuffer: frame), turns: turns, flip: flip) }

    init(_ image: CGImage, turns: Int, flip: Bool) { self.init(CIImage(cgImage: image), turns: turns, flip: flip) }

    /** A square of the picture, in pixels from the top left, as the model takes it. */
    private struct Look {
        var x: Double
        var y: Double
        var edge: Double
        /** Red, green, blue and nothing, row by row from the top. */
        var pixels: [UInt8]

        /** Which of the model's places [px], [py] is; nil outside. */
        func place(_ px: Double, _ py: Double) -> Int? {
            let n = Double(VideoFabricFinder.side), i = (px - x) / edge * n, j = (py - y) / edge * n
            return i >= 0 && j >= 0 && i < n && j < n ? Int(j) * VideoFabricFinder.side + Int(i) : nil
        }
    }

    /** How far [part] in [rect] (fractions of the picture, mirrored if that is) is dressed; [seen]: a body was found there. */
    func share(_ part: VideoBodyPart, _ rect: VideoRect, seen: Bool,
               detection: VideoCoverDetection = VideoCoverDetection()) -> Double? {
        let w = Double(picture.extent.width), h = Double(picture.extent.height)
        guard Self.model != nil, w > 0, h > 0, rect.w > 0, rect.h > 0 else { return nil }
        // The picture itself isn't mirrored.
        let midX = (flip ? 1 - rect.midX : rect.midX) * w, midY = rect.midY * h
        let width = rect.w * w, height = rect.h * h
        var edges: [Double] = []
        for k in Self.sizes {
            let e = min(w, h, max(64, k * max(width, height)))
            if edges.last != e { edges.append(e) }
        }
        let looks = edges.map { look(midX, midY, $0, w, h) }
        /** The places of the part out to [reach] of its size to every side. */
        func places(_ reach: Double) -> [(x: Double, y: Double)] {
            (0..<576).compactMap { i in
                let x = midX + width * reach * (Double(i % 24) / 11.5 - 1), y = midY + height * reach * (Double(i / 24) / 11.5 - 1)
                return x >= 0 && y >= 0 && x < w && y < h ? (x, y) : nil
            }
        }
        // Its middle: beside it are the arms, below the groin the legs, which are bare more often.
        let around = places(0.65), middle = places(part == .chest ? 0.35 : 0.25)
        guard let first = looks.first else { return nil }
        let light: [UInt8] = around.compactMap { p in
            guard let i = first.place(p.x, p.y) else { return nil }
            return max(first.pixels[4 * i], first.pixels[4 * i + 1], first.pixels[4 * i + 2])
        }
        // Too dark for anybody to tell.
        guard let level = Self.level(light) else { return nil }
        var seenAs: [(look: Look, kinds: [VideoSkinKind])] = []
        for l in looks {
            for pixels in [l.pixels, l.pixels.map { level[Int($0)] }] {
                guard let image = Self.image(pixels), let kinds = Self.kinds(image) else { return nil }
                seenAs.append((l, kinds))
            }
        }
        func kinds(_ p: (x: Double, y: Double)) -> [VideoSkinKind] { seenAs.compactMap { s in s.look.place(p.x, p.y).map { s.kinds[$0] } } }
        return VideoFabric.share(middle: middle.map(kinds), around: around.map(kinds), seen: seen, detection: detection)
    }

    private func look(_ midX: Double, _ midY: Double, _ edge: Double, _ w: Double, _ h: Double) -> Look {
        let x = min(max(midX - edge / 2, 0), w - edge), y = min(max(midY - edge / 2, 0), h - edge), n = Self.side
        var pixels = [UInt8](repeating: 0, count: 4 * n * n)
        // Core Image counts from the bottom.
        let k = Double(n) / edge
        let square = picture.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -x, y: -(h - y - edge)).concatenating(CGAffineTransform(scaleX: k, y: k)), highQualityDownsample: true)
        pixels.withUnsafeMutableBytes {
            Self.context.render(square, toBitmap: $0.baseAddress!, rowBytes: 4 * n, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: nil)
        }
        return Look(x: x, y: y, edge: edge, pixels: pixels)
    }

    /** What every value becomes so that [values] go from black to white; nil when there is next to no light in them. */
    private static func level(_ values: [UInt8]) -> [UInt8]? {
        let v = values.sorted()
        guard let last = v.indices.last else { return nil }
        let high = Double(v[last * 98 / 100]), low = min(Double(v[last / 100]), high / 2)
        guard high >= 16 else { return nil }
        let gain = min(10, max(1, 235 / (high - low)))
        return (0..<256).map { UInt8(min(255, max(0, (Double($0) - low) * gain))) }
    }

    private static func image(_ pixels: [UInt8]) -> CGImage? {
        guard let data = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * side, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)
    }

    /** What is seen at each of 256 × 256 places of [image], row by row from the top. */
    static func kinds(_ image: CGImage) -> [VideoSkinKind]? {
        guard let model else { return nil }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        let all = VideoSkinKind.allCases
        guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
              let scores = (request.results?.first as? VNCoreMLFeatureValueObservation)?.featureValue.multiArrayValue,
              scores.shape.map(\.intValue) == [1, all.count, side, side] else { return nil }
        let n = side * side
        let v = MLShapedArray<Float>(converting: scores).scalars
        return (0..<n).map { i in all.max { v[$0.rawValue * n + i] < v[$1.rawValue * n + i] } ?? .background }
    }
}
