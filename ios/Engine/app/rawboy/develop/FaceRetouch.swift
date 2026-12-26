import Foundation

/** One retouch value of a face, 0..100. */
public enum FaceValue: String, CaseIterable, Sendable {
    /** The natural mix of all the skin's values but shine; the others come on top of it. */
    case amount
    case blemishes, skinEven, redness, underEyes, lines, shine
    /** Eyes and teeth: none of them is in the amount. */
    case whites, irisLight, irisColor, sharpness, teeth
}

/** How one face is retouched; all zero changes nothing. */
public struct FaceValues: Equatable, Sendable {
    private var values = [Float](repeating: 0, count: FaceValue.allCases.count)

    public static let none = FaceValues()

    public init() {}

    private static let index = Dictionary(uniqueKeysWithValues: FaceValue.allCases.enumerated().map { ($1, $0) })

    public subscript(v: FaceValue) -> Float {
        get { values[Self.index[v]!] }
        set { values[Self.index[v]!] = min(max(newValue, 0), 100) }
    }

    public var isActive: Bool { values.contains { $0 > 0 } }

    /** The skin's part. A slider adds to what the amount gives, so moving one never changes the others. */
    public var skin: PortraitWeights {
        var p = DevelopParams()
        p.portraitRetouch = self[.amount]
        p.retouchBlemishes = self[.blemishes]
        p.retouchSkinEven = self[.skinEven]
        p.retouchRedness = self[.redness]
        p.retouchUnderEye = self[.underEyes]
        p.retouchLines = self[.lines]
        p.retouchShine = self[.shine]
        return PortraitWeights.of(p)
    }

    public func toJson() -> [String: Any] {
        Dictionary(uniqueKeysWithValues: FaceValue.allCases.filter { self[$0] != 0 }.map { ($0.rawValue, Masks.num(self[$0])) })
    }

    public static func parse(_ v: Any?) -> FaceValues {
        var out = FaceValues()
        guard let o = v as? [String: Any] else { return out }
        for k in FaceValue.allCases {
            if let n = (o[k.rawValue] as? NSNumber)?.floatValue, n.isFinite { out[k] = n }
        }
        return out
    }
}

/**
 * The retouch of a photo's faces (RawBoy Camera's photo editor): one set of values for all of them, and sets of their own
 * for some. Rendered through a RetouchMap that the editor makes from the faces it finds in the photo; the numbers in [own] are
 * the [roster]'s. Metal on iOS only, not in presets.
 */
public struct FaceRetouch: Equatable, Sendable {
    /** The faces as they were found when a value was last set. */
    public private(set) var roster = FaceRoster()
    /** For every face without values of its own. */
    public private(set) var all = FaceValues.none
    public private(set) var own: [Int: FaceValues] = [:]

    public static let none = FaceRetouch()

    public init() {}

    /** [values] for every face, whichever they are: edits pasted on another photo, where nobody is recognised. */
    public init(all values: FaceValues, roster: FaceRoster = FaceRoster()) {
        guard values.isActive else { return }
        all = values
        self.roster = roster
    }

    public subscript(face: Int) -> FaceValues { own[face] ?? all }

    public var isActive: Bool { all.isActive || own.values.contains(where: \.isActive) }

    /** Sets [value] of [face], or with nil of every face; [roster] is the photo's faces now. */
    public mutating func set(_ value: FaceValue, _ v: Float, face: Int?, roster: FaceRoster) {
        change(face, roster) { $0[value] = v }
    }

    public mutating func set(_ values: FaceValues, face: Int?, roster: FaceRoster) { change(face, roster) { $0 = values } }

    private mutating func change(_ face: Int?, _ now: FaceRoster, _ edit: (inout FaceValues) -> Void) {
        roster = now
        if let face {
            var v = self[face]
            edit(&v)
            own[face] = v
        } else {
            edit(&all)
            for id in own.keys { edit(&own[id]!) }
        }
        own = own.filter { $0.value != all }
        // Without a value there is nothing to keep: the photo counts as not edited.
        if !isActive { self = .none }
    }

    // MARK: - JSON

    func toJson() -> [String: Any] {
        guard isActive else { return [:] }
        return ["all": all.toJson(), "own": Dictionary(uniqueKeysWithValues: own.map { (String($0), $1.toJson()) }), "roster": roster.toJson()]
    }

    static func parse(_ v: Any?) -> FaceRetouch {
        var out = FaceRetouch()
        guard let o = v as? [String: Any] else { return out }
        out.roster = FaceRoster.parse(o["roster"])
        out.all = FaceValues.parse(o["all"])
        for (k, values) in o["own"] as? [String: Any] ?? [:] {
            guard let id = Int(k), out.roster[id] != nil else { continue }
            out.own[id] = FaceValues.parse(values)
        }
        return out.isActive ? out : .none
    }
}
