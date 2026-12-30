import XCTest
@testable import RawBoyEngine

/** The photo editor's rules without a screen: the light ruler, the capture record and what is kept of an edit. */
final class PhotoEditStoreTests: XCTestCase {
    private func store() -> (PhotoEditStore, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rb-edits-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (PhotoEditStore(dir: dir), dir)
    }

    private var shot: DevelopParams {
        var p = DevelopParams()
        p.exposure = 0.37
        p.highlights = -23.4
        p.shadows = 75
        p.film = "portra400"
        p.cropLeft = 0.1
        return p
    }

    /** Only edits with curves of Lab have their mark, so that a version of the app without them can tell. */
    func testMarkOfLabCurves() throws {
        let (store, dir) = store(), key = EditKey.asset(id: "x", raw: true)
        func marks() throws -> [String: Int] {
            let file = dir.appendingPathComponent("edits/\(key.file).json")
            return try XCTUnwrap((JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])?["functions"] as? [String: Int])
        }
        var p = shot
        p.exposure = 1
        try store.save(key, p, shot: shot)
        XCTAssertEqual(try marks(), CaptureRecipe.functions)
        var t = Tone()
        t[curve: .labB] = [CurvePoint(0, 0), CurvePoint(0.5, 0.45), CurvePoint(1, 1)]
        p.masks = [MaskLayer(id: "a", name: "a", shape: .brush, adjust: LayerAdjust(tone: t))]
        try store.save(key, p, shot: shot)
        XCTAssertEqual(try marks()[CaptureRecipe.lab], 1)
        XCTAssertFalse(store.isNewer(key))
        XCTAssertEqual(store.params(key, defaults: shot), p)
        XCTAssertTrue(CaptureRecipe.isNewer(["develop": 2]))
        XCTAssertTrue(CaptureRecipe.isNewer(["hologram": 1]))
        XCTAssertFalse(CaptureRecipe.isNewer([:]))
    }

    private func painted(_ strokes: Int, points: Int, seed: Float = 0) -> DevelopParams {
        var p = shot
        p.exposure = 1 + seed
        p.masks = (0..<4).map { l in
            MaskLayer(id: "l\(l)", name: "Brush", shape: .brush, adjust: LayerAdjust(exposure: 0.3), strokes: (0..<strokes).map { s in
                BrushStroke(id: "s\(l)-\(s)", erase: false, auto: false, radius: 0.03, hardness: 40, flow: 80,
                            points: (0..<points * 2).map { (i: Int) -> Float in
                                let v: Float = Float(i * 7 + s * 13 + l) * 0.6180339
                                return (v.truncatingRemainder(dividingBy: 1) * 1e5).rounded() / 1e5
                            })
            })
        }
        return p
    }

    /** Numbers are written as they always were: by their shortest text. */
    func testNumbersAreTheirShortestText() {
        for f in [0, -0.0, 0.1, 0.37, -23.4, 0.00001, 0.000012, 1e-7, 63.99999, 64.1, 6512.3, 1 / 3, -1, 2, 100, .pi] as [Float] {
            XCTAssertEqual(Masks.num(f), Double("\(f)"), "\(f)")
        }
        for i in stride(from: -100_000, through: 200_000, by: 37) {
            let f = (Float(i) / 1e5 * 1e5).rounded() / 1e5
            XCTAssertEqual(Masks.num(f), Double("\(f)"))
        }
        var r = SystemRandomNumberGenerator()
        for _ in 0..<50_000 {
            let f = Float.random(in: -70...70, using: &r)
            XCTAssertEqual(Masks.num(f), Double("\(f)"))
        }
    }

    /** Written later, the edits are the photo's at once for everybody who asks, and the newest win. */
    func testEditsSavedSoonAreThereAtOnce() throws {
        let (store, dir) = store(), key = EditKey.asset(id: "x", raw: true)
        for i in 0..<20 {
            let p = painted(3, points: 50, seed: Float(i))
            store.saveSoon(key, p, shot: shot) { XCTAssertNil($0) }
            XCTAssertTrue(store.isEdited(key))
            if i % 4 == 0 { XCTAssertEqual(store.params(key, defaults: shot), p) }
        }
        let last = painted(3, points: 50, seed: 19)
        store.written()
        XCTAssertEqual(PhotoEditStore(dir: dir).params(key, defaults: shot), last)
        XCTAssertEqual(store.params(key, defaults: shot), last)
        // Over other defaults it isn't what was read before.
        var other = shot
        other.clipLevel = 0.7
        XCTAssertEqual(store.params(key, defaults: other)?.clipLevel, 0.7)
        // A photo as shot again has none, also when edits were still waiting.
        store.saveSoon(key, painted(3, points: 50), shot: shot) { _ in }
        store.saveSoon(key, shot, shot: shot) { XCTAssertNil($0) }
        XCTAssertFalse(store.isEdited(key))
        XCTAssertNil(store.params(key, defaults: shot))
        store.written()
        XCTAssertNil(PhotoEditStore(dir: dir).params(key, defaults: shot))
        // Taken back while they wait, and put there again.
        store.saveSoon(key, last, shot: shot) { _ in }
        let undo = try XCTUnwrap(store.takeBack(key))
        XCTAssertNil(store.params(key, defaults: shot))
        undo()
        XCTAssertEqual(store.params(key, defaults: shot), last)
    }

    /** Edits the disk refuses: the photo is what it was before. */
    func testEditsThatCannotBeWritten() throws {
        let (store, dir) = store(), key = EditKey.asset(id: "x", raw: true)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("edits"))
        let said = expectation(description: "the error")
        store.saveSoon(key, painted(1, points: 5), shot: shot) { if $0 != nil { said.fulfill() } }
        wait(for: [said], timeout: 5)
        XCTAssertFalse(store.isEdited(key))
    }

    /** Prints what painted masks cost to keep and to read. */
    func testPaintedMaskTimings() throws {
        for (strokes, points) in [(10, 200), (60, 400)] {
            let (store, _) = store(), key = EditKey.asset(id: "x", raw: true)
            let p = painted(strokes, points: points)
            func ms(_ work: () throws -> Void) rethrows -> Double {
                let t = CFAbsoluteTimeGetCurrent()
                try work()
                return (CFAbsoluteTimeGetCurrent() - t) * 1000
            }
            store.saveSoon(key, p, shot: shot) { _ in }
            store.written()
            let main = ms { store.saveSoon(key, p, shot: shot) { _ in } }, all = ms { store.written() }
            let read = ms { XCTAssertEqual(store.params(key, defaults: shot), p) }, again = ms { _ = store.params(key, defaults: shot); _ = store.isNewer(key) }
            print(String(format: "bench editor edits 4 x %d strokes of %d: caller %.2f ms, writing %.1f, reading %.1f, again %.2f", strokes, points, main, all, read, again))
        }
    }

    func testAnUntouchedPhotoReadsZero() {
        for dial in EditDial.allCases {
            let home = dial.home(shot)
            XCTAssertEqual(dial.value(shot, from: shot), home)
            XCTAssertTrue(dial.isHome(shot, shot))
            if dial != .temperature, dial != .filmGrain { XCTAssertEqual(dial.text(home), "0") }
            var p = shot
            let to = dial == .temperature ? Float(7000) : dial.major
            dial.set(to, on: &p, from: shot)
            XCTAssertEqual(dial.value(p, from: shot), to, accuracy: 0.001, dial.rawValue)
            XCTAssertFalse(dial.isHome(p, shot))
            dial.set(home, on: &p, from: shot)
            XCTAssertEqual(p, shot, "exactly as shot, not a rounded value")
        }
    }

    func testTemperature() {
        var shot = shot
        shot.temperature = 5237.4
        let d = EditDial.temperature, range = d.range(from: shot)
        XCTAssertEqual(d.text(shot.temperature), "5240K")
        // The same way on the ruler looks the same everywhere, and back is back.
        let a = d.dragged(from: 5237.4, travel: 100, in: range), b = d.dragged(from: a, travel: -100, in: range)
        XCTAssertGreaterThan(a, 5237.4)
        XCTAssertEqual(b, 5237.4, accuracy: 0.5)
        XCTAssertEqual(d.dragged(from: 5000, travel: 9000, in: range), 12000)
        XCTAssertEqual(d.dragged(from: 5000, travel: -9000, in: range), 2000)
        XCTAssertEqual(d.place(5237.4) - d.place(4000), d.place(a) - d.place(d.dragged(from: 4000, travel: 100, in: range)), accuracy: 0.1)
        var p = shot
        d.set(6123, on: &p, from: shot)
        XCTAssertEqual(p.temperature, 6100)
        d.set(5250, on: &p, from: shot)
        XCTAssertEqual(p, shot, "the nearest step to the shot's own is the shot's own")
        // A look that warms can be past the ruler's end.
        shot.temperature = 13800
        XCTAssertEqual(d.range(from: shot), 2000...13800)
        for k in stride(from: Float(2000), through: 12000, by: 90) {
            let ticks = d.ticks(at: k, reach: 170, in: range)
            XCTAssertTrue(ticks.contains { $0.label != nil }, "a number in sight at \(k)")
            let xs = ticks.filter { $0.label != nil }.map(\.x)
            for (x, y) in zip(xs, xs.dropFirst()) { XCTAssertGreaterThan(y - x, 43, "numbers don't touch at \(k)") }
        }
    }

    func testWarmthOfAJpegKeepsItsOtherValues() {
        var shot = DevelopParams()
        shot.temperature = 6504
        for w in [Float(-100), -35, 1, 60, 100] {
            var p = shot
            EditDial.warmth.set(w, on: &p, from: shot)
            XCTAssertEqual(EditDial.warmth.value(p, from: shot), w)
            XCTAssertEqual(p.temperature > shot.temperature, w > 0)
            XCTAssertEqual(p.tint, shot.tint)
        }
    }

    func testColorDials() {
        var mono = shot
        mono.saturation = -100
        XCTAssertEqual(EditDial.color(raw: true, shot: shot), [.temperature, .tint, .saturation])
        XCTAssertEqual(EditDial.color(raw: false, shot: mono), [.warmth, .tint])
        XCTAssertEqual(EditDial.temperature.on(raw: false, shot: shot), .warmth)
        XCTAssertEqual(EditDial.warmth.on(raw: true, shot: shot), .temperature)
        XCTAssertEqual(EditDial.saturation.on(raw: true, shot: mono), .temperature, "stays in the first row")
        XCTAssertEqual(EditDial.shadows.on(raw: false, shot: mono), .shadows)
    }

    func testAPairIsItsRawUnlessItsJpegWasEditedLast() throws {
        let (store, dir) = store()
        let raw = EditKey.asset(id: "P", raw: true), photo = EditKey.asset(id: "P", raw: false)
        XCTAssertTrue(store.pairIsRaw(raw: raw, photo: photo), "no edits: the RAW")
        var p = shot
        p.exposure = 1
        let early = Date(timeIntervalSinceNow: -100), late = Date(timeIntervalSinceNow: 100)
        try store.save(raw, p, shot: shot, now: early)
        try store.save(photo, p, shot: shot)
        XCTAssertFalse(store.pairIsRaw(raw: raw, photo: photo))
        let undo = store.takeBack(photo)
        XCTAssertTrue(store.pairIsRaw(raw: raw, photo: photo), "only the RAW has edits")
        undo?()
        XCTAssertFalse(store.pairIsRaw(raw: raw, photo: photo))
        try store.save(raw, p, shot: shot, now: late)
        XCTAssertTrue(store.pairIsRaw(raw: raw, photo: photo))
        store.remove(raw)
        XCTAssertFalse(PhotoEditStore(dir: dir).pairIsRaw(raw: raw, photo: photo), "after the app was ended")
    }

    /** Sessions kept by the versions whose pairs could be switched, and that came back on the tab that was open. */
    func testOldSessionOpens() throws {
        func old(_ json: String) throws -> EditSession { try JSONDecoder().decode(EditSession.self, from: Data(json.utf8)) }
        let pair = try old(#"{"item":"A","dial":"shadows","date":1000,"raw":false}"#)
        XCTAssertEqual(pair.item, "A")
        XCTAssertEqual(pair.start, .shadows)
        XCTAssertEqual(try old(#"{"item":"A","dial":"bloom","date":1000,"tab":"look","look":"effects"}"#).start, .exposure, "an effect isn't on Adjust")
    }

    /** The editor comes back on Adjust: only its own dial and curve are kept, not those of another tab. */
    func testSessionKeepsThePlaceInAdjustAlone() {
        func kept(_ tab: EditTab, _ dial: EditDial) -> EditSession { EditSession(item: "A", tab: tab, dial: dial, section: "curve", channel: "red") }
        let adjust = kept(.adjust, .noise)
        XCTAssertEqual(adjust.start, .noise)
        XCTAssertEqual(adjust.section, "curve")
        XCTAssertEqual(adjust.channel, "red")
        let tone = kept(.look, .bloom)
        XCTAssertEqual(tone.start, .exposure)
        XCTAssertNil(tone.section, "the curve of the effects' Tone")
        XCTAssertNil(tone.channel)
        XCTAssertEqual(kept(.retouch, .shadows).start, .shadows)
    }

    func testCopiesDontPairWithTheRaw() {
        func e(_ id: String, _ name: String, raw: Bool = false) -> GalleryRawEntry {
            GalleryRawEntry(id: id, displayName: name, dateAddedSeconds: 1, isRaw: raw, isVideo: false, fileExtension: (name as NSString).pathExtension)
        }
        let items = GalleryPairing.pair([e("1", "IMG_1-camera.jpg"), e("2", "IMG_1.dng", raw: true), e("3", "IMG_1-camera-edited.jpg"),
                                         e("4", "IMG_1-camera-edited.jpg"), e("5", "IMG_2.dng", raw: true), e("6", "IMG_2-edited.jpg")])
        XCTAssertEqual(items.filter { $0.kind == .rawPlusPhoto }.map(\.id), ["1"])
        XCTAssertEqual(items.count, 5)
        // The JPEG as it is, without edits: under its own name again it could take the RAW from the original.
        let copy = GalleryPairing.copyName("IMG_1-camera.jpg")
        XCTAssertEqual(copy, "IMG_1-camera-copy.jpg")
        for order in [["9", "1"], ["1", "9"]] {
            let again = GalleryPairing.pair(order.map { e($0, $0 == "9" ? copy : "IMG_1-camera.jpg") } + [e("2", "IMG_1.dng", raw: true)])
            XCTAssertEqual(again.filter { $0.kind == .rawPlusPhoto }.map(\.id), ["1"])
        }
    }

    func testRulerStaysInTheSettingsLimits() {
        var p = shot
        EditDial.shadows.set(90, on: &p, from: shot)
        XCTAssertEqual(p.shadows, 100)
        XCTAssertEqual(EditDial.shadows.range(from: shot), -175...25)
        EditDial.exposure.set(-9, on: &p, from: shot)
        XCTAssertEqual(p.exposure, -5, accuracy: 0.04)
        // 48 points are one number on the ruler.
        XCTAssertEqual(EditDial.exposure.dragged(from: 0, travel: 24, in: -5...5), 0.5)
        XCTAssertEqual(EditDial.contrast.dragged(from: 0, travel: -48, in: -100...100), -20)
        XCTAssertEqual(EditDial.contrast.dragged(from: 0, travel: 4800, in: -100...100), 100)
    }

    func testExtremeHalationDialReadsOnAndGetsItBack() throws {
        var extreme = shot
        extreme.extremeHalation = true
        let d = EditDial.halation
        XCTAssertEqual(d.value(extreme, from: extreme), 100)
        XCTAssertTrue(d.isHome(extreme, extreme))
        var off = extreme
        d.set(0, on: &off, from: extreme)
        XCTAssertFalse(off.extremeHalation)
        XCTAssertEqual(off.filmHalo, 0)
        var back = off
        d.set(d.home(extreme), on: &back, from: extreme)
        XCTAssertEqual(back, extreme)
        var mid = extreme
        d.set(40, on: &mid, from: extreme)
        XCTAssertFalse(mid.extremeHalation)
        XCTAssertEqual(mid.filmHalo, 40)
        var pasted = extreme
        d.turn(0, on: &pasted, from: extreme)
        XCTAssertEqual(pasted, extreme, "pasting effects that didn't turn it keeps it")
        var normal = shot
        d.set(100, on: &normal, from: shot)
        XCTAssertFalse(normal.extremeHalation)

        // Older CaptureRecipe.Pick JSON without extremeHalation still decodes cleanly.
        let legacyJson = Data(#"{"lookId":"portra400","strength":80,"exposureEv":0,"film":true,"mono":false}"#.utf8)
        let decoded = try JSONDecoder().decode(CaptureRecipe.Pick.self, from: legacyJson)
        XCTAssertFalse(decoded.extremeHalation)
        let roundTrip = try JSONDecoder().decode(
            CaptureRecipe.Pick.self,
            from: JSONEncoder().encode(CaptureRecipe.Pick(lookId: "portra400", strength: 80, exposureEv: 0, film: true, mono: false, extremeHalation: true))
        )
        XCTAssertTrue(roundTrip.extremeHalation)
    }

    func testValueTexts() {
        XCTAssertEqual(EditDial.exposure.text(0.7), "+0.7")
        XCTAssertEqual(EditDial.exposure.text(-0.65), "\u{2212}0.65")
        XCTAssertEqual(EditDial.exposure.text(2), "+2.0")
        XCTAssertEqual(EditDial.exposure.text(0.02), "0")
        XCTAssertEqual(EditDial.exposure.text(0.7), "+0.7")
        XCTAssertEqual(EditDial.exposure.text(0.7, turning: true), "+0.70", "as wide as +0.75")
        XCTAssertEqual(EditDial.contrast.text(7, turning: true), "+7")
        XCTAssertEqual(EditDial.highlights.text(-40), "\u{2212}40")
        XCTAssertEqual(EditDial.highlights.label(-2), "\u{2212}40")
        XCTAssertEqual(EditDial.exposure.label(1), "+1")
    }

    private func recipe(_ state: DevelopParams?) -> CaptureRecipe {
        var context = RenderContext()
        context.exactBlack = true
        context.addedBaselineEv = 1
        return CaptureRecipe(date: Date(timeIntervalSince1970: 1_798_000_000),
                             pick: .init(lookId: "portra400", strength: 80, exposureEv: 0.33, film: true, mono: false),
                             context: context, exposure: .init(captureEv: 0.33, drEv: 1), state: state.map(Edits.encodeFull))
    }

    func testCaptureRecordComesBack() throws {
        let (store, _) = store()
        let key = EditKey.asset(id: "A/L0/001", raw: true)
        try store.saveRecipe(recipe(shot), rawFile: "IMG_20261224_142500.dng")
        XCTAssertEqual(store.recipe(key, rawFile: "IMG_20261224_142500.dng")?.params(DevelopParams()), shot, "found by name until Photos has the shot")
        store.bindRecipe(rawFile: "IMG_20261224_142500.dng", to: key)
        let back = try XCTUnwrap(store.recipe(key, rawFile: "another.dng"))
        XCTAssertEqual(back.params(DevelopParams()), shot)
        XCTAssertEqual(back.pick, recipe(nil).pick)
        XCTAssertEqual(back.context, recipe(nil).context)
        XCTAssertEqual(back.exposure, recipe(nil).exposure)
        XCTAssertEqual(back.functions, CaptureRecipe.functions)
        XCTAssertEqual(back.date, recipe(nil).date)
        XCTAssertNil(store.recipe(.asset(id: "B", raw: true), rawFile: "IMG_20261224_142500.dng"), "moved, not copied")
        // A Pure RAW's record has no develop yet.
        try store.saveRecipe(recipe(nil), rawFile: "IMG_20261224_142600.dng")
        XCTAssertNil(try XCTUnwrap(store.recipe(.asset(id: "C", raw: true), rawFile: "IMG_20261224_142600.dng")).state)
        XCTAssertNil(CaptureRecipe.parse(Data("{}".utf8)))
    }

    /** The app installed again: the DNG has the record itself, with what a Pure RAW would have got. */
    func testRecordInsideTheDng() throws {
        let url = ProcessScratch.temporary.appendingPathComponent("record-\(UUID().uuidString).dng")
        try SyntheticBayerDng.build(width: 64, height: 48, pixels: [UInt16](repeating: 1500, count: 64 * 48), white: 4095).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertNil(CaptureRecipe.read(from: url))
        recipe(shot).put(into: url)
        XCTAssertEqual(CaptureRecipe.read(from: url)?.params(DevelopParams()), shot)
        var pure = recipe(nil)
        pure.undeveloped = .init(aspect: FrameAspect.square.rawValue, leakSeed: 0.25, imprint: Imprint(.date(text: "25 12 '26", style: .redLed)))
        pure.put(into: url)
        let back = try XCTUnwrap(CaptureRecipe.read(from: url))
        XCTAssertNil(back.state)
        XCTAssertEqual(back.undeveloped, pure.undeveloped)
        XCTAssertEqual(back.context, pure.context)
    }

    func testWhatIsInAJpegIsKeptBesideTheRecordOfItsRaw() throws {
        let (store, _) = store()
        let photo = EditKey.asset(id: "A", raw: false), raw = EditKey.asset(id: "A", raw: true)
        XCTAssertNil(store.baked(photo))
        try store.saveRecipe(recipe(shot), key: raw)
        store.saveBaked([.grain, .frame], key: photo)
        XCTAssertEqual(store.baked(photo), [.grain, .frame])
        XCTAssertNil(store.baked(raw))
        XCTAssertNotNil(store.recipe(raw, rawFile: "x.dng"))
        store.saveBaked([], key: photo)
        XCTAssertEqual(store.baked(photo), [], "known to have none")
        store.forget(photo)
        XCTAssertNil(store.baked(photo))
    }

    /** The camera names its file, Photos hands the name on and the gallery pairs by lower-case stems: one record for all. */
    func testRecordIsFoundUnderTheNameTheGalleryKnows() throws {
        let (store, _) = store()
        let key = EditKey.asset(id: "A", raw: true)
        try store.saveRecipe(recipe(shot), rawFile: "IMG_20261224_142500" + ".dng")
        XCTAssertNotNil(store.recipe(key, rawFile: "img_20261224_142500.DNG"))
        XCTAssertNil(store.recipe(key, rawFile: "IMG_20261224_142501.dng"))
        store.bindRecipe(rawFile: "img_20261224_142500.dng", to: key)
        XCTAssertNotNil(store.recipe(key, rawFile: "renamed.dng"))
        XCTAssertEqual(PhotoEditStore.copyId(rawFile: "IMG_20261224_142500.dng"), PhotoEditStore.copyId(rawFile: "img_20261224_142500.DNG"))
    }

    func testEditsSurviveAndRevert() throws {
        let (store, dir) = store()
        let raw = EditKey.asset(id: "A", raw: true), photo = EditKey.asset(id: "A", raw: false)
        var p = shot
        p.exposure = 1.37
        try store.save(raw, p, shot: shot)
        store.savePreview(raw, Data([1]), revision: store.revision(raw))
        XCTAssertTrue(store.isEdited(raw))
        XCTAssertFalse(store.isEdited(photo), "the pair's JPEG has edits of its own")
        // After the app was ended: a new store over the same folder.
        let again = PhotoEditStore(dir: dir)
        XCTAssertTrue(again.isEdited(raw))
        XCTAssertEqual(again.params(raw, defaults: DevelopParams()), p)
        try again.save(raw, shot, shot: shot)
        XCTAssertFalse(again.isEdited(raw), "back to as shot is no edit")
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.previewURL(raw).path))
        again.savePreview(raw, Data([1]), revision: again.revision(raw))
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.previewURL(raw).path), "a late picture of a reverted photo")
    }

    func testSessionGoesStale() {
        let (store, _) = store()
        XCTAssertNil(store.session)
        let at = Date(timeIntervalSince1970: 1000)
        let s = EditSession(item: "A", dial: "shadows", date: at)
        store.session = s
        XCTAssertEqual(store.session, s)
        XCTAssertTrue(s.isFresh(at.addingTimeInterval(599)))
        XCTAssertFalse(s.isFresh(at.addingTimeInterval(601)))
        XCTAssertFalse(s.isFresh(at.addingTimeInterval(-5)), "the clock was changed")
        store.session = nil
        XCTAssertNil(store.session)
    }

    func testDeletedPhotosKeepTheirEditsForThirtyDays() throws {
        let (store, _) = store()
        let gone = EditKey.asset(id: "gone", raw: true), here = EditKey.asset(id: "here", raw: false)
        var p = shot
        p.contrast = 30
        for k in [gone, here] { try store.save(k, p, shot: shot) }
        try store.saveRecipe(recipe(shot), key: gone)
        let day: TimeInterval = 24 * 3600
        let t = Date(timeIntervalSince1970: 0)
        store.prune(now: t) { $0.intersection(["here"]) }
        store.prune(now: t + 29 * day) { $0.intersection(["here"]) }
        XCTAssertTrue(store.isEdited(gone))
        // Recovered from Recently Deleted: the count starts over.
        store.prune(now: t + 29.5 * day) { $0 }
        store.prune(now: t + 31 * day) { $0.intersection(["here"]) }
        XCTAssertTrue(store.isEdited(gone))
        store.prune(now: t + 62 * day) { $0.intersection(["here"]) }
        XCTAssertFalse(store.isEdited(gone))
        XCTAssertNil(store.recipe(gone, rawFile: ""))
        XCTAssertTrue(store.isEdited(here))
    }

    /** On a restored phone Photos gives every photo another id: the edits that came with the backup are not dropped for that. */
    func testEditsOutliveARestoredPhone() throws {
        let (store, _) = store()
        let a = EditKey.asset(id: "a", raw: true), b = EditKey.asset(id: "b", raw: false)
        var p = shot
        p.contrast = 30
        for k in [a, b] { try store.save(k, p, shot: shot) }
        let day: TimeInterval = 24 * 3600
        let t = Date(timeIntervalSince1970: 0)
        for at in [0, 31, 62] as [Double] { store.prune(now: t + at * day) { _ in [] } }
        XCTAssertTrue(store.isEdited(a))
        XCTAssertTrue(store.isEdited(b))
        // A photo edited on the new phone doesn't start the count for the old ones.
        let new = EditKey.asset(id: "new", raw: true)
        try store.save(new, p, shot: shot)
        for at in [63, 95, 130] as [Double] { store.prune(now: t + at * day) { $0.intersection(["new"]) } }
        XCTAssertTrue(store.isEdited(a))
        XCTAssertTrue(store.isEdited(b))
    }

    func testOnlyNewRecordsAreWide() throws {
        let (store, _) = store()
        var old = recipe(nil)
        XCTAssertTrue(old.isWide, "a shot taken now")
        old.functions[CaptureRecipe.wide] = nil
        let read = try XCTUnwrap(CaptureRecipe.parse(old.json()))
        XCTAssertFalse(read.isWide)
        // Its edits, saved by today's app, stay what they were: the state itself has no mark.
        var p = DevelopParams()
        p.contrast = 5
        let key = EditKey.asset(id: "OLD", raw: true)
        try store.save(key, p, shot: DevelopParams())
        XCTAssertEqual(store.params(key, defaults: DevelopParams())?.wideColor, false)
        p.wideColor = true
        try store.save(key, p, shot: DevelopParams())
        XCTAssertEqual(store.params(key, defaults: DevelopParams())?.wideColor, true)
    }

    /** A raw without a record opens as it always did, and the record made for it says so from then on. */
    func testRawWithoutARecordStaysNarrow() throws {
        let made = CaptureRecipe.unrecorded(pick: recipe(nil).pick, context: RenderContext())
        XCTAssertFalse(made.isWide)
        XCTAssertFalse(made.isWideFilm)
        XCTAssertFalse(try XCTUnwrap(CaptureRecipe.parse(made.json())).isWide)
        XCTAssertEqual(made.functions["develop"], 1)
    }

    /** Which film tables a photo prints through is its own mark, not whatever new photos get. */
    func testFilmTablesAreRememberedPerPhoto() throws {
        var with = recipe(nil), without = recipe(nil)
        with.functions[CaptureRecipe.wideFilm] = 1
        without.functions[CaptureRecipe.wideFilm] = nil
        XCTAssertTrue(try XCTUnwrap(CaptureRecipe.parse(with.json())).isWideFilm)
        XCTAssertFalse(try XCTUnwrap(CaptureRecipe.parse(without.json())).isWideFilm)
    }

    func testThePictureFollowsTheFingerBetweenSteps() {
        let shot = DevelopParams()
        var p = shot
        EditDial.exposure.set(0.512, on: &p, from: shot, stepped: false)
        XCTAssertEqual(p.exposure, shot.exposure + 0.512, accuracy: 1e-5)
        EditDial.exposure.set(0.512, on: &p, from: shot)
        XCTAssertEqual(p.exposure, shot.exposure + 0.5, accuracy: 1e-5)
        EditDial.contrast.set(900, on: &p, from: shot, stepped: false)
        XCTAssertEqual(p.contrast, 100)
    }

    // MARK: - Copy and paste

    private let from = EditKey.asset(id: "A", raw: true)

    /** Another photo of the series: shot with other values. */
    private var other: DevelopParams {
        var p = DevelopParams()
        p.exposure = -0.8
        p.highlights = -60
        p.shadows = 12
        p.temperature = 4300
        p.tint = -6
        p.saturation = 10
        p.film = "gold200"
        p.cropLeft = 0.3
        return p
    }

    func testPasteGivesTheSameNumbersOnTheRuler() {
        var shot = shot
        shot.temperature = 5237.4
        shot.tint = 4
        var p = shot
        EditDial.exposure.set(0.7, on: &p, from: shot)
        EditDial.highlights.set(-40, on: &p, from: shot)
        EditDial.saturation.set(20, on: &p, from: shot)
        let copied = CopiedEdits(p, shot: shot, raw: true, source: from)
        let out = copied.pasted(on: other, shot: other, raw: true)
        for d in EditDial.light + [.saturation] {
            XCTAssertEqual(d.value(out.params, from: other), d.value(p, from: shot), accuracy: 0.001, d.rawValue)
        }
        // Its own look, crop and untouched white stay.
        XCTAssertEqual(out.params.film, other.film)
        XCTAssertEqual(out.params.cropLeft, other.cropLeft)
        XCTAssertEqual(out.params.temperature, other.temperature)
        XCTAssertEqual(out.params.tint, other.tint)
        XCTAssertFalse(out.whiteSkipped)
        XCTAssertEqual(copied.pasted(on: p, shot: shot, raw: true).params, p, "on the photo itself nothing changes")
    }

    func testPasteReplacesThePartsAndOnlyThem() {
        var edited = other
        EditDial.contrast.set(30, on: &edited, from: other)
        EditDial.saturation.set(15, on: &edited, from: other)
        var p = shot
        EditDial.exposure.set(1, on: &p, from: shot)
        let light = CopiedEdits(p, shot: shot, raw: true, source: from, parts: [.light]).pasted(on: edited, shot: other, raw: true).params
        // All was copied, one part of it is pasted; the rest can still be asked for.
        let some = CopiedEdits(p, shot: shot, raw: true, source: from, parts: Set(EditPart.allCases)).taking([.light])
        XCTAssertEqual(some.pasted(on: edited, shot: other, raw: true).params, light)
        XCTAssertEqual(some.taking(EditPart.usual).pasted(on: edited, shot: other, raw: true).params, CopiedEdits(p, shot: shot, raw: true, source: from).pasted(on: edited, shot: other, raw: true).params)
        XCTAssertEqual(light.contrast, other.contrast, "a zero is copied too")
        XCTAssertEqual(light.saturation, edited.saturation, "color wasn't copied")
        XCTAssertEqual(CopiedEdits(shot, shot: shot, raw: true, source: from).pasted(on: edited, shot: other, raw: true).params, other)
        XCTAssertEqual(CopiedEdits(p, shot: shot, raw: true, source: from, parts: []).pasted(on: edited, shot: other, raw: true).params, edited)
    }

    func testPastedWhiteBalance() {
        var shot = shot
        shot.temperature = 5237.4
        shot.tint = 4
        var p = shot
        EditDial.temperature.set(6500, on: &p, from: shot)
        EditDial.tint.set(10, on: &p, from: shot)
        var out = CopiedEdits(p, shot: shot, raw: true, source: from).pasted(on: other, shot: other, raw: true)
        XCTAssertEqual(out.params.temperature, 6500)
        XCTAssertEqual(out.params.tint, 14, "one white for the series: both as they are")
        // Tint alone goes over each photo's own white.
        p.temperature = shot.temperature
        out = CopiedEdits(p, shot: shot, raw: true, source: from).pasted(on: other, shot: other, raw: true)
        XCTAssertEqual(out.params.temperature, other.temperature)
        XCTAssertEqual(out.params.tint, other.tint + 10)
        // A JPEG keeps its own, also one it was given in the editor.
        var jpeg = other
        EditDial.warmth.set(25, on: &jpeg, from: other)
        out = CopiedEdits(p, shot: shot, raw: true, source: from).pasted(on: jpeg, shot: other, raw: false)
        XCTAssertEqual(out.params.temperature, jpeg.temperature)
        XCTAssertEqual(out.params.tint, jpeg.tint)
        XCTAssertTrue(out.whiteSkipped)
        XCTAssertFalse(CopiedEdits(shot, shot: shot, raw: true, source: from).pasted(on: jpeg, shot: other, raw: false).whiteSkipped, "nothing to skip")
        // A JPEG's warmth on a raw is as much warmer, inside what the ruler has.
        let warm = CopiedEdits(jpeg, shot: other, raw: false, source: from)
        out = warm.pasted(on: shot, shot: shot, raw: true)
        XCTAssertEqual(EditDial.warmth.value(out.params, from: shot), 25)
        var cold = other
        cold.temperature = 11500
        XCTAssertEqual(warm.pasted(on: cold, shot: cold, raw: true).params.temperature, 12000)
    }

    func testPasteBringsNoColourToABlackAndWhitePhoto() {
        var mono = other
        mono.saturation = -100
        var p = shot
        EditDial.saturation.set(40, on: &p, from: shot)
        XCTAssertEqual(CopiedEdits(p, shot: shot, raw: true, source: from).pasted(on: mono, shot: mono, raw: true).params, mono)
        // And its own missing saturation says nothing about another photo's.
        var vivid = other
        EditDial.saturation.set(30, on: &vivid, from: other)
        XCTAssertEqual(CopiedEdits(mono, shot: mono, raw: true, source: from).pasted(on: vivid, shot: other, raw: true).params.saturation, vivid.saturation)
    }

    func testCopyPartsRemembersTheChoice() throws {
        let name = "rb-parts-\(UUID().uuidString)"
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(CopyPartsChoice.load(d), Set(EditPart.allCases).subtracting([.crop, .heal]), "the cut and the healed spots only when they are ticked")
        CopyPartsChoice.save([.color], d)
        XCTAssertEqual(CopyPartsChoice.load(d), [.color])
        CopyPartsChoice.save([.color, .crop], d)
        XCTAssertEqual(CopyPartsChoice.load(d), [.color, .crop])
    }

    func testUndoOfAPasteAndLatePictures() throws {
        let (store, _) = store()
        let edited = EditKey.asset(id: "A", raw: true), plain = EditKey.asset(id: "B", raw: true)
        var one = shot
        one.exposure += 1
        var two = shot
        two.contrast = 33
        try store.save(edited, one, shot: shot, now: Date(timeIntervalSince1970: 1000))
        store.savePreview(edited, Data([1]), revision: store.revision(edited))
        let undos = [store.snapshot(edited), store.snapshot(plain)]
        let late = store.revision(edited)
        try store.save(edited, two, shot: shot, now: Date(timeIntervalSince1970: 2000))
        try store.save(plain, two, shot: shot, now: Date(timeIntervalSince1970: 2000))
        store.dropPreview(edited)
        store.savePreview(edited, Data([9]), revision: late)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.previewURL(edited).path), "a picture of the edits before")
        store.savePreview(edited, Data([2]), revision: store.revision(edited))
        store.savePreview(plain, Data([2]), revision: store.revision(plain))
        for undo in undos { undo() }
        XCTAssertEqual(store.params(edited, defaults: DevelopParams())?.exposure, one.exposure)
        XCTAssertEqual(store.revision(edited), Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(try Data(contentsOf: store.previewURL(edited)), Data([1]))
        XCTAssertFalse(store.isEdited(plain))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.previewURL(plain).path))
    }

    /** Levels and curves go over as they are, by a box of their own. */
    func testLevelsAndCurvesArePasted() throws {
        let shot = DevelopParams()
        var p = shot
        p.tone[levels: .rgb].black = 20
        p.exposure += 0.5
        let tone = CopiedEdits(p, shot: shot, raw: true, source: from, parts: [.tone]).pasted(on: shot, shot: shot, raw: false).params
        XCTAssertEqual(tone.tone, p.tone)
        XCTAssertEqual(tone.exposure, shot.exposure)
        let light = CopiedEdits(p, shot: shot, raw: true, source: from, parts: [.light]).pasted(on: shot, shot: shot, raw: true).params
        XCTAssertEqual(light.tone, shot.tone)
        // None of its own is copied too: it takes the other photo's away.
        XCTAssertEqual(CopiedEdits(shot, shot: shot, raw: true, source: from).pasted(on: p, shot: shot, raw: true).params.tone, shot.tone)
    }
}
