import XCTest

/** The RAW timelapse's arithmetic: frames, room, the frames' timing and the exposure that follows the light. */
final class IntervalPlanTests: XCTestCase {
    func testPaceLearnsFromExportsOfItsOwnSort() {
        let name = "series-pace-test"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        defer { store.removePersistentDomain(forName: name) }
        let pace = SeriesPace(store)
        let first = pace.perFrame(.compressed, .final), other = pace.perFrame(.compressed, .fast)
        pace.learn(.compressed, .final, frames: SeriesPace.enough - 1, seconds: 1000)
        XCTAssertEqual(pace.perFrame(.compressed, .final), first, "too short to say anything")
        pace.learn(.compressed, .final, frames: 3600, seconds: 360)
        XCTAssertEqual(pace.perFrame(.compressed, .final), 0.1, accuracy: 1e-9)
        XCTAssertEqual(pace.seconds(.compressed, .final, frames: 1800), 180)
        pace.learn(.compressed, .final, frames: 60, seconds: 12)
        XCTAssertEqual(pace.perFrame(.compressed, .final), 0.11, accuracy: 1e-9, "a short one counts for little")
        XCTAssertEqual(pace.perFrame(.compressed, .fast), other)
    }

    func testFrameCountFollowsTheFormat() {
        var s = IntervalSettings()
        s.interval = 1
        s.total = 3600
        XCTAssertEqual(s.frameCount(.compressed), 3600)
        XCTAssertEqual(s.frameCount(.proRaw), 1800)
        s.total = 0
        XCTAssertEqual(s.frameCount(.compressed), 3600, "an hour of an endless one")
    }

    func testForecast() {
        var s = IntervalSettings()
        XCTAssertEqual(s.frames, 3600)
        XCTAssertEqual(IntervalForecast.clock(IntervalForecast.clipSeconds(frames: 3600)), "2:00")
        XCTAssertEqual(IntervalForecast.clock(IntervalForecast.clipSeconds(frames: 960)), "0:32")
        XCTAssertFalse(s.smooth, "smooth exposure is off until it is asked for")
        s.total = 0
        XCTAssertNil(s.frames)
        s.total = 1800
        s.interval = 1
        s.format = .proRaw
        XCTAssertEqual(s.frames, 900, "ProRAW isn't promised at 1 s")
    }

    func testRoom() {
        XCTAssertEqual(IntervalForecast.framesThatFit(freeBytes: 9_000_000_000, bytesPerFrame: 8_000_000), 1000)
        XCTAssertEqual(IntervalForecast.framesThatFit(freeBytes: 500_000_000, bytesPerFrame: 8_000_000), 0)
        var s = IntervalSettings()
        s.frameBytes[IntervalFormat.compressed.rawValue] = 10_000_000
        XCTAssertEqual(s.bytes(.compressed), 36_000_000_000)
    }

    /** What is missing, with the space the app leaves free counted in. */
    func testMissingSpace() {
        XCTAssertEqual(IntervalForecast.missing(35_000_000_000, freeBytes: 12_000_000_000), 24_000_000_000)
        XCTAssertEqual(IntervalForecast.missing(35_000_000_000, freeBytes: 36_000_000_000), 0)
    }

    func testDarkSeriesDoesNotShrinkTheEstimate() {
        var s = IntervalSettings()
        s.frameBytes[IntervalFormat.heic.rawValue] = 1_200_000
        XCTAssertEqual(s.bytesPerFrame(.heic), IntervalFormat.heic.typicalBytes)
        s.frameBytes[IntervalFormat.heic.rawValue] = 3_000_000
        XCTAssertEqual(s.bytesPerFrame(.heic), 3_000_000)
    }

