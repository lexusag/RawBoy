import CoreVideo
import ImageIO
import Vision

/**
 * The bodies, cats and dogs (in video also the faces) of a video frame, for tracking. Vision on the frames rather than
 * more types on the camera's metadata output: changing those reconfigures the session, and brightness and white
 * balance jump.
 */
enum VisionSubjects {
    /** `turn`, `mirror`: as SubjectTracker.feed's frame is shown; `held`: the phone's quarter turns from portrait. */
    static func detect(_ buffer: CVPixelBuffer, turn: Int, mirror: Bool, held: Int,
                       faces: Bool) -> [SubjectPick.Detection] {
        let turns = SubjectPick.visionTurns(turn: turn, held: held, mirror: mirror)
        let orientation: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        let humans = VNDetectHumanRectanglesRequest()
        let animals = VNRecognizeAnimalsRequest()
        let face = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation[turns.look])
        try? handler.perform(faces ? [humans, animals, face] : [humans, animals])
        /// Vision's boxes have their origin at the bottom left.
        func found(_ kind: SubjectPick.Detection.Kind, _ box: CGRect) -> SubjectPick.Detection {
            let top = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            return SubjectPick.Detection(kind: kind, id: nil,
                                         rect: SubjectPick.turned(top, turns: turns.back, mirror: mirror))
        }
        var out = (humans.results ?? []).filter { $0.confidence >= 0.5 }.map { found(.humanBody, $0.boundingBox) }
        for animal in animals.results ?? [] where animal.confidence >= 0.5 {
            let cat = animal.labels.first?.identifier == VNAnimalIdentifier.cat.rawValue
            out.append(found(cat ? .catBody : .dogBody, animal.boundingBox))
        }
        if faces { out += (face.results ?? []).map { found(.face, $0.boundingBox) } }
        return out
    }
}
