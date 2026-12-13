import CoreVideo
import Foundation
import RawBoyEngine

/**
 * Follows the tapped subject in the camera's video frames (Track subject after tap): a small upright grey copy of each
 * frame, as the viewfinder shows it (turned and mirrored like linearizeFragment), searched by PatternTracker on a
 * queue of its own. Android makes the same copy on the GPU (ViewfinderRenderer.onTrackLuma).
 *
 * feed runs on the camera's frame queue and drops frames while one is being tracked; results arrive on `onResult`
 * (the tracker's queue) tagged with the start's generation, so a result from before a new tap can be ignored.
 */
final class SubjectTracker: @unchecked Sendable {
    /** Long side of the grey copy (Android's TRACK_MAX_DIMENSION). */
    static let maxDimension = 320

    enum Event {
        /** Following from (x, y); false: too little detail there, the plain focus lock stays. */
        case started(Bool)
        /** Where the subject is; found false: out of sight this frame, its last position held. */
        case moved(x: Double, y: Double, found: Bool)
        /** Out of sight for too long to hold: the whole frame is being searched. */
        case searching
        case lost
    }

    /** Called on the tracker's queue with the generation the event belongs to. */
    var onResult: ((Int, Event) -> Void)?

    private let queue = DispatchQueue(label: "RawBoy-track", qos: .userInitiated)
    private let lock = NSLock()
    private let tracker = PatternTracker()
    // Under lock: the point to start at with the next frame, whether frames are wanted, the generation, busy.
    private var start: CGPoint?
    private var running = false
    private var generation = 0
    private var busy = false
    private var lastFeed: TimeInterval = 0
    /** About 15 frames a second: plenty to follow a subject, and the copy costs a few ms of CPU each. */
    private static let interval: TimeInterval = 1.0 / 15

    /** Starts following the subject at (x, y) (upright normalised, as shown) from the next frame. */
    func begin(_ x: Double, _ y: Double) {
        lock.withLock {
            generation += 1
            start = CGPoint(x: x, y: y)
            running = true
        }
    }

    /** Stops following; returns the new generation. */
    @discardableResult
    func end() -> Int {
        lock.withLock {
            generation += 1
            start = nil
            running = false
            return generation
        }
    }

    var currentGeneration: Int { lock.withLock { generation } }

    /**
     * A camera frame (BGRA): `rotation` clockwise quarter turns from a landscape buffer to upright (portrait buffers,
     * the selfie camera's, aren't turned), `mirror` for the selfie camera, as the viewfinder's Frame says.
     */
    func feed(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let job: (Int, CGPoint?)? = lock.withLock {
            guard running, !busy, now - lastFeed >= Self.interval else { return nil }
            busy = true
            lastFeed = now
            let s = start
            start = nil
            return (generation, s)
        }
        guard case let (gen, startAt)? = job else { return }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let turn = width > height ? rotation : 0
        // The grey copy is made here on the tracker's own queue, not on the camera's frame queue it was taken on: that
        // queue also feeds the viewfinder. The buffer stays held meanwhile (one at a time: `busy`).
        queue.async { [self] in
            defer { lock.withLock { busy = false } }
            guard case let (w, h, grey)? = Self.grey(buffer, rotation: turn, mirror: mirror) else { return }
            let ms = Int64(now * 1000)
            let event: Event?
            if let p = startAt {
                let ok = tracker.start(width: w, height: h, grey: grey, x: Float(p.x), y: Float(p.y), now: ms)
                if !ok { lock.withLock { if generation == gen { running = false } } }
                event = .started(ok)
            } else if let r = tracker.update(width: w, height: h, grey: grey, now: ms) {
                if r.lost { lock.withLock { if generation == gen { running = false } } }
                event = r.lost ? .lost : r.searching ? .searching
                    : .moved(x: Double(r.x), y: Double(r.y), found: r.found)
            } else {
                event = nil
            }
            // A tap or release since this frame was taken: its answer belongs to the old lock.
            guard let event, lock.withLock({ generation == gen }) else { return }
            onResult?(gen, event)
        }
    }

    /**
     * The frame as an upright grey copy at most maxDimension px on the long side: each pixel the mean of a 4 x 4 grid of
     * buffer samples over its footprint (point samples alias into noise the tracker would chase). Supports 32-bit BGRA
     * (photo viewfinder / SDR video) and 10-bit bi-planar YUV (`x420` plane 0 luma, Apple Log / HLG video).
     */
    private static func grey(_ buffer: CVPixelBuffer, rotation: Int, mirror: Bool) -> (Int, Int, [UInt8])? {
        let fmt = CVPixelBufferGetPixelFormatType(buffer)
        let isBgra = fmt == kCVPixelFormatType_32BGRA
        let isYuv10 = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        guard isBgra || isYuv10 else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = isYuv10 ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer) else {
            return nil
        }
        let bw = isYuv10 ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let bh = isYuv10 ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        let stride = isYuv10 ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let turned = rotation % 2 == 1
        let uw = turned ? bh : bw
        let uh = turned ? bw : bh
        let scale = min(1, Double(maxDimension) / Double(max(uw, uh)))
        let w = max(1, Int((Double(uw) * scale).rounded()))
        let h = max(1, Int((Double(uh) * scale).rounded()))
        let px = base.assumingMemoryBound(to: UInt8.self)
        let sub = 4
        // The sample positions along each axis, worked out once instead of per pixel (the grid is the same on every row).
        let us: [Double] = (0..<(w * sub)).map { i in
            let u = (Double(i) + 0.5) / Double(w * sub)
            return mirror ? 1 - u : u
        }
        let vs: [Double] = (0..<(h * sub)).map { (Double($0) + 0.5) / Double(h * sub) }
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0
                for j in 0..<sub {
                    let v = vs[y * sub + j]
                    for i in 0..<sub {
                        let u = us[x * sub + i]
                        // Buffer position that lands at (u, v) after turning clockwise (linearizeFragment's rule).
                        let b: (Double, Double)
                        switch rotation {
                        case 1: b = (v, 1 - u)
                        case 2: b = (1 - u, 1 - v)
                        case 3: b = (1 - v, u)
                        default: b = (u, v)
                        }
                        let bx = min(bw - 1, Int(b.0 * Double(bw)))
                        let by = min(bh - 1, Int(b.1 * Double(bh)))
                        if isYuv10 {
                            // Plane 0: 10-bit luma left-aligned in UInt16; top 8 bits give 0..255 luma directly.
                            let row = base.advanced(by: by * stride).assumingMemoryBound(to: UInt16.self)
                            sum += Int(row[bx] >> 8)
                        } else {
                            let p = px + by * stride + bx * 4
                            // BGRA; Rec.709 luma weights in 8-bit fixed point.
                            sum += (Int(p[2]) * 54 + Int(p[1]) * 183 + Int(p[0]) * 19) >> 8
                        }
                    }
                }
                out[y * w + x] = UInt8(sum / (sub * sub))
            }
        }
        return (w, h, out)
    }
}