    /** The phone's odd frames go back to their neighbours; a sunset, a lamp and a raw series stay as they are. */
    func testLevelling() throws {
        func log(_ light: [Double?]) -> [Int: IntervalFrame] {
            Dictionary(uniqueKeysWithValues: light.enumerated().map { ($0.offset, IntervalFrame(n: $0.offset, t: 0, ev: 0, light: $0.element)) })
        }
        var odd: [Double] = Array(repeating: -4, count: 60)
        for i in [0, 8, 18, 19, 59] { odd[i] += 0.2 }
        let c = SeriesLevel.corrections(log(odd))
        for i in 0..<60 { XCTAssertEqual(odd[i] + (c[i] ?? 0), -4, accuracy: 1e-9, "\(i)") }
        let sunset = (0..<100).map { -2 - Double($0) * 0.05 }
        for (_, d) in SeriesLevel.corrections(log(sunset)) { XCTAssertEqual(d, 0, accuracy: 0.11) }
        XCTAssertEqual(try XCTUnwrap(SeriesLevel.corrections(log(sunset))[50]), 0, accuracy: 1e-9)
        let lamp = (0..<100).map { $0 < 50 ? -4.0 : -3.8 }
        for (_, d) in SeriesLevel.corrections(log(lamp)) { XCTAssertEqual(d, 0, accuracy: 1e-9) }
        var flash = Array(repeating: -4.0, count: 40); flash[20] = -2
        XCTAssertNil(SeriesLevel.corrections(log(flash))[20])
        XCTAssertTrue(SeriesLevel.corrections(log(Array(repeating: nil, count: 20))).isEmpty)
        // A line written before frames were measured.
        XCTAssertNil(try JSONDecoder().decode(IntervalFrame.self, from: Data(#"{"n":1,"t":5,"ev":0}"#.utf8)).light)
    }

    func testFormats() {
        XCTAssertEqual(IntervalFormat.allCases.map { IntervalFrame.fileName(7, $0) }, ["00007.heic", "00007.jpg", "00007.dng", "00007.dng"])
        let s = IntervalSettings()
        XCTAssertEqual(IntervalFormat.allCases.map(s.bytes), IntervalFormat.allCases.map(s.bytes).sorted(), "from the lightest to the heaviest")
        XCTAssertEqual(IntervalFormat.allCases.filter(\.isRaw), [.compressed, .proRaw])
    }

    func testStoredSettingsSurviveUnknownValues() throws {
        let json = Data(#"{"interval": 7, "total": 3600, "format": "tiff", "smooth": true}"#.utf8)
        let s = try JSONDecoder().decode(IntervalSettings.self, from: json)
        XCTAssertEqual(s.interval, 5)
        XCTAssertEqual(s.total, 3600)
        XCTAssertEqual(s.format, .compressed)
        XCTAssertFalse(s.smooth, "never remembered")
        XCTAssertEqual(try JSONDecoder().decode(IntervalSettings.self, from: JSONEncoder().encode(s)), s)
    }

    func testSlotsDoNotDrift() {
        let clock = IntervalClock(interval: 5, slots: 4)
        XCTAssertEqual(clock.next(after: -1, elapsed: 0), 0)
        // The frame took 1.2 s: the next is still due at 5 s, not at 6.2 s.
        XCTAssertEqual(clock.next(after: 0, elapsed: 1.2), 1)
        XCTAssertEqual(clock.time(of: 1), 5)
        // A capture that hung past slot 2 gives it up.
        XCTAssertEqual(clock.next(after: 1, elapsed: 12.5), 3)
        XCTAssertNil(clock.next(after: 3, elapsed: 16))
        XCTAssertEqual(IntervalClock(interval: 5, slots: nil).next(after: 9_999, elapsed: 50_000), 10_000)
    }

    /** A sunset of 8 EV over 2 hours: the picture's brightness never jumps and follows the light in the end. */
    func testSunset() {
        let start = ExposureRamp.Exposure(seconds: 1.0 / 500, iso: 50)
        var ramp = ExposureRamp(start: start, isoRange: 50...6400, secondsRange: 1.0 / 8000...1, interval: 5)
        var last = 0.0, worst = 0.0, lag = 0.0
        for i in 0..<1440 {
            let light = -8 * Double(i) / 1440
            // A cloud's flicker on the metering.
            let flicker = i % 7 == 0 ? 0.2 : 0
            let e = ramp.advance(offset: light + ramp.targetEv + flicker)
            worst = max(worst, abs(ramp.targetEv - last))
            last = ramp.targetEv
            lag = max(lag, abs(light + ramp.targetEv))
            XCTAssertEqual(log2(e.gain / start.gain), ramp.targetEv, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(e.seconds, 0.5 + 1e-9)
        }
        XCTAssertLessThanOrEqual(worst, ramp.maxStep + 1e-9)
        XCTAssertLessThan(lag, 0.35)
        XCTAssertGreaterThan(ramp.targetEv, 7.6)
    }

    func testSunriseLowersIsoFirst() {
        let start = ExposureRamp.Exposure(seconds: 0.4, iso: 800)
        var ramp = ExposureRamp(start: start, isoRange: 50...6400, secondsRange: 1.0 / 8000...1, interval: 10)
        for _ in 0..<20 { _ = ramp.advance(offset: 2 + ramp.targetEv) }
        XCTAssertEqual(ramp.targetEv, 0, accuracy: 0.05, "the offset at the start is the exposure that was asked for")
        for _ in 0..<100 { _ = ramp.advance(offset: 4 + ramp.targetEv) }
        XCTAssertEqual(ramp.targetEv, -2, accuracy: 0.05)
        XCTAssertEqual(ramp.exposure.seconds, 0.4, accuracy: 1e-6)
        XCTAssertEqual(ramp.exposure.iso, 200, accuracy: 8)
    }

    /** Only what the phone missed is taken out of the frame, never the light the ramp added. */
    func testCorrectionIsTheRestOnly() {
        let start = ExposureRamp.Exposure(seconds: 0.01, iso: 100)
        let applied = ExposureRamp.Exposure(seconds: 0.02, iso: 97)
        XCTAssertEqual(ExposureRamp.correctionEv(targetEv: 1, applied: applied, start: start), 1 - log2(1.94), accuracy: 1e-9)
        XCTAssertEqual(ExposureRamp.correctionEv(targetEv: 1, applied: .init(seconds: 0.02, iso: 100), start: start), 0, accuracy: 1e-9)
    }

    /** A frame that can't be read: the one before stands in, those before the first are owed to it. */
    func testUnreadableFramesAreStoodInFor() throws {
        struct Bad: Error {}
        var gaps = SeriesGaps<Int>(frames: 100)
        XCTAssertEqual(try gaps.next(.failure(Bad())), [])
        XCTAssertEqual(try gaps.next(.success(1)), [1, 1])
        XCTAssertEqual(try gaps.next(.failure(Bad())), [1])
        XCTAssertEqual(try gaps.next(.success(3)), [3])
        XCTAssertEqual(gaps.missing, 2)
        XCTAssertNoThrow(try gaps.end())
    }

    /** A drive or a look that is broken is not a few bad frames. */
    func testTooManyUnreadableFramesFailTheExport() throws {
        struct Bad: Error {}
        var inARow = SeriesGaps<Int>(frames: 1000)
        _ = try inARow.next(.success(0))
        for _ in 0..<5 { _ = try inARow.next(.failure(Bad())) }
        XCTAssertThrowsError(try inARow.next(.failure(Bad())))

        var nothing = SeriesGaps<Int>(frames: 3)
        for _ in 0..<3 { _ = try nothing.next(.failure(Bad())) }
        XCTAssertThrowsError(try nothing.end())
    }
}
