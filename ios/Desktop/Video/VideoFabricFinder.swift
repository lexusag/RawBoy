import CoreML
import Foundation
import RawBoyEngine
import Vision

/**
 * How far a private part is dressed: MediaPipe's segmenter for skin, hair and clothes, which the phones use for skin
 * (tools/clothes_parsing makes the Core ML form), looks at the body round it. On this Mac, as everything here.
 */
enum VideoFabricFinder {
    /** What the model tells apart, in its order. */
    private enum Kind: Int, CaseIterable {
        case background, hair, bodySkin, faceSkin, clothes, other
    }

    private static let side = 256
    /** nil if the app came without it: then nothing counts as dressed, and everything is covered. */
    private nonisolated(unsafe) static let model: VNCoreMLModel? = {
        guard let url = LutRepository.resourceBundle.url(forResource: "SelfieMulticlass", withExtension: "mlmodelc") else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        return (try? MLModel(contentsOf: url, configuration: configuration)).flatMap { try? VNCoreMLModel(for: $0) }
    }()

    /** The share of [s]'s middle that is fabric, in the picture of [handler], upright [size] large; nil when it can't be told. */
    static func share(_ handler: VNImageRequestHandler, _ s: VideoSighting, size: CGSize, flip: Bool) -> Double? {
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0 else { return nil }
        // The picture itself isn't mirrored.
        let r = flip ? VideoRect(x: 1 - s.rect.x - s.rect.w, y: s.rect.y, w: s.rect.w, h: s.rect.h) : s.rect
        // Enough of the body round it for the model to know what it sees, square as it wants it.
        let edge = min(w, h, max(64, 3.5 * max(r.w * w, r.h * h)))
        let x = min(max(r.midX * w - edge / 2, 0), w - edge), y = min(max(r.midY * h - edge / 2, 0), h - edge)
        guard let kinds = kinds(handler, CGRect(x: x / w, y: 1 - (y + edge) / h, width: edge / w, height: edge / h)) else { return nil }
        // Its middle: beside it are the arms, below the groin the legs, which are bare more often.
        let inner = s.part == .chest ? 0.35 : 0.25
        var fabric = 0, body = 0, all = 0
        for j in 0..<24 {
            for i in 0..<24 {
                let px = (r.midX + r.w * inner * (Double(i) / 11.5 - 1)) * w, py = (r.midY + r.h * inner * (Double(j) / 11.5 - 1)) * h
                let mx = Int((px - x) / edge * Double(side)), my = Int((py - y) / edge * Double(side))
                guard (0..<side).contains(mx), (0..<side).contains(my) else { continue }
                all += 1
                let k = kinds[my * side + mx]
                if k != Kind.background.rawValue { body += 1 }
                if k == Kind.clothes.rawValue { fabric += 1 }
            }
        }
        // Mostly wall: this isn't where the part is.
        guard all > 0, Double(body) >= 0.4 * Double(all) else { return nil }
        return Double(fabric) / Double(body)
    }

    /** What is seen at each of 256 × 256 places in [region] (Vision's: from the bottom left), row by row from the top. */
    static func kinds(_ handler: VNImageRequestHandler, _ region: CGRect) -> [Int]? {
        guard let model else { return nil }
        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill
        request.regionOfInterest = region.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard (try? handler.perform([request])) != nil,
              let scores = (request.results?.first as? VNCoreMLFeatureValueObservation)?.featureValue.multiArrayValue,
              scores.shape.map(\.intValue) == [1, Kind.allCases.count, side, side] else { return nil }
        let n = side * side
        let v = MLShapedArray<Float>(converting: scores).scalars
        return (0..<n).map { i in (0..<Kind.allCases.count).max { v[$0 * n + i] < v[$1 * n + i] } ?? 0 }
    }
}
