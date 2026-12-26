import XCTest
@testable import RawBoyEngine

/** What a preset keeps, on which photos it gives what, and its files. */
final class EditPresetTests: XCTestCase {
    private func shot(_ kelvin: Float) -> DevelopParams {
        var p = DevelopParams()
        p.exposure = 0.3
        p.temperature = kelvin
        p.tint = 4
        return p
    }

    private func edited(_ shot: DevelopParams) -> DevelopParams {
        var p = shot
        p.exposure += 0.7
        p.shadows = 20
        p.temperature = 6800
        p.tint = 12
        p.saturation = 15
        p.tone[levels: .rgb].black = 12
        return p
    }

    private func dir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-presets-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testThePhotoItWasSavedFromLooksTheSame() throws {
        let shot = shot(5200), p = edited(shot)
        let edits = CopiedEdits.forPreset(p, shot: shot, raw: true, parts: Set(EditPart.allCases))
        let read = try XCTUnwrap(EditPreset.parse(EditPreset(name: "A", edits: edits).json())).edits
        XCTAssertEqual(read, edits)
        let out = read.pasted(on: shot, shot: shot, raw: true).params
        XCTAssertEqual(out.temperature, 6800, accuracy: 1)
        XCTAssertEqual(out.tint, 12, accuracy: 0.001)
        XCTAssertEqual(out.exposure, p.exposure, accuracy: 0.001)
        XCTAssertEqual(out.shadows, 20)
        XCTAssertEqual(out.saturation, 15)
        XCTAssertEqual(out.tone, p.tone)
    }

    /** The curves of Lab go along with the light's, Finish's and a layer's. */
    func testLabCurvesGoAlong() throws {
        let shot = shot(5200), a = [CurvePoint(0, 0), CurvePoint(0.5, 0.5), CurvePoint(0.6, 0.66), CurvePoint(1, 1)]
        var p = shot
        p.tone[curve: .labA] = a
        p.finish.tone[curve: .labB] = a
        XCTAssertNil(EditPreset(name: "none", edits: .forPreset(shot, shot: shot, raw: true, parts: Set(EditPart.allCases))).functions[CaptureRecipe.lab])
        let preset = EditPreset(name: "Lab", date: Date(timeIntervalSince1970: 1_000_000), edits: .forPreset(p, shot: shot, raw: true, parts: Set(EditPart.allCases)))
        XCTAssertEqual(preset.functions[CaptureRecipe.lab], 1)
        let read = try XCTUnwrap(EditPreset.parse(preset.json()))
        XCTAssertEqual(read, preset)
        let out = read.edits.pasted(on: shot, shot: shot, raw: true).params
        XCTAssertEqual(out.tone, p.tone)
        XCTAssertEqual(out.finish.tone, p.finish.tone)
        XCTAssertEqual(CaptureRecipe.functions(of: out)[CaptureRecipe.lab], 1)

        p.masks = [MaskLayer(id: "a", name: "a", shape: .radial(cx: 0.5, cy: 0.5, rx: 0.2, ry: 0.2, angle: 0, feather: 50), adjust: LayerAdjust(tone: p.tone))]
        let copied = CopiedEdits(p, shot: shot, raw: true, source: .asset(id: "x", raw: true), parts: Set(EditPart.allCases))
        XCTAssertEqual(copied.pasted(on: shot, shot: shot, raw: true).params.masks.first?.adjust.tone, p.tone)
    }

    /** Lamp light stays lamp light, as much warmer as the preset's photo was made. */
    func testWhiteIsAShiftInAnyLight() {
        let day = shot(5200), lamp = shot(3000)
        let edits = CopiedEdits.forPreset(edited(day), shot: day, raw: true, parts: [.color])
        let out = edits.pasted(on: lamp, shot: lamp, raw: true).params
        XCTAssertEqual(1e6 / out.temperature - 1e6 / 3000, 1e6 / 6800 - 1e6 / 5200, accuracy: 0.1)
        XCTAssertLessThan(out.temperature, 3600)
        XCTAssertEqual(out.exposure, lamp.exposure, "only the parts it has")
        let jpeg = edits.pasted(on: day, shot: day, raw: false)
        XCTAssertTrue(jpeg.whiteSkipped)
        XCTAssertEqual(jpeg.params.temperature, day.temperature)
        XCTAssertEqual(jpeg.params.saturation, 15)
    }

