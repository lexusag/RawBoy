import XCTest
@testable import RawBoyEngine

/** The effects RawBoy Camera keeps with a photo: its light leak, its frame or date stamp, and what a JPEG has in it already. */
final class PhotoEffectsTests: XCTestCase {
    private func facts() -> ImprintFacts {
        var f = ImprintFacts(date: Date(timeIntervalSince1970: 1_798_200_000), exposureTime: 0.008, fNumber: 1.78, focalLength: 24, iso: 125)
        f.frameNumber = 7
        f.mode = "FILM"
        f.compensationEv = -0.33
        f.spotMetered = true
        return f
    }

    private func roundTrip(_ p: DevelopParams) throws -> DevelopParams {
        let json = try JSONSerialization.data(withJSONObject: Edits.encodeFull(p))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        return try XCTUnwrap(Edits.decodeFull(state, defaults: DevelopParams()))
    }

    func testTheSameStateReadTwiceIsTheSameEdit() throws {
        var p = DevelopParams()
        p.anotherLeak(width: 4000, height: 3000, shortSideSprockets: false, seed: 0.3)
        p.imprint = ImprintStyle().imprint(.contax645, facts())
        XCTAssertEqual(try roundTrip(p), p)
        XCTAssertEqual(try roundTrip(p), try roundTrip(p))
        p.setLeakStrength(35)
        p.setLeak(on: false)
        p.setImprint(on: false)
        let back = try roundTrip(p)
        XCTAssertEqual(back, p)
        XCTAssertEqual(back.leakStrength, 35)
        XCTAssertFalse(back.leakOn)
        XCTAssertEqual(back.imprint?.on, false)
    }

    func testOldEditsHaveNoneAndNewOnesSayTheyNeedThisVersion() throws {
        var p = DevelopParams()
        XCTAssertNil(Edits.encodeFull(p)["imprint"])
        XCTAssertNil(CaptureRecipe.functions(of: p)[CaptureRecipe.effects])
        p.filmLeaks = [FilmLeaks.randomForCamera(aspect: 1.33, seed: 0.2, shortSideSprockets: false)]
        XCTAssertNil(FilmLeaks.toJson(p.filmLeaks)[0]["strength"], "a leak as the camera made it is written as before")
        XCTAssertNil(CaptureRecipe.functions(of: p)[CaptureRecipe.effects])
        p.setLeakStrength(50)
        XCTAssertEqual(CaptureRecipe.functions(of: p)[CaptureRecipe.effects], 1)
        XCTAssertFalse(CaptureRecipe.isNewer(CaptureRecipe.functions(of: p)))
    }

    func testLeakStrengthTurnsAllOfItDown() {
        var leak = FilmLeaks.randomForCamera(aspect: 1.33, seed: 0.2, shortSideSprockets: false)
        leak.warmth = 40
        leak.fade = 20
        let full = FilmLeaks.pack([leak], imageWidth: 400, imageHeight: 300)
        leak.strength = 50
        let half = FilmLeaks.pack([leak], imageWidth: 400, imageHeight: 300)
        XCTAssertEqual(half.tint[3], full.tint[3] / 2, accuracy: 1e-6)
        for i in 0..<4 { XCTAssertEqual(half.grade[i], full.grade[i] / 2, accuracy: 1e-6) }
        XCTAssertEqual(half.box, full.box)
        leak.strength = 0
        XCTAssertTrue(FilmLeaks.isIdentity(leak))
    }

    func testAnotherLeakKeepsTheStrengthAndIsNew() {
        var p = DevelopParams()
        p.anotherLeak(width: 4000, height: 3000, shortSideSprockets: false)
        XCTAssertEqual(p.leakStrength, DevelopParams.newLeakStrength)
        p.setLeakStrength(25)
        let first = p.filmLeaks[0]
        p.anotherLeak(width: 4000, height: 3000, shortSideSprockets: false)
        XCTAssertEqual(p.filmLeaks.count, 1)
        XCTAssertEqual(p.leakStrength, 25)
        XCTAssertNotEqual(p.filmLeaks[0].seed, first.seed)
        XCTAssertTrue(p.leakOn)
    }

    func testBakedListIsWhatThePictureHas() {
        var p = DevelopParams()
        p.grain = 0
        p.bloom = 0
        XCTAssertEqual(BakedEffect.of(p), [], "filmGrain and halation have values without a film too")
        p.grain = 20
        p.film = "gold200"
        XCTAssertEqual(BakedEffect.of(p), [.film, .grain, .halation])
        p.filmGrain = 0
        p.halation = 0
        p.bloom = 10
        p.anotherLeak(width: 4000, height: 3000, shortSideSprockets: false, seed: 0.4)
        p.imprint = ImprintStyle().imprint(.dateStamp, facts())
        XCTAssertEqual(BakedEffect.of(p), [.film, .bloom, .leak, .date])
        p.setLeak(on: false)
        p.setImprint(on: false)
        XCTAssertEqual(BakedEffect.of(p), [.film, .bloom])
    }

