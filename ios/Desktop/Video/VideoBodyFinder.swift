import CoreImage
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

    /**
     * Runs Vision's face and body detectors once on [handler] and filters by [detection].
     * Above 70%, [base] holds the exact 0.15-threshold sightings and [all] adds lower-threshold sightings (and body-pose
     * faces) only where no existing box of the same part largely contains them.
     */
    private static func detectSplit(_ handler: VNImageRequestHandler, size: CGSize, flip: Bool, _ parts: Set<VideoBodyPart>,
                                    detection: VideoCoverDetection) throws -> (base: [VideoSighting], all: [VideoSighting]) {
        let faces = VNDetectFaceRectanglesRequest(), bodies = VNDetectHumanBodyPoseRequest()
        try handler.perform((parts.contains(.face) ? [faces] : []) + [bodies])
        let w = Double(size.width), h = Double(size.height)
        let faceMin = Float(detection.faceConfidence)
        let faceBoxes = parts.contains(.face) ? (faces.results ?? []).filter { $0.confidence >= faceMin }.map {
            VideoSighting(part: .face, rect: rect($0.boundingBox, flip: flip))
        } : []
        let high = detection.level > VideoCoverDetection.standard
        let baseJoint = Float(high ? VideoCoverDetection().jointConfidence : detection.jointConfidence)
        let lowJoint = Float(detection.jointConfidence)
        let poses = (bodies.results ?? []).map { b -> (standard: VideoBody, relaxed: VideoBody?) in
            let standard = body(b, width: w, height: h, flip: flip, jointConfidence: baseJoint)
            let relaxed = high ? body(b, width: w, height: h, flip: flip, jointConfidence: lowJoint) : nil
            return (standard, relaxed)
        }
        return VideoSighting.combine(faces: faceBoxes, bodies: poses, width: w, height: h, parts: parts, detection: detection)
    }

    /**
     * The [parts] in a picture whose upright size is [size]; [fabric], the same picture, is asked how far the private ones
     * are dressed. Above 70% detection, contrast- and shadow-lifted passes are unioned onto the base frame (dropping an
     * addition only when an existing box largely contains it) while keeping [base] at the exact 70% detections.
     */
    private static func sightingsSplit(_ handler: VNImageRequestHandler, extra: () -> CIImage, size: CGSize, flip: Bool,
                                       _ parts: Set<VideoBodyPart>, fabric: VideoFabricFinder?,
                                       detection: VideoCoverDetection) throws -> (base: [VideoSighting], all: [VideoSighting]) {
        guard !detection.isOff else { return ([], []) }
        let first = try detectSplit(handler, size: size, flip: flip, parts, detection: detection)
        let baseCount = first.base.count
        var found = first.all
        if detection.extraLooks > 0 {
            let upright = extra()
            let passes: [(gamma: Double, contrast: Double)] = [(0.65, 1.35), (0.45, 1.2)]
            for pass in passes.prefix(detection.extraLooks) {
                let adjusted = upright
                    .applyingFilter("CIGammaAdjust", parameters: ["inputPower": pass.gamma])
                    .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: pass.contrast])
                let more = try detectSplit(VNImageRequestHandler(ciImage: adjusted, orientation: .up), size: size, flip: flip, parts, detection: detection).all
                found = VideoSighting.union(found, with: more)
            }
        }
        if let fabric {
            for i in found.indices where found[i].part != .face {
                found[i].fabric = fabric.share(found[i].part, found[i].rect, seen: true, detection: detection)
            }
        }
        return (Array(found.prefix(baseCount)), found)
    }

    private static func sightings(_ handler: VNImageRequestHandler, extra: () -> CIImage, size: CGSize, flip: Bool,
                                  _ parts: Set<VideoBodyPart>, fabric: VideoFabricFinder?,
                                  detection: VideoCoverDetection) throws -> [VideoSighting] {
        try sightingsSplit(handler, extra: extra, size: size, flip: flip, parts, fabric: fabric, detection: detection).all
    }

    /** Upright [image] with its origin at zero, for extra Vision passes. */
    private static func upright(_ image: CIImage, turns: Int) -> CIImage {
        let up = image.oriented(orientation(turns))
        return up.transformed(by: CGAffineTransform(translationX: -up.extent.minX, y: -up.extent.minY))
    }

    /** Vision's joints (from the bottom left) as ours, in pixels. */
    private static func body(_ b: VNHumanBodyPoseObservation, width: Double, height: Double, flip: Bool,
                             jointConfidence: Float) -> VideoBody {
        let points = (try? b.recognizedPoints(.all)) ?? [:]
        func at(_ name: VNHumanBodyPoseObservation.JointName) -> VideoBody.Point? {
            guard let p = points[name], p.confidence > jointConfidence else { return nil }
            return VideoBody.Point(x: (flip ? 1 - p.location.x : p.location.x) * width, y: (1 - p.location.y) * height)
        }
        return VideoBody(nose: at(.nose), eyes: [.leftEye, .rightEye].compactMap(at), ears: [.leftEar, .rightEar].compactMap(at),
                         neck: at(.neck), leftShoulder: at(.leftShoulder), rightShoulder: at(.rightShoulder), root: at(.root),
                         leftHip: at(.leftHip), rightHip: at(.rightHip), leftKnee: at(.leftKnee), rightKnee: at(.rightKnee))
    }

    /** The [parts] in a stored frame; with [fabric] also how far the private ones are dressed. */
    private static func sightingsSplit(in frame: CVPixelBuffer, turns: Int, flip: Bool, _ parts: Set<VideoBodyPart>, fabric: Bool = false,
                                       detection: VideoCoverDetection = VideoCoverDetection()) throws -> (base: [VideoSighting], all: [VideoSighting]) {
        guard !detection.isOff else { return ([], []) }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        return try sightingsSplit(VNImageRequestHandler(cvPixelBuffer: frame, orientation: orientation(turns)),
                                  extra: { upright(CIImage(cvPixelBuffer: frame), turns: turns) },
                                  size: turns % 2 == 0 ? CGSize(width: w, height: h) : CGSize(width: h, height: w), flip: flip, parts,
                                  fabric: fabric ? VideoFabricFinder(frame, turns: turns, flip: flip) : nil, detection: detection)
    }

    /** The [parts] in a stored frame; with [fabric] also how far the private ones are dressed. */
    static func sightings(in frame: CVPixelBuffer, turns: Int, flip: Bool, _ parts: Set<VideoBodyPart>, fabric: Bool = false,
                          detection: VideoCoverDetection = VideoCoverDetection()) throws -> [VideoSighting] {
        try sightingsSplit(in: frame, turns: turns, flip: flip, parts, fabric: fabric, detection: detection).all
    }

    /** The [parts] in a photo. */
    static func sightings(in image: CGImage, turns: Int, flip: Bool, _ parts: Set<VideoBodyPart>, fabric: Bool = false,
                          detection: VideoCoverDetection = VideoCoverDetection()) throws -> [VideoSighting] {
        guard !detection.isOff else { return [] }
        return try sightings(VNImageRequestHandler(cgImage: image, orientation: orientation(turns)),
                             extra: { upright(CIImage(cgImage: image), turns: turns) },
                             size: turns % 2 == 0 ? CGSize(width: image.width, height: image.height) : CGSize(width: image.height, height: image.width),
                             flip: flip, parts, fabric: fabric ? VideoFabricFinder(image, turns: turns, flip: flip) : nil, detection: detection)
    }

    /**
     * Looks for [parts] in every fifteenth of a second between [from] and [to]: a track for each that is in the picture at the
     * same time as others like it. Where one isn't seen, an object tracker goes on from where it was; those stretches are
     * marked as unsure. With [fabric] it is looked twice a second how far the private ones are dressed, and whether anybody is there at all.
     */
    static func find(_ parts: Set<VideoBodyPart>, in media: VideoMedia, turns: Int, flip: Bool, from: Double, to: Double,
                     fabric: Bool = false, detection: VideoCoverDetection = VideoCoverDetection(), work: VideoWork) throws -> [VideoFound] {
        guard !detection.isOff else { return [] }
        let o = orientation(media.turns + turns)
        let aspect = media.width / max(1, media.height)
        var seen = VideoSightings(aspect: (turns % 2 == 0) ? aspect : 1 / aspect, from: from, to: to, detection: detection)
        var followers: [Int: (sequence: VNSequenceRequestHandler, last: VNDetectedObjectObservation)] = [:]
        var before: CVPixelBuffer?
        var nextLook = from
        let baseTrackMin = Float(VideoCoverDetection().trackConfidence)
        let highTrackMin = Float(detection.trackConfidence)

        /** Where path [i] went between the last frame and this one; nil when it is lost. */
        func follow(_ i: Int, _ frame: CVPixelBuffer) -> VideoRect? {
            let trackMin = seen.paths[i].isStandard ? baseTrackMin : highTrackMin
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
            guard let r = request.results?.first as? VNDetectedObjectObservation, r.confidence >= trackMin else {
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
            let split = try sightingsSplit(in: frame, turns: media.turns + turns, flip: flip, parts, fabric: look, detection: detection)
            let missing = seen.add(split.all, base: split.base, at: t)
            for i in followers.keys where !missing.contains(i) { followers[i] = nil }
            // A tracker goes on with whatever is where somebody was, a curtain too.
            let there = look && !missing.isEmpty ? VideoFabricFinder(frame, turns: media.turns + turns, flip: flip) : nil
            for i in missing {
                let r = follow(i, frame), path = seen.paths[i]
                seen.follow(i, r, fabric: path.part == .face ? nil : there?.share(path.part, r ?? path.box, seen: false, detection: detection), at: t)
            }
            before = frame
            work.progress = (t - from) / max(0.1, to - from)
            return true
        }
        return seen.tracks()
    }
}
