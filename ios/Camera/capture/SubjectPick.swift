import CoreGraphics
import Foundation
import RawBoyEngine

/**
 * The rules of finding the object under a tap and following it (tracking, iOS only so far): which detection the tap
 * means, taking it up again, the object a mask finds there and its name, and the tracking frame's size. Rectangles are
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

    /**
     * The quarter turns (clockwise) for looking at a camera buffer with Vision, which misses people and animals lying
     * on their side: `look` turns the buffer upright by gravity, `back` turns what was found there into the picture as
     * shown (then mirrored for the selfie camera). `turn`: buffer to portrait UI; `held`: the phone's quarter turns
     * from portrait, which the selfie camera sees the other way round.
     */
    static func visionTurns(turn: Int, held: Int, mirror: Bool) -> (look: Int, back: Int) {
        let look = ((turn + (mirror ? -held : held)) % 4 + 4) % 4
        return (look, ((turn - look) % 4 + 4) % 4)
    }

    /** `box` turned `turns` quarter turns clockwise, then mirrored left to right. */
    static func turned(_ box: CGRect, turns: Int, mirror: Bool) -> CGRect {
        var r = box
        for _ in 0..<((turns % 4 + 4) % 4) { r = CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width) }
        if mirror { r.origin.x = 1 - r.maxX }
        return r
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
        /**
         * No detector has seen it this long: lost, whatever the patch sees (one left on the background would hold the
         * lock for ever).
         */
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
            if unseen > Self.giveUpMs { return .lost }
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

        /** Held on another box of the subject than the tapped kind (the body while the face is covered). */
        var standingIn: Bool {
            func kind(_ k: Detection.Kind) -> Detection.Kind { k == .humanFullBody ? .humanBody : k }
            return kind(target.kind) != kind(tapped)
        }

        /** Frames stopped coming for a while: the time without them doesn't count as out of sight. */
        mutating func rebase(now: Int64) {
            lastSeen = now
            lastAlive = now
        }

        /**
         * The patch found the subject at `centre` while no detector did: it is still there (no search meanwhile), and
         * when a detector sees it again, it is looked for there.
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
     * When the followed thing's name is said again: on the first sighting after it was visibly gone (hidden or searched
     * for), and when the tapped kind is back after another box of the subject stood in for it. A stand-in taking over
     * with no search shown says nothing: the subject is still covered.
     */
    struct NameCue {
        private var away = false
        private var searching = false
        private var stoodIn = false

        mutating func searched() {
            away = true
            searching = true
        }

        /** One frame's answer; `hidden`: unseen long enough to show. True: say the name. */
        mutating func moved(found: Bool, hidden: Bool, standIn: Bool) -> Bool {
            guard found else {
                if hidden { away = true }
                return false
            }
            if standIn && !searching {
                stoodIn = true
                return false
            }
            let say = away || (stoodIn && !standIn)
            away = false
            searching = false
            stoodIn = standIn
            return say
        }
    }

    /** A face or an animal's head: a tap on it means it, whatever a mask says. */
    static func isHead(_ kind: Detection.Kind) -> Bool {
        kind == .face || kind == .catHead || kind == .dogHead
    }

    /** A detected box up to this many times the tapped object's in area is the same thing. */
    static let sameThingRatio: CGFloat = 4

    /**
     * Whether detection `d` under the tap still stands beside the object a mask found at the tap itself: a body much
     * larger than that object is what is behind it (a cup held in front of a person), not what was tapped.
     */
    static func keeps(_ d: Detection, object: CGRect) -> Bool {
        isHead(d.kind) || d.area <= object.width * object.height * sameThingRatio
    }

    /** The square around a tap searched first, so a small thing stands out: share of the picture's short side. */
    static let cropShare: CGFloat = 0.4

    /** That square in pixels of a picture of `size`, around `point` (normalised) and inside the picture. */
    static func cropRect(around point: CGPoint, in size: CGSize, share: CGFloat = cropShare) -> CGRect {
        let side = (min(size.width, size.height) * share).rounded()
        let x = min(max(point.x * size.width - side / 2, 0), size.width - side).rounded()
        let y = min(max(point.y * size.height - side / 2, 0), size.height - side).rounded()
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /**
     * An object found in `crop` (pixels of a picture of `size`) as shares of the picture: nil when the crop's side cuts
     * it (its box reaches a side of the crop that isn't the picture's), so the whole picture is searched instead;
     * `allowCut` takes the part inside the crop all the same.
     */
    static func uncrop(_ shape: ObjectShape, crop: CGRect, in size: CGSize, allowCut: Bool = false) -> ObjectShape? {
        let edge: CGFloat = 0.005
        let b = shape.box
        let cut = (b.minX <= edge && crop.minX > 0) || (b.minY <= edge && crop.minY > 0)
            || (b.maxX >= 1 - edge && crop.maxX < size.width) || (b.maxY >= 1 - edge && crop.maxY < size.height)
        guard allowCut || !cut else { return nil }
        func x(_ v: CGFloat) -> CGFloat { (crop.minX + v * crop.width) / size.width }
        func y(_ v: CGFloat) -> CGFloat { (crop.minY + v * crop.height) / size.height }
        return ObjectShape(box: CGRect(x: x(b.minX), y: y(b.minY), width: b.width * crop.width / size.width,
                                       height: b.height * crop.height / size.height),
                           seed: CGPoint(x: x(shape.seed.x), y: y(shape.seed.y)),
                           outline: shape.outline.map { CGPoint(x: x($0.x), y: y($0.y)) })
    }

    /** How much larger than the cut part of an object the square searched again around it is. */
    static let regrowth: CGFloat = 1.6

    /**
     * The square (pixels of a picture of `size`) to search again around the part of an object a square's side cut
     * (`cut`, shares of the picture): centred on that part, `regrowth` times its long side and never smaller than the
     * square before (`least`, pixels), inside the picture. A tall thing tapped near one end reaches past a square
     * centred on the tap; one centred on what was seen of it holds it whole.
     */
    static func grownSquare(around cut: CGRect, in size: CGSize, least: CGFloat) -> CGRect {
        let long = max(cut.width * size.width, cut.height * size.height)
        let side = min(max(long * regrowth, least), min(size.width, size.height)).rounded()
        let x = min(max(cut.midX * size.width - side / 2, 0), size.width - side).rounded()
        let y = min(max(cut.midY * size.height - side / 2, 0), size.height - side).rounded()
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /**
     * A mask of the whole picture covering this much of it is more likely what is behind a small thing (the table, the
     * wall) than what was tapped: the mask of the square around the tap stands then.
     */
    static func nearlyWhole(_ box: CGRect) -> Bool { box.width * box.height >= 0.7 }

    /**
     * The smallest of `boxes` (shares of the square around the tap, top left origin) holding `point`, as a box of the
     * picture; nil when none does, or it reaches a side of the square (cut) or covers nearly all of it. For Vision's
     * objectness boxes, the last resort when no mask has the object.
     */
    static func smallestBox(_ boxes: [CGRect], holding point: CGPoint, crop: CGRect, in size: CGSize) -> ObjectShape? {
        let held = boxes.filter { $0.contains(point) && !nearlyWhole($0) }.sorted { $0.width * $0.height < $1.width * $1.height }
        for b in held {
            if let shape = uncrop(ObjectShape(box: b, seed: CGPoint(x: b.midX, y: b.midY)), crop: crop, in: size) {
                return shape
            }
        }
        return nil
    }

    /**
     * The part of the picture the tracker's grey copy shows: the middle 1 / zoom of it, a little more than digital zoom
     * shows, so a subject stepping off the screen isn't lost at once. Points and boxes are shares of the whole picture
     * outside and of the copy inside.
     */
    struct Window: Equatable {
        static let margin: CGFloat = 1.25
        /** Past this the camera frame has no more pixels to give a 320 px copy. */
        static let maxZoom: CGFloat = 4
        var zoom: CGFloat = 1

        static func over(zoom: Float) -> Window {
            Window(zoom: min(max(CGFloat(zoom) / margin, 1), maxZoom))
        }

        /** Whether `other` differs enough to move the copy: a pinch passes through many zooms. */
        func differs(from other: Window) -> Bool {
            abs(zoom - other.zoom) > 0.05 * zoom || (other.zoom == 1) != (zoom == 1)
        }

        func inside(_ p: CGPoint) -> CGPoint {
            CGPoint(x: 0.5 + (p.x - 0.5) * zoom, y: 0.5 + (p.y - 0.5) * zoom)
        }

        func outside(_ p: CGPoint) -> CGPoint {
            CGPoint(x: 0.5 + (p.x - 0.5) / zoom, y: 0.5 + (p.y - 0.5) / zoom)
        }

        func inside(_ r: CGRect) -> CGRect {
            CGRect(origin: inside(r.origin), size: CGSize(width: r.width * zoom, height: r.height * zoom))
        }

        func holds(_ p: CGPoint) -> Bool {
            CGRect(x: 0, y: 0, width: 1, height: 1).contains(inside(p))
        }
    }

    /** What a detector's kind is called under the brackets (English, translated by the screen). */
    static func name(_ kind: Detection.Kind) -> String {
        switch kind {
        case .face: return "Face"
        case .humanBody, .humanFullBody: return "Person"
        case .catHead, .catBody: return "Cat"
        case .dogHead, .dogBody: return "Dog"
        }
    }

    /**
     * Vision's classes (VNClassifyImageRequest) of common household things and their names, the more specific first:
     * a class's parent ("toy" over a figurine) is always at least as confident as the class itself.
     */
    static let classNames: [(identifier: String, name: String)] = [
        ("figurine", "Figurine"), ("stuffed_animals", "Soft toy"), ("doll", "Doll"), ("toy", "Toy"),
        ("watch", "Watch"), ("clock", "Clock"), ("mug", "Cup"), ("cup", "Cup"), ("drinking_glass", "Glass"),
        ("bottle", "Bottle"), ("wine_bottle", "Bottle"), ("vase", "Vase"), ("bouquet", "Flowers"),
        ("flower_arrangement", "Flowers"), ("flower", "Flower"), ("plant", "Plant"), ("chair", "Chair"),
        ("sofa", "Sofa"), ("lamp", "Lamp"), ("candle", "Candle"), ("book", "Book"), ("phone", "Smartphone"),
        ("laptop", "Laptop"), ("computer_keyboard", "Keyboard"), ("television", "TV"),
        ("computer_monitor", "Monitor"), ("camera", "Camera"), ("headphones", "Headphones"),
        ("sunglasses", "Sunglasses"), ("eyeglasses", "Glasses"), ("backpack", "Backpack"), ("bag", "Bag"),
        ("shoes", "Shoe"), ("ball", "Ball"), ("bicycle", "Bicycle"), ("motorcycle", "Motorcycle"), ("car", "Car"),
        ("bird", "Bird"), ("cat", "Cat"), ("dog", "Dog"), ("fruit", "Fruit"),
    ]

    /** A class this confident names the object; below it there is no label. */
    static let nameConfidence: Float = 0.35

    /** The object's name from the classes seen in its crop, or nil. */
    static func name(classes: [(identifier: String, confidence: Float)]) -> String? {
        let sure = Set(classes.filter { $0.confidence >= nameConfidence }.map(\.identifier))
        return classNames.first { sure.contains($0.identifier) }?.name
    }

    /**
     * PatternTracker's starting scale for an object's box in a width x height frame: its patch covers most of the box's
     * short side (the corners of a whole box are background on a round object).
     */
    static func patchScale(_ box: CGRect, width: Int, height: Int) -> Float {
        let short = min(box.width * CGFloat(width), box.height * CGFloat(height))
        // Below 1 for a small thing: a full-size patch on it would be mostly the background.
        return Float(min(max(short * 0.6 / CGFloat(PatternTracker.templateSize), 0.6), 3))
    }

    /**
     * The One-Euro filter (Casiez et al.): a low-pass whose cutoff rises with speed, so a still value doesn't shake and
     * a moving one doesn't trail behind.
     */
    struct OneEuro {
        /** Hz at rest, and Hz added per unit a second of speed. */
        let minCutoff: Double
        let beta: Double
        private var value: Double?
        private var speed = 0.0

        init(minCutoff: Double, beta: Double) {
            self.minCutoff = minCutoff
            self.beta = beta
        }

        mutating func update(_ x: Double, dt: Double) -> Double {
            guard let last = value, dt > 0 else {
                value = x
                speed = 0
                return x
            }
            func share(_ cutoff: Double) -> Double { 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }
            speed += share(1) * ((x - last) / dt - speed)
            let next = last + share(minCutoff + beta * abs(speed)) * (x - last)
            value = next
            return next
        }
    }

    /** Where the tracking frame stands: its middle and size, shares of the unzoomed picture (size nil: not known). */
    struct Mark: Equatable {
        var centre: CGPoint
        var size: CGSize?
    }

    /** Eases the tracking frame: its middle follows closely, its size slowly (detectors' boxes breathe). */
    struct MarkSmoother {
        private var x = OneEuro(minCutoff: 1.2, beta: 8)
        private var y = OneEuro(minCutoff: 1.2, beta: 8)
        private var w = OneEuro(minCutoff: 0.5, beta: 4)
        private var h = OneEuro(minCutoff: 0.5, beta: 4)
        private var last: Double?

        /** `time`: the frame's, seconds. */
        mutating func update(_ mark: Mark, time: Double) -> Mark {
            let dt = last.map { min(max(time - $0, 0), 0.5) } ?? 0
            last = time
            let centre = CGPoint(x: x.update(mark.centre.x, dt: dt), y: y.update(mark.centre.y, dt: dt))
            let size = mark.size.map { CGSize(width: w.update($0.width, dt: dt), height: h.update($0.height, dt: dt)) }
            return Mark(centre: centre, size: size)
        }
    }

    /**
     * The middle of a detected `box` that hasn't been reported anew: moved as far as the patch on the object has since
     * that report (`then` to `now`), so the frame doesn't wait for the detector. A patch that went further than the
     * box's long side is on something else: the box stays.
     */
    static func carried(_ box: CGRect, patchThen then: CGPoint, patchNow now: CGPoint) -> CGPoint {
        let dx = now.x - then.x, dy = now.y - then.y
        guard hypot(dx, dy) <= max(box.width, box.height) else { return CGPoint(x: box.midX, y: box.midY) }
        return CGPoint(x: box.midX + dx, y: box.midY + dy)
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

    /** Gap between the tracking frame and its name, and between the name and the picture's edge (points). */
    static let labelGap: CGFloat = 6
    static let labelMargin: CGFloat = 4

    /**
     * Where the followed thing's name (`label` points, as drawn before it is turned) stands: below its brackets `mark`
     * as the screen shows them (the picture is turned by `turns` clockwise quarter turns), above them where it doesn't
     * fit below, and wholly inside `picture` either way (over the brackets when neither side has room: a tall thing).
     */
    static func labelPosition(_ mark: CGRect, picture: CGSize, turns: Int, label: CGSize) -> CGPoint {
        let k = ((turns % 4) + 4) % 4
        // Screen "down" in the upright picture's coordinates, and the label's extent along the picture's axes.
        let down = [CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0)][k]
        let size = k % 2 == 1 ? CGSize(width: label.height, height: label.width) : label
        let reach = k % 2 == 1 ? (mark.width + size.width) / 2 + labelGap : (mark.height + size.height) / 2 + labelGap
        func at(_ side: CGFloat) -> CGPoint {
            CGPoint(x: mark.midX + down.dx * reach * side, y: mark.midY + down.dy * reach * side)
        }
        let inside = CGRect(origin: .zero, size: picture).insetBy(dx: labelMargin, dy: labelMargin)
        func fits(_ p: CGPoint) -> Bool {
            inside.contains(CGRect(x: p.x - size.width / 2, y: p.y - size.height / 2, width: size.width,
                                   height: size.height))
        }
        let p = fits(at(1)) || !fits(at(-1)) ? at(1) : at(-1)
        func clamp(_ v: CGFloat, _ half: CGFloat, _ side: CGFloat) -> CGFloat {
            let lo = half + labelMargin, hi = side - half - labelMargin
            return lo <= hi ? min(max(v, lo), hi) : side / 2
        }
        return CGPoint(x: clamp(p.x, size.width / 2, picture.width), y: clamp(p.y, size.height / 2, picture.height))
    }

    /**
     * A followed subject's autofocus box (device coordinates, 0...1) moved far enough from where it is to be set again:
     * each new box restarts the camera's focus search.
     */
    static let refocusShare: CGFloat = 0.03
    /** In video each new box shows as focus breathing in the recording: the subject must move further first. */
    static let videoRefocusShare: CGFloat = 0.06
    static func refocuses(from old: CGPoint, to new: CGPoint, video: Bool = false) -> Bool {
        let share = video ? videoRefocusShare : refocusShare
        return abs(new.x - old.x) >= share || abs(new.y - old.y) >= share
    }

    /** A followed subject's exposure point moves only this far (device coordinates) before photo mode meters it again. */
    static let remeterShare: CGFloat = 0.06
    /** And at most this often (s): each new exposure point restarts the camera's auto exposure, which pumps. */
    static let remeterInterval: TimeInterval = 0.5

    /**
     * Whether a focus call sets the camera's exposure point (and restarts its auto exposure). A tap or a release always
     * does. A followed subject never does in video: there the hardware exposure is the recording's, and re-metering
     * with each move pumped the whole frame; it stays where the tap metered. In photo it follows the subject, but only
     * after a real move and not more than every `remeterInterval` (the live develop eases its own metering).
     */
    static func remeters(follow: Bool, video: Bool, from old: CGPoint, to new: CGPoint,
                         sinceLast: TimeInterval) -> Bool {
        guard follow else { return true }
        if video { return false }
        let moved = abs(new.x - old.x) >= remeterShare || abs(new.y - old.y) >= remeterShare
        return moved && sinceLast >= remeterInterval
    }
}
