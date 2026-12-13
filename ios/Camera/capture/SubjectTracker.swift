import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import os
import RawBoyEngine

/**
 * Follows the tapped subject in the camera's video frames (tracking). It starts at once on a face, body, cat or dog one
 * of the camera's detectors has under the tap (SubjectPick), else on the tapped patch. Then, unless it was a face or an
 * animal's head, the object at the tap itself is looked for (ObjectFinder): the patch moves onto it, takes its size and
 * name, and a detector's box much larger than it is dropped. The patch is followed by PatternTracker in a small upright
 * grey copy of each frame, as the viewfinder shows it (TrackPixels), on a queue of its own. Android makes the same copy
 * on the GPU (ViewfinderRenderer.onTrackLuma) and only follows the patch.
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
        /**
         * Where the subject is; found false: out of sight this frame, its last position held. size: the object's, as
         * a share of the frame, nil while only a patch is followed; shift: from (x, y), a place on the object, to the
         * middle of its box; standIn: another box of the subject than the tapped kind holds the lock; mark: the
         * tracking frame, eased, set while found.
         */
        case moved(x: Double, y: Double, found: Bool, size: CGSize?, shift: CGVector = .zero, standIn: Bool = false,
                   mark: SubjectPick.Mark? = nil)
        /** What is followed is called this (English), nil: nothing sure. */
        case named(String?)
        /** Out of sight for too long to hold: the whole frame is being searched. */
        case searching
        case lost
    }

    /** Called on the tracker's queue with the generation the event belongs to. */
    var onResult: ((Int, Event) -> Void)?

    private let queue = DispatchQueue(label: "RawBoy-track", qos: .userInitiated)
    private let lock = NSLock()
    private var tracker = PatternTracker()
    /** The start in progress, on the tracker's queue. */
    private var session: Session?
    /** A picture to look for the tapped object in. */
    private struct Look: Sendable {
        let image: CGImage
        let point: CGPoint
        let generation: Int
    }

    // Under lock: one object is looked for at a time (quick taps would stack the pipelines), the newest tap waits.
    private var finding = false
    private var waiting: Look?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "Track")
    /** How long after the tap a detection under it still wins: the body and pet detectors can answer late. */
    private static let pickWindowMs: Int64 = 600
    /** A detection older than this is gone: the detectors report what they see, never that something left. */
    private static let freshSeconds: TimeInterval = 0.3
    /** Least time between restarts of the patch on a detection it has strayed from (each throws its views away). */
    private static let reseedMs: Int64 = 1000
    /** Long side of the picture the object is looked for in. */
    private static let pictureDimension = 1024.0
    /** How long detections wait for the object at the tap to be known, ms. */
    private static let maskWaitMs: Int64 = 1500
    /** How long a tap with nothing else to follow waits for it before giving up, ms. */
    private static let findWaitMs: Int64 = 5000
    /** The largest patch scale on an object's outline: a larger one is mostly background beside a corner. */
    private static let outlineScale: Float = 1.5
    /** Frames between lines of the tracker's mean time in the log. */
    private static let logEvery = 150

    private struct Session {
        let generation: Int
        let tap: CGPoint
        /** The tapped point, then the patch's last found place. */
        var point: CGPoint
        var pickUntil: Int64
        var follower: SubjectPick.Follower?
        /** The grey copy of the tap's frame, kept while the object is looked for. */
        var tapGrey: (Int, Int, [UInt8])?
        /** The finder's answer, waiting for a frame: the inner value nil when it found nothing. */
        var answer: ObjectShape??
        /** The found object's name, when known, and whether the frame stands on that object and waits for it. */
        var objectName: String?
        var awaitsName = false
        /** The tapped object's box, as found. */
        var object: CGRect?
        /** The frame's size and offset from the patch, at `scale`. */
        var box: CGSize?
        var shift = CGVector.zero
        var scale: Float = 1
        var maskPending = false
        /** When the tap's frame came. */
        var began: Int64 = 0
        var announced = false
        /** The patch is being searched for. */
        var searching = false
        var lastStep: Int64
        /** When the patch was last started on a followed detection's box. */
        var seeded: Int64 = 0
        /** The followed detection as last reported (when) and where the patch was then. */
        var report: (at: TimeInterval, patch: CGPoint)?
        var smoother = SubjectPick.MarkSmoother()
    }

    // Under lock: each kind's latest detections and when they came.
    private var seen: [SubjectPick.Detection.Kind: (list: [SubjectPick.Detection], at: TimeInterval)] = [:]
    // Under lock: the point to start at with the next frame, whether frames are wanted, the generation, busy.
    private var start: CGPoint?
    private var running = false
    private var generation = 0
    private var busy = false
    /** The last tracked frame's time, seconds on the frames' clock. */
    private var lastFeed = -Double.infinity
    private var tapAt: TimeInterval = 0
    // On the tracker's queue: time spent per frame, for the log.
    private var spent = 0.0
    private var frames = 0
    /**
     * Least time between tracked frames, on the frames' own clock: every other frame at 30 fps. Under 1/15 s, or
     * frames' jitter would make it every second or third one in turns.
     */
    private static let interval: TimeInterval = 0.06

    /** Starts following the subject at (x, y) (upright normalised, as shown) from the next frame. */
    func begin(_ x: Double, _ y: Double) {
        lock.withLock {
            generation += 1
            start = CGPoint(x: x, y: y)
            running = true
            tapAt = ProcessInfo.processInfo.systemUptime
            // The tap's first frame doesn't wait out the tracker's pace.
            lastFeed = -.infinity
            waiting = nil
        }
    }

    /** Stops following; returns the new generation. */
    @discardableResult
    func end() -> Int {
        lock.withLock {
            generation += 1
            start = nil
            running = false
            waiting = nil
            return generation
        }
    }

    var currentGeneration: Int { lock.withLock { generation } }

    /** The detectors' latest sightings (any queue). A kind that isn't in the list keeps its last ones for a moment. */
    func detections(_ list: [SubjectPick.Detection]) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            for (kind, found) in Dictionary(grouping: list, by: \.kind) { seen[kind] = (found, now) }
        }
    }

    /** When `kind` was last reported. */
    private func reportedAt(_ kind: SubjectPick.Detection.Kind) -> TimeInterval {
        lock.withLock { seen[kind]?.at ?? 0 }
    }

    private func fresh(_ now: TimeInterval) -> [SubjectPick.Detection] {
        lock.withLock { seen.values.filter { now - $0.at <= Self.freshSeconds }.flatMap(\.list) }
    }

    /**
     * A camera frame (BGRA): `rotation` clockwise quarter turns from a landscape buffer to upright (portrait buffers,
     * the selfie camera's, aren't turned), `mirror` for the selfie camera, as the viewfinder's Frame says. `time`: the
     * frame's presentation time.
     */
    func feed(_ buffer: CVPixelBuffer, time: CMTime, rotation: Int, mirror: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let stamp = time.seconds.isFinite ? time.seconds : now
        let job: (Int, CGPoint?)? = lock.withLock {
            // A clock that went back (the session restarted) doesn't hold frames off.
            guard running, !busy, stamp < lastFeed || stamp - lastFeed >= Self.interval else { return nil }
            busy = true
            lastFeed = stamp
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
            let ms = Int64(now * 1000)
            let began = ProcessInfo.processInfo.systemUptime
            var event = step(generation: gen, startAt: startAt, buffer: buffer, rotation: turn, mirror: mirror,
                             now: now, ms: ms)
            if let e = event { event = marked(e, at: stamp) }
            measure(began)
            if case .started(true)? = event {
                let waited = Int((ProcessInfo.processInfo.systemUptime - lock.withLock { tapAt }) * 1000)
                Self.log.notice("tracking \(waited) ms after the tap")
            }
            // A tap or release since this frame was taken: its answer belongs to the old lock.
            guard let event, lock.withLock({ generation == gen }) else { return }
            switch event {
            case .lost, .started(false): lock.withLock { if generation == gen { running = false } }
            default: break
            }
            onResult?(gen, event)
        }
    }

    /** The event with the tracking frame's eased place; after a search it starts where the subject is found. */
    private func marked(_ event: Event, at time: Double) -> Event {
        switch event {
        case .moved(let x, let y, let found, let size, let shift, let standIn, _):
            guard found, var s = session else { return event }
            let raw = SubjectPick.Mark(centre: CGPoint(x: x + shift.dx, y: y + shift.dy), size: size)
            let mark = s.smoother.update(raw, time: time)
            session = s
            return .moved(x: x, y: y, found: found, size: size, shift: shift, standIn: standIn, mark: mark)
        case .searching:
            session?.smoother = SubjectPick.MarkSmoother()
            return event
        default:
            return event
        }
    }

    private func measure(_ began: TimeInterval) {
        spent += ProcessInfo.processInfo.systemUptime - began
        frames += 1
        // The first frame of all, then means.
        if frames == 1 || frames % Self.logEvery == 0 {
            Self.log.notice("tracker: \(Int(self.spent / Double(self.frames) * 1000)) ms a frame over \(self.frames)")
        }
    }

    /** One frame on the tracker's queue: at most one event, and a name before it. */
    private func step(generation gen: Int, startAt: CGPoint?, buffer: CVPixelBuffer, rotation: Int, mirror: Bool,
                      now: TimeInterval, ms: Int64) -> Event? {
        let detected = fresh(now)
        // The grey copy, made at most once a frame and only when something needs it.
        var copy: (Int, Int, [UInt8])??
        func frame() -> (Int, Int, [UInt8])? {
            if copy == nil {
                copy = .some(TrackPixels.grey(buffer, rotation: rotation, mirror: mirror,
                                              maxDimension: Self.maxDimension))
            }
            return copy!
        }
        if let p = startAt {
            var s = Session(generation: gen, tap: p, point: p, pickUntil: ms + Self.pickWindowMs, lastStep: ms)
            s.began = ms
            tracker.stop()
            tracker.learns = true
            let d = SubjectPick.pick(p, in: detected)
            if let d {
                follow(d, &s, frame(), ms)
                s.announced = true
            } else if case let (w, h, grey)? = frame() {
                s.announced = tracker.start(width: w, height: h, grey: grey, x: Float(p.x), y: Float(p.y), now: ms)
            }
            // A face or an animal's head is what was meant; anything else is checked against the object at the tap.
            if d.map({ !SubjectPick.isHead($0.kind) }) ?? true {
                s.tapGrey = frame()
                s.maskPending = findObject(in: buffer, rotation: rotation, mirror: mirror, at: p, generation: gen)
                if !s.maskPending { s.tapGrey = nil }
            }
            session = s
            return s.announced ? .started(true) : nil
        }
        guard var s = session, s.generation == gen else { return nil }
        defer { session = s }
        // Frames stopped for a while (Settings, the gallery, sleep, an interruption): that wasn't the subject hiding.
        if ms - s.lastStep > PatternTracker.lostAfterMs {
            tracker.rebase(now: ms)
            s.follower?.rebase(now: ms)
        }
        s.lastStep = ms
        if let answer = s.answer {
            s.answer = nil
            s.maskPending = false
            // Detections held back while it was looked for get their moment now.
            s.pickUntil = max(s.pickUntil, ms + 200)
            let event = take(answer, &s, frame(), ms)
            s.tapGrey = nil
            if let event { return event }
        }
        // A slow answer doesn't hold the detectors back for ever (a late one is still taken).
        if s.maskPending && ms - s.began >= Self.maskWaitMs {
            s.maskPending = false
            s.pickUntil = max(s.pickUntil, ms + 200)
        }
        // A detection under the tap that answers a moment late still wins, and a face over a body; a body only once
        // the object at the tap is known not to be something small in front of it.
        if ms < s.pickUntil, s.follower?.target.kind != .face, let d = SubjectPick.pick(s.point, in: detected),
           s.follower == nil || d.kind == .face,
           SubjectPick.isHead(d.kind) || (!s.maskPending && (s.object.map { SubjectPick.keeps(d, object: $0) } ?? true)) {
            follow(d, &s, frame(), ms)
            if !s.announced {
                s.announced = true
                return .started(true)
            }
        }
        if var follower = s.follower {
            let state = follower.update(detected, now: ms)
            if state == .lost {
                s.follower = follower
                return .lost
            }
            // The patch on the object goes along: kept on the detection while it is seen, and the subject's place
            // while the detectors don't see it (a hand in front, a turned head), learning nothing meanwhile.
            var glimpsed: PatternTracker.Result?
            // Where a seen subject is shown: the detector's box, carried by the patch while the box is an old report.
            var carried: CGPoint?
            if case let (w, h, grey)? = frame() {
                tracker.learns = state == .seen
                let r = tracker.update(width: w, height: h, grey: grey, now: ms)
                let box = follower.target.rect
                if state == .seen {
                    let at = reportedAt(follower.target.kind)
                    let fresh = at != s.report?.at
                    let patch = r.flatMap { $0.found && !$0.searching ? CGPoint(x: Double($0.x), y: Double($0.y)) : nil }
                    if fresh {
                        let off = r.map { hypot(CGFloat($0.x) - box.midX, CGFloat($0.y) - box.midY) } ?? .infinity
                        let astray = r == nil || r!.lost || !r!.found || off > max(box.width, box.height) / 2
                        // Only on a new report: an old box is where the subject was, not where to put the patch.
                        if astray && ms - s.seeded >= Self.reseedMs {
                            seed(box, &s, (w, h, grey), ms)
                            s.report = (at, CGPoint(x: box.midX, y: box.midY))
                        } else {
                            s.report = astray ? nil : patch.map { (at, $0) }
                        }
                    } else if let patch, let report = s.report, r?.ambiguous == false {
                        carried = SubjectPick.carried(box, patchThen: report.patch, patchNow: patch)
                    }
                } else if let r, r.found, !r.searching {
                    glimpsed = r
                    follower.glimpse(CGPoint(x: Double(r.x), y: Double(r.y)), now: ms)
                }
            }
            s.follower = follower
            let r = follower.target.rect
            if let g = glimpsed {
                return .moved(x: Double(g.x), y: Double(g.y), found: true, size: r.size, standIn: follower.standingIn)
            }
            switch state {
            case .lost: return .lost
            case .searching: return .searching
            case .seen, .hidden:
                let middle = carried ?? CGPoint(x: r.midX, y: r.midY)
                return .moved(x: middle.x, y: middle.y, found: state == .seen, size: r.size,
                              standIn: follower.standingIn)
            }
        }
        // Nothing to copy the frame for: no patch followed.
        if tracker.active, case let (w, h, grey)? = frame() {
            if let r = tracker.update(width: w, height: h, grey: grey, now: ms) {
                s.searching = r.searching
                let grown = CGFloat(r.scale / s.scale)
                let size = s.box.map { CGSize(width: $0.width * grown, height: $0.height * grown) }
                let shift = CGVector(dx: s.shift.dx * grown, dy: s.shift.dy * grown)
                // Looked for without a detector: one that now has something where the subject was last seen, of
                // about its size, takes over (the patch alone may not know a person that turned while hidden).
                if r.searching || r.lost, ms >= s.pickUntil,
                   let d = SubjectPick.takeOver(at: s.point, size: size, in: detected, likeness: { p in
                       self.tracker.likeness(width: w, height: h, grey: grey, x: Float(p.x), y: Float(p.y)) ?? -1
                   }) {
                    follow(d, &s, (w, h, grey), ms)
                    return .moved(x: d.rect.midX, y: d.rect.midY, found: true, size: d.rect.size)
                }
                if r.lost { return .lost }
                if r.searching { return .searching }
                if r.found { s.point = CGPoint(x: Double(r.x), y: Double(r.y)) }
                return .moved(x: Double(r.x), y: Double(r.y), found: r.found, size: size, shift: shift)
            }
        }
        // Nothing to follow and nothing still coming: the first answer may be slow (the model loading).
        let looking = s.tapGrey != nil && ms - s.began < Self.findWaitMs
        if !s.announced && !looking && !tracker.active && ms >= s.pickUntil { return .started(false) }
        return nil
    }

    /**
     * The finder's answer for the tap: the patch moves onto the object found there and takes its size. An object too
     * plain in the middle (a black screen) is followed by a place on its outline. A detection followed meanwhile stays
     * when it is about that object, and is dropped when it is much more than it.
     */
    private func take(_ found: ObjectShape?, _ s: inout Session, _ now: (Int, Int, [UInt8])?, _ ms: Int64) -> Event? {
        guard let shape = found else { return nil }
        // Known even when nothing below follows it: a body much larger than it is what is behind it.
        s.object = shape.box
        if let follower = s.follower, SubjectPick.keeps(follower.target, object: shape.box) { return nil }
        guard let (w, h, grey) = now, let (tw, th, tapped) = s.tapGrey, tw == w, th == h else { return nil }
        // The tap's patch has moved on or gone since: a late answer mustn't pull it off what it is on.
        if s.follower == nil && tracker.active {
            let moved = shape.box.offsetBy(dx: s.point.x - s.tap.x, dy: s.point.y - s.tap.y)
            guard !s.searching, moved.insetBy(dx: -0.03, dy: -0.03).contains(s.point) else { return nil }
        }
        // A patch on the object, taken from the tap's picture (the mask is of it) and found again in this one.
        let sized = PatternTracker()
        let scale = SubjectPick.patchScale(shape.box, width: w, height: h)
        var at: CGPoint?
        if sized.start(width: w, height: h, grey: tapped, x: Float(shape.seed.x), y: Float(shape.seed.y), now: ms,
                       scale: scale),
           let r = sized.update(width: w, height: h, grey: grey, now: ms), r.found {
            at = CGPoint(x: Double(r.x), y: Double(r.y))
            tracker = sized
            s.scale = scale
            s.shift = CGVector(dx: shape.box.midX - shape.seed.x, dy: shape.box.midY - shape.seed.y)
        } else if s.follower == nil && tracker.active {
            // The object's middle is too plain to follow: the tap's patch stays, framed as the object is.
            at = s.point
            s.scale = 1
            s.shift = CGVector(dx: shape.box.midX - s.tap.x, dy: shape.box.midY - s.tap.y)
        } else if s.follower != nil,
                  sized.start(width: w, height: h, grey: tapped, x: Float(s.tap.x), y: Float(s.tap.y), now: ms),
                  let r = sized.update(width: w, height: h, grey: grey, now: ms), r.found {
            // The detection is not what was tapped even so: the tapped patch, found again in this picture. Not found,
            // the detection stays: a box too large beats a patch on the wall.
            at = CGPoint(x: Double(r.x), y: Double(r.y))
            tracker = sized
            s.scale = 1
            s.shift = CGVector(dx: shape.box.midX - s.tap.x, dy: shape.box.midY - s.tap.y)
        }
        if at == nil {
            let spotScale = min(scale, Self.outlineScale)
            for spot in PatternTracker.texturedSpots(width: w, height: h, grey: tapped, candidates: shape.outline,
                                                     scale: spotScale) {
                guard sized.start(width: w, height: h, grey: tapped, x: Float(spot.x), y: Float(spot.y), now: ms,
                                  scale: spotScale),
                      let r = sized.update(width: w, height: h, grey: grey, now: ms), r.found else { continue }
                at = CGPoint(x: Double(r.x), y: Double(r.y))
                tracker = sized
                s.scale = spotScale
                s.shift = CGVector(dx: shape.box.midX - spot.x, dy: shape.box.midY - spot.y)
                Self.log.notice("the object's middle is plain: followed by its outline")
                break
            }
        }
        guard let at else {
            Self.log.notice("the object at the tap has nothing to follow")
            return nil
        }
        s.follower = nil
        s.box = shape.box.size
        s.point = at
        s.searching = false
        // What an earlier detection was called is gone with it; the object's own name may still be coming.
        s.awaitsName = true
        onResult?(s.generation, .named(s.objectName))
        if !s.announced {
            s.announced = true
            return .started(true)
        }
        return .moved(x: at.x, y: at.y, found: true, size: shape.box.size, shift: s.shift)
    }

    /** Follows detection `d` from now on, with a patch on its box beside it. */
    private func follow(_ d: SubjectPick.Detection, _ s: inout Session, _ grey: (Int, Int, [UInt8])?, _ ms: Int64) {
        s.follower = SubjectPick.Follower(d, now: ms)
        s.report = nil
        s.awaitsName = false
        s.box = nil
        s.shift = .zero
        tracker.stop()
        if let grey { seed(d.rect, &s, grey, ms) }
        onResult?(s.generation, .named(SubjectPick.name(d.kind)))
        Self.log.notice("following a detected \(String(describing: d.kind), privacy: .public)")
    }

    /** (Re)starts the patch on a detection's box, so it can stand in while the detectors lose the object. */
    private func seed(_ box: CGRect, _ s: inout Session, _ grey: (Int, Int, [UInt8]), _ ms: Int64) {
        let (w, h, g) = grey
        s.seeded = ms
        tracker.learns = true
        tracker.start(width: w, height: h, grey: g, x: Float(box.midX), y: Float(box.midY), now: ms,
                      scale: SubjectPick.patchScale(box, width: w, height: h))
    }

    /**
     * Looks for the object at `point` in this frame, off the tracker's queue; the answer reaches the session with a
     * later frame. False when the frame couldn't be copied.
     */
    private func findObject(in buffer: CVPixelBuffer, rotation: Int, mirror: Bool, at point: CGPoint,
                            generation gen: Int) -> Bool {
        // Upright as shown, as the grey copy is, so the mask's places are the tap's.
        var image = CIImage(cvPixelBuffer: buffer)
        switch rotation {
        case 1: image = image.oriented(.right)
        case 2: image = image.oriented(.down)
        case 3: image = image.oriented(.left)
        default: break
        }
        if mirror { image = image.oriented(.upMirrored) }
        let scale = min(1, Self.pictureDimension / Double(max(image.extent.width, image.extent.height)))
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // A copy of its own: the camera's buffer goes back at once.
        guard let copy = context.createCGImage(image, from: image.extent) else { return false }
        let look = Look(image: copy, point: point, generation: gen)
        let now = lock.withLock { () -> Bool in
            // A newer tap (or a release) may already have passed.
            guard generation == gen else { return false }
            if finding {
                waiting = look
                return false
            }
            finding = true
            return true
        }
        if now { run(look) }
        return true
    }

    /** Names the object in `box` while the frame already stands on it; a picture waiting to be searched goes first. */
    private func nameObject(_ box: CGRect, _ look: Look) {
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self, self.currentGeneration == look.generation,
                  let name = ObjectFinder.name(look.image, box) else { return }
            Self.log.notice("object: named \(name, privacy: .public)")
            self.queue.async {
                guard var s = self.session, s.generation == look.generation,
                      self.currentGeneration == look.generation else { return }
                s.objectName = name
                self.session = s
                if s.awaitsName { self.onResult?(s.generation, .named(name)) }
            }
        }
    }

    /** Looks in `first`, then in whatever picture waited meanwhile. */
    private func run(_ first: Look) {
        Task.detached(priority: .userInitiated) { [weak self] in
            var next: Look? = first
            while let look = next {
                let found = await ObjectFinder.find(in: look.image, at: look.point) {
                    self?.currentGeneration == look.generation
                }
                guard let self else { return }
                self.queue.async {
                    guard self.session?.generation == look.generation else { return }
                    self.session?.answer = .some(found)
                }
                if let box = found?.box { self.nameObject(box, look) }
                next = self.lock.withLock { () -> Look? in
                    let waited = self.waiting
                    self.waiting = nil
                    self.finding = waited != nil
                    return waited
                }
            }
        }
    }
}
