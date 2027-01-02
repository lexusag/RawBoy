import XCTest
@testable import RawBoyEngine

/** The same cases as web's channelorder.test.ts. */
final class ChannelOrderTests: XCTestCase {
    /** What [m] (on linear Rec.2020) does to a linear sRGB colour. */
    private func inSrgb(_ m: [Double], _ rgb: [Double]) -> [Double] {
        let toSrgb = PrimariesTrack.rec2020ToSrgb
        return Mat3.apply(toSrgb, Mat3.apply(m, Mat3.apply(Mat3.inverse(toSrgb), rgb)))
    }

    func testShowsTheChannelsItsNameLists() {
        let named: [Character: Double] = ["r": 1, "g": 2, "b": 3]
        for o in ChannelOrder.allCases {
            let shown = inSrgb(o.matrix(), [1, 2, 3]), grey = Mat3.apply(o.matrix(), [0.18, 0.18, 0.18])
            for (i, c) in o.key.enumerated() {
                XCTAssertEqual(shown[i], named[c]!, accuracy: 1e-5, o.key)
                XCTAssertEqual(grey[i], 0.18, accuracy: 1e-6, o.key)
            }
        }
    }

    func testLightAddedBeforeItKeepsItsColour() {
        for o in ChannelOrder.allCases {
            let v = o.before([1, 2, 4, 7])
            let seen = Mat3.apply(o.matrix(), v.prefix(3).map(Double.init))
            XCTAssertTrue(seen[0] < seen[1] && seen[1] < seen[2], o.key)
            XCTAssertEqual(v[3], 7)
        }
    }

    func testIsKeptInEdits() throws {
        var p = DevelopParams()
        p.channelOrder = .gbr
        let text = try XCTUnwrap(Edits.encode(p, defaults: DevelopParams()))
        XCTAssertEqual(Edits.decode(text, defaults: DevelopParams())?.channelOrder, .gbr)
        let unknown = text.replacingOccurrences(of: "gbr", with: "rrr")
        XCTAssertEqual(Edits.decode(unknown, defaults: DevelopParams())?.channelOrder, .rgb)
    }

    func testIsKeptInColorPresets() throws {
        var p = DevelopParams()
        p.channelOrder = .gbr
        let presets = try Presets.decode(Presets.encode([Presets.capture("IR", p, [.color])]))
        let preset = try XCTUnwrap(presets.first)
        XCTAssertEqual(Presets.apply(preset, DevelopParams()).channelOrder, .gbr)
    }
}
