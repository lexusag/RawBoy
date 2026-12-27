import XCTest
@testable import RawBoyEngine

/** Colour and black and white sections in preset lists: the same cases as PresetsTest.kt. */
final class PresetSectionTests: XCTestCase {
    private func params(_ change: (inout DevelopParams) -> Void) -> DevelopParams {
        var p = DevelopParams()
        change(&p)
        return p
    }

    func testBlackAndWhitePresetsHaveTheirOwnSection() {
        let mono = Presets.capture("Mono", params { $0.lut = "asset:luts/Yellow Mono 400.cube" }, [.lut])
        let grey = Presets.capture("Grey", params { $0.saturation = -100 }, [.color])
        let half = Presets.capture("Half", params { $0.lut = "asset:luts/Yellow Mono 400.cube"; $0.lutAmount = 50 }, [.lut])
        let warm = Presets.capture("Warm", params { $0.lut = "asset:luts/Yellow Warm 200.cube" }, [.lut])
        XCTAssertTrue(mono.isMonochrome)
        XCTAssertTrue(grey.isMonochrome)
        XCTAssertFalse(half.isMonochrome)
        XCTAssertFalse(warm.isMonochrome)
        // A film stock drops the LUT, so the photo keeps its colour.
        let film = Presets.capture("Film", params { $0.lut = "asset:luts/Yellow Mono 400.cube"; $0.film = "portra400" },
                                   [.light, .lut])
        XCTAssertFalse(film.isMonochrome)

        func shape(_ s: [(label: String?, presets: [Preset])]) -> [String] {
            s.map { "\($0.label ?? "-"): \($0.presets.map(\.name).joined(separator: ","))" }
        }
        XCTAssertEqual(shape(Presets.sections([warm, mono, half, grey])), ["Colour: Warm,Half", "Black & white: Mono,Grey"])
        XCTAssertEqual(shape(Presets.sections([warm])), ["-: Warm"])
        XCTAssertEqual(shape(Presets.sections([mono])), ["Black & white: Mono"])
    }

    func testPresetsAreGroupedByType() {
        func preset(_ name: String, _ groups: Set<PresetGroup>) -> Preset { Presets.capture(name, DevelopParams(), groups) }
        let list = [preset("Look", [.light, .detail]), preset("Grain", [.detail]), preset("Lens", [.lens]),
                    preset("Noise", [.denoise, .detail]), preset("Both", [.lens, .detail])]
        XCTAssertEqual(Presets.typeSections(list).map { "\($0.label): \($0.presets.map(\.name).joined(separator: ","))" },
                       ["Lens: Lens", "Detail: Grain,Noise", "Mixed: Look,Both"])
    }

    func testDetailGroupCarriesAnamorphicFlareAndColor() throws {
        let flare = params { $0.anamorphic = 45; $0.anamorphicColor = .magenta; $0.anamorphicGhosts = true }
        let preset = try XCTUnwrap(Presets.decode(Presets.encode([Presets.capture("Flare", flare, [.detail])])).first)
        let applied = Presets.apply(preset, DevelopParams())
        XCTAssertEqual(applied.anamorphic, 45)
        XCTAssertEqual(applied.anamorphicColor, .magenta)
        XCTAssertTrue(applied.anamorphicGhosts)
    }
}
