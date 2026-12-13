import CoreGraphics
import Foundation
import RawBoyEngine

/**
 * The rules of finding the object under a tap and following it (tracking, iOS only so far): which detection the tap
 * means, taking it up again, an object's box in a foreground mask, and the tracking frame's size. Rectangles are
 * normalised (0...1), upright as the viewfinder shows the picture, before digital zoom.
 */
enum SubjectPick {
    /** An object one of the camera's detectors reports. */
    struct Detection: Equatable {
        enum Kind: CaseIterable { case face, humanBody, humanFullBody, catHead, catBody, dogHead, dogBody }
        let kind: Kind
        /** The detector's ID, where it gives one. An object that left and came back has a new one. */
        var id: Int?
        let rect: CGRect

        fileprivate var area: CGFloat { rect.width * rect.height }
        fileprivate var centre: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
    }

    /** Kinds that can be boxes of one subject: a person's face and body, a cat's or a dog's head and body. */
    static func related(_ a: Detection.Kind, _ b: Detection.Kind) -> Bool {
        func family(_ k: Detection.Kind) -> Int {
            switch k {
            case .face, .humanBody, .humanFullBody: return 0
            case .catHead, .catBody: return 1
            case .dogHead, .dogBody: return 2
            }
        }
        return family(a) == family(b)
    }

    /** A metadata rectangle (the sensor's landscape frame) upright as shown; mirrored for the selfie camera. */
    static func upright(_ sensor: CGRect, front: Bool) -> CGRect {
        let x = 1 - sensor.maxY
        return CGRect(x: front ? 1 - x - sensor.height : x, y: sensor.minX, width: sensor.height, height: sensor.width)
    }

    /** The detection a tap at `point` means: a face wins, then the smallest box holding the point. */
    static func pick(_ point: CGPoint, in detections: [Detection]) -> Detection? {
        let under = detections.filter { $0.rect.contains(point) }
        let faces = under.filter { $0.kind == .face }
        return (faces.isEmpty ? under : faces).min { $0.area < $1.area }
    }

    /**
     * The followed object `last` among `detections`: the one with its ID, else (the detector gave none, or `otherId`:
     * it has been gone long enough to come back under a new one) the nearest of its kind close to where it was or
     * holding its middle (a box that shrank to what a hand left visible), else another box of the same subject: a
     * related kind that holds its middle, or whose middle it holds (a face inside the body that was followed).
     */
    static func reacquire(_ last: Detection, in detections: [Detection], otherId: Bool) -> Detection? {
        let same = detections.filter { $0.kind == last.kind }
        if let id = last.id, let found = same.first(where: { $0.id == id }) { return found }
        guard last.id == nil || otherId else { return nil }
        let reach = max(0.2, last.rect.width, last.rect.height)
        func distance(_ d: Detection) -> CGFloat { hypot(d.rect.midX - last.rect.midX, d.rect.midY - last.rect.midY) }
        if let near = same.filter({ distance($0) <= reach || $0.rect.contains(last.centre) })
            .min(by: { distance($0) < distance($1) }) { return near }
        return detections.filter {
            $0.kind != last.kind && related($0.kind, last.kind)
                && ($0.rect.contains(last.centre) || last.rect.contains($0.centre))
        }.min { distance($0) < distance($1) }
    }

    /**
     * The detection that takes over a patch being searched for (followed without a detector): one holding the patch's
     * last place (a face first, then the smallest box, as a tap picks), when the object's size is known of a like size
     * (within 4x in area), so a person isn't taken for something small that was tapped on them, and only where the
     * picture still looks like the subject (`likeness`, the patch's correlation with its known views at a point, at
     * least PatternTracker.minScore at that place or the detection's middle): someone walking in front of the subject
     * holds its place too.
     */
    static func takeOver(at point: CGPoint, size: CGSize?, in detections: [Detection],
                         likeness: (CGPoint) -> Float) -> Detection? {
        let fits = detections.filter { d in
            guard let size else { return true }
            let ratio = d.area / max(size.width * size.height, 1e-6)
            return ratio >= 0.25 && ratio <= 4
        }
        guard let d = pick(point, in: fits) else { return nil }
        return max(likeness(point), likeness(d.centre)) >= PatternTracker.minScore ? d : nil
    }

    /**
     * Follows one detected object, on PatternTracker's clock for searching and giving up. While it is followed under a
     * related kind (a face behind a hand, held on its body), the tapped kind is taken back as soon as one shows inside.
     */
    struct Follower {
        enum State: Equatable { case seen, hidden, searching, lost }
        /** Out of sight (of the detectors and of the patch) this long: lost. */
        static let giveUpMs = PatternTracker.lostAfterMs + PatternTracker.searchForMs
        private(set) var target: Detection
        private let tapped: Detection.Kind
        /** When a detector last saw it, and when it or the patch last did. */
        private var lastSeen: Int64
        private var lastAlive: Int64

