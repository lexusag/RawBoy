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
 * With the LiDAR camera (feedDepth) the distance helps (DepthTrack): the tapped object is cut from what is behind it,
 * and a patch match clearly nearer (something covering the subject) or farther is refused. Without a depth picture of
 * a frame, everything goes as without LiDAR.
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
    /** Makes the grey copies, on the tracker's queue. */
    private let copier = TrackPixels.GreyCopier()
    /** The start in progress, on the tracker's queue. */
    private var session: Session?
    /** A picture to look for the tapped object in: the whole, and the square `rect` of its `size` around the tap. */
    private struct Look: Sendable {
        let image: CGImage
        let part: CGImage
        let rect: CGRect
        let size: CGSize
        let point: CGPoint
        let generation: Int
    }

    /** The grey copy the patch is followed in, and which part of the picture it shows. */
    private struct Grey {
        let width: Int
        let height: Int
        let pixels: [UInt8]
        let window: SubjectPick.Window
    }

    // Under lock: one object is looked for at a time (quick taps would stack the pipelines), the newest tap waits.
    private var finding = false
    private var waiting: Look?
    private let context = CIContext(options: [.cacheIntermediates: false])
    private static let log = Logger(subsystem: "app.rawboy.camera", category: "Track")
    /** How long after the tap a detection under it still wins: the body and pet detectors can answer late. */
    private static let pickWindowMs: Int64 = 600
    /** More of it when the body and animal detectors start with the tap (they only run while tracking): first sightings come late. */
    private static let coldPickMs: Int64 = 500
    /** A detection older than this is gone: the detectors report what they see, never that something left. */
    private static let freshSeconds: TimeInterval = 0.6
    /** Least time between restarts of the patch on a detection it has strayed from (each throws its views away). */
    private static let reseedMs: Int64 = 1000
    /** Long side of the picture the object is looked for in, and of the square around the tap. */
    private static let pictureDimension = 1024.0
    private static let partDimension = 768.0
    /** How long detections wait for the object at the tap to be known, ms. */
    private static let maskWaitMs: Int64 = 1500
    /** How long a tap with nothing else to follow waits for it before giving up, ms. */
    private static let findWaitMs: Int64 = 5000
    /** The largest patch scale on an object's outline: a larger one is mostly background beside a corner. */
    private static let outlineScale: Float = 1.5
    /** How long after the tap's frame a depth picture still shows what was tapped, s (LiDAR starting up). */
    private static let tapDepthSeconds = 0.5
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
        var tapGrey: Grey?
        /** What the grey copies show now. */
        var window = SubjectPick.Window()
        /** The finder's answer, waiting for a frame: the inner value nil when it found nothing. */
        var answer: ObjectShape??
        /** What the finder tried for that answer, for the debug log (ObjectFinder.record). */
        var answerTrace: String?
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
        /** How far the subject is (LiDAR). */
        var distance = SubjectDistance()
        var smoother = SubjectPick.MarkSmoother()
    }

    // Under lock: each kind's latest detections and when they came.
    private var seen: [SubjectPick.Detection.Kind: (list: [SubjectPick.Detection], at: TimeInterval)] = [:]
    // Under lock: the point to start at with the next frame, whether frames are wanted, the generation, busy.
    private var start: CGPoint?
    private var running = false
    private var generation = 0
    private var busy = false
    /** Under lock: Vision is looking at a frame, and when (the frames' clock) it last started to. */
    private var looking = false
    private var lastLook = -Double.infinity
    private let visionQueue = DispatchQueue(label: "RawBoy-track-vision", qos: .userInitiated)
    /** The last tracked frame's time, seconds on the frames' clock. */
    private var lastFeed = -Double.infinity
    private var tapAt: TimeInterval = 0
    /** Under lock: how long after the tap's frame a detection under it still wins, ms. */
    private var pickWindow = SubjectTracker.pickWindowMs
    private var tapPoint = CGPoint.zero
    // On the tracker's queue: time spent per frame, for the log.
    private var spent = 0.0
    private var frames = 0
    /**
     * Least time between tracked frames, on the frames' own clock: every other frame at 30 fps. Under 1/15 s, or
     * frames' jitter would make it every second or third one in turns.
     */
    private static let interval: TimeInterval = 0.06
    /** The same while the phone is hot (ThermalLevel serious or worse): about every fourth frame at 30 fps. */
    private static let hotInterval: TimeInterval = 0.12
    /** Least time between the frames Vision looks at (bodies, animals): ~4 a second, ~2 while hot. */
    private static let visionInterval: TimeInterval = 0.23
    private static let hotVisionInterval: TimeInterval = 0.48
    /** Under lock: the phone is hot, so frames are tracked less often and the whole frame is never searched. */
    private var hot = false
    /** Under lock: the latest depth pictures (empty without LiDAR, and while hot). */
    private var depths = DepthHistory()
    /** Under lock: the tap's frame's time, and its depth picture (LiDAR starts with the tap: the first to come). */
    private var tapTime: Double?
    private var tapDepth: SceneDepth?

    /**
     * The phone is hot (serious or worse) or cool again. Hot: fewer frames are tracked and a subject out of sight is
     * only held, not searched for in the whole frame (it is lost when its time is up).
     */
    func setHot(_ on: Bool) {
        lock.withLock {
            hot = on
            if on { depths.clear() }
        }
    }

    /**
     * A depth picture (DepthFloat32) of the video's frames at `time`, turned as feed turns them. Kept only while
     * following.
     */
    func feedDepth(_ buffer: CVPixelBuffer, time: CMTime, rotation: Int, mirror: Bool) {
        guard time.seconds.isFinite, lock.withLock({ running && !hot }) else { return }
        let turn = CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer) ? rotation : 0
        guard let map = SceneDepth.upright(buffer, rotation: turn, mirror: mirror) else { return }
        let atTap: CGPoint? = lock.withLock {
            guard running && !hot else { return nil }
            depths.add(map, time: time.seconds)
            guard tapDepth == nil, let t = tapTime, abs(time.seconds - t) <= Self.tapDepthSeconds else { return nil }
            tapDepth = map
            return tapPoint
        }
        if let atTap {
            ObjectFinder.record(map.near(atTap).map { String(format: "depth at the tap %.2f m", $0) }
                ?? "depth at the tap: none")
        }
    }

    /** The depth picture of the tap of `generation`, nil without LiDAR or once another tap came. */
    private func tapDepthMap(_ generation: Int) -> SceneDepth? {
        lock.withLock { self.generation == generation ? tapDepth : nil }
    }

    private func depth(at time: Double) -> SceneDepth? {
        lock.withLock { depths.nearest(time) }
    }

    /** Starts following the subject at (x, y) (upright normalised, as shown) from the next frame. */
    func begin(_ x: Double, _ y: Double) {
        lock.withLock {
            generation += 1
            start = CGPoint(x: x, y: y)
            // Vision starts with the tap, so a detection under it may win a little later.
            pickWindow = Self.pickWindowMs + Self.coldPickMs
            lastLook = -.infinity
            running = true
            tapAt = ProcessInfo.processInfo.systemUptime
            tapPoint = CGPoint(x: x, y: y)
            tapTime = nil
            tapDepth = nil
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

    /** While following, gives Vision a frame now and then, one at a time, off the tracker's queue. */
    private func look(_ buffer: CVPixelBuffer, stamp: TimeInterval, rotation: Int, mirror: Bool, held: Int,
                      faces: Bool) {
        let gen: Int? = lock.withLock {
            let pace = hot ? Self.hotVisionInterval : Self.visionInterval
            guard running, !looking, stamp < lastLook || stamp - lastLook >= pace else { return nil }
            looking = true
            lastLook = stamp
            return generation
        }
        guard let gen else { return }
        let turn = CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer) ? rotation : 0
        visionQueue.async { [self] in
            let found = VisionSubjects.detect(buffer, turn: turn, mirror: mirror, held: held, faces: faces)
            let current = lock.withLock {
                looking = false
                return running && generation == gen
            }
            if current { detections(found) }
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
     * frame's presentation time; `zoom`: the digital zoom the viewfinder shows; `held`: the phone's quarter turns from
     * portrait; `faces`: Vision looks for faces too (the camera's own face detector is off).
     */
    func feed(_ buffer: CVPixelBuffer, time: CMTime, rotation: Int, mirror: Bool, zoom: Float, held: Int = 0,
              faces: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        let stamp = time.seconds.isFinite ? time.seconds : now
        look(buffer, stamp: stamp, rotation: rotation, mirror: mirror, held: held, faces: faces)
        let job: (Int, CGPoint?, Bool, Int64)? = lock.withLock {
            // A clock that went back (the session restarted) doesn't hold frames off.
            let pace = hot ? Self.hotInterval : Self.interval
            guard running, !busy, stamp < lastFeed || stamp - lastFeed >= pace else { return nil }
            busy = true
            lastFeed = stamp
            let s = start
            start = nil
            if s != nil {
                tapTime = stamp
                tapDepth = hot ? nil : depths.nearest(stamp)
            }
            return (generation, s, hot, pickWindow)
        }
        guard case let (gen, startAt, isHot, window)? = job else { return }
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
                             zoom: zoom, hot: isHot, now: now, ms: ms, stamp: stamp, pickWindow: window)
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
                      zoom: Float, hot: Bool, now: TimeInterval, ms: Int64, stamp: Double,
                      pickWindow: Int64) -> Event? {
        let detected = fresh(now)
        // Searching the whole frame costs tens of tracked frames: not while hot.
        tracker.searchesFrame = !hot
        let map = depth(at: stamp)
        tracker.refuses = nil
        var window = SubjectPick.Window.over(zoom: zoom)
        // The grey copy, made at most once a frame and only when something needs it.
        var copy: Grey??
        func frame() -> Grey? {
            if copy == nil {
                copy = .some(copier.grey(buffer, rotation: rotation, mirror: mirror,
                                         maxDimension: Self.maxDimension, zoom: Double(window.zoom))
                    .map { Grey(width: $0.0, height: $0.1, pixels: $0.2, window: window) })
            }
            return copy!
        }
        if let p = startAt {
            var s = Session(generation: gen, tap: p, point: p, pickUntil: ms + pickWindow, lastStep: ms)
            s.began = ms
            s.window = window
            tracker.stop()
            tracker.learns = true
            let d = SubjectPick.pick(p, in: detected)
            s.distance.reset(map?.near(p))
            if let d {
                follow(d, &s, frame(), ms)
                s.announced = true
            } else if let g = frame() {
                s.announced = Self.start(tracker, g, at: p, now: ms)
            }
            // A face or an animal's head is what was meant; anything else is checked against the object at the tap.
            if d.map({ !SubjectPick.isHead($0.kind) }) ?? true {
                s.tapGrey = frame()
                s.maskPending = findObject(in: buffer, rotation: rotation, mirror: mirror, at: p, zoom: zoom,
                                           generation: gen)
                if !s.maskPending {
                    s.tapGrey = nil
                    ObjectFinder.record(String(format: "tap %.3f,%.3f: frame not copied, no search", p.x, p.y))
                }
            } else if let d {
                ObjectFinder.record(String(format: "tap %.3f,%.3f: detected ", p.x, p.y) + "\(d.kind), no search")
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
        // Digital zoom moved: the copy shows another part, and the patch goes with it.
        if s.window.differs(from: window) {
            let grown = Float(window.zoom / s.window.zoom)
            let before = tracker.scale
            tracker.reframe(grown)
            // As the patch's scale went: reframe keeps it within its limits, and the frame's size is measured against it.
            s.scale *= tracker.active && before > 0 ? tracker.scale / before : grown
            s.window = window
        } else {
            window = s.window
        }
        if let answer = s.answer {
            s.answer = nil
            s.maskPending = false
            // Detections held back while it was looked for get their moment now.
            s.pickUntil = max(s.pickUntil, ms + 200)
            let before = tracker.active ? s.point : nil
            let event = take(answer, &s, frame(), ms)
            s.tapGrey = nil
            // The patch moved onto the object: its distance from here on.
            if answer != nil && s.point != before, let z = map?.near(s.point) { s.distance.reset(z) }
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
        // Depth has its say on the patch from here: a match at another distance is not the subject.
        let wasRefused = refused
        refused = false
        if let map {
            let distance = s.distance
            let window = window
            tracker.refuses = { [weak self] x, y, relock in
                let z = map.near(window.outside(CGPoint(x: Double(x), y: Double(y))))
                let refused = distance.refuses(z, relock: relock)
                if refused { self?.note(refused: z, subject: distance.metres, relock: relock, after: wasRefused) }
                return refused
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
            var glimpsed: CGPoint?
            // Where a seen subject is shown: the detector's box, carried by the patch while the box is an old report.
            var carried: CGPoint?
            if let g = frame() {
                tracker.learns = state == .seen
                // The detector already says where the subject is: a whole-frame search would only cost.
                tracker.searchesFrame = !hot && state != .seen
                // While the detectors see the subject, its distance is what they see it at; a patch astray is refused.
                if state == .seen {
                    let z = map?.near(CGPoint(x: follower.target.rect.midX, y: follower.target.rect.midY))
                    if s.distance.refuses(z, relock: false) { s.distance.reset(z) } else { s.distance.follow(z) }
                    tracker.refuses = nil
                }
                let u = Self.update(tracker, g, now: ms)
                let r = u?.r
                let box = follower.target.rect
                if state == .seen {
                    let at = reportedAt(follower.target.kind)
                    let fresh = at != s.report?.at
                    let patch = u.flatMap { $0.r.found && !$0.r.searching ? $0.at : nil }
                    if fresh {
                        let off = u.map { hypot($0.at.x - box.midX, $0.at.y - box.midY) } ?? .infinity
                        let astray = r == nil || r!.lost || !r!.found || off > max(box.width, box.height) / 2
                        // Only on a new report: an old box is where the subject was, not where to put the patch.
                        if astray && ms - s.seeded >= Self.reseedMs {
                            seed(box, &s, g, ms)
                            s.report = (at, CGPoint(x: box.midX, y: box.midY))
                        } else {
                            s.report = astray ? nil : patch.map { (at, $0) }
                        }
                    } else if let patch, let report = s.report, r?.ambiguous == false {
                        carried = SubjectPick.carried(box, patchThen: report.patch, patchNow: patch)
                    }
                } else if let u, u.r.found, !u.r.searching {
                    glimpsed = u.at
                    follower.glimpse(u.at, now: ms)
                }
            }
            s.follower = follower
            let r = follower.target.rect
            if let g = glimpsed {
                return .moved(x: g.x, y: g.y, found: true, size: r.size, standIn: follower.standingIn)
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
        if tracker.active, let g = frame() {
            if let (r, at) = Self.update(tracker, g, now: ms) {
                if r.found { s.distance.follow(map?.near(at)) }
                s.searching = r.searching
                let grown = CGFloat(r.scale / s.scale)
                let size = s.box.map { CGSize(width: $0.width * grown, height: $0.height * grown) }
                let shift = CGVector(dx: s.shift.dx * grown, dy: s.shift.dy * grown)
                // Looked for without a detector: one that now has something where the subject was last seen, of
                // about its size, takes over (the patch alone may not know a person that turned while hidden).
                if r.searching || r.lost, ms >= s.pickUntil,
                   let d = SubjectPick.takeOver(at: s.point, size: size, in: detected, likeness: { p in
                       // Nor one whose place reads another distance than the subject's.
                       guard g.window.holds(p), !s.distance.refuses(map?.near(p), relock: true) else { return -1 }
                       let q = g.window.inside(p)
                       return self.tracker.likeness(width: g.width, height: g.height, grey: g.pixels, x: Float(q.x),
                                                    y: Float(q.y)) ?? -1
                   }) {
                    follow(d, &s, g, ms)
                    s.distance.reset(map?.near(CGPoint(x: d.rect.midX, y: d.rect.midY)))
                    return .moved(x: d.rect.midX, y: d.rect.midY, found: true, size: d.rect.size)
                }
                if r.lost { return .lost }
                if r.searching { return .searching }
                if r.found { s.point = at }
                return .moved(x: at.x, y: at.y, found: r.found, size: size, shift: shift)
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
    private func take(_ found: ObjectShape?, _ s: inout Session, _ now: Grey?, _ ms: Int64) -> Event? {
        // What became of the answer, for the debug log.
        var outcome = "nothing found"
        defer {
            if let trace = s.answerTrace {
                ObjectFinder.record("\(trace) -> \(outcome) after \(ms - s.began) ms")
                s.answerTrace = nil
            }
        }
        guard let shape = found else { return nil }
        // Known even when nothing below follows it: a body much larger than it is what is behind it.
        s.object = shape.box
        if let follower = s.follower, SubjectPick.keeps(follower.target, object: shape.box) {
            outcome = "kept detected \(follower.target.kind)"
            return nil
        }
        guard let now, let tapped = s.tapGrey, tapped.width == now.width, tapped.height == now.height else {
            outcome = "rejected: grey copy changed size"
            return nil
        }
        // The tap's patch has moved on or gone since: a late answer mustn't pull it off what it is on.
        if s.follower == nil && tracker.active {
            let moved = shape.box.offsetBy(dx: s.point.x - s.tap.x, dy: s.point.y - s.tap.y)
            guard !s.searching, moved.insetBy(dx: -0.03, dy: -0.03).contains(s.point) else {
                outcome = s.searching ? "rejected: patch searching" : "rejected: patch moved off the object"
                return nil
            }
        }
        // A patch on the object, taken from the tap's picture (the mask is of it) and found again in this one: where it
        // is now, and the patch is followed from then on. `spot` is where on the object it was taken.
        func onObject(_ spot: CGPoint, scale: Float) -> CGPoint? {
            let sized = PatternTracker()
            guard Self.start(sized, tapped, at: spot, now: ms, scale: scale) else { return nil }
            sized.reframe(Float(now.window.zoom / tapped.window.zoom))
            let own = sized.scale
            guard let u = Self.update(sized, now, now: ms), u.r.found else { return nil }
            tracker = sized
            s.scale = own
            s.shift = CGVector(dx: shape.box.midX - spot.x, dy: shape.box.midY - spot.y)
            return u.at
        }
        let scale = SubjectPick.patchScale(tapped.window.inside(shape.box), width: now.width, height: now.height)
        var at = onObject(shape.seed, scale: scale)
        if at == nil {
            if s.follower == nil && tracker.active {
                // The object's middle is too plain to follow: the tap's patch stays, framed as the object is.
                at = s.point
                s.scale = tracker.scale
                s.shift = CGVector(dx: shape.box.midX - s.tap.x, dy: shape.box.midY - s.tap.y)
            } else if s.follower != nil {
                // The detection is not what was tapped even so: the tapped patch, found again in this picture. Not
                // found, the detection stays: a box too large beats a patch on the wall.
                at = onObject(s.tap, scale: 1)
            }
        }
        if at == nil {
            let spotScale = min(scale, Self.outlineScale)
            for spot in PatternTracker.texturedSpots(width: tapped.width, height: tapped.height, grey: tapped.pixels,
                                                     candidates: shape.outline.filter(tapped.window.holds)
                                                         .map(tapped.window.inside),
                                                     scale: spotScale) {
                at = onObject(tapped.window.outside(spot), scale: spotScale)
                guard at != nil else { continue }
                Self.log.notice("the object's middle is plain: followed by its outline")
                break
            }
        }
        guard let at else {
            Self.log.notice("the object at the tap has nothing to follow")
            outcome = "rejected: nothing to follow on it"
            return nil
        }
        outcome = String(format: "framed %.0fx%.0f%%", shape.box.width * 100, shape.box.height * 100)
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

    /** On the tracker's queue: a match was refused by distance in the last frame. */
    private var refused = false

    /** Debug builds: the first of a run of refusals in the tracking log (numbers only). */
    private func note(refused z: Float?, subject: Float?, relock: Bool, after: Bool) {
        let first = !after && !refused
        refused = true
        guard first, let z, let subject else { return }
        ObjectFinder.record(String(format: "depth refused %.2f m, subject %.2f m", z, subject) + (relock ? " relock" : ""))
    }

    /** Follows detection `d` from now on, with a patch on its box beside it. */
    private func follow(_ d: SubjectPick.Detection, _ s: inout Session, _ grey: Grey?, _ ms: Int64) {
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
    private func seed(_ box: CGRect, _ s: inout Session, _ grey: Grey, _ ms: Int64) {
        s.seeded = ms
        let middle = CGPoint(x: box.midX, y: box.midY)
        guard grey.window.holds(middle) else { return tracker.stop() }
        tracker.learns = true
        Self.start(tracker, grey, at: middle, now: ms,
                   scale: SubjectPick.patchScale(grey.window.inside(box), width: grey.width, height: grey.height))
    }

    /** Starts `tracker` on the patch at `point` of the whole picture. */
    @discardableResult
    private static func start(_ tracker: PatternTracker, _ grey: Grey, at point: CGPoint, now: Int64,
                              scale: Float = 1) -> Bool {
        // Off the part the copy shows, the patch would be taken at its edge, on something else.
        guard grey.window.holds(point) else { return false }
        let p = grey.window.inside(point)
        return tracker.start(width: grey.width, height: grey.height, grey: grey.pixels, x: Float(p.x), y: Float(p.y),
                             now: now, scale: scale)
    }

    /** The tracker's answer for this copy, and the patch's place in the whole picture. */
    private static func update(_ tracker: PatternTracker, _ grey: Grey,
                               now: Int64) -> (r: PatternTracker.Result, at: CGPoint)? {
        tracker.update(width: grey.width, height: grey.height, grey: grey.pixels, now: now).map {
            ($0, grey.window.outside(CGPoint(x: Double($0.x), y: Double($0.y))))
        }
    }

    /**
     * Looks for the object at `point` in this frame, off the tracker's queue; the answer reaches the session with a
     * later frame. False when the frame couldn't be copied.
     */
    private func findObject(in buffer: CVPixelBuffer, rotation: Int, mirror: Bool, at point: CGPoint, zoom: Float,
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
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let size = image.extent.size
        // The square around the tap is cut from the full frame, smaller the more digital zoom magnifies what was tapped.
        let share = SubjectPick.cropShare / min(max(CGFloat(zoom), 1), SubjectPick.Window.maxZoom)
        let rect = SubjectPick.cropRect(around: point, in: size, share: share)
        // A copy of its own: the camera's buffer goes back at once.
        func copy(_ image: CIImage, limit: Double) -> CGImage? {
            let scale = min(1, limit / Double(max(image.extent.width, image.extent.height)))
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            return context.createCGImage(small, from: small.extent)
        }
        // Core Image's origin is at the bottom left.
        let square = CGRect(x: rect.minX, y: size.height - rect.maxY, width: rect.width, height: rect.height)
        guard let whole = copy(image, limit: Self.pictureDimension),
              let part = copy(image.cropped(to: square), limit: Self.partDimension) else { return false }
        let look = Look(image: whole, part: part, rect: rect, size: size, point: point, generation: gen)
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
            guard let self, self.currentGeneration == look.generation else { return }
            // From the square around the tap where the object lies inside it: a small one has more pixels there.
            let r = look.rect
            let inPart = CGRect(x: (box.minX * look.size.width - r.minX) / r.width,
                                y: (box.minY * look.size.height - r.minY) / r.height,
                                width: box.width * look.size.width / r.width,
                                height: box.height * look.size.height / r.height)
            let whole = CGRect(x: -0.01, y: -0.01, width: 1.02, height: 1.02)
            let name = whole.contains(inPart) ? ObjectFinder.name(look.part, inPart) : ObjectFinder.name(look.image, box)
            guard let name else { return }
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
                let (found, steps) = await ObjectFinder.find(in: look.image, part: look.part, rect: look.rect,
                                                              of: look.size, at: look.point, depth: { [weak self] in
                    self?.tapDepthMap(look.generation)
                }, current: {
                    self?.currentGeneration == look.generation
                })
                guard let self else { return }
                let trace = String(format: "tap %.3f,%.3f frame %.0fx%.0f square %.0f: ", look.point.x, look.point.y,
                                   look.size.width, look.size.height, look.rect.width) + steps
                self.queue.async {
                    guard self.session?.generation == look.generation else {
                        ObjectFinder.record(trace + " -> superseded by a new tap")
                        return
                    }
                    self.session?.answer = .some(found)
                    self.session?.answerTrace = trace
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