    /** A film on a JPEG brings its grain and halation, but not to a picture that has them. */
    func testALookIsNotPutOnWithWhatThePictureHas() throws {
        let film = LookBase.without([.film, .frame], filmed)
        XCTAssertEqual(film, filmed)
        let bare = LookBase.without([.grain, .halation], filmed)
        XCTAssertEqual(BakedEffect.of(bare), [.film])
        XCTAssertEqual(bare.film, filmed.film)
    }

    private var filmed: DevelopParams {
        var p = DevelopParams()
        p.film = "portra800"
        p.filmGrain = 80
        return p
    }

    func testBakedCommentReadsBack() {
        for effects in [Set<BakedEffect>(), [.film, .grain], Set(BakedEffect.allCases)] {
            XCTAssertEqual(BakedEffect.parse(BakedEffect.comment(effects)), effects)
        }
        XCTAssertNil(BakedEffect.parse(nil))
        XCTAssertNil(BakedEffect.parse("Shot by the sea"))
    }

    func testImprintFollowsTheCamerasFieldsAndFacts() {
        var style = ImprintStyle()
        style.fields = [.iso, .shutter]
        guard case let .frame(info)? = style.imprint(.pentax645, facts())?.content else { return XCTFail("no frame") }
        XCTAssertEqual(info.iso, 125)
        XCTAssertEqual(info.exposureTime, 0.008)
        XCTAssertNil(info.fNumber)
        XCTAssertNil(info.date)
        XCTAssertNil(style.imprint(.dateStamp, ImprintFacts()), "nobody knows the date")
        XCTAssertNil(style.imprint(.none, facts()))
    }

    func testImprintFromElsewhereIsChecked() throws {
        let good = try XCTUnwrap(ImprintStyle().imprint(.pentax645, facts())?.toJson() as? [String: Any])
        XCTAssertNotNil(Imprint.parse(good))
        let long = Imprint(.date(text: String(repeating: "8", count: 5000), style: .classic))
        XCTAssertNil(Imprint.parse(long.toJson()))
        XCTAssertNil(Imprint.parse(Imprint(.frame(Pentax645Info(iso: 1e300))).toJson()))
        XCTAssertNil(Imprint.parse(["on": true]))
    }

    func testEveryFormatSaysWhatIsInIt() throws {
        let url = ProcessScratch.temporary.appendingPathComponent("baked-\(UUID().uuidString).dng")
        try SyntheticBayerDng.build(width: 64, height: 48, pixels: [UInt16](repeating: 1500, count: 64 * 48), white: 4095).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = try RawImage.open(url: url)
        defer { image.close() }
        let copy = WorkingCopy(image, context: RenderContext())
        for format in ExportFormat.allCases {
            for effects in [[], [.film, .leak, .date]] as [Set<BakedEffect>] {
                var s = ExportSettings(format: format, jpegEncoder: .jpegli)
                s.comment = BakedEffect.comment(effects)
                let out = try Exporter().export(image, sourceName: "baked", params: copy.shaderParams(copy.defaults, lut: nil, film: nil), settings: s)
                defer { try? FileManager.default.removeItem(at: out) }
                XCTAssertEqual(BakedEffect.read(out), effects, "\(format)")
            }
        }
        XCTAssertNil(BakedEffect.read(url), "a file that doesn't say")
    }

    func testPureRawGetsItsCropLeakAndFrameWhenOpened() {
        var u = CaptureRecipe.Undeveloped()
        XCTAssertEqual(u.applied(to: DevelopParams(), width: 4000, height: 3000), DevelopParams())
        u.aspect = FrameAspect.square.rawValue
        u.leakSeed = 0.6
        u.imprint = ImprintStyle().imprint(.dateStamp, facts())
        let p = u.applied(to: DevelopParams(), width: 4000, height: 3000)
        XCTAssertEqual(p.crop.width * 4000, p.crop.height * 3000, accuracy: 1)
        XCTAssertEqual(p.imprint, u.imprint)
        XCTAssertEqual(p.filmLeaks.count, 1)
        XCTAssertEqual(p.leakStrength, 100)
        var eh = DevelopParams()
        eh.extremeHalation = true
        XCTAssertTrue(BakedEffect.of(eh).contains(.halation))
    }
}