    func testAnUntouchedWhiteIsTheShotsOwn() {
        let day = shot(5237.4), other = shot(4111.3)
        var p = day
        p.saturation = 10
        let out = CopiedEdits.forPreset(p, shot: day, raw: true, parts: [.color]).pasted(on: edited(other), shot: other, raw: true)
        XCTAssertEqual(out.params.temperature, other.temperature)
        XCTAssertEqual(out.params.tint, other.tint)
    }

    func testPartsOfANewerVersionAreLeftOut() throws {
        let json: [String: Any] = ["parts": ["light", "hologram"], "values": ["exposure": 0.5, "sparkle": 3]]
        let edits = try XCTUnwrap(CopiedEdits.parse(json))
        XCTAssertEqual(edits.parts, [.light])
        XCTAssertEqual(edits.pasted(on: shot(5000), shot: shot(5000), raw: true).params.exposure, 0.8, accuracy: 0.001)
        XCTAssertNil(CopiedEdits.parse(["parts": ["hologram"]]))
    }

    func testStoreKeepsRenamesAndBringsBack() throws {
        let dir = dir(), store = EditPresetStore(dir: dir)
        let s = shot(5000), edits = CopiedEdits.forPreset(edited(s), shot: s, raw: true, parts: [.light])
        for (i, name) in ["Preset 1", "Preset 3", "Sunset"].enumerated() {
            try store.save(EditPreset(name: name, date: Date(timeIntervalSince1970: Double(i)), edits: edits), picture: Data([UInt8(i)]))
        }
        XCTAssertEqual(store.presets.map(\.name), ["Sunset", "Preset 3", "Preset 1"])
        XCTAssertEqual(EditPreset.freeName({ "Preset \($0)" }, taken: store.presets), "Preset 2")
        var middle = store.presets[1]
        middle.name = "Winter"
        try store.save(middle)
        XCTAssertEqual(EditPresetStore(dir: dir).presets.map(\.name), ["Sunset", "Winter", "Preset 1"])
        let undo = store.remove(middle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pictureURL(middle.id).path))
        XCTAssertEqual(EditPresetStore(dir: dir).presets.count, 2)
        undo()
        XCTAssertEqual(store.presets.map(\.name), ["Sunset", "Winter", "Preset 1"])
        XCTAssertEqual(try Data(contentsOf: store.pictureURL(middle.id)), Data([1]))
    }

    /** A photo shot with Velvia, and Portra a third of a stop lighter. */
    private struct TwoFilms: PhotoLooks {
        let shot: DevelopParams
        func base(_ text: String?) -> DevelopParams {
            guard let text else { return shot }
            var p = shot
            p.exposure += 0.3
            p.film = "portra400"
            p.lookPick = text
            return p
        }
        func text(_ pick: LookPick?) -> String? { pick?.id == "velvia50" ? nil : pick?.text }
    }

    func testFilmFinishAndDetailGoWithIt() throws {
        let photo = TwoFilms(shot: DevelopParams())
        var p = photo.base("film:portra400@60.0")
        p.exposure += 0.5
        p.sharpening = 40
        p.finish = Finish.parse(["contrast": 20])
        let all = Set(EditPart.allCases)
        let preset = EditPreset(name: "P", edits: .forPreset(p, shot: photo.base(p.lookPick), look: p.lookPick, raw: true, parts: all))
        XCTAssertFalse(preset.edits.parts.contains(.crop))
        let back = try XCTUnwrap(EditPreset.parse(preset.json()))
        XCTAssertEqual(back.edits, preset.edits)
        XCTAssertNotEqual(back.edits.pasted(on: photo.shot, looks: photo, raw: true).params, photo.shot)
        let on = back.edits.pasted(on: photo.shot, looks: photo, raw: true).params
        XCTAssertEqual(on.lookPick, p.lookPick)
        XCTAssertEqual(on.exposure, p.exposure, accuracy: 0.001)
        XCTAssertEqual(on.sharpening, 40)
        XCTAssertEqual(on.finish, p.finish)
        XCTAssertEqual(back.edits.pasted(on: on, looks: photo, raw: true).params, on, "put on once more it changes nothing")
        // Saved with the film it was shot with: on that photo it is no other film.
        let own = CopiedEdits.forPreset(photo.shot, shot: photo.shot, look: "film:velvia50@80.0", raw: true, parts: [.look])
        XCTAssertNil(own.pasted(on: on, looks: photo, raw: true).params.lookPick)
    }
}
