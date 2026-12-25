import CoreVideo
import Foundation
import Vision

/** Faces in clips, with their eyes, brows and mouths, for the skin retouch. By Apple's Vision, on this Mac. */
enum VideoFaceFinder {
    /** Long side of the frames looked at. */
    private static let side = 1280

    /** [media]'s faces between [from] and [to], and wherever it was looked through before: what is [known], else what Caches has. */
    static func analyse(_ media: VideoMedia, from: Double, to: Double, known: VideoFaces?, work: VideoWork) throws -> VideoFaces {
        let kept = VideoCache.file(for: media.url, kind: "faces-v1", extension: "json")
        var faces = known ?? (try? Data(contentsOf: kept)).flatMap { try? JSONDecoder().decode(VideoFaces.self, from: $0) } ?? VideoFaces()
        let missing = faces.missing(from: from, to: to)
        guard !missing.isEmpty else { return faces }
        let whole = missing.reduce(0) { $0 + $1.to - $1.from }
        var before = 0.0
        for part in missing {
            try work.check()
            var seen: [(t: Double, faces: [VideoFacePose])] = []
            try VideoFrames.read(media, from: part.from, to: part.to, longSide: side, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                 rate: VideoFaces.rate) { b, t in
                try work.check()
                seen.append((t, try find(in: b, media)))
                work.progress = (before + t - part.from) / whole
                return true
            }
            faces.add(from: part.from, to: part.to, seen)
            before += part.to - part.from
        }
        if let data = try? JSONEncoder().encode(faces) { try? data.write(to: kept, options: .atomic) }
        return faces
    }

    /** The faces in one stored frame of [media]. */
    static func find(in frame: CVPixelBuffer, _ media: VideoMedia) throws -> [VideoFacePose] {
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cvPixelBuffer: frame, orientation: VideoFinder.orientation(media.turns)).perform([request])
        let long = max(media.width, media.height, 1), w = media.width / long, h = media.height / long
        return (request.results ?? []).compactMap { o in
            guard let lm = o.landmarks, lm.confidence > 0.3 else { return nil }
            let box = o.boundingBox
            func points(_ r: VNFaceLandmarkRegion2D?) -> [VideoFacePose.Point] {
                (r?.normalizedPoints ?? []).map {
                    VideoFacePose.Point((box.minX + Double($0.x) * box.width) * w, (1 - box.minY - Double($0.y) * box.height) * h)
                }
            }
            return VideoFacePose(outline: points(lm.faceContour), eyes: [points(lm.leftEye), points(lm.rightEye)],
                                 brows: [points(lm.leftEyebrow), points(lm.rightEyebrow)], lips: points(lm.outerLips))?
                .stored(turns: media.turns, width: w, height: h).rounded
        }
    }
}
