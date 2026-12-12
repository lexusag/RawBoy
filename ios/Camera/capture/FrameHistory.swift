import CoreMedia
import Foundation

/**
 * The last few frames' state by presentation time, so a consumer working on an older frame (the viewfinder's 512 px
 * readback, analysed a few frames after it was shot) gets what the camera reported for that frame and not for the
 * newest one: after an ISO change the analysis read the new ISO against a frame still at the old one.
 *
 * The values are the device's `iso` / `exposureDuration` as each frame is delivered, which match the frame's own (its
 * EXIF attachment, checked while ISO was stepped by hand on an iPhone 15 Pro Max). The EXIF itself isn't used: it
 * rounds ISO to third stops and the time to nominal fractions (ISO 2500 for 2680), up to a sixth of a stop off the
 * device's values the shots are measured in.
 */
struct FrameHistory<Value> {
    private var entries: [(time: CMTime, value: Value)] = []
    let capacity: Int

    init(capacity: Int = 16) { self.capacity = capacity }

    mutating func append(_ time: CMTime, _ value: Value) {
        guard time.isValid else { return }
        entries.append((time, value))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    /** The value recorded for exactly `time`; nil when it has left the history or was never recorded. */
    func value(at time: CMTime) -> Value? {
        guard time.isValid else { return nil }
        return entries.last { CMTimeCompare($0.time, time) == 0 }?.value
    }

    mutating func removeAll() { entries.removeAll() }
}
