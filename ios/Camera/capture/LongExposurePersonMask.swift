import CoreGraphics
import CoreVideo
import Foundation
import os
import RawBoyEngine
import Vision

/**
 * Cuts the tracked person out of the frames a video long exposure kept (Vision's person instance mask), once per
 * frame after the capture, and a second mask without what was moving then (against the next frame), the face kept.
 * Blocking: run off the main thread.
 */
enum LongExposurePersonMask {
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "longExposureSubject")
    /** Long side of the copy the person under the point is picked on, and of the one sharpness is measured on. */
    private static let pickDimension = 256
    private static let sharpnessDimension = 640
    /** Soft edge of the cut: the blur radius is the frame's long side over this. */
    private static let featherDivisor = 500

    /** One moment per snapshot with a person under the tracked point, in the snapshots' order. */
    static func moments(_ snapshots: [LongExposureSnapshot], orientation: Int) -> [LongExposureSubjectMoment] {
        var moments: [LongExposureSubjectMoment] = []
        for snapshot in snapshots {
            if Task.isCancelled { break }
            autoreleasepool {
                do {
                    if let moment = try moment(snapshot, orientation: orientation) { moments.append(moment) }
                } catch {
                    log.error("person mask: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        let summary = moments.map { String(format: "%.1fs sharp=%.0f face=%d", $0.seconds, $0.sharpness, $0.faceVisible ? 1 : 0) }
            .joined(separator: ", ")
        log.notice("sharp subject: \(moments.count) of \(snapshots.count) frames [\(summary, privacy: .public)]")
        return moments
    }

    private static func moment(_ snapshot: LongExposureSnapshot, orientation: Int) throws -> LongExposureSubjectMoment? {
        let width = snapshot.texture.width, height = snapshot.texture.height
        let halves = LongExposureSubjectImage.halves(snapshot.texture)
        let gain = LongExposureSubjectImage.gain(halves: halves, width: width, height: height, around: snapshot.point)
        let picture = LongExposureSubjectImage.displayPicture(
            halves: halves, width: width, height: height, orientation: orientation, gain: gain)
        guard let image = image(picture.pixels, width: picture.width, height: picture.height) else { return nil }
        let point = LongExposureSubjectImage.upright(snapshot.point, orientation: orientation)

        let persons = VNGeneratePersonInstanceMaskRequest()
        let faces = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([persons, faces])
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
        guard let found, let soft = TrackPixels.values(found.mask, width: picture.width, height: picture.height) else {
            return nil
        }

        // The person's faces. Vision's boxes are measured from the bottom left.
        let own = (faces.results ?? []).map(\.boundingBox).filter { box in
            let x = min(picture.width - 1, max(0, Int(box.midX * CGFloat(picture.width))))
            let y = min(picture.height - 1, max(0, Int((1 - box.midY) * CGFloat(picture.height))))
            return soft[y * picture.width + x] > 0.5
        }
        let stored = LongExposureSubjectImage.restore(
            mask: soft, maskWidth: picture.width, maskHeight: picture.height, orientation: orientation,
            width: width, height: height)
        let feathered = LongExposureSubjectImage.feather(
            stored, width: width, height: height, radius: max(width, height) / featherDivisor)
        let still = snapshot.nextLuma.map { next in
            let w = next.width, h = next.height
            let motion = LongExposureSubjectImage.motion(
                current: LongExposureSubjectImage.luma(snapshot.luma), next: LongExposureSubjectImage.luma(next),
                person: LongExposureSubjectImage.restore(
                    mask: soft, maskWidth: picture.width, maskHeight: picture.height, orientation: orientation,
                    width: w, height: h),
                width: w, height: h, gain: gain)
            let kept = own.map { box in
                let a = LongExposureSubjectImage.stored(CGPoint(x: box.minX, y: 1 - box.maxY), orientation: orientation)
                let b = LongExposureSubjectImage.stored(CGPoint(x: box.maxX, y: 1 - box.minY), orientation: orientation)
                return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            }
            return LongExposureSubjectImage.still(whole: feathered, width: width, height: height, motion: motion,
                                                  motionWidth: w, motionHeight: h, faces: kept)
        }
        return LongExposureSubjectMoment(
            snapshot: snapshot, mask: feathered, stillMask: still, width: width, height: height,
            sharpness: sharpness(picture.pixels, mask: soft, width: picture.width, height: picture.height),
            faceVisible: !own.isEmpty)
    }

    private static func sharpness(_ rgbx: [UInt8], mask: [Float], width: Int, height: Int) -> Double {
        let step = max(1, Int((Double(max(width, height)) / Double(sharpnessDimension)).rounded()))
        let w = width / step, h = height / step
        var grey = [UInt8](repeating: 0, count: w * h)
        var inside = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for j in 0..<step {
                    for i in 0..<step {
                        let at = ((y * step + j) * width + x * step + i) * 4
                        sum += (Int(rgbx[at]) * 54 + Int(rgbx[at + 1]) * 183 + Int(rgbx[at + 2]) * 19) >> 8
                    }
                }
                grey[y * w + x] = UInt8(sum / (step * step))
                inside[y * w + x] = mask[(y * step + step / 2) * width + x * step + step / 2] > 0.5
            }
        }
        return LongExposureSubjectImage.sharpness(grey: grey, mask: inside, width: w, height: h)
    }

    private static func image(_ rgbx: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgbx) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
