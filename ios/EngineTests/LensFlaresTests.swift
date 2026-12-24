import XCTest
@testable import RawBoyEngine

/** Lens flares against the web's numbers (LensFlares.ts). */
final class LensFlaresTests: XCTestCase {
    func testRandomMatchesTheWeb() {
        for type in FlareType.allCases {
            let f = LensFlares.random(type: type, aspect: 1.5, seed: 0.37)
            XCTAssertEqual(f.type, type)
            XCTAssertEqual(Double(f.x), 0.8636528635770083, accuracy: 1e-6)
            XCTAssertEqual(Double(f.y), 0.311209451854229, accuracy: 1e-6)
            XCTAssertEqual(Double(f.size), 0.6068372751672286, accuracy: 1e-6)
            XCTAssertEqual(f.seed, 0.15208271518349648, accuracy: 1e-12)
            XCTAssertEqual(f.angle, type == .streak ? 161 : 167)
            XCTAssertEqual(f.softness, 31)
            XCTAssertEqual(f.hue, 30)
            XCTAssertEqual(f.tint, 0)
        }
    }

    func testPacksAsTheWeb() {
        let f = LensFlares.random(type: .ghosts, aspect: 1.5, seed: 0.37)
        let u = LensFlares.pack([f], imageWidth: 6000, imageHeight: 4000)
        XCTAssertEqual(u.count, 1)
        let web: [([Float], [Float])] = [
            (u.at, [5181.917, 1244.8378, 0.00027464805, 1]), (u.form, [-0.97437006, 0.22495106, 0.15208271, 0.31]),
            (u.tint, [1, 0.56, 0.12, 0]), (u.look, [1, 0, 0, 0]),
        ]
        for (got, want) in web { for (g, w) in zip(got, want) { XCTAssertEqual(g, w, accuracy: max(1e-6, abs(w) * 1e-5)) } }
        var off = f
        off.enabled = false
        XCTAssertEqual(LensFlares.pack([off], imageWidth: 6000, imageHeight: 4000).count, 0)
        XCTAssertEqual(LensFlares.pack([LensFlare](repeating: f, count: 9), imageWidth: 6000, imageHeight: 4000).count, LensFlares.maxFlares)
    }

    func testCleansWhatItParses() {
        XCTAssertTrue(LensFlares.parse("x").isEmpty)
        let p = LensFlares.parse([["type": "rays", "x": 0.2, "y": 0.3, "size": 99, "intensity": 900], 5] as [Any])
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].type, .rays)
        XCTAssertEqual(p[0].size, LensFlares.sizeMax)
        XCTAssertLessThanOrEqual(p[0].intensity, 200)
        XCTAssertFalse(p[0].hide)
    }
}
