import CoreGraphics
import Foundation
import RawBoyEngine

/** Where the retouch works on a face, to be drawn over the photo. Places are fractions of the decoded picture. */
struct FaceArea: Sendable {
    /** The skin in red, half clear; what is left out is a hole. */
    let skin: CGImage?
    let rect: CGRect
    /** Around the face; empty for one without a mesh (a profile). */
    let outline: [SIMD2<Float>]
    /** The eyes and the lips, which are left out. */
    let features: [[SIMD2<Float>]]

    init(_ masks: FaceMasks) {
        rect = masks.skin.rect
        skin = Self.tint(masks.skin)
        let points = stride(from: 0, to: masks.mesh.count - 1, by: 2).map { SIMD2(masks.mesh[$0], masks.mesh[$0 + 1]) }
        outline = Self.hull(points)
        features = points.count < 468 ? [] : [FaceParts.rightEye, FaceParts.leftEye, SkinSegmenter.lips].map { $0.map { points[$0] } }
    }

    private static func tint(_ m: MaskPatch) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: m.width * m.height * 4)
        for (i, v) in m.data.prefix(m.width * m.height).enumerated() {
            // Premultiplied.
            let a = v / 2
            bytes[i * 4] = a
            bytes[i * 4 + 3] = a
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: m.width, height: m.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: m.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /** The outermost points in order around all of them (Andrew's monotone chain): of a face's mesh, the face's oval. */
    static func hull(_ all: [SIMD2<Float>]) -> [SIMD2<Float>] {
        let p = all.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        guard p.count > 2 else { return p }
        func half(_ points: some Sequence<SIMD2<Float>>) -> [SIMD2<Float>] {
            var out: [SIMD2<Float>] = []
            for q in points {
                while out.count > 1 {
                    let a = out[out.count - 1] - out[out.count - 2], b = q - out[out.count - 2]
                    guard a.x * b.y - a.y * b.x <= 0 else { break }
                    out.removeLast()
                }
                out.append(q)
            }
            return out.dropLast()
        }
        return half(p) + half(p.reversed())
    }
}