        init(_ target: Detection, now: Int64) {
            self.target = target
            tapped = target.kind
            lastSeen = now
            lastAlive = now
        }

        mutating func update(_ detections: [Detection], now: Int64) -> State {
            let unseen = now - lastSeen
            let gone = now - lastAlive
            if gone > Self.giveUpMs { return .lost }
            let here = target.centre
            func distance(_ d: Detection) -> CGFloat { hypot(d.centre.x - here.x, d.centre.y - here.y) }
            if target.kind != tapped, let back = detections.filter({
                $0.kind == tapped && (target.rect.contains($0.centre) || $0.rect.contains(here))
            }).min(by: { distance($0) < distance($1) }) {
                see(back, now)
                return .seen
            }
            if let found = SubjectPick.reacquire(target, in: detections, otherId: unseen > PatternTracker.lostAfterMs) {
                see(found, now)
                return .seen
            }
            // Searching only once neither the detectors nor the patch have seen it for a while: a patch that sees it
            // now and then mustn't flip the frame between searching and found.
            return gone > PatternTracker.lostAfterMs ? .searching : .hidden
        }

        /**
         * The patch found the subject at `centre` while no detector did: it is still there (the lock holds), and when a
         * detector sees it again, it is looked for there.
         */
        mutating func glimpse(_ centre: CGPoint, now: Int64) {
            target = Detection(kind: target.kind, id: target.id,
                               rect: target.rect.offsetBy(dx: centre.x - target.rect.midX, dy: centre.y - target.rect.midY))
            lastAlive = now
        }

        private mutating func see(_ d: Detection, _ now: Int64) {
            target = d
            lastSeen = now
            lastAlive = now
        }
    }

    /**
     * The box of the object a foreground mask (width x height, `isSet` true on the object) has at `point`: nil when the
     * mask is empty there (within 1/32 of the short side) or covers nearly the whole picture, nothing to frame.
     */
    static func maskBox(width: Int, height: Int, at point: CGPoint, isSet: (Int, Int) -> Bool) -> CGRect? {
        guard width > 0, height > 0 else { return nil }
        let px = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let py = min(max(Int(point.y * CGFloat(height)), 0), height - 1)
        let slack = max(1, min(width, height) / 32)
        let hit = (max(0, py - slack)...min(height - 1, py + slack)).contains { y in
            (max(0, px - slack)...min(width - 1, px + slack)).contains { isSet($0, y) }
        }
        guard hit else { return nil }
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            for x in 0..<width where isSet(x, y) {
                minX = min(minX, x)
                maxX = max(maxX, x)
                minY = min(minY, y)
                maxY = max(maxY, y)
            }
        }
        let box = CGRect(x: CGFloat(minX) / CGFloat(width), y: CGFloat(minY) / CGFloat(height),
                         width: CGFloat(maxX - minX + 1) / CGFloat(width),
                         height: CGFloat(maxY - minY + 1) / CGFloat(height))
        return box.width < 0.95 || box.height < 0.95 ? box : nil
    }

    /**
     * PatternTracker's starting scale for an object's box in a width x height frame: its patch covers most of the box's
     * short side (the corners of a whole box are background on a round object).
     */
    static func patchScale(_ box: CGRect, width: Int, height: Int) -> Float {
        let short = min(box.width * CGFloat(width), box.height * CGFloat(height))
        return Float(min(max(short * 0.6 / CGFloat(PatternTracker.templateSize), 1), 3))
    }

    /** Eases the tracking frame's size and holds it still against a detector's small changes. */
    struct SizeSmoother {
        private var eased: CGSize?
        private var shown: CGSize?

        mutating func update(_ size: CGSize) -> CGSize {
            guard let last = eased, let held = shown else {
                eased = size
                shown = size
                return size
            }
            let next = CGSize(width: last.width + (size.width - last.width) * 0.35,
                              height: last.height + (size.height - last.height) * 0.35)
            eased = next
            if abs(next.width - held.width) > held.width * 0.06 || abs(next.height - held.height) > held.height * 0.06 {
                shown = next
                return next
            }
            return held
        }
    }

    /** The smallest side of the tracking frame, points. */
    static let minSide: CGFloat = 56

    /**
     * The tracking frame for an object of `size` (share of the unzoomed picture) centred at `centre`, in a picture of
     * `picture` points shown at digital `zoom`: at least minSide a side and wholly inside the picture.
     */
    static func frame(size: CGSize, zoom: CGFloat, centre: CGPoint, picture: CGSize) -> CGRect {
        let w = min(max(size.width * zoom * picture.width, minSide), picture.width)
        let h = min(max(size.height * zoom * picture.height, minSide), picture.height)
        let x = min(max(centre.x, w / 2), picture.width - w / 2)
        let y = min(max(centre.y, h / 2), picture.height - h / 2)
        return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }
}
