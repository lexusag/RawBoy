import CoreVideo
import Foundation
import Vision

// Finding faces and private parts, in one picture or all through a clip. Apple's Vision finds the faces and how the bodies
// stand (on this Mac; nothing is sent anywhere), VideoBody.swift where the parts are from that.

extension VideoFinder {
    /** Why a clip couldn't be looked through. */
    struct Trouble: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /** The [parts] in a picture whose upright size is [size]; [fabric], the same picture, is asked how far the private ones are dressed. */
    private static func sightings(_ handler: VNImageRequestHandler, size: CGSize, flip: Bool, _ parts: Set<VideoBodyPart>,
                                  fabric: VideoFabricFinder?) throws -> [VideoSighting] {
        let faces = VNDetectFaceRectanglesRequest(), bodies = VNDetectHumanBodyPoseRequest()
        try handler.perform((parts.contains(.face) ? [faces] : []) + [bodies])
        let w = Double(size.width), h = Double(size.height)
        var found = parts.contains(.face) ? (faces.results ?? []).map { VideoSighting(part: .face, rect: rect($0.boundingBox, flip: flip)) } : []
        for b in bodies.results ?? [] {
            let body = body(b, width: w, height: h, flip: flip)
            for s in body.sightings(width: w, height: h) where parts.contains(s.part) { found.append(s) }
            // A face turned away or half hidden, which the face detector misses.
            if parts.contains(.face), let face = body.face(width: w, height: h), !found.contains(where: { $0.part == .face && $0.rect.touches(face.rect) }) {
                found.append(face)
            }
        }
        if let fabric { for i in found.indices where found[i].part != .face { found[i].fabric = fabric.share(found[i].part, found[i].rect, seen: true) } }
        return found
    }

    /** Vision's joints (from the bottom left) as ours, in pixels. */
    private static func body(_ b: VNHumanBodyPoseObservation, width: Double, height: Double, flip: Bool) -> VideoBody {
        let points = (try? b.recognizedPoints(.all)) ?? [:]
        func at(_ name: VNHumanBodyPoseObservation.JointName) -> VideoBody.Point? {
            guard let p = points[name], p.confidence > 0.15 else { return nil }
            return VideoBody.Point(x: (flip ? 1 - p.location.x : p.location.x) * width, y: (1 - p.location.y) * height)
        }
        return VideoBody(nose: at(.nose), eyes: [.leftEye, .rightEye].compactMap(at), ears: [.leftEar, .rightEar].compactMap(at),
                         neck: at(.neck), leftShoulder: at(.leftShoulder), rightShoulder: at(.rightShoulder), root: at(.root),
                         leftHip: at(.leftHip), rightHip: at(.rightHip), leftKnee: at(.leftKnee), rightKnee: at(.rightKnee))
    }

    /** The [parts] in a stored frame; with [fabric] also how far the private ones are dressed. */
    static func sightings(in frame: CVPixelBuffer, turns: Int, flip: Bool, _ parts: Set<VideoBodyPart>, fabric: Bool = false) throws -> [VideoSighting] {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        return try sightings(VNImageRequestHandler(cvPixelBuffer: frame, orientation: orientation(turns)),
                             size: turns % 2 == 0 ? CGSize(width: w, height: h) : CGSize(width: h, height: w), flip: flip, parts,
                             fabric: fabric ? VideoFabricFinder(frame, turns: turns, flip: flip) : nil)
    }

    /** The [parts] in a photo. */
    static func sightings(in image: CGImage, turns: Int, flip: Bool, _ parts: Set<VideoBodyPart>, fabric: Bool = false) throws -> [VideoSighting] {
        try sightings(VNImageRequestHandler(cgImage: image, orientation: orientation(turns)),
                      size: turns % 2 == 0 ? CGSize(width: image.width, height: image.height) : CGSize(width: image.height, height: image.width),
                      flip: flip, parts, fabric: fabric ? VideoFabricFinder(image, turns: turns, flip: flip) : nil)
    }

    /**
     * Looks for [parts] in every fifteenth of a second between [from] and [to]: a track for each that is in the picture at the
     * same time as others like it. Where one isn't seen, an object tracker goes on from where it was; those stretches are
     * marked as unsure. With [fabric] it is looked twice a second how far the private ones are dressed, and whether anybody is there at all.
     */
    static func find(_ parts: Set<VideoBodyPart>, in media: VideoMedia, turns: Int, flip: Bool, from: Double, to: Double,
                     fabric: Bool = false, work: VideoWork) throws -> [VideoFound] {
        let o = orientation(media.turns + turns)
        let aspect = media.width / max(1, media.height)
        var seen = VideoSightings(aspect: (turns % 2 == 0) ? aspect : 1 / aspect, from: from, to: to)
        var followers: [Int: (sequence: VNSequenceRequestHandler, last: VNDetectedObjectObservation)] = [:]
        var before: CVPixelBuffer?
        var nextLook = from

        /** Where path [i] went between the last frame and this one; nil when it is lost. */
        func follow(_ i: Int, _ frame: CVPixelBuffer) -> VideoRect? {
            var f: (sequence: VNSequenceRequestHandler, last: VNDetectedObjectObservation)
            if let going = followers[i] {
                f = going
            } else {
                guard let before else { return nil }
                let start = box(seen.paths[i].box, flip: flip)
                guard start.width > 0.01, start.height > 0.01 else { return nil }
                f = (VNSequenceRequestHandler(), VNDetectedObjectObservation(boundingBox: start))
                // It has to have seen what it follows.
                let first = VNTrackObjectRequest(detectedObjectObservation: f.last)
                first.trackingLevel = .accurate
                try? f.sequence.perform([first], on: before, orientation: o)
                if let r = first.results?.first as? VNDetectedObjectObservation { f.last = r }
            }
            let request = VNTrackObjectRequest(detectedObjectObservation: f.last)
            request.trackingLevel = .accurate
            try? f.sequence.perform([request], on: frame, orientation: o)
            guard let r = request.results?.first as? VNDetectedObjectObservation, r.confidence >= 0.4 else {
                followers[i] = nil
                return nil
            }
            f.last = r
            followers[i] = f
            return rect(r.boundingBox, flip: flip)
        }

        try VideoFrames.read(media, from: from, to: to, longSide: 960, format: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, rate: 15) { frame, t in
            try work.check()
            let look = fabric && t >= nextLook
            if look { nextLook = t + 0.45 }
            let missing = seen.add(try sightings(in: frame, turns: media.turns + turns, flip: flip, parts, fabric: look), at: t)
            for i in followers.keys where !missing.contains(i) { followers[i] = nil }
            // A tracker goes on with whatever is where somebody was, a curtain too.
            let there = look && !missing.isEmpty ? VideoFabricFinder(frame, turns: media.turns + turns, flip: flip) : nil
            for i in missing {
                let r = follow(i, frame), path = seen.paths[i]
                seen.follow(i, r, fabric: path.part == .face ? nil : there?.share(path.part, r ?? path.box, seen: false), at: t)
            }
            before = frame
            work.progress = (t - from) / max(0.1, to - from)
            return true
        }
        return seen.tracks()
    }
}
