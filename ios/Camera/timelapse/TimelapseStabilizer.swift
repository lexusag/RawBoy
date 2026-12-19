import CoreGraphics
import Foundation
import Vision

/**
 * Takes the shake out of a timelapse by the picture itself: the shift between each two pictures of the finished clip is
 * measured (Vision's translational registration, on small copies), added up to the camera's path, smoothed, and the
 * difference is what a render moves each picture by. Works on any clip, needs no motion data and costs a few
 * milliseconds a picture. No UIKit.
 *
 * Every point is a fraction of the picture's width and height, y up (Vision's and Core Image's origin: lower left).
 * A step is how far the content moved from the previous picture to this one.
 */
enum TimelapseStabilizer {
    /** The long side of the copies the shift is measured on. */
    static let analysisSide = 360

    /**
     * Content shift between [reference] and [current], as a fraction of the picture: positive x = the content moved right
     * (and up for y) in [current]. Nil when Vision could not match them.
     */
    static func step(from reference: CGImage, to current: CGImage) -> CGPoint? {
        let request = VNTranslationalImageRegistrationRequest(targetedCGImage: current, options: [:])
        let handler = VNImageRequestHandler(cgImage: reference, options: [:])
        guard (try? handler.perform([request])) != nil,
              let result = request.results?.first as? VNImageTranslationAlignmentObservation else { return nil }
        // The transform moves [current] onto [reference]: the content's own move is its opposite.
        let t = result.alignmentTransform
        return CGPoint(x: -t.tx / CGFloat(current.width), y: -t.ty / CGFloat(current.height))
    }

    /**
     * What to move each picture by (fractions again) so the camera follows its smoothed path: the path is the steps added
     * up, the smoothed path a Gaussian average over `radius` pictures either side, and a picture moves by the gap
     * between the two. A gap beyond [limit] (the zoom's spare border) is held at it.
     */
    static func corrections(steps: [CGPoint], radius: Int, limit: CGPoint) -> [CGPoint] {
        let n = steps.count
        guard n > 0, radius > 0 else { return Array(repeating: .zero, count: n) }
        var path = [CGPoint](repeating: .zero, count: n)
        var sum = CGPoint.zero
        for i in 0..<n {
            sum = CGPoint(x: sum.x + steps[i].x, y: sum.y + steps[i].y)
            path[i] = sum
        }
        let sigma = max(1, Double(radius) / 2)
        let weights = (-radius...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        var out = [CGPoint](repeating: .zero, count: n)
        for i in 0..<n {
            var wx = 0.0, wy = 0.0, total = 0.0
            for j in max(0, i - radius)...min(n - 1, i + radius) {
                let w = weights[j - i + radius]
                wx += Double(path[j].x) * w
                wy += Double(path[j].y) * w
                total += w
            }
            // Content that sits at `path` and should sit at the smoothed spot moves by the difference.
            let dx = CGFloat(wx / total) - path[i].x
            let dy = CGFloat(wy / total) - path[i].y
            out[i] = CGPoint(x: min(max(dx, -limit.x), limit.x), y: min(max(dy, -limit.y), limit.y))
        }
        return out
    }
}
