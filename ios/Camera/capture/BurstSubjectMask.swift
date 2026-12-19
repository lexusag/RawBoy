import CoreGraphics
import Foundation
import os
import RawBoyEngine
import Vision

/**
 * The tracked subject's mask on a Bayer burst's reference frame (Vision's person instance mask, once per burst, after
 * the capture), or a soft ellipse in the tracked box when no person is under the tracked point. Blocking: run off the
 * main thread. The pixel work is in the engine (`BurstSubject`); only the Vision calls are here.
 */
enum BurstSubjectMask {
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "burstSubject")
    /** Long side of the picture Vision looks at, and of the copy the person under the point is picked on. */
    private static let visionDimension = 768
    private static let pickDimension = 256
    /** The person mask is grown and softened by this share of its long side (motion blur lies outside the person). */
    private static let growDivisor = 250
    private static let featherDivisor = 250

    enum Kind: String { case person, box }

    /**
     * - Parameters:
     *   - reference: the reference frame's Bayer plane.
     *   - seed: where the subject was when that frame arrived (upright).
     *   - orientation: the picture's EXIF orientation, so Vision sees people upright.
     */
    static func make(reference: [UInt16], layout: BurstSubject.Layout, seed: BurstSubject.Seed, front: Bool,
                     orientation: Int) -> (mask: BurstSubject.Mask, kind: Kind)? {
        let sensorPoint = BurstSubject.sensorPoint(upright: seed.centre, front: front)
        if let person = reference.withUnsafeBufferPointer({
            personMask(plane: $0, layout: layout, sensorPoint: sensorPoint, orientation: orientation)
        }) {
            return (person, .person)
        }
        // No person there (an animal, a thing): the tracked box, if the tracker gave one.
        guard seed.size != nil else { return nil }
        let rect = BurstSubject.region(for: seed, front: front)
        let h = 96, w = max(8, Int((Double(h) * Double(layout.width) / Double(layout.height)).rounded()))
        return (BurstSubject.ellipseMask(rect: rect, width: w, height: h), .box)
    }

    private static func personMask(plane: UnsafeBufferPointer<UInt16>, layout: BurstSubject.Layout,
                                   sensorPoint: CGPoint, orientation: Int) -> BurstSubject.Mask? {
        guard let picture = BurstSubject.preview(plane, layout: layout, orientation: orientation,
                                                 maxDimension: visionDimension),
              let image = cgImage(picture.rgba, width: picture.width, height: picture.height) else { return nil }
        let point = BurstSubject.toDisplay(sensorPoint, orientation: orientation)
        do {
            return try autoreleasepool {
                let persons = VNGeneratePersonInstanceMaskRequest()
                let handler = VNImageRequestHandler(cgImage: image)
                try handler.perform([persons])
                guard let result = persons.results?.first else { return nil }
                // As ObjectFinder: of the people under the point, the smallest.
                var found: (mask: CVPixelBuffer, area: CGFloat)?
                for instance in result.allInstances {
                    let mask = try result.generateScaledMaskForImage(forInstances: [instance], from: handler)
                    guard let (w, h, bits) = TrackPixels.bits(mask, maxDimension: pickDimension),
                          let shape = ObjectShape.find(width: w, height: h, bits: bits, at: point) else { continue }
                    let area = shape.box.width * shape.box.height
                    if area < found?.area ?? .infinity { found = (mask, area) }
                }
                guard let found, let soft = TrackPixels.values(found.mask, width: picture.width, height: picture.height)
                else { return nil }
                let long = max(picture.width, picture.height)
                return BurstSubject.sensorMask(display: soft, width: picture.width, height: picture.height,
                                               orientation: orientation)
                    .dilated(radius: max(1, long / growDivisor))
                    .feathered(radius: max(1, long / featherDivisor))
            }
        } catch {
            log.error("person mask: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func cgImage(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/** The tracked subject's place, shared between the main actor (which hears the tracker) and the capture callbacks. */
final class BurstSubjectSeedBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: BurstSubject.Seed?

    init(_ seed: BurstSubject.Seed?) { value = seed }

    var seed: BurstSubject.Seed? { lock.withLock { value } }

    func set(_ seed: BurstSubject.Seed?) { lock.withLock { value = seed } }
}
