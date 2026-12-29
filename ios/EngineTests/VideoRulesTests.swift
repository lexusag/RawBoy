import XCTest

/** Video mode's rules behind formats, versions, captions, covers, sound and dragging (`Desktop/Video/`, pure). */
final class VideoRulesTests: XCTestCase {
    private func project(_ durations: [Double]) -> VideoProject {
        var p = VideoProject()
        p.clips = durations.enumerated().map { VideoClip(path: "/clips/c\($0.offset).mov", sourceDuration: $0.element) }
        return p
    }

    // MARK: Words out of the apps' way

    func testWordsMoveOutOfWhatTheAppsDrawOver() throws {
        let reels = try XCTUnwrap(VideoDestination.all.first { $0.id == "reels" }), safe = try XCTUnwrap(reels.safe)
        var p = project([4, 4])
        p.width = 1920
        p.height = 1080
        p.transcripts[p.clips[0].path] = VideoTranscript(language: "en", words: [VideoWord(from: 0.1, to: 0.9, text: "Ready")])
        p.captions.burnIn = true
        p.titles = [VideoTitle(start: 0, text: "Name\nRole", style: .lowerThird), VideoTitle(start: 1, text: "Middle")]
        p.titles[1].place.y = 0.4
        let v = VideoVersion(name: "9:16", width: 1080, height: 1920)
        p.versions = [v]
        XCTAssertNil(reels.coveredWords(p), "a wide picture isn't shown there")
        XCTAssertNotNil(reels.coveredWords(p.applied(v.id)))

        let main = p.applied(nil)
        p.freeWords(in: v.id, from: safe)
        let up = p.applied(v.id)
        XCTAssertNil(reels.coveredWords(up))
        XCTAssertLessThan(up.captions.y, 1 - safe.bottom)
        XCTAssertLessThan(up.titles[0].place.y, up.captions.y, "the title goes above the captions")
        XCTAssertEqual(up.titles[1].place.y, 0.4, "what was free stays")
        XCTAssertEqual(p.applied(nil).captions.y, main.captions.y, "the main version is left alone")
        XCTAssertEqual(p.applied(nil).titles, main.titles)
    }

    func testANewNameIsNotOverTheCaptions() {
        var p = project([4, 4])
        p.width = 1920
        p.height = 1080
        p.titles = [VideoTitle(start: 0, text: "Name\nRole", style: .lowerThird), VideoTitle(start: 1, text: "Middle")]
        p.versions = [VideoVersion(name: "9:16", width: 1080, height: 1920)]
        let before = p
        p.liftOverCaptions(p.titles[0].id, in: nil)
        XCTAssertEqual(p, before, "there are no captions")
        p.transcripts[p.clips[0].path] = VideoTranscript(language: "en", words: [VideoWord(from: 0.1, to: 0.9, text: "Ready")])
        p.captions.burnIn = true
        for v in [nil, p.versions[0].id] {
            for t in p.titles { p.liftOverCaptions(t.id, in: v) }
            let q = p.applied(v), short = Double(min(q.width, q.height)) / Double(q.height)
            let name: Double = 1.2 * q.titles[0].style.size, spoken: Double = 1.2 * q.captions.style.size * q.captions.scale
            XCTAssertLessThan(q.titles[0].place.y + (name + spoken) * short, q.captions.y)
            XCTAssertEqual(q.titles[0].place.x, 0.3)
            XCTAssertEqual(q.titles[1].place.y, 0.5, "what was free stays")
        }
    }

    func testClipsMoveTogether() {
        var p = project([1, 1, 1, 1, 1])
        let ids = p.clips.map(\.id)
        func order() -> [Int] { p.clips.compactMap { c in ids.firstIndex(of: c.id) } }
        VideoDrag.reorder(&p, moving: [ids[0], ids[2]], toGap: 4)
        XCTAssertEqual(order(), [1, 3, 0, 2, 4])
        VideoDrag.reorder(&p, moving: [ids[0], ids[2]], toGap: 0)
        XCTAssertEqual(order(), [0, 2, 1, 3, 4])
        VideoDrag.reorder(&p, moving: [ids[1], ids[4]], toGap: 99)
        XCTAssertEqual(order(), [0, 2, 3, 1, 4])
    }

    func testAFlatRecordingIsNoticed() {
        /** Grey steps from [dark] to [light] with a little of one colour in them. */
        func picture(_ dark: Float, _ light: Float, _ colour: Float) -> [SIMD3<Float>] {
            (0..<1000).map { let y = dark + (light - dark) * Float($0) / 999; return SIMD3(y * (1 + colour), y, y * (1 - colour)) }
        }
        XCTAssertTrue(VideoColour.isFlat(picture(0.12, 0.7, 0.06)))
        XCTAssertFalse(VideoColour.isFlat(picture(0.01, 0.95, 0.06)), "a normal picture")
        XCTAssertFalse(VideoColour.isFlat(picture(0.12, 0.7, 0.4)), "strong colours")
        XCTAssertFalse(VideoColour.isFlat(picture(0.4, 0.45, 0)), "a plain wall")
    }

    // MARK: Time

    func testBroadcastRatesAreExactAndWholeTicks() {
        XCTAssertEqual(VideoRate.exact(29.97), 30_000.0 / 1001, accuracy: 1e-12)
        XCTAssertEqual(VideoRate.exact(23.976), 24_000.0 / 1001, accuracy: 1e-12)
        XCTAssertEqual(VideoRate.exact(25), 25)
        for fps in VideoProject.frameRates {
            let ticks = Double(VideoRate.timescale) / VideoRate.exact(fps)
            XCTAssertEqual(ticks, ticks.rounded(), accuracy: 1e-9, "\(fps)")
            XCTAssertEqual(VideoRate.frameTicks(fps), Int64(ticks.rounded()))
        }
        XCTAssertEqual(VideoRate.nearest(29.97003), 29.97)
        XCTAssertEqual(VideoRate.nearest(29.999), 30)
        XCTAssertEqual(VideoRate.nearest(240), 60)
        XCTAssertEqual(VideoRate.nearest(0), 30)
        XCTAssertEqual(VideoRate.label(29.97), "29.97")
        XCTAssertEqual(VideoRate.label(25), "25")
    }

