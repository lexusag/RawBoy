import CoreGraphics
import Foundation

/** Where a face is in the photo. */
public struct FacePlace: Equatable, Sendable {
    /** In fractions of the decoded picture (upright, before the user's crop and straighten), y down. */
    public var box: CGRect
    /** Clockwise quarter turns of the face from upright: somebody lying down, or a phone held the wrong way. */
    public var turns: Int

    public init(box: CGRect, turns: Int = 0) {
        self.box = box
        self.turns = turns
    }

    /** Towards the top of the head, in a picture with y down. */
    public var up: SIMD2<Float> { [SIMD2(0, -1), SIMD2(1, 0), SIMD2(0, 1), SIMD2(-1, 0)][turns] }
}

/** One face of a photo. Its settings hang on `id`; `place` is where it was last seen, to know it again. */
public struct FaceRecord: Equatable, Identifiable, Sendable {
    public let id: Int
    public var place: FacePlace
    /** Added by hand where the detector saw nothing. */
    public var byHand: Bool

    public init(id: Int, place: FacePlace, byHand: Bool = false) {
        self.id = id
        self.place = place
        self.byHand = byHand
    }
}

/**
 * The faces of one photo, saved with its edits. The detector gives no lasting identity and no fixed order, so each run's
 * boxes are matched to the faces known before: a face keeps its number (and with it its settings) when the photo is
 * opened again or its preview is made anew. A face that isn't found this time stays in the list, and numbers are never
 * given out twice, so settings can't land on somebody else.
 */
public struct FaceRoster: Equatable, Sendable {
    public private(set) var faces: [FaceRecord] = []
    private var nextId = 1

    public init() {}

    /** How much two boxes must overlap (shared area / joint area) to be the same face. */
    public static let sameFace: CGFloat = 0.25

    /** Takes in a run of the detector. Returns the numbers of [places], in their order. */
    public mutating func update(_ places: [FacePlace]) -> [Int] {
        let boxes = places.map(\.box)
        var pairs: [(overlap: CGFloat, face: Int, box: Int)] = []
        for (f, face) in faces.enumerated() {
            for (b, box) in boxes.enumerated() {
                let o = Self.overlap(face.place.box, box)
                if o >= Self.sameFace { pairs.append((o, f, b)) }
            }
        }
        // The closest pairs first; equal ones in a fixed order, so that a run always ends the same.
        pairs.sort { ($0.overlap, $1.face, $1.box) > ($1.overlap, $0.face, $0.box) }
        var ids = [Int?](repeating: nil, count: boxes.count)
        var taken = Set<Int>()
        for p in pairs where ids[p.box] == nil && !taken.contains(p.face) {
            ids[p.box] = faces[p.face].id
            taken.insert(p.face)
            faces[p.face].place = places[p.box]
        }
        // New faces are numbered from left to right.
        for b in boxes.indices.sorted(by: { (boxes[$0].midX, boxes[$0].midY) < (boxes[$1].midX, boxes[$1].midY) })
        where ids[b] == nil {
            ids[b] = append(places[b], byHand: false)
        }
        return ids.map { $0! }
    }

    /**
     * A face the user marked. One that is known already keeps its number; the mark still counts, since the detector may
     * have missed that face this time.
     */
    public mutating func add(_ box: CGRect) -> Int {
        let known = faces.indices.map { (face: $0, overlap: Self.overlap(faces[$0].place.box, box)) }.max { $0.overlap < $1.overlap }
        if let known, known.overlap >= Self.sameFace {
            faces[known.face].byHand = true
            return faces[known.face].id
        }
        return append(FacePlace(box: box), byHand: true)
    }

    public subscript(id: Int) -> FaceRecord? { faces.first { $0.id == id } }

    private mutating func append(_ place: FacePlace, byHand: Bool) -> Int {
        defer { nextId += 1 }
        faces.append(FaceRecord(id: nextId, place: place, byHand: byHand))
        return nextId
    }

    public static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        guard !both.isNull else { return 0 }
        let shared = both.width * both.height
        let joint = a.width * a.height + b.width * b.height - shared
        return joint > 0 ? shared / joint : 0
    }

    // MARK: - JSON (part of an edit's `faces`)

    func toJson() -> [String: Any] {
        ["next": nextId, "faces": faces.map { f -> [String: Any] in
            let b = f.place.box
            return ["id": f.id, "box": [b.minX, b.minY, b.width, b.height].map { Double($0) }, "turns": f.place.turns, "byHand": f.byHand]
        }]
    }

    /** Faces from untrusted JSON: damaged ones are dropped, and a number comes only once. */
    static func parse(_ v: Any?) -> FaceRoster {
        var out = FaceRoster()
        guard let o = v as? [String: Any], let list = o["faces"] as? [[String: Any]] else { return out }
        for f in list.prefix(200) {
            guard let id = f["id"] as? Int, (1..<1_000_000).contains(id), out[id] == nil,
                  let b = (f["box"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.doubleValue }), b.count == 4, b.allSatisfy(\.isFinite) else { continue }
            let whole = CGRect(x: 0, y: 0, width: 1, height: 1), read = CGRect(x: b[0], y: b[1], width: b[2], height: b[3])
            // Cut only when it has to be: cutting rounds, and a photo opened again must have the very same edits.
            let box = whole.contains(read) ? read : read.intersection(whole)
            guard !box.isNull, box.width > 0, box.height > 0 else { continue }
            let turns = f["turns"] as? Int ?? 0
            out.faces.append(FaceRecord(id: id, place: FacePlace(box: box, turns: (0...3).contains(turns) ? turns : 0), byHand: f["byHand"] as? Bool ?? false))
        }
        let next = o["next"] as? Int ?? 1
        out.nextId = max((out.faces.map(\.id).max() ?? 0) + 1, (1..<1_000_000).contains(next) ? next : 1)
        return out
    }
}