    func testOldProjectsKeepTheirRateAndMarkers() throws {
        let p = try VideoProject.decode(Data(#"{"version":2,"fps":25,"markers":[1,2.5],"clips":[{"path":"a.mov","sourceOut":3}]}"#.utf8))
        XCTAssertEqual(p.fps, 25)
        XCTAssertEqual(p.markers, [1, 2.5])
        XCTAssertEqual(p.clips[0].fill, .crop)
        XCTAssertTrue(p.versions.isEmpty)
    }

    func testEverythingSurvivesSaving() throws {
        var p = project([4, 3])
        p.fps = 29.97
        p.markers = [1, VideoMarker(time: 2, name: "Intro")]
        p.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 0, to: 4)
        p.clips[0].covers = [VideoCover(kind: .leak, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.1, h: 0.1)]))]
        p.clips[0].covers[0].found = .groin
        p.clips[0].covers[0].edge = 10
        p.clips[0].covers[0].blades = 6
        p.clips[0].covers[0].leak.type = "fog"
        p.clips[0].covers[0].leak.angle = 77
        p.clips[0].covers[0].flare.tint = 40
        p.clips[1].hold = 2
        p.clips[1].voice = VideoVoice(path: "/clips/RawBoy Proxies/c1.m4a")
        p.titles = [VideoTitle(start: 1, text: "Привіт", style: .lowerThird)]
        p.overlays = [VideoOverlay(light: .flare, start: 1, seconds: 2, seed: 4)]
        p.transcripts = ["/clips/c0.mov": VideoTranscript(language: "uk", words: [VideoWord(from: 0, to: 1, text: "Так.")])]
        p.speech = ["/clips/c0.mov": [[0, 1]]]
        var v = VideoVersion(name: "Vertical", width: 1080, height: 1920)
        v.framings[p.clips[0].id.uuidString] = VideoFraming(crop: VideoCrop(zoom: 1.2, centerX: 0.3, centerY: 0.5), fill: .blur)
        v.hidden = [p.clips[1].id.uuidString]
        p.versions = [v]
        let folder = URL(fileURLWithPath: "/clips")
        let saved = try p.relativized(to: folder).encoded()
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("/clips/"))
        XCTAssertEqual(try VideoProject.decode(saved).resolved(from: folder), p)
    }

    func testShownMomentsAreEvenAndBelongToTheClip() {
        var c = VideoClip(path: "/a.mov", sourceDuration: 10)
        c.sourceIn = 2
        c.sourceOut = 4
        c.speed = 0.3
        let t = c.shownMoments(from: 1.75, to: 4.25, fps: 30)
        for (a, b) in zip(t, t.dropFirst()) { XCTAssertEqual(b - a, 0.01, accuracy: 1e-9) }
        // The clip's own first frame is one of them.
        XCTAssertLessThan(t.map { abs($0 - 2) }.min() ?? 1, 1e-9)
        XCTAssertGreaterThanOrEqual(t[0], 1.75 - 1e-9)
        XCTAssertLessThan(t[0], 1.76)
        // Along a ramp each one is what the timeline shows at that frame.
        c.ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 2, to: 4)
        let r = c.shownMoments(from: 2, to: 4, fps: 29.97)
        XCTAssertEqual(Double(r.count), c.duration * VideoRate.exact(29.97), accuracy: 1.01)
        for n in stride(from: 0, to: r.count, by: 7) { XCTAssertEqual(r[n], c.sourceTime(at: Double(n) / VideoRate.exact(29.97)), accuracy: 1e-6) }
        // Both halves of a cut clip still go by the same recipe.
        var half = c
        half.sourceIn = 3
        XCTAssertEqual(half.betweenRecipe(fps: 30), c.betweenRecipe(fps: 30))
        half.speed = 0.5
        XCTAssertNotEqual(half.betweenRecipe(fps: 30), c.betweenRecipe(fps: 30))
    }

    // MARK: Dropped frames

    /** Frame times at [fps] without those numbered in [left]. */
    private func times(_ count: Int, fps: Double = 30, without left: Set<Int> = []) -> [Double] {
        (0..<count).filter { !left.contains($0) }.map { Double($0) / fps }
    }

    func testMissingFramesAreFoundByTheirTimes() {
        let d = VideoDrops(times: times(120, without: [10, 50, 51, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89]))
        XCTAssertEqual(d.step, 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(d.holes.map(\.missing), [1, 2])
        XCTAssertEqual(d.holes[1].from, 49.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(d.holes[1].to, 52.0 / 30, accuracy: 1e-9)
        for (m, k) in zip(d.holes[1].moments, [50.0, 51]) { XCTAssertEqual(m, k / 30, accuracy: 1e-9) }
        // A third of a second is too long to make up.
        XCTAssertEqual(d.long.map(\.missing), [10])
        // Times that waver a little, as phones write them, miss nothing; no frames at all neither.
        let wavering = times(90).enumerated().map { (k, t) -> Double in k % 3 == 0 ? t + 0.004 : t - 0.003 }
        XCTAssertEqual(VideoDrops(times: wavering).holes, [])
        XCTAssertEqual(VideoDrops(times: []).holes, [])
        XCTAssertEqual(VideoDrops(times: [0]).holes, [])
    }

    func testRepeatedFramesCountOnlyWhereThePictureJumpsAfterThem() {
        let t = times(90)
        var c = t.indices.map { 0.01 + 0.002 * sin(Double($0)) }
        c[0] = 0
        // Frame 20 shows 19 again, 40 and 41 show 39.
        c[20] = 0.0002
        c[21] = 0.019
        (c[40], c[41], c[42]) = (0, 0.0004, 0.026)
        let d = VideoDrops(times: t, changes: c)
        XCTAssertEqual(d.holes, [VideoHole(from: t[19], to: t[21], missing: 1), VideoHole(from: t[39], to: t[42], missing: 2)])
        XCTAssertEqual(VideoDrops(times: t).holes, [])
        // 24 frames stored as 30: every fifth repeats, and what follows moves on as usual.
        let film = t.indices.map { $0 % 5 == 4 ? 0.0001 : 0.01 }
        XCTAssertEqual(VideoDrops(times: t, changes: film).holes, [])
        // Nothing moves: a frame can't be told from its neighbour.
        var still = [Double](repeating: 0.0006, count: 90)
        still[30] = 0
        still[31] = 0.001
        XCTAssertEqual(VideoDrops(times: t, changes: still).holes, [])
        // One repeated and one left out next to each other are one hole.
        var both = [Double](repeating: 0.01, count: 89)
        both[20] = 0
        both[21] = 0.024
        let hole = VideoDrops(times: times(90, without: [21]), changes: both).holes
        XCTAssertEqual(hole.map(\.missing), [2])
        XCTAssertEqual(hole[0].from, 19.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(hole[0].to, 22.0 / 30, accuracy: 1e-9)
    }

    func testOnlyShortStretchesComeFromThePatch() {
        let d = VideoDrops(times: times(300, without: [30, 33, 150]))
        let w = d.wanted(from: 0, to: 10, length: 10, handle: 0.25)
        XCTAssertEqual(w?.from, 0)
        XCTAssertEqual(w?.to, 10)
        let copy = VideoPatchCopy(path: "/p.mov", from: 0, to: 10, holes: w?.holes ?? [])
        // Two near each other share a stretch.
        XCTAssertEqual(copy.stretches.count, 2)
        XCTAssertEqual(copy.start, 29.0 / 30, accuracy: 1e-9)
        for (a, b) in [(0.0, 10.0), (1.0, 5.0), (1.05, 1.1), (29.0 / 30, 34.0 / 30), (2, 4), (0, 1.0005), (5.0335, 6)] {
            let p = copy.pieces(from: a, to: b)
            XCTAssertEqual(p.first?.from, a)
            XCTAssertEqual(p.last?.to, b)
            for (x, y) in zip(p, p.dropFirst()) {
                XCTAssertEqual(x.to, y.from)
                XCTAssertNotEqual(x.patched, y.patched)
            }
            for x in p { XCTAssertGreaterThan(x.to, x.from) }
            // Every missing frame is shown from the patch for as long as it lasts.
            for h in copy.holes {
                for m in h.moments where m > a + 0.002 && m < b - 0.002 {
                    XCTAssertTrue(p.contains { $0.patched && $0.from <= m && (m < $0.to) }, "\(m) in \(a)-\(b)")
                }
            }
        }
        XCTAssertEqual(copy.pieces(from: 2, to: 4).map(\.patched), [false])
        XCTAssertEqual(copy.pieces(from: 0, to: 10).map(\.patched), [false, true, false, true, false])
        // A change of file falls where both show the same frame.
        for s in copy.stretches {
            XCTAssertGreaterThan(s.enter, s.from + 0.005)
            XCTAssertLessThan(s.enter, s.from + 1.0 / 30 - 0.005)
            XCTAssertGreaterThan(s.leave, s.to + 0.005)
            XCTAssertLessThan(s.leave, s.to + 1.0 / 30 - 0.005)
        }
        // Nothing missing in the part a clip plays: no copy. Much missing in a long file: only the clip's part.
        XCTAssertNil(d.wanted(from: 2, to: 4, length: 10, handle: 0.25))
        let dark = VideoDrops(times: times(9000, without: Set(stride(from: 1, to: 9000, by: 3))))
        let part = dark.wanted(from: 100, to: 104, length: 300, handle: 0.25)
        XCTAssertEqual(part?.from, 99.75)
        XCTAssertEqual(part?.to, 104.25)
        XCTAssertEqual(part?.holes.count ?? 0, 45, accuracy: 2)
        let short = VideoPatchCopy(path: "/p.mov", from: 99.75, to: 104.25, holes: part?.holes ?? [])
        XCTAssertTrue(short.serves(100, 104, dark.holes(from: 100, to: 104)))
        XCTAssertFalse(short.serves(100, 105, dark.holes(from: 100, to: 105)))
    }

    func testPatchesStayWithTheClip() throws {
        var p = VideoProject()
        var c = VideoClip(path: "/v/a.mov", sourceDuration: 10)
        XCTAssertFalse(try JSONDecoder().decode(VideoClip.self, from: Data("{\"path\":\"/a.mov\"}".utf8)).patches)
        c.patches = true
        c.patched = VideoPatchCopy(path: "/v/RawBoy Proxies/a (patched).mov", from: 0, to: 10, holes: [VideoHole(from: 1, to: 1.1, missing: 2)])
        p.clips = [c]
        let folder = URL(fileURLWithPath: "/v")
        let saved = p.relativized(to: folder)
        XCTAssertEqual(saved.clips[0].patched?.path, "RawBoy Proxies/a (patched).mov")
        let opened = try JSONDecoder().decode(VideoProject.self, from: JSONEncoder().encode(saved)).resolved(from: folder)
        XCTAssertEqual(opened.clips[0].patched, c.patched)
        XCTAssertTrue(opened.clips[0].patches)
        // Frames made for a speed hold others once missing ones are filled.
        c.between = .blend
        var without = c
        without.patches = false
        XCTAssertNotEqual(c.betweenRecipe(fps: 30), without.betweenRecipe(fps: 30))
    }

    func testNewFramesAreSteadiedByTheirPlaceBetweenTheOthers() {
        var s = VideoStabiliser(times: [0, 0.1, 0.2, 0.3, 0.6, 0.7], steps: Array(repeating: VideoShakeStep(), count: 6), aspect: 1.5)
        s.x = [0, 0.01, 0.01, 0.03, 0.06, 0.05]
        s.y = [0, 0, 0, 0, -0.03, 0]
        // One frame repeated, two left out.
        let f = s.filled([VideoHole(from: 0.1, to: 0.3, missing: 1), VideoHole(from: 0.3, to: 0.6, missing: 2)])
        for (a, b) in zip(f.times, [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        for (a, b) in zip(f.x, [0, 0.01, 0.02, 0.03, 0.04, 0.05, 0.06, 0.05]) { XCTAssertEqual(a, b, accuracy: 1e-9) }
        XCTAssertEqual(f.y.count, 8)
        XCTAssertEqual(f.turn.count, 8)
        XCTAssertEqual(f.shift(at: 0.5).y, -0.02, accuracy: 1e-9)
        XCTAssertEqual(s.filled([]), s)
    }

    func testThePanelSaysWhatIsMissing() {
        let d = VideoDrops(times: times(120, without: [10, 50, 51, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89]))
        XCTAssertEqual(d.says(from: 0, to: 4, patched: true, drawn: true),
                       "3 frames are missing at 2 places; new ones are drawn there. 1 longer gap stays as recorded.")
        XCTAssertEqual(d.says(from: 0, to: 1, patched: nil, drawn: true),
                       "1 frame is missing at 1 place: the camera left it out, and movement jerks there.")
        XCTAssertEqual(d.says(from: 0.5, to: 1, patched: true, drawn: false), "No frames are missing here.")
    }

    func testFramesInBetweenAreOfferedWhereTheyChangeSomething() {
        var c = VideoClip(path: "/a.mov", sourceDuration: 10)
        func gains(_ b: VideoBetween, _ speed: Double, _ source: Double, _ fps: Double) -> Bool {
            c.speed = speed
            return c.gains(from: b, sourceFps: source, fps: fps)
        }
        XCTAssertFalse(gains(.blend, 1, 30, 29.97))
        XCTAssertFalse(gains(.recorded, 0.2, 30, 30))
        XCTAssertTrue(gains(.blend, 0.5, 30, 30))
        XCTAssertTrue(gains(.drawn, 0.5, 30, 30))
        // 120 fps at a quarter has every frame; at half every second one is left out, which can only be blended.
        XCTAssertFalse(gains(.drawn, 0.25, 120, 30))
        XCTAssertFalse(gains(.drawn, 0.5, 120, 30))
        XCTAssertTrue(gains(.blend, 0.5, 120, 30))
        XCTAssertTrue(gains(.drawn, 0.4, 120, 30))
        XCTAssertFalse(VideoClip(photo: "/a.jpg", seconds: 4).gains(from: .blend, sourceFps: 0, fps: 30))
    }

    func testClipFitsALengthBySpeed() {
        var c = VideoClip(path: "/a.mov", sourceDuration: 10)
        c.fit(4)
        XCTAssertEqual(c.speed, 2.5, accuracy: 1e-9)
        c.ramp = VideoSpeedRamp(shape: .slowEnd, factor: 0.3, from: 0, to: 10)
        c.fit(20)
        XCTAssertEqual(c.duration, 20, accuracy: 1e-6)
        c.fit(1000)
        XCTAssertEqual(c.speed, 0.1, accuracy: 1e-9)
        c.fit(0.001)
        XCTAssertEqual(c.speed, 20, accuracy: 1e-9)
    }

    func testOldSmoothSwitchBecomesDrawnFrames() throws {
        func clip(_ smooth: String) throws -> VideoClip {
            try JSONDecoder().decode(VideoClip.self, from: Data("{\"path\":\"/a.mov\",\"smooth\":\(smooth)}".utf8))
        }
        XCTAssertEqual(try clip("{\"path\":\"/b.mov\",\"from\":0,\"to\":2,\"on\":true}").between, .drawn)
        XCTAssertEqual(try clip("{\"path\":\"/b.mov\",\"from\":0,\"to\":2,\"on\":false}").between, .recorded)
        XCTAssertEqual(try clip("null").between, .recorded)
        XCTAssertTrue(try clip("null").keepPitch)
    }

    func testRampSlowsTheMiddleAndKeepsItsSpeedsWhenTrimmed() {
        var c = VideoClip(path: "/a.mov", sourceDuration: 10)
        c.ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 0, to: 10)
        XCTAssertGreaterThan(c.duration, 15)
        XCTAssertEqual(c.segments.first?.speed ?? 0, 1, accuracy: 0.01)
        XCTAssertEqual(c.segments[c.segments.count / 2].speed, 0.25, accuracy: 0.01)
        XCTAssertEqual(c.segments.map { $0.to - $0.from }.reduce(0, +), 10, accuracy: 1e-9)
        for t in stride(from: 0.0, through: 10, by: 0.7) {
            XCTAssertEqual(c.sourceTime(at: c.offset(ofSource: t)), t, accuracy: 1e-6)
        }
        let whole = c.duration
        var p = VideoProject()
        p.clips = [c]
        XCTAssertTrue(p.split(at: whole / 2))
        XCTAssertEqual(p.duration, whole, accuracy: 0.02)
        XCTAssertEqual(p.clips[1].segments.first?.speed ?? 0, 0.25, accuracy: 0.02)
    }

    func testFreezeFrameHoldsAndSplits() {
        var p = project([4, 3])
        var h = p.clips[0]
        h.id = UUID()
        h.sourceIn = 2
        h.hold = 1.5
        p.clips.insert(h, at: 1)
        XCTAssertEqual(p.duration, 8.5, accuracy: 1e-9)
        XCTAssertEqual(p.locate(5)?.sourceTime ?? 0, 2, accuracy: 1e-9)
        XCTAssertTrue(p.split(at: 5))
        XCTAssertEqual(p.clips.map(\.duration), [4, 1, 0.5, 3])
    }

    func testHiddenClipsTakeNoTime() {
        var p = project([4, 3, 2])
        p.clips[1].hidden = true
        p.clips[2].transition = VideoTransition(kind: .fade, duration: 1)
        XCTAssertEqual(p.starts, [0, 4, 3])
        XCTAssertEqual(p.duration, 5)
        XCTAssertEqual(p.locate(4.5)?.index, 2)
        XCTAssertEqual(p.playing.starts, [0, 3])
        XCTAssertEqual(p.playing.duration, p.duration)
        p.clips[2].hidden = true
        p.clips[0].hidden = true
        XCTAssertEqual(p.duration, 0)
        XCTAssertNil(p.locate(0))
    }

    // MARK: Staying attached

    func testTitlesAndMarkersMoveWithTheirClip() {
        var p = project([4, 3, 5])
        p.titles = [VideoTitle(start: 5, text: "a"), VideoTitle(start: 8, text: "b")]
        p.markers = [1, 8]
        var voice = VideoAudio(path: "/v.m4a")
        voice.loop = false
        voice.start = 7.5
        var music = VideoAudio(path: "/m.mp3")
        music.start = 2
        p.audio = [voice, music]
        // The first clip loses its first two seconds.
        var q = p
        q.trimStart(0, to: 2)
        q.carry(from: p)
        XCTAssertEqual(q.titles.map(\.start), [3, 6])
        XCTAssertEqual(q.markers, [0, 6])
        XCTAssertEqual(q.audio[0].start, 5.5, accuracy: 1e-9)
        XCTAssertEqual(q.audio[1].start, 2)
        // The last clip goes first: what lay on it goes along.
        q = p
        q.move(2, to: 0)
        q.carry(from: p)
        XCTAssertEqual(q.titles.map(\.start), [10, 1])
        XCTAssertEqual(q.markers, [1, 6])
        // The middle clip goes away: its title goes to where the next one starts now.
        q = p
        q.clips.remove(at: 1)
        q.carry(from: p)
        XCTAssertEqual(q.titles.map(\.start), [4, 5])
        // A cut moves nothing, and what the edit itself moved is left alone.
        q = p
        q.split(at: 4.5)
        q.titles[1].start = 0
        q.carry(from: p)
        XCTAssertEqual(q.titles.map(\.start), [5, 0])
    }

    func testDraggingSnapsAndReorders() {
        var p = project([4, 3, 2])
        let targets = VideoDrag.targets(p, playhead: 5.1)
        XCTAssertEqual(VideoDrag.snap([4.95], to: targets, reach: 0.2)?.target, 5.1)
        XCTAssertEqual(VideoDrag.snap([3.9, 5.9], to: targets, reach: 0.2)?.shift ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertNil(VideoDrag.snap([6], to: targets, reach: 0.2))
        XCTAssertEqual(VideoDrag.insertion(p, at: 1), 0)
        XCTAssertEqual(VideoDrag.insertion(p, at: 3), 1)
        XCTAssertEqual(VideoDrag.insertion(p, at: 20), 3)
        let frame = p.minimumClip, second = p.clips[1].id
        XCTAssertEqual(VideoDrag.ends(p, second)?.first ?? 0, p.starts[1], accuracy: 1e-9)
        XCTAssertEqual(VideoDrag.ends(p, second)?.last ?? 0, p.starts[1] + p.clips[1].duration - frame, accuracy: 1e-9)
        XCTAssertNil(VideoDrag.ends(p, UUID()))
        // By itself a clip has neither a fade nor another clip over its first frame.
        p.clips[1].transition = VideoTransition(duration: 1)
        p.fadeIn = 1
        p.titles = [VideoTitle(start: 3, text: "Over the cut")]
        let title = VideoDrag.ends(p, p.titles[0].id)
        XCTAssertEqual(title?.first ?? 0, 3, accuracy: 1e-9)
        XCTAssertEqual(title?.last ?? 0, 6 - frame, accuracy: 1e-9)
        let alone = VideoDrag.alone(p, second)
        XCTAssertEqual(alone?.clips.map(\.id), [second])
        XCTAssertNil(alone?.clips[0].transition)
        XCTAssertEqual(alone?.fadeIn, 0)
        XCTAssertEqual(alone?.titles, [])
        p.clips[1].transition = nil
        XCTAssertNil(VideoDrag.alone(p, p.titles[0].id))
        VideoDrag.reorder(&p, from: 0, toGap: 3)
        XCTAssertEqual(p.clips.map(\.name), ["c1.mov", "c2.mov", "c0.mov"])
        VideoDrag.reorder(&p, from: 2, toGap: 0)
        XCTAssertEqual(p.clips.map(\.name), ["c0.mov", "c1.mov", "c2.mov"])
        XCTAssertEqual(VideoDrag.rows([(0, 3), (1, 2), (2, 4), (5, 6)]), [0, 1, 1, 0])
        XCTAssertEqual(VideoDrag.rulerStep(pps: 10), 10)
    }

    func testMovedFilesAreFoundByNameAndLength() {
        let files = ["/new/day 2/A.MOV", "/new/day 1/a.mov", "/new/b.mp4"].map { VideoRelink.Candidate(path: $0, bytes: 1) }
        let found = VideoRelink.byName(["/old/day 1/A.mov", "/old/c.mov"], among: files)
        XCTAssertEqual(found, ["/old/day 1/A.mov": "/new/day 1/a.mov"])
        // Files from a Mac's disk may spell й with a separate breve.
        XCTAssertEqual(VideoRelink.byName(["/x/Ка\u{0439}.mov"], among: [.init(path: "/y/Ка\u{0438}\u{0306}.mov", bytes: 1)]).count, 1)
        XCTAssertTrue(VideoRelink.matches(path: "/x/new.mov", length: 12.345, wantedPath: "/x/old.MOV", wanted: 12.34))
        XCTAssertFalse(VideoRelink.matches(path: "/x/new.mp4", length: 12.345, wantedPath: "/x/old.MOV", wanted: 12.34))
        XCTAssertFalse(VideoRelink.matches(path: "/x/new.mov", length: 12.5, wantedPath: "/x/old.MOV", wanted: 12.34))
    }

    // MARK: Framing and versions

    func testTheWholePictureFitsAndZoomingFillsTheFrame() {
        let fit = VideoPlacement.of(.full, fill: .blur, sourceWidth: 1920, sourceHeight: 1080, outWidth: 1080, outHeight: 1920)
        XCTAssertEqual(fit.source, .full)
        XCTAssertEqual(fit.frame.w, 1)
        XCTAssertEqual(fit.frame.h, 607.5 / 1920, accuracy: 1e-9)
        XCTAssertEqual(fit.frame.midY, 0.5, accuracy: 1e-9)
        let filled = VideoPlacement.of(VideoCrop(zoom: 4, centerX: 0, centerY: 0.5), fill: .blur, sourceWidth: 1920, sourceHeight: 1080,
                                       outWidth: 1080, outHeight: 1920)
        XCTAssertEqual(filled.frame, .full)
        XCTAssertEqual(filled.source.w, 0.25, accuracy: 1e-9)
        XCTAssertEqual(filled.source.x, 0)
        // Whatever the zoom, pixels stay square.
        for z in [1, 1.5, 2.2, 3.5] {
            let p = VideoPlacement.of(VideoCrop(zoom: z, centerX: 0.4, centerY: 0.6), fill: .colour, sourceWidth: 1920, sourceHeight: 1080,
                                      outWidth: 1080, outHeight: 1350)
            XCTAssertEqual(p.source.w * 1920 / (p.frame.w * 1080), p.source.h * 1080 / (p.frame.h * 1350), accuracy: 1e-9)
        }
    }

    func testVersionsKeepOnlyWhatDiffers() {
        var p = project([4, 3])
        p.titles = [VideoTitle(start: 0, text: "a")]
        let v = VideoVersion(name: "Vertical", width: 1080, height: 1920)
        p.versions = [v]
        p.setFraming(p.clips[0].id, in: v.id) { $0.crop.centerX = 0.2 }
        p.setPlace(p.titles[0].id, in: v.id, VideoPlace(x: 0.5, y: 0.2))
        p.setHidden(p.clips[1].id, in: v.id, true)
        p.versions[0].coversShown = false
        let s = p.applied(v.id)
        XCTAssertEqual(s.width, 1080)
        XCTAssertEqual(s.clips[0].crop.centerX, 0.2)
        XCTAssertEqual(p.clips[0].crop.centerX, 0.5)
        XCTAssertEqual(s.titles[0].place.y, 0.2)
        XCTAssertEqual(p.titles[0].place.y, 0.5)
        XCTAssertEqual(s.duration, 4)
        XCTAssertEqual(p.duration, 7)
        XCTAssertFalse(s.coversShown)
        // A trim is made once for all versions; the second half of a cut keeps the framing.
        p.trimStart(0, to: 1)
        XCTAssertEqual(p.applied(v.id).duration, 3)
        p.split(at: 1)
        XCTAssertEqual(p.applied(v.id).clips[1].crop.centerX, 0.2)
        p.setHidden(p.clips[2].id, in: v.id, false)
        XCTAssertEqual(p.applied(v.id).duration, 6)
        // Another shape keeps a tracked subject in view by itself.
        p.clips[2].follow = VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.1, h: 0.1)])
        XCTAssertTrue(p.applied(v.id).clips[2].followOn)
        XCTAssertFalse(p.clips[2].followOn)
    }

    func testTracksGlideTurnAndTellWhereTheyAreUnsure() {
        var t = VideoTrack(points: (0...100).map { i in
            VideoTrackPoint(t: Double(i) / 10, x: 0.5 + (i % 2 == 0 ? 0.02 : -0.02), y: 0.25, w: 0.1, h: 0.2, sure: (40...50).contains(i) ? 0.2 : 0.9)
        })
        XCTAssertEqual(t.at(5.05)?.x ?? 0, 0.5, accuracy: 1e-9)
        let smooth = t.smoothed(seconds: 0.5)
        XCTAssertEqual(smooth.points[50].x, 0.5, accuracy: 0.001)
        let spans = t.unsureSpans(from: 0, to: 12)
        XCTAssertEqual(spans.count, 2)
        XCTAssertEqual(spans[0].from, 3.9, accuracy: 1e-9)
        XCTAssertEqual(spans[0].to, 5.1, accuracy: 1e-9)
        XCTAssertEqual(spans[1].from, 10, accuracy: 1e-9)
        t.nudge(at: 4.5, dx: 0.1, dy: 0, reach: 2)
        XCTAssertEqual(t.points[45].x, 0.58, accuracy: 1e-6)
        XCTAssertEqual(t.points[45].sure, 1)
        XCTAssertEqual(t.points[80].x, 0.52, accuracy: 1e-9)
        let turned = t.turned(1).points[80]
        XCTAssertEqual(turned.x, 0.75, accuracy: 1e-9)
        XCTAssertEqual(turned.y, 0.52, accuracy: 1e-9)
        XCTAssertEqual(turned.w, 0.2)
        XCTAssertEqual(t.turned(4), t)
        XCTAssertEqual(t.mirrored.mirrored.points[3].x, t.points[3].x, accuracy: 1e-9)
        XCTAssertEqual(VideoTrack(points: []).unsureSpans(from: 1, to: 2).count, 1)
    }

    func testCoversAreCheckedOnTheTimeline() {
        var p = project([4, 4])
        let points = (0...40).map { VideoTrackPoint(t: Double($0) / 10, x: 0.5, y: 0.5, w: 0.1, h: 0.1, sure: (10...20).contains($0) ? 0.1 : 1) }
        p.clips[1].covers = [VideoCover(kind: .blur, track: VideoTrack(points: points))]
        p.clips[1].speed = 2
        let d = p.coverDoubts
        XCTAssertEqual(d.count, 1)
        XCTAssertEqual(d[0].start, 4 + 0.45, accuracy: 1e-9)
        XCTAssertEqual(d[0].end, 4 + 1.05, accuracy: 1e-9)
        // Two covers that are unsure at about the same time are one place to look at.
        let later = (0...40).map { VideoTrackPoint(t: Double($0) / 10, x: 0.2, y: 0.5, w: 0.1, h: 0.1, sure: (15...30).contains($0) ? 0.1 : 1) }
        p.clips[1].covers.append(VideoCover(kind: .blur, track: VideoTrack(points: later)))
        XCTAssertEqual(p.coverDoubts.count, 1)
        XCTAssertEqual(p.coverDoubts[0].start, 4 + 0.45, accuracy: 1e-9)
        XCTAssertEqual(p.coverDoubts[0].end, 4 + 1.55, accuracy: 1e-9)
        p.clips[1].hidden = true
        XCTAssertTrue(p.coverDoubts.isEmpty)
    }

    // MARK: Destinations

    func testDestinationsPickSizesAndSayWhatIsWrong() throws {
        func place(_ id: String) throws -> VideoDestination { try XCTUnwrap(VideoDestination.all.first { $0.id == id }) }
        XCTAssertEqual(Set(VideoDestination.all.map(\.id)).count, VideoDestination.all.count)
        for d in VideoDestination.all { XCTAssertTrue(d.accepts(width: d.bestWidth, height: d.bestHeight), d.id) }
        let youTube = try place("youtube"), patreon = try place("patreon"), reels = try place("reels"), shorts = try place("shorts")
        XCTAssertEqual(youTube.bitrate(width: 1920, height: 1080, fps: 30), 8, accuracy: 1e-9)
        XCTAssertEqual(youTube.bitrate(width: 1920, height: 1080, fps: 59.94), 12, accuracy: 1e-9)
        XCTAssertEqual(youTube.bitrate(width: 3840, height: 2160, fps: 25), 45, accuracy: 1e-6)
        XCTAssertEqual(patreon.size(3840, 2160).width, 1920)
        XCTAssertEqual(patreon.size(3840, 2160).height, 1080)
        XCTAssertEqual(reels.size(720, 1280).width, 720)
        XCTAssertLessThan(patreon.bitrate(width: 1920, height: 1080, fps: 60) * 1000 + patreon.audioKbps, 8000)
        var p = project([100, 100])
        XCTAssertEqual(shorts.problems(p).count, 2)
        p.width = 1080
        p.height = 1920
        p.rangeOut = 60
        XCTAssertTrue(shorts.problems(p).isEmpty)
        XCTAssertEqual(youTube.problems(p).count, 1)
        XCTAssertEqual(reels.fileName("Осінь 1/2"), "Осінь 1-2 - Reels.mp4")
    }

    func testChaptersFollowYouTubesRules() {
        let range = (start: 5.0, end: 125.0)
        let m = [VideoMarker(time: 5, name: "Intro"), VideoMarker(time: 40, name: "Light"), VideoMarker(time: 60), VideoMarker(time: 95.5, name: "Print")]
        XCTAssertEqual(VideoExtras.chapters(m, range: range).text, "0:00 Intro\n0:35 Light\n1:30 Print")
        XCTAssertNil(VideoExtras.chapters(Array(m.prefix(2)), range: range).text)
        XCTAssertEqual(VideoExtras.chapters(Array(m.dropFirst()), range: range).text, "0:00 Start\n0:35 Light\n1:30 Print")
        XCTAssertNotNil(VideoExtras.chapters(m + [VideoMarker(time: 100, name: "x")], range: range).problem)
        XCTAssertNotNil(VideoExtras.chapters([1, 2], range: range).problem)
    }

    // MARK: Words

    private func words(_ text: String, from: Double, each: Double = 0.4) -> [VideoWord] {
        text.split(separator: " ").enumerated().map { VideoWord(from: from + Double($0.offset) * each, to: from + Double($0.offset + 1) * each, text: String($0.element)) }
    }

    func testCaptionsFollowTheCutAndBreakWell() {
        var p = project([10, 10])
        p.transcripts["/clips/c0.mov"] = VideoTranscript(language: "en", words: words("One two three four. Five six seven eight.", from: 2) + words("After a pause.", from: 8))
        p.trimStart(0, to: 1)
        let c = VideoCaptions.of(p)
        XCTAssertEqual(c.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " "),
                       "One two three four. Five six seven eight. After a pause.")
        XCTAssertEqual(c.last?.text, "After a pause.")
        XCTAssertEqual(c[0].from, 1, accuracy: 1e-9)
        for (a, b) in zip(c, c.dropFirst()) { XCTAssertLessThanOrEqual(a.to, b.from + 1e-9) }
        XCTAssertEqual(c[0].word(at: 1.5), 1)
        // The words of a stretch cut out are gone; those kept move with the clip.
        p.trimEnd(0, to: 5)
        p.move(0, to: 1)
        let d = VideoCaptions.of(p)
        XCTAssertFalse(d.contains { $0.text.contains("pause") })
        XCTAssertEqual(d[0].from, 11, accuracy: 1e-9)
        p.clips[1].volume = 0
        XCTAssertTrue(VideoCaptions.of(p).isEmpty)
    }

    func testCaptionLinesAreEven() {
        XCTAssertEqual(VideoCaptions.wrap(["short"], to: 20), [1])
        XCTAssertEqual(VideoCaptions.wrap(["one", "two", "three", "four", "five", "six"], to: 16), [3, 3])
        XCTAssertEqual(VideoCaptions.wrap(["a", "verylongwordindeed"], to: 10), [1, 1])
    }

    func testSubtitleFiles() {
        var p = project([10])
        p.transcripts["/clips/c0.mov"] = VideoTranscript(language: "uk", words: words("Добрий день & привіт", from: 1))
        let c = VideoCaptions.of(p)
        XCTAssertEqual(VideoCaptions.file(c, vtt: false), "1\n00:00:01,000 --> 00:00:02,850\nДобрий день & привіт\n\n")
        XCTAssertEqual(VideoCaptions.file(c, vtt: true, range: (0.5, 9)), "WEBVTT\n\n00:00:00.500 --> 00:00:02.350\nДобрий день &amp; привіт\n\n")
        XCTAssertEqual(VideoCaptions.stamp(3725.0426, vtt: true), "01:02:05.043")
    }

    func testCorrectingWordsKeepsTheirTimes() {
        var t = VideoTranscript(language: "en", words: words("the raw boy app", from: 0, each: 1))
        t.correct(from: 0, to: 4, text: "The Raw Boy app.")
        XCTAssertEqual(t.words.map(\.text), ["The", "Raw", "Boy", "app."])
        XCTAssertEqual(t.words[2].from, 2)
        t.correct(from: 0, to: 4, text: "The RawBoy app.")
        XCTAssertEqual(t.words.count, 3)
        XCTAssertEqual(t.words[0].from, 0)
        XCTAssertEqual(t.words[2].to, 4, accuracy: 1e-9)
        t.correct(from: 0, to: 4, text: "")
        XCTAssertTrue(t.words.isEmpty)
    }

    func testMusicDucksOnlyWhereSomeoneSpeaks() {
        var p = project([10, 5])
        XCTAssertEqual(p.talking.count, 1)
        p.speech = ["/clips/c0.mov": [[1, 2], [2.5, 3], [7, 8]], "/clips/c1.mov": []]
        XCTAssertEqual(p.talking.map(\.0), [1, 7])
        XCTAssertEqual(p.talking.map(\.1), [3, 8])
        p.clips[0].speed = 2
        XCTAssertEqual(p.talking[0].0, 0.5)
        let spans = VideoProject.speechSpans([(0, 0.9), (0.5, 0.8), (1, 0.1), (3, 0.9), (5, 0.9), (5.5, 0.9)], window: 0.5)
        XCTAssertEqual(spans, [[0, 1], [5, 6]])
    }

    // MARK: Sound

    private func tone(_ hz: Double, _ db: Double, seconds: Double) -> [Float] {
        let a = pow(10, db / 20)
        return (0..<Int(48_000 * seconds)).flatMap { i -> [Float] in
            let v = Float(a * sin(2 * .pi * hz * Double(i) / 48_000))
            return [v, v]
        }
    }

    func testLoudnessAsTheStandardMeasuresIt() throws {
        // EBU Tech 3341, case 1: a stereo 1 kHz sine at -23 dBFS is -23 LUFS; case 3: quiet ends don't count.
        var m = VideoLoudness()
        m.add(tone(1000, -23, seconds: 5))
        XCTAssertEqual(try XCTUnwrap(m.integrated), -23, accuracy: 0.1)
        XCTAssertEqual(m.gain, Float(pow(10, 9.0 / 20)), accuracy: 0.05)
        var g = VideoLoudness()
        g.add(tone(1000, -36, seconds: 3))
        g.add(tone(1000, -23, seconds: 10))
        g.add(tone(1000, -36, seconds: 3))
        XCTAssertEqual(try XCTUnwrap(g.integrated), -23, accuracy: 0.15)
        var silent = VideoLoudness()
        silent.add([Float](repeating: 0, count: 96_000))
        XCTAssertNil(silent.integrated)
        XCTAssertEqual(silent.gain, 1)
    }

    func testTheLimiterHoldsPeaksAndLeavesTheRest() {
        let quiet = tone(440, -20, seconds: 0.5)
        var x = quiet + tone(440, 0, seconds: 0.2) + tone(440, -20, seconds: 1)
        let given = x
        var limiter = VideoLimiter(gain: 2)
        limiter.process(&x)
        let out = Array(x.dropFirst(limiter.delay * 2)) + limiter.flush()
        XCTAssertEqual(out.count, given.count)
        let ceiling = Float(pow(10, VideoLoudness.ceiling / 20))
        XCTAssertLessThanOrEqual(out.map(abs).max() ?? 1, ceiling + 1e-6)
        // Before the loud part it is only louder, sample for sample.
        for i in stride(from: 0, to: 40_000, by: 997) { XCTAssertEqual(out[i], given[i] * 2, accuracy: 1e-5) }
        // Its level is back within a second.
        let tail = out.suffix(4000).map(abs).max() ?? 0
        XCTAssertEqual(tail, 0.2, accuracy: 0.003)
    }

    // MARK: Colour

    func testMakersLogCurves() {
        // Middle grey where the makers' documents put it: 10-bit codes 420, 470 (45.9 %), 400 (39.1 %) and 372.
        XCTAssertEqual(VideoLogCurve.encode(0.18, .sLog3Cine) * 1023, 420, accuracy: 0.5)
        XCTAssertEqual(VideoLogCurve.encode(0.18, .fLog) * 1023, 470, accuracy: 1)
        XCTAssertEqual(VideoLogCurve.encode(0.18, .fLog2) * 1023, 400, accuracy: 1)
        XCTAssertEqual(VideoLogCurve.encode(0.18, .nLog) * 1023, 372, accuracy: 1)
        XCTAssertEqual(VideoLogCurve.encode(0, .sLog3) * 1023, 95, accuracy: 0.01)
        for f in VideoSourceFormat.allCases {
            for x in [0.0, 0.0005, 0.005, 0.02, 0.18, 0.32, 0.9, 3] where f.shaderInput > 0 || x <= 1 {
                XCTAssertEqual(VideoLogCurve.decode(VideoLogCurve.encode(x, f), f), x, accuracy: max(2e-4, x * 1e-3), "\(f) \(x)")
            }
            // White stays white in every gamut.
            for row in VideoLogCurve.toRec2020(f) { XCTAssertEqual(row.reduce(0, +), 1, accuracy: 1e-9) }
        }
        XCTAssertEqual(VideoLogCurve.toRec2020(.rec709)[0][0], 0.6274, accuracy: 0.0002)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "C0012_SLog3.MP4", transfer: nil), .sLog3Cine)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "DSCF1.MOV", transfer: "ITU_R_709_2"), .rec709)
    }

    // MARK: Sound as on a tape

    private func tone(_ hz: Double, _ count: Int) -> [Float] {
        (0..<count).flatMap { i in [Float(sin(2 * .pi * hz * Double(i) / 48_000)), Float(0.25)] }
    }

    func testATapePlaysAtAnySpeed() {
        for (speed, hz) in [(0.5, 1000.0), (0.1, 3000), (2, 1000), (8, 500), (1.37, 440)] {
            let input = tone(hz, 48_000), count = Int(48_000 / speed)
            var whole = VideoTapeResampler(count: count) { Double($0) * speed }
            let out = whole.feed(input, last: true)
            XCTAssertEqual(out.count, count * 2)
            // Away from the ends every sample is where the slowed or hurried tone is, and the steady side stays steady.
            var worst: Float = 0, steady: Float = 0
            for n in stride(from: count / 10, to: count * 9 / 10, by: 7) {
                worst = max(worst, abs(out[n * 2] - Float(sin(2 * .pi * hz * Double(n) * speed / 48_000))))
                steady = max(steady, abs(out[n * 2 + 1] - 0.25))
            }
            XCTAssertLessThan(worst, 0.01, "\(speed)")
            XCTAssertLessThan(steady, 1e-4, "\(speed)")
            // However the input arrives.
            var parts = VideoTapeResampler(count: count) { Double($0) * speed }
            var again: [Float] = []
            for i in stride(from: 0, to: input.count, by: 2_222) { again += parts.feed(Array(input[i..<min(input.count, i + 2_222)])) }
            again += parts.feed([], last: true)
            XCTAssertEqual(again, out, "\(speed)")
        }
        // Eight times as fast, 9 kHz would be far above what can be heard; it must not come back as something else.
        var fast = VideoTapeResampler(count: 6_000) { Double($0) * 8 }
        let left = fast.feed(tone(9_000, 48_000), last: true).enumerated().filter { $0.offset % 2 == 0 }.map { abs($0.element) }
        XCTAssertLessThan(left[600..<5_400].max() ?? 1, 0.01)
    }

    func testWhichSoundAClipNeeds() throws {
        var c = VideoClip(path: "/a.mov", sourceDuration: 60)
        c.sourceIn = 12
        c.sourceOut = 21
        c.speed = 0.5
        XCTAssertNil(VideoTape(c, length: 60))
        c.keepPitch = false
        let t = try XCTUnwrap(VideoTape(c, length: 60))
        XCTAssertEqual([t.from, t.to, t.duration], [10, 25, 30])
        XCTAssertEqual(t.offset(ofSource: 12), 4, accuracy: 1e-9)
        XCTAssertEqual(t.sourceTime(at: 4), 12, accuracy: 1e-9)
        // A small trim keeps it, another speed doesn't.
        c.sourceIn = 13
        XCTAssertEqual(VideoTape(c, length: 60)?.recipe, t.recipe)
        c.speed = 0.6
        XCTAssertNotEqual(VideoTape(c, length: 60)?.recipe, t.recipe)
        c.sourceOut = 24
        XCTAssertEqual(try XCTUnwrap(VideoTape(c, length: 24.3)).to, 24.3, accuracy: 1e-9)
        c.speed = 1
        XCTAssertNil(VideoTape(c, length: 60))
        c.ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.3, from: 13, to: 24)
        XCTAssertNotNil(VideoTape(c, length: 60))
    }

    func testMatchingAClipToAnother() throws {
        let look = (0..<400).map { i in SIMD3<Float>(0.2, 0.18, 0.16) * Float(0.5 + Double(i % 20) / 20) }
        let warmer = look.map { SIMD3($0.x * 1.32, $0.y, $0.z / 1.32) * 0.5 }
        let a = try XCTUnwrap(VideoColourStats(linear: warmer)), b = try XCTUnwrap(VideoColourStats(linear: look))
        let m = a.matching(b)
        XCTAssertEqual(m.ev, 1, accuracy: 0.02)
        XCTAssertEqual(m.temperature, -0.8, accuracy: 0.02)
        XCTAssertEqual(m.tint, 0, accuracy: 0.02)
        XCTAssertNil(VideoColourStats(linear: [SIMD3(0, 0, 0)]))
    }

    func testAVersionThatLeavesAClipOutClosesUp() {
        var p = VideoProject()
        p.clips = [3, 2, 4].map { VideoClip(path: "/c\($0).mov", sourceDuration: $0) }
        p.titles = [VideoTitle(start: 3.5, text: "over the second"), VideoTitle(start: 6, text: "over the third")]
        p.markers = [VideoMarker(time: 4, name: "gone"), VideoMarker(time: 7, name: "kept")]
        p.rangeIn = 5
        var v = VideoVersion(name: "9:16", width: 1080, height: 1920)
        v.hidden = [p.clips[1].id.uuidString]
        p.versions = [v]
        let q = p.applied(v.id)
        XCTAssertEqual(q.duration, 7, accuracy: 1e-9)
        XCTAssertTrue(q.titles[0].hidden)
        XCTAssertFalse(q.titles[1].hidden)
        XCTAssertEqual(q.titles[1].start, 4, accuracy: 1e-6)
        XCTAssertEqual(q.markers.map(\.name), ["kept"])
        XCTAssertEqual(q.markers[0].time, 5, accuracy: 1e-6)
        XCTAssertEqual(q.rangeIn ?? 0, 3, accuracy: 1e-6)
        // And back: where a moment of the version is in the whole edit.
        XCTAssertEqual(p.moved(4, from: q), 6, accuracy: 1e-6)
    }

    // MARK: Skin retouch

    private typealias P = VideoFacePose.Point

    /** The points of an upright face 0.2 wide around (0.5, 0.4), moved by [turn]. */
    private func points(_ turn: (P) -> P = { $0 }) -> (outline: [P], eyes: [[P]], brows: [[P]], lips: [P]) {
        func arc(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ from: Double = 0, _ to: Double = 2 * .pi) -> [P] {
            // A closed one doesn't come back to its first point.
            (0..<(to - from > 6 ? 16 : 17)).map { k in
                let a = from + (to - from) * Double(k) / 16
                return turn(P(x + rx * cos(a), y + ry * sin(a)))
            }
        }
        return (arc(0.5, 0.36, 0.1, 0.14, 0, .pi), [arc(0.46, 0.36, 0.015, 0.006), arc(0.54, 0.36, 0.015, 0.006)],
                [arc(0.46, 0.335, 0.02, 0.002), arc(0.54, 0.335, 0.02, 0.002)], arc(0.5, 0.44, 0.03, 0.01))
    }

    private func pose(_ turn: (P) -> P = { $0 }) throws -> VideoFacePose {
        let p = points(turn)
        return try XCTUnwrap(VideoFacePose(outline: p.outline, eyes: p.eyes, brows: p.brows, lips: p.lips))
    }

    func testAFaceIsMeasuredWhicheverWayItLies() throws {
        let up = try pose()
        XCTAssertEqual(up.middle.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(up.halfWidth, 0.1, accuracy: 1e-6)
        // From three quarters of eyes to chin above the eyes down to the chin.
        XCTAssertEqual(up.middle.y + up.chin.y, 0.5, accuracy: 1e-6)
        XCTAssertEqual(up.middle.y - up.chin.y, 0.36 - 0.14 * 0.75, accuracy: 1e-6)
        // Eyes with their brows above the middle, the mouth below.
        XCTAssertEqual(up.parts[0].x, -0.4, accuracy: 0.01)
        XCTAssertEqual(up.parts[1].x, 0.4, accuracy: 0.01)
        XCTAssertGreaterThan(up.parts[2].y, 0.3)
        // Tilted and moved, only the middle and the directions differ.
        let c = cos(0.6), s = sin(0.6)
        let tilted = try pose { P(0.2 + c * $0.x - s * $0.y, 0.1 + s * $0.x + c * $0.y) }
        XCTAssertEqual(tilted.halfWidth, 0.1, accuracy: 1e-6)
        for (a, b) in zip(up.parts, tilted.parts) {
            XCTAssertEqual(a.x, b.x, accuracy: 1e-6)
            XCTAssertEqual(a.y, b.y, accuracy: 1e-6)
            XCTAssertEqual(a.rx, b.rx, accuracy: 1e-6)
        }
        XCTAssertNil(VideoFacePose(outline: [], eyes: [[], []], brows: [], lips: []))
        // A frame stored on its side (upright picture 0.5625 x 1): as the renderer reads it, upright (x, y) lies at (y, 1 - x).
        let side = up.stored(turns: 1, width: 0.5625, height: 1)
        XCTAssertEqual(side.middle.x, up.middle.y, accuracy: 1e-9)
        XCTAssertEqual(side.middle.y, 0.5625 - up.middle.x, accuracy: 1e-9)
        XCTAssertEqual(side.chin.x, up.chin.y, accuracy: 1e-9)
        XCTAssertEqual(up.stored(turns: 1, width: 0.5625, height: 1).stored(turns: 3, width: 1, height: 0.5625).middle.x, up.middle.x, accuracy: 1e-9)
        XCTAssertEqual(up.stored(turns: 2, width: 1, height: 0.5625).middle.y, 0.5625 - up.middle.y, accuracy: 1e-9)
    }

    func testFacesAreFollowedAndComeSoftly() throws {
        func face(_ x: Double, _ half: Double = 0.1) -> VideoFacePose { VideoFacePose(middle: P(x, 0.4), halfWidth: half, halfHeight: half * 1.3) }
        var faces = VideoFaces()
        // One goes to the right and is missed for a moment; another comes at 1 s and leaves at 2 s; something at 2.5 s is no face.
        let seen = (0..<45).map { k -> (t: Double, faces: [VideoFacePose]) in
            let t = Double(k) / 15
            var all: [VideoFacePose] = []
            if !(12...15).contains(k) { all.append(face(0.2 + 0.1 * t)) }
            if k >= 15, k <= 30 { all.insert(face(0.8, 0.05), at: 0) }
            if k == 38 { all.append(face(0.6, 0.03)) }
            return (t, all)
        }
        faces.add(from: 0, to: 3, seen)
        XCTAssertEqual(faces.tracks.count, 2)
        // From the first frame to the last, through the gap too.
        for t in [0, 0.03, 0.9, 1.5, 2.98] {
            let first = try XCTUnwrap(faces.at(t).first)
            XCTAssertEqual(first.weight, 1, "\(t)")
            XCTAssertEqual(first.pose.middle.x, 0.2 + 0.1 * min(t, 44.0 / 15), accuracy: 0.002, "\(t)")
        }
        XCTAssertEqual(faces.at(0.95).count, 1)
        XCTAssertEqual(try XCTUnwrap(faces.at(1.1).last).weight, 0.5, accuracy: 0.01)
        XCTAssertEqual(faces.at(1.5).map(\.weight), [1, 1])
        XCTAssertEqual(faces.at(2.05).count, 1)
        XCTAssertTrue(faces.any(from: 0, to: 0.5))
        // Another part of the file later, and back from the cache.
        XCTAssertEqual(faces.missing(from: 1, to: 5).map(\.from), [3])
        faces.add(from: 5, to: 6, [(5.5, [])])
        XCTAssertEqual(faces.missing(from: 0, to: 9).map { [$0.from, $0.to] }, [[3, 5], [6, 9]])
        XCTAssertTrue(faces.missing(from: 0.5, to: 2.5).isEmpty)
        XCTAssertFalse(faces.any(from: 5, to: 6))
        XCTAssertEqual(try JSONDecoder().decode(VideoFaces.self, from: JSONEncoder().encode(faces)), faces)
        XCTAssertThrowsError(try JSONDecoder().decode(VideoFacePose.self, from: Data("[1, 2]".utf8)))
    }

    func testRetouchStaysWithTheClip() throws {
        var c = VideoClip(path: "/a.mov", sourceDuration: 60)
        XCTAssertFalse(c.isRetouched)
        c.retouch = 0.6
        c.sourceIn = 10
        c.sourceOut = 20
        XCTAssertTrue(c.isRetouched)
        XCTAssertEqual(c.faceSpan(length: 60).from, 8)
        XCTAssertEqual(c.faceSpan(length: 21).to, 21)
        XCTAssertEqual(try JSONDecoder().decode(VideoClip.self, from: JSONEncoder().encode(c)).retouch, 0.6)
        XCTAssertEqual(try JSONDecoder().decode(VideoClip.self, from: Data(#"{"path": "/a.mov"}"#.utf8)).retouch, 0)
        c.hold = 2
        XCTAssertEqual(c.faceSpan(length: 60).to, 12)
        var p = VideoProject()
        p.clips = [c, VideoClip(path: "/b.mov", sourceDuration: 5)]
        XCTAssertEqual(p.retouched.map(\.path), ["/a.mov"])
        p.clips[0].hidden = true
        XCTAssertTrue(p.retouched.isEmpty)
    }

    // MARK: Frame rate detection

    func testFrameRateDetectPicksMostTimelineTime() {
        var p = project([3, 5, 3])
        let rates = ["/clips/c0.mov": 24.0, "/clips/c1.mov": 30, "/clips/c2.mov": 24]
        // Two 24 fps clips (6 s total) beat one 30 fps clip (5 s).
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 24)
        // Trimming a clip reduces the timeline time it contributes.
        p.clips[0].sourceOut = 1
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 30)
    }

    func testFrameRateDetectCountsSpeedAndRamps() {
        var p = project([4, 6])
        let rates = ["/clips/c0.mov": 60.0, "/clips/c1.mov": 30]
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 30)
        // Slowed to half speed, the 4 s clip covers 8 s on the timeline and wins.
        p.clips[0].speed = 0.5
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 60)
        // Sped up to 2x, it covers only 2 s.
        p.clips[0].speed = 2
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 30)
        // A slow ramp extends the timeline duration too.
        p.clips[0].speed = 1
        p.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.25, from: 0, to: 4)
        XCTAssertGreaterThan(p.clips[0].duration, 6)
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 60)
    }

    func testFrameRateDetectSnapsToNearestOfferedRate() {
        // Broadcast rates snap cleanly and phone "about 30" clips sum under 30.
        var p = project([2, 2, 3])
        var rates = ["/clips/c0.mov": 29.99, "/clips/c1.mov": 30.01, "/clips/c2.mov": 29.97003]
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 30)
        p.clips[2].sourceOut = 5
        p.clips[2].sourceDuration = 5
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 29.97)
        // 23.976 and 59.94 broadcast rates.
        let cinema = project([4])
        XCTAssertEqual(VideoFrameRateDetect.detect(from: cinema) { _ in 23.97602 }, 23.976)
        XCTAssertEqual(VideoFrameRateDetect.detect(from: cinema) { _ in 59.94006 }, 59.94)
        rates = ["/clips/c0.mov": 23.976, "/clips/c1.mov": 24, "/clips/c2.mov": 59.94]
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 59.94)
    }

    func testFrameRateDetectBreaksTiesHigher() {
        var p = project([4, 4])
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 24 : 30 }, 30)
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 29.97 : 30 }, 30)
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 23.976 : 24 }, 24)
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 59.94 : 60 }, 60)
        // Within tolerance still counts as a tie and goes to the higher rate.
        p.clips[0].sourceOut = 4 + VideoFrameRateDetect.tieTolerance * 0.5
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 24 : 60 }, 60)
        // Outside tolerance the longer rate wins.
        p.clips[0].sourceOut = 4 + 0.01
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { $0.path == "/clips/c0.mov" ? 24 : 60 }, 24)
    }

    func testFrameRateDetectIgnoresPhotosHiddenHeldUnknownAndSound() {
        var p = VideoProject()
        let video = VideoClip(path: "/clips/v.mov", sourceDuration: 2)
        let photo = VideoClip(photo: "/clips/p.jpg", seconds: 30)
        var hidden = VideoClip(path: "/clips/h.mov", sourceDuration: 30)
        hidden.hidden = true
        var held = VideoClip(path: "/clips/f.mov", sourceDuration: 5)
        held.hold = 30
        let unknown = VideoClip(path: "/clips/u.mov", sourceDuration: 30)
        p.clips = [photo, hidden, held, unknown, video]
        p.overlays = [VideoOverlay(start: 0, clip: VideoClip(path: "/clips/over.mov", sourceDuration: 60))]
        p.audio = [VideoAudio(path: "/clips/song.mp3")]
        let rates = ["/clips/v.mov": 25.0, "/clips/h.mov": 60, "/clips/f.mov": 59.94, "/clips/over.mov": 60]
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 }, 25)

        // Single-clip rate: video and freeze frame offer it, photo and unknown give nil.
        XCTAssertEqual(VideoFrameRateDetect.rate(for: video, sourceFps: 25), 25)
        XCTAssertEqual(VideoFrameRateDetect.rate(for: held, sourceFps: 59.94006), 59.94)
        XCTAssertNil(VideoFrameRateDetect.rate(for: photo, sourceFps: 30))
        XCTAssertNil(VideoFrameRateDetect.rate(for: unknown, sourceFps: 0))
        XCTAssertNil(VideoFrameRateDetect.rate(for: unknown, sourceFps: .nan))

        // Without any usable video clip, detection returns nil.
        p.clips.removeLast()
        XCTAssertNil(VideoFrameRateDetect.detect(from: p) { rates[$0.path] ?? 0 })
        XCTAssertNil(VideoFrameRateDetect.detect(from: VideoProject()) { _ in 30 })
    }

    func testConformedClipsFollowProjectFrameRateChanges() throws {
        var p = project([4, 4, 4, 4])
        p.fps = 30
        let rates = ["/clips/c0.mov": 60.0, "/clips/c1.mov": 60, "/clips/c2.mov": 50, "/clips/c3.mov": 60]
        // c0: conformed; c1: same speed by hand; c2: 50 fps conformed; c3: conformed, volume raised later.
        XCTAssertTrue(p.clips[0].conform(sourceFps: 60, fps: 30))
        p.clips[1].speed = 0.5
        p.clips[1].volume = 0
        XCTAssertTrue(p.clips[2].conform(sourceFps: 50, fps: 30))
        XCTAssertTrue(p.clips[3].conform(sourceFps: 60, fps: 30))
        p.clips[3].volume = 0.7

        // Round-trip keeps the conform flag; older JSON without the key decodes as false and is left alone.
        let decoded = try VideoProject.decode(p.encoded())
        XCTAssertEqual(decoded.clips.map(\.conformed), [true, false, true, true])
        let old = try JSONDecoder().decode(VideoClip.self, from: Data(#"{"path":"/clips/c0.mov","speed":0.5,"volume":0}"#.utf8))
        XCTAssertFalse(old.conformed)

        // Titles, markers and placed sounds follow the retimed clips via carry(from:).
        p.titles = [VideoTitle(start: 4, text: "mid c0"), VideoTitle(start: 9, text: "in c1")]
        p.markers = [VideoMarker(time: 4), VideoMarker(time: 9)]
        var voice = VideoAudio(path: "/v.m4a")
        voice.loop = false
        voice.start = 9
        p.audio = [voice]

        // 30 -> 24 fps: conformed clips follow; hand-set c1 stays; c3 keeps its raised volume.
        let before24 = p
        p.setFps(24) { rates[$0.path] ?? 0 }
        p.carry(from: before24)
        XCTAssertEqual(p.fps, 24)
        XCTAssertEqual(p.clips[0].speed, 24.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(p.clips[0].volume, 0)
        XCTAssertEqual(p.clips[1].speed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.clips[2].speed, 24.0 / 50, accuracy: 1e-9)
        XCTAssertEqual(p.clips[3].speed, 24.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(p.clips[3].volume, 0.7, accuracy: 1e-9)
        // c0 grew from 8 s to 10 s (source t=2 s moves from 4 s to 5 s; c1 starts at 10 s so +1 s moves from 9 s to 11 s).
        XCTAssertEqual(p.titles.map(\.start), [5, 11])
        XCTAssertEqual(p.markers.map(\.time), [5, 11])
        XCTAssertEqual(p.audio[0].start, 11, accuracy: 1e-9)

        // Broadcast rate: exact(29.97) / sourceFps.
        p.setFps(29.97) { rates[$0.path] ?? 0 }
        XCTAssertEqual(p.clips[0].speed, VideoRate.exact(29.97) / 60, accuracy: 1e-9)

        // Rate at or above source: 60 fps clip reaches 1.0x, 50 fps clip reaches 1.2x (still 1 recorded frame per output frame).
        p.setFps(60) { rates[$0.path] ?? 0 }
        XCTAssertEqual(p.clips[0].speed, 1.0, accuracy: 1e-9)
        XCTAssertEqual(p.clips[2].speed, 60.0 / 50, accuracy: 1e-9)
        XCTAssertTrue(p.clips[0].conformed)
        XCTAssertTrue(p.clips[2].conformed)

        // Lowering back to 25 fps still follows.
        p.setFps(25) { rates[$0.path] ?? 0 }
        XCTAssertEqual(p.clips[0].speed, 25.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(p.clips[2].speed, 0.5, accuracy: 1e-9)

        // Split keeps both halves conformed; applied versions reflect the retimed speeds.
        var v = VideoVersion(name: "9:16", width: 1080, height: 1920)
        v.hidden = [p.clips[1].id.uuidString]
        p.versions = [v]
        XCTAssertTrue(p.split(0, within: 4))
        XCTAssertTrue(p.clips[0].conformed)
        XCTAssertTrue(p.clips[1].conformed)
        p.setFps(30) { rates[$0.path] ?? 0 }
        XCTAssertEqual(p.clips[0].speed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.clips[1].speed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.applied(v.id).clips[0].speed, 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.applied(v.id).clips[1].speed, 0.5, accuracy: 1e-9)

        // Changing speed by hand, fitting a length, or adding a ramp breaks conform even if the flag stayed set.
        p.clips[0].speed = 0.75
        p.clips[1].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.3, from: p.clips[1].sourceIn, to: p.clips[1].sourceOut)
        p.clips[3].fit(6)
        XCTAssertFalse(p.clips[3].conformed)
        p.setFps(24) { rates[$0.path] ?? 0 }
        XCTAssertEqual(p.clips[0].speed, 0.75, accuracy: 1e-9)
        XCTAssertFalse(p.clips[0].conformed)
        XCTAssertEqual(p.clips[1].speed, 0.5, accuracy: 1e-9)
        XCTAssertFalse(p.clips[1].conformed)
        XCTAssertEqual(p.clips[3].speed, 4.0 / 6, accuracy: 1e-9)
    }

    func testSmoothCopyValidityAcrossFrameRateChanges() {
        var c = VideoClip(path: "/a.mov", sourceDuration: 10)
        c.between = .blend
        c.speed = 1
        // 60 fps clip blended at 30 fps: valid at 30 fps, invalid once project is raised to 60 fps (no longer gains).
        c.smooth = VideoSmoothCopy(path: "/copy30.mov", from: 0, to: 10, recipe: c.betweenRecipe(fps: 30))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 60, fps: 30, allowStale: false))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 60, fps: 30, allowStale: true))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 60, fps: 60, allowStale: false))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 60, fps: 60, allowStale: true))

        // 60 fps clip blended at 24 fps, then raised to 50 fps: still gains, but 24 fps copy is coarser than both 60 and 50.
        c.smooth = VideoSmoothCopy(path: "/copy24.mov", from: 0, to: 10, recipe: c.betweenRecipe(fps: 24))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 60, fps: 50, allowStale: true))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 60, fps: 50, allowStale: false))
        // Lowered from 30 to 24 fps: 30 fps copy still covers 24 fps as a preview stand-in, not for strict export.
        c.smooth = VideoSmoothCopy(path: "/copy30.mov", from: 0, to: 10, recipe: c.betweenRecipe(fps: 30))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 60, fps: 24, allowStale: true))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 60, fps: 24, allowStale: false))

        // 30 fps clip at 0.5x made at 24 fps (48 source-fps > 30): usable stand-in while 30 fps copy is built, not for export.
        c.speed = 0.5
        c.smooth = VideoSmoothCopy(path: "/slow24.mov", from: 0, to: 10, recipe: c.betweenRecipe(fps: 24))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 30, fps: 30, allowStale: true))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 30, fps: 30, allowStale: false))

        // Drawn frames on a Mac that cannot draw: exact match is kept, stale copy is not used since no new one can be made.
        c.between = .drawn
        c.smooth = VideoSmoothCopy(path: "/drawn24.mov", from: 0, to: 10, recipe: c.betweenRecipe(fps: 24))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 30, fps: 24, canDraw: false, allowStale: true))
        XCTAssertFalse(c.usesSmoothCopy(sourceFps: 30, fps: 30, canDraw: false, allowStale: true))
        XCTAssertTrue(c.usesSmoothCopy(sourceFps: 30, fps: 30, canDraw: true, allowStale: true))
    }

    // MARK: Align cuts to beat

    func testBeatAlignMovesCutsOntoBeatsInOrderAndIsIdempotent() {
        var p = VideoProject()
        var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 4)
        c0.sourceOut = 1.15
        var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 4)
        c1.sourceOut = 1.4
        c1.speed = 2 // 0.70 s on timeline
        var c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 6)
        c2.sourceOut = 2
        c2.ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.5, from: 0, to: 6)
        let c3 = VideoClip(path: "/clips/c3.mov", sourceDuration: 3)
        p.clips = [c0, c1, c2, c3]
        let originalIDs = p.clips.map(\.id)
        let originalRamp = c2.ramp
        let song = VideoAudio(path: "/music/song.mp3")
        p.audio = [song]

        let grid = MontageBeats.steady(bpm: 120, duration: 20)
        let first = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(first.moved, 3)
        XCTAssertEqual(first.left, 0)
        XCTAssertEqual(p.clips.map(\.id), originalIDs, "clip order stays")
        XCTAssertEqual(p.clips.map(\.speed), [1, 2, 1, 1], "speeds never change")
        XCTAssertEqual(p.clips[2].ramp, originalRamp, "speed ramp stays")

        // Cut 1 moved 1.15 -> 1.0; cut 2 targets its original time 1.85 and therefore snaps to 2.0 (no drift).
        XCTAssertEqual(p.starts[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(p.starts[2], 2.0, accuracy: 1e-6)
        XCTAssertEqual(p.clips[1].sourceOut, 2.0, accuracy: 1e-6)
        for cut in p.starts.dropFirst() {
            let nearest = grid.beats.map { abs($0 - cut) }.min() ?? .infinity
            XCTAssertLessThan(nearest, 1e-6, "cut \(cut) lands on a beat")
        }

        // Running it twice changes nothing more.
        let afterFirst = p
        let second = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(second.moved, 0)
        XCTAssertEqual(second.alreadyAligned, 3)
        XCTAssertEqual(second.left, 0)
        XCTAssertEqual(p, afterFirst)
    }

    func testBeatAlignPrefersBarLinesForLongShots() {
        var grid = MontageBeats.steady(bpm: 120, duration: 20)
        grid.downbeat = 1 // bar lines at 0.5, 2.5, 4.5, 6.5, ...
        let song = VideoAudio(path: "/music/song.mp3")

        // Long shot (2.15 s >= 3.5 beats): closer to off-bar 2.0 (0.15 s) than bar 2.5 (0.35 s), prefers bar 2.5.
        var longP = VideoProject()
        var longClip = VideoClip(path: "/clips/a.mov", sourceDuration: 5)
        longClip.sourceOut = 2.15
        longP.clips = [longClip, VideoClip(path: "/clips/b.mov", sourceDuration: 2)]
        longP.audio = [song]
        let longRes = VideoBeatAlign.align(&longP, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(longRes.moved, 1)
        XCTAssertEqual(longP.starts[1], 2.5, accuracy: 1e-6)

        // Short shot (1.15 s < 3.5 beats) ending at the same 2.15 s: snaps to the closer off-bar beat 2.0.
        var shortP = VideoProject()
        var lead = VideoClip(path: "/clips/lead.mov", sourceDuration: 5)
        lead.sourceOut = 1.0
        var shortClip = VideoClip(path: "/clips/short.mov", sourceDuration: 5)
        shortClip.sourceOut = 1.15
        shortP.clips = [lead, shortClip, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        shortP.audio = [song]
        let shortRes = VideoBeatAlign.align(&shortP, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(shortRes.alreadyAligned, 1)
        XCTAssertEqual(shortRes.moved, 1)
        XCTAssertEqual(shortP.starts[2], 2.0, accuracy: 1e-6)

        // Long shot whose bar line is past sourceDuration falls back to the reachable off-bar beat, and stays there on a second run.
        var capped = VideoProject()
        var tight = VideoClip(path: "/clips/tight.mov", sourceDuration: 2.2)
        tight.sourceOut = 2.15
        capped.clips = [tight, VideoClip(path: "/clips/b.mov", sourceDuration: 2)]
        capped.audio = [song]
        XCTAssertEqual(VideoBeatAlign.align(&capped, song: song, grid: grid, fileDuration: 20).moved, 1)
        XCTAssertEqual(capped.starts[1], 2.0, accuracy: 1e-6)
        let snapshot = capped
        XCTAssertEqual(VideoBeatAlign.align(&capped, song: song, grid: grid, fileDuration: 20).moved, 0)
        XCTAssertEqual(capped, snapshot)
    }

    func testBeatAlignRespectsMaterialLimitsPhotosAndFreezeFrames() {
        let grid = MontageBeats.steady(bpm: 120, duration: 30)
        let song = VideoAudio(path: "/music/song.mp3")

        // No tail handle, but head handle (sourceIn > 0): extends by pulling sourceIn earlier within 0...sourceDuration.
        var headP = VideoProject()
        var tailFull = VideoClip(path: "/clips/h.mov", sourceDuration: 5)
        tailFull.sourceIn = 3.15
        tailFull.sourceOut = 5.0
        headP.clips = [tailFull, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        headP.audio = [song]
        XCTAssertEqual(VideoBeatAlign.align(&headP, song: song, grid: grid, fileDuration: 30).moved, 1)
        XCTAssertEqual(headP.starts[1], 2.0, accuracy: 1e-6)
        XCTAssertEqual(headP.clips[0].sourceIn, 3.0, accuracy: 1e-6)
        XCTAssertEqual(headP.clips[0].sourceOut, 5.0, accuracy: 1e-6)

        // Unreachable video clip (cannot extend to 0.5, cannot shorten to 0.0) stays and increments left; photo and freeze frame resize freely; hidden clip stays untouched.
        var mix = VideoProject()
        let tiny = VideoClip(path: "/clips/tiny.mov", sourceDuration: 0.3)
        let photo = VideoClip(photo: "/clips/p.jpg", seconds: 1.35)
        var hold = VideoClip(path: "/clips/f.mov", sourceDuration: 5)
        hold.sourceIn = 1
        hold.hold = 0.85
        var hidden = VideoClip(path: "/clips/hidden.mov", sourceDuration: 2)
        hidden.hidden = true
        let tail = VideoClip(path: "/clips/tail.mov", sourceDuration: 2)
        mix.clips = [tiny, photo, hold, hidden, tail]
        mix.audio = [song]

        let res = VideoBeatAlign.align(&mix, song: song, grid: grid, fileDuration: 30)
        XCTAssertEqual(res.moved, 2)
        XCTAssertEqual(res.left, 1)
        XCTAssertEqual(mix.clips[0].sourceIn, 0, accuracy: 1e-9)
        XCTAssertEqual(mix.clips[0].sourceOut, 0.3, accuracy: 1e-9)
        XCTAssertEqual(mix.starts[2], 1.5, accuracy: 1e-6)
        XCTAssertEqual(mix.clips[2].hold ?? 0, 1.0, accuracy: 1e-6)
        XCTAssertEqual(mix.starts[4], 2.5, accuracy: 1e-6)
        XCTAssertEqual(mix.clips[3], hidden)

        let afterFirst = mix
        let again = VideoBeatAlign.align(&mix, song: song, grid: grid, fileDuration: 30)
        XCTAssertEqual(again.moved, 0)
        XCTAssertEqual(again.alreadyAligned, 2)
        XCTAssertEqual(again.left, 1)
        XCTAssertEqual(mix, afterFirst)
    }

    func testBeatAlignRespectsTransitionOverlaps() {
        let grid = MontageBeats.steady(bpm: 120, duration: 20)
        let song = VideoAudio(path: "/music/song.mp3")

        var p = VideoProject()
        var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 5)
        c0.sourceOut = 3.15
        var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 5)
        c1.sourceOut = 2.2
        c1.transition = VideoTransition(kind: .fade, duration: 0.5)
        var c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 5)
        c2.sourceOut = 2
        c2.transition = VideoTransition(kind: .dip, duration: 0.4)
        p.clips = [c0, c1, c2]
        p.audio = [song]

        let res = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(res.moved, 2)
        XCTAssertEqual(res.left, 0)
        // Each transition's midpoint sits on a beat.
        XCTAssertEqual(p.starts[1] + p.overlap(1) / 2, 3.0, accuracy: 1e-6)
        XCTAssertEqual(p.starts[2] + p.overlap(2) / 2, 4.5, accuracy: 1e-6)
        XCTAssertEqual(p.overlap(1), 0.5, accuracy: 1e-6)
        XCTAssertEqual(p.overlap(2), 0.4, accuracy: 1e-6)
        let snap = p
        XCTAssertEqual(VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20).moved, 0)
        XCTAssertEqual(p, snap)

        // A clip after a transition cannot shorten below twice that overlap (which would move the already-aligned transition).
        var guardP = VideoProject()
        var a = VideoClip(path: "/clips/a.mov", sourceDuration: 5)
        a.sourceOut = 2.5
        var b = VideoClip(path: "/clips/b.mov", sourceDuration: 1.2)
        b.sourceOut = 1.05
        b.transition = VideoTransition(kind: .fade, duration: 0.5)
        let c = VideoClip(path: "/clips/c.mov", sourceDuration: 2)
        guardP.clips = [a, b, c]
        guardP.audio = [song]
        let guardRes = VideoBeatAlign.align(&guardP, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(guardRes.moved, 1)
        XCTAssertEqual(guardRes.left, 1)
        XCTAssertEqual(guardP.starts[1] + guardP.overlap(1) / 2, 2.0, accuracy: 1e-6)
        XCTAssertEqual(guardP.overlap(1), 0.5, accuracy: 1e-6)
        XCTAssertEqual(guardP.clips[1].duration, 1.05, accuracy: 1e-6)
    }

    func testBeatAlignAccountsForStartTrimAndLoopOfSong() {
        let grid = MontageBeats.steady(bpm: 120, duration: 10)
        var song = VideoAudio(path: "/music/song.mp3")
        song.start = 2.0
        song.sourceIn = 1.0
        song.length = 4.0
        song.loop = true

        func makeTimeline(_ audio: VideoAudio) -> VideoProject {
            var p = VideoProject()
            var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 3)
            c0.sourceOut = 1.2
            var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 4)
            c1.sourceOut = 2.05
            var c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 5)
            c2.sourceOut = 3.7
            let c3 = VideoClip(path: "/clips/c3.mov", sourceDuration: 2)
            p.clips = [c0, c1, c2, c3]
            p.audio = [audio]
            return p
        }

        // Looped: cut 1 at 1.2 is > 1 beat before song.start (left); cut 2 snaps to bar 3.0; cut 3 snaps to looped bar 7.0.
        var looped = makeTimeline(song)
        let loopedRes = VideoBeatAlign.align(&looped, song: song, grid: grid, fileDuration: 10)
        XCTAssertEqual(loopedRes.moved, 2)
        XCTAssertEqual(loopedRes.left, 1)
        XCTAssertEqual(looped.starts[1], 1.2, accuracy: 1e-6)
        XCTAssertEqual(looped.starts[2], 3.0, accuracy: 1e-6)
        XCTAssertEqual(looped.starts[3], 7.0, accuracy: 1e-6)

        // Not looped: beats end before 6.0, so cut 3 at 6.70 cannot reach any beat and is left.
        song.loop = false
        var unlooped = makeTimeline(song)
        let unloopedRes = VideoBeatAlign.align(&unlooped, song: song, grid: grid, fileDuration: 10)
        XCTAssertEqual(unloopedRes.moved, 1)
        XCTAssertEqual(unloopedRes.left, 2)
        XCTAssertEqual(unlooped.starts[2], 3.0, accuracy: 1e-6)
        XCTAssertEqual(unlooped.starts[3], 6.7, accuracy: 1e-6)

        // Song choice: selected music wins; voice is ignored; otherwise the track covering the most timeline time wins.
        var pick = project([12])
        XCTAssertNil(VideoBeatAlign.chooseSong(in: pick) { _ in 10 })
        var voice = VideoAudio(path: "/v.m4a")
        voice.isVoice = true
        voice.loop = false
        var shortSong = VideoAudio(path: "/short.mp3")
        shortSong.loop = false
        var loopedShort = VideoAudio(path: "/loop.mp3")
        loopedShort.loop = true
        pick.audio = [voice]
        XCTAssertNil(VideoBeatAlign.chooseSong(in: pick, selected: voice.id) { _ in 60 })
        pick.audio = [voice, shortSong, loopedShort]
        let durations = ["/v.m4a": 60.0, "/short.mp3": 6.0, "/loop.mp3": 4.0]
        XCTAssertEqual(VideoBeatAlign.chooseSong(in: pick, selected: voice.id) { durations[$0.path] ?? 0 }?.id, loopedShort.id)
        XCTAssertEqual(VideoBeatAlign.chooseSong(in: pick, selected: shortSong.id) { durations[$0.path] ?? 0 }?.id, shortSong.id)
        loopedShort.loop = false
        pick.audio = [voice, shortSong, loopedShort]
        XCTAssertEqual(VideoBeatAlign.chooseSong(in: pick) { durations[$0.path] ?? 0 }?.id, shortSong.id)
    }

    func testBeatAlignCarriesItemsWithoutMovingBeatSong() {
        var p = VideoProject()
        var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 4)
        c0.sourceOut = 1.2
        var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 4)
        c1.sourceOut = 2.0
        var c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 4)
        c2.sourceOut = 2.0
        p.clips = [c0, c1, c2]
        var song = VideoAudio(path: "/music/song.mp3")
        song.start = 1.0
        song.loop = false
        var voice = VideoAudio(path: "/voice.m4a")
        voice.isVoice = true
        voice.loop = false
        voice.start = 2.2
        p.audio = [song, voice]
        p.titles = [VideoTitle(start: 2.2, text: "Mid")]
        p.overlays = [VideoOverlay(light: .leak, start: 3.5, seconds: 1, seed: 1)]
        p.markers = [VideoMarker(time: 2.2, name: "Note")]

        let grid = MontageBeats.steady(bpm: 120, duration: 10)
        let res = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 10)
        XCTAssertEqual(res.moved, 1)
        XCTAssertEqual(res.alreadyAligned, 1)
        XCTAssertEqual(p.starts[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(p.starts[2], 3.0, accuracy: 1e-6)
        // The beat song stays pinned while titles, overlays, markers and other sounds follow the -0.2 s shift.
        XCTAssertEqual(p.audio[0].start, 1.0, accuracy: 1e-9)
        XCTAssertEqual(p.audio[1].start, 2.0, accuracy: 1e-6)
        XCTAssertEqual(p.titles[0].start, 2.0, accuracy: 1e-6)
        XCTAssertEqual(p.overlays[0].start, 3.3, accuracy: 1e-6)
        XCTAssertEqual(p.markers[0].time, 2.0, accuracy: 1e-6)
    }

    /** Conformed slow-motion clips weigh by source length so Detect never flip-flops across rate changes. */
    func testFrameRateDetectIsStableWithConformedSlowMotion() {
        var p = VideoProject()
        p.fps = 24
        let normal = VideoClip(path: "/clips/a24.mov", sourceDuration: 5)
        var slow = VideoClip(path: "/clips/b60.mov", sourceDuration: 3)
        slow.speed = 24.0 / 60.0 // 7.5 s stretched on timeline, 3 s source
        slow.conformed = true
        p.clips = [normal, slow]
        let rates: [String: Double] = ["/clips/a24.mov": 60.0, "/clips/b60.mov": 60.0]
        let mixed: [String: Double] = ["/clips/a24.mov": 24.0, "/clips/b60.mov": 60.0]

        // 5 s of 24 fps beats 3 s of conformed 60 fps even though the conformed clip is 7.5 s on the 24 fps timeline.
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 24)
        p.setFps(60) { mixed[$0.path] ?? 0 }
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 24)
        p.setFps(30) { mixed[$0.path] ?? 0 }
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 24)

        // When the conformed clip has more source time (6 s > 5 s), 60 fps wins consistently at every rate.
        p.setFps(24) { mixed[$0.path] ?? 0 }
        p.clips[1].sourceDuration = 6
        p.clips[1].sourceOut = 6
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 60)
        p.setFps(60) { mixed[$0.path] ?? 0 }
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 60)

        // A hand-set (non-conformed) slow-motion clip still counts by its timeline length (7.5 s > 5 s).
        p.setFps(24) { rates[$0.path] ?? 0 }
        var manual = VideoClip(path: "/clips/b60.mov", sourceDuration: 3)
        manual.speed = 0.4
        manual.conformed = false
        p.clips = [normal, manual]
        XCTAssertEqual(VideoFrameRateDetect.detect(from: p) { mixed[$0.path] ?? 0 }, 60)
    }

    /** All music tracks stay pinned so split songs never shift, and all pieces of the same song contribute beats. */
    func testBeatAlignPinsAllMusicAndUsesAllPiecesOfSameSong() {
        var p = VideoProject()
        var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 5)
        c0.sourceOut = 1.2
        var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 6)
        c1.sourceOut = 3.4 // orig cut 2 at 4.6
        let c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 3)
        p.clips = [c0, c1, c2]

        var piece1 = VideoAudio(path: "/music/song.mp3")
        piece1.start = 0.0
        piece1.length = 3.0
        piece1.loop = false
        var piece2 = VideoAudio(path: "/music/song.mp3")
        piece2.start = 4.2 // beats at 4.2, 4.7, 5.2... (off piece1's 0.5 grid)
        piece2.length = 4.0
        piece2.loop = false
        var otherMusic = VideoAudio(path: "/music/pad.mp3")
        otherMusic.start = 1.3
        otherMusic.loop = false
        var voice = VideoAudio(path: "/voice.m4a")
        voice.isVoice = true
        voice.start = 2.2
        voice.loop = false
        p.audio = [piece1, piece2, otherMusic, voice]

        let grid = MontageBeats.steady(bpm: 120, duration: 10)
        let res = VideoBeatAlign.align(&p, song: piece1, grid: grid, fileDuration: 10)
        XCTAssertEqual(res.moved, 2)
        XCTAssertEqual(p.starts[1], 1.0, accuracy: 1e-6)
        // Cut 2 aligns to piece 2's beat at 4.7 (nearest to original 4.6).
        XCTAssertEqual(p.starts[2], 4.7, accuracy: 1e-6)
        // Every music piece stays pinned; voice-over follows the -0.2 s shift.
        XCTAssertEqual(p.audio[0].start, 0.0, accuracy: 1e-9)
        XCTAssertEqual(p.audio[1].start, 4.2, accuracy: 1e-9)
        XCTAssertEqual(p.audio[2].start, 1.3, accuracy: 1e-9)
        XCTAssertEqual(p.audio[3].start, 2.0, accuracy: 1e-6)
    }

    /** Aligning never extends a clip with covers past the span its covers were tracked or searched over. */
    func testBeatAlignDoesNotExtendClipsWithCoversPastTrackedOrSearchedSpan() {
        let grid = MontageBeats.steady(bpm: 120, duration: 20) // beats every 0.5 s
        let song = VideoAudio(path: "/music/song.mp3")

        // Hand-made cover tracked 2.0...4.45 on a 10 s clip trimmed 2.0...4.35 (duration 2.4):
        // nearest beat 2.5 would require extending past 4.45, so it trims shorter to 2.0 instead.
        var handP = VideoProject()
        var covered = VideoClip(path: "/clips/covered.mov", sourceDuration: 10)
        covered.sourceIn = 2.0
        covered.sourceOut = 4.4
        let handTrack = VideoTrack(points: [VideoTrackPoint(t: 2.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
                                            VideoTrackPoint(t: 4.45, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])
        covered.covers = [VideoCover(kind: .blur, track: handTrack)]
        handP.clips = [covered, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        handP.audio = [song]
        let handRes = VideoBeatAlign.align(&handP, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(handRes.moved, 1)
        XCTAssertEqual(handP.starts[1], 2.0, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(handP.clips[0].sourceIn, 2.0 - 1e-9)
        XCTAssertLessThanOrEqual(handP.clips[0].sourceOut, 4.45 + 1e-9)

        // Find cover (own = true) tracked 2.0...4.45 stays bounded by its track even if searched is wider.
        var findP = VideoProject()
        var findClip = VideoClip(path: "/clips/find.mov", sourceDuration: 10)
        findClip.sourceIn = 2.0
        findClip.sourceOut = 4.4
        var findCover = VideoCover(kind: .blur, track: handTrack)
        findCover.found = .chest
        findCover.own = true
        findClip.covers = [findCover]
        findClip.searched = VideoCoverSearch(parts: [.chest], from: 0, to: 10)
        findP.clips = [findClip, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        findP.audio = [song]
        XCTAssertEqual(VideoBeatAlign.align(&findP, song: song, grid: grid, fileDuration: 20).moved, 1)
        XCTAssertEqual(findP.starts[1], 2.0, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(findP.clips[0].sourceOut, 4.45 + 1e-9)

        // Cover tracked wide enough (1.5...5.0) still allows extending to 2.5.
        var wideP = VideoProject()
        var wideClip = VideoClip(path: "/clips/wide.mov", sourceDuration: 10)
        wideClip.sourceIn = 2.0
        wideClip.sourceOut = 4.4
        let wideTrack = VideoTrack(points: [VideoTrackPoint(t: 1.5, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
                                            VideoTrackPoint(t: 5.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])
        wideClip.covers = [VideoCover(kind: .blur, track: wideTrack)]
        wideP.clips = [wideClip, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        wideP.audio = [song]
        XCTAssertEqual(VideoBeatAlign.align(&wideP, song: song, grid: grid, fileDuration: 20).moved, 1)
        XCTAssertEqual(wideP.starts[1], 2.5, accuracy: 1e-6)
        XCTAssertEqual(wideP.clips[0].sourceOut, 4.5, accuracy: 1e-6)

        // Untracked single-point cover cannot extend at all.
        var singleP = VideoProject()
        var singleClip = VideoClip(path: "/clips/single.mov", sourceDuration: 10)
        singleClip.sourceIn = 2.0
        singleClip.sourceOut = 2.4
        singleClip.covers = [VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 2.2, x: 0.5, y: 0.5, w: 0.2, h: 0.2)]))]
        singleP.clips = [singleClip, VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        singleP.audio = [song]
        let singleRes = VideoBeatAlign.align(&singleP, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(singleRes.left, 1)
        XCTAssertEqual(singleP.clips[0].sourceIn, 2.0, accuracy: 1e-9)
        XCTAssertEqual(singleP.clips[0].sourceOut, 2.4, accuracy: 1e-9)
    }

    /** Measuring each cut from its original time prevents cumulative drift across successive cuts. */
    func testBeatAlignDoesNotDriftAcrossCuts() {
        let grid = MontageBeats.steady(bpm: 120, duration: 20)
        let song = VideoAudio(path: "/music/song.mp3")

        var p = VideoProject()
        var c0 = VideoClip(path: "/clips/c0.mov", sourceDuration: 4)
        c0.sourceOut = 1.15 // orig cut 1 = 1.15 -> 1.0
        var c1 = VideoClip(path: "/clips/c1.mov", sourceDuration: 4)
        c1.sourceOut = 0.70 // orig cut 2 = 1.85 -> 2.0 (would drift to 1.5 if measured after cut 1)
        var c2 = VideoClip(path: "/clips/c2.mov", sourceDuration: 4)
        c2.sourceOut = 0.70 // orig cut 3 = 2.55 -> 2.5 (would drift to 2.0, >1 beat from 2.55)
        let c3 = VideoClip(path: "/clips/c3.mov", sourceDuration: 2)
        p.clips = [c0, c1, c2, c3]
        p.audio = [song]

        let origCuts = Array(p.starts.dropFirst())
        let res = VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20)
        XCTAssertEqual(res.moved, 3)
        XCTAssertEqual(p.starts[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(p.starts[2], 2.0, accuracy: 1e-6)
        XCTAssertEqual(p.starts[3], 2.5, accuracy: 1e-6)
        for (orig, now) in zip(origCuts, p.starts.dropFirst()) {
            XCTAssertLessThanOrEqual(abs(now - orig), 0.25 + 1e-6)
        }
        let snap = p
        XCTAssertEqual(VideoBeatAlign.align(&p, song: song, grid: grid, fileDuration: 20).moved, 0)
        XCTAssertEqual(p, snap)
    }

    /** Aligning never shrinks a shot below min(0.25 beat, half original length) or minimumClip. */
    func testBeatAlignRespectsMinimumShotLength() {
        // 120 bpm (period 0.5 s -> quarter beat = 0.125 s), beat at 0.06 s:
        // a 0.40 s clip cannot extend to 0.56 and must not shrink to 0.06 (< 0.125 s).
        let grid120 = MontageBeats.steady(bpm: 120, duration: 20)
        var s120 = VideoAudio(path: "/music/s120.mp3")
        s120.start = 0.06
        var p1 = VideoProject()
        p1.clips = [VideoClip(path: "/clips/short.mov", sourceDuration: 0.40), VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        p1.audio = [s120]
        let r1 = VideoBeatAlign.align(&p1, song: s120, grid: grid120, fileDuration: 20)
        XCTAssertEqual(r1.moved, 0)
        XCTAssertEqual(r1.left, 1)
        XCTAssertEqual(p1.clips[0].duration, 0.40, accuracy: 1e-9)

        // 60 bpm (period 1.0 s -> quarter beat = 0.25 s): for a 0.20 s clip, half original length (0.10 s) governs.
        let grid60 = MontageBeats.steady(bpm: 60, duration: 20)
        var s60Allow = VideoAudio(path: "/music/s60.mp3")
        s60Allow.start = 0.12
        var p2 = VideoProject()
        p2.clips = [VideoClip(path: "/clips/tiny.mov", sourceDuration: 0.20), VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        p2.audio = [s60Allow]
        XCTAssertEqual(VideoBeatAlign.align(&p2, song: s60Allow, grid: grid60, fileDuration: 20).moved, 1)
        XCTAssertEqual(p2.clips[0].duration, 0.12, accuracy: 1e-6)

        // At 0.08 s (< 0.5 * 0.20 = 0.10 s, even though above minimumClip 0.05 s), shrinking is refused.
        var s60Block = s60Allow
        s60Block.start = 0.08
        var p3 = VideoProject()
        p3.clips = [VideoClip(path: "/clips/tiny.mov", sourceDuration: 0.20), VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        p3.audio = [s60Block]
        XCTAssertEqual(VideoBeatAlign.align(&p3, song: s60Block, grid: grid60, fileDuration: 20).left, 1)
        XCTAssertEqual(p3.clips[0].duration, 0.20, accuracy: 1e-9)

        // Never shrinks under minimumClip (1 frame = 1/30 s at default 30 fps) even when half the original shot is smaller.
        var s60Floor = s60Allow
        s60Floor.start = 0.028 // > 0.5 * 0.05 (0.025), but < minimumClip (1/30 ≈ 0.0333)
        var p4 = VideoProject()
        p4.clips = [VideoClip(path: "/clips/micro.mov", sourceDuration: 0.05), VideoClip(path: "/clips/end.mov", sourceDuration: 2)]
        p4.audio = [s60Floor]
        XCTAssertEqual(VideoBeatAlign.align(&p4, song: s60Floor, grid: grid60, fileDuration: 20).left, 1)
        XCTAssertEqual(p4.clips[0].duration, 0.05, accuracy: 1e-9)
    }
}
