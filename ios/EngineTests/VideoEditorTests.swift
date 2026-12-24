import XCTest

/** RawBoy Desktop's Video mode: the project model, timeline edits and export arithmetic (`Desktop/Video/`, pure). */
final class VideoEditorTests: XCTestCase {
    private func project(_ durations: [Double]) -> VideoProject {
        var p = VideoProject()
        p.clips = durations.enumerated().map { VideoClip(path: "/clips/c\($0.offset).mov", sourceDuration: $0.element) }
        return p
    }

    func testDurationAndStarts() {
        let p = project([4, 2.5, 3])
        XCTAssertEqual(p.duration, 9.5, accuracy: 1e-9)
        XCTAssertEqual(p.starts, [0, 4, 6.5])
    }

    func testLocate() {
        var p = project([4, 2.5, 3])
        p.clips[1].sourceIn = 10
        p.clips[1].sourceOut = 12.5
        XCTAssertEqual(p.locate(1)?.index, 0)
        XCTAssertEqual(p.locate(4)?.index, 1)
        XCTAssertEqual(p.locate(5)!.sourceTime, 11, accuracy: 1e-9)
        // The very end belongs to the last clip, at its out point.
        XCTAssertEqual(p.locate(9.5)?.index, 2)
        XCTAssertEqual(p.locate(9.5)!.sourceTime, 3, accuracy: 1e-9)
        XCTAssertNil(VideoProject().locate(0))
    }

    func testSplitKeepsTheTotalAndGivesTheSecondPieceANewId() {
        var p = project([4, 2])
        XCTAssertTrue(p.split(at: 1.5))
        XCTAssertEqual(p.clips.count, 3)
        XCTAssertEqual(p.clips[0].sourceOut, 1.5, accuracy: 1e-9)
        XCTAssertEqual(p.clips[1].sourceIn, 1.5, accuracy: 1e-9)
        XCTAssertEqual(p.clips[1].sourceOut, 4, accuracy: 1e-9)
        XCTAssertNotEqual(p.clips[0].id, p.clips[1].id)
        XCTAssertEqual(p.duration, 6, accuracy: 1e-9)
    }

    func testSplitAtACutDoesNothing() {
        var p = project([4, 2])
        XCTAssertFalse(p.split(at: 4))
        XCTAssertFalse(p.split(at: 4 + 0.5 / 30))
        XCTAssertFalse(p.split(at: 0))
        XCTAssertEqual(p.clips.count, 2)
    }

    func testTrimsKeepAFrameAndStayInsideTheFile() {
        var p = project([4])
        p.trimStart(0, to: 3.99)
        XCTAssertEqual(p.clips[0].sourceIn, 4 - 1.0 / 30, accuracy: 1e-9)
        p.trimStart(0, to: -2)
        XCTAssertEqual(p.clips[0].sourceIn, 0)
        p.trimEnd(0, to: 10)
        XCTAssertEqual(p.clips[0].sourceOut, 4)
        p.trimEnd(0, to: 0)
        XCTAssertEqual(p.clips[0].sourceOut, 1.0 / 30, accuracy: 1e-9)
    }

    func testMove() {
        var p = project([1, 2, 3])
        let ids = p.clips.map(\.id)
        p.move(0, to: 2)
        XCTAssertEqual(p.clips.map(\.id), [ids[1], ids[2], ids[0]])
        p.move(2, to: -5)
        XCTAssertEqual(p.clips.map(\.id), ids)
    }

    func testPathsAreSavedRelativeToTheProjectFolder() {
        var p = project([1])
        p.clips[0].path = "/Videos/trip/day1/a.mov"
        p.audio = [VideoAudio(path: "/Music/song.mp3"), VideoAudio(path: "/Videos/trip/sound/wind.wav")]
        let folder = URL(fileURLWithPath: "/Videos/trip")
        let saved = p.relativized(to: folder)
        XCTAssertEqual(saved.clips[0].path, "day1/a.mov")
        XCTAssertEqual(saved.audio[0].path, "/Music/song.mp3")  // outside the folder: stays absolute
        XCTAssertEqual(saved.audio[1].path, "sound/wind.wav")
        XCTAssertEqual(saved.resolved(from: folder), p)
    }

    func testAutomaticSizeFollowsThePictureInEvenPixels() throws {
        let size = VideoProject.automaticSize(forPicture: 4001, 3001)
        XCTAssertEqual(size?.width, 4000)
        XCTAssertEqual(size?.height, 3000)
        XCTAssertNil(VideoProject.automaticSize(forPicture: 0, 0))
        XCTAssertTrue(VideoProject().automaticSize)
        var p = VideoProject()
        p.automaticSize = false
        XCTAssertFalse(try VideoProject.decode(p.encoded()).automaticSize)
        // Files from before the setting existed are automatic.
        XCTAssertTrue(try VideoProject.decode(Data(#"{"width":1280}"#.utf8)).automaticSize)
        XCTAssertTrue(VideoFrameSize.presets.contains { $0.width == 1280 && $0.height == 720 })
    }

    func testRoundTripAndForwardCompatibleDecoding() throws {
        var p = project([2])
        p.clips[0].grade.kind = .film
        p.clips[0].grade.choice = "portra400"
        p.clips[0].crop.zoom = 1.5
        XCTAssertEqual(try VideoProject.decode(p.encoded()), p)
        // A file from a later version with fewer and unknown keys still opens with defaults.
        let json = #"{"clips":[{"path":"a.mov","sourceDuration":3,"grade":{"kind":"look","future":1}}],"tracks":[]}"#
        let q = try VideoProject.decode(Data(json.utf8))
        XCTAssertEqual(q.fps, 30)
        XCTAssertEqual(q.clips[0].sourceOut, 3)
        XCTAssertEqual(q.clips[0].grade.kind, .look)
        XCTAssertEqual(q.clips[0].grade.strength, 1)
        XCTAssertEqual(q.clips[0].speed, 1)
        XCTAssertNil(q.clips[0].transition)
    }

    func testAProjectOfANewerRawBoyIsLeftAlone() {
        XCTAssertThrowsError(try VideoProject.decode(Data(#"{"version": 4, "clips": []}"#.utf8))) { XCTAssertTrue($0 is VideoProject.Newer) }
    }

    func testVersion1MusicOpensAsASoundTrack() throws {
        let json = #"{"clips":[],"music":{"path":"song.mp3","volume":0.5,"fadeOut":3}}"#
        let p = try VideoProject.decode(Data(json.utf8))
        XCTAssertEqual(p.audio.count, 1)
        XCTAssertEqual(p.audio[0].path, "song.mp3")
        XCTAssertEqual(p.audio[0].volume, 0.5)
        XCTAssertEqual(p.audio[0].fadeOut, 3)
        XCTAssertTrue(p.audio[0].loop)
        XCTAssertEqual(p.version, 3)
        // Saved again, it is a version 2 file with no music key.
        let saved = String(decoding: try p.encoded(), as: UTF8.self)
        XCTAssertFalse(saved.contains("\"music\""))
        XCTAssertEqual(try VideoProject.decode(p.encoded()), p)
    }

    func testSourceFormatGuess() {
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "VID_20261210_Log_HEVC.mp4", transfer: nil), .appleLog)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "PXL_1234-flat.mp4", transfer: nil), .appleLog)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "IMG_1.MOV", transfer: "ITU_R_2100_HLG"), .hlg)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "IMG_2.MOV", transfer: "SMPTE_ST_2084_PQ"), .hlg)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "IMG_3.MOV", transfer: "AppleLog"), .appleLog)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "IMG_4.MOV", transfer: "ITU_R_709_2"), .rec709)
        XCTAssertEqual(VideoSourceFormat.guess(fileName: "clip.mkv", transfer: nil), .rec709)
    }

    func testCropFillsTheFrameAndStaysInside() {
        let full = VideoCrop.full
        // 16:9 source into 16:9: everything.
        let a = full.sampleRect(sourceWidth: 1920, sourceHeight: 1080, outWidth: 3840, outHeight: 2160)
        XCTAssertEqual(a.width, 1, accuracy: 1e-9)
        XCTAssertEqual(a.height, 1, accuracy: 1e-9)
        // 16:9 source into 9:16: the middle strip, full height.
        let b = full.sampleRect(sourceWidth: 1920, sourceHeight: 1080, outWidth: 1080, outHeight: 1920)
        XCTAssertEqual(b.height, 1, accuracy: 1e-9)
        XCTAssertEqual(b.width, (9.0 / 16) / (16.0 / 9), accuracy: 1e-9)
        XCTAssertEqual(b.x + b.width / 2, 0.5, accuracy: 1e-9)
        // Zoomed 2x and pushed to the corner: half the size, clamped inside the picture.
        var c = VideoCrop()
        c.zoom = 2
        c.centerX = 0
        c.centerY = 1
        let r = c.sampleRect(sourceWidth: 1920, sourceHeight: 1080, outWidth: 1920, outHeight: 1080)
        XCTAssertEqual(r.width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.x, 0, accuracy: 1e-9)
        XCTAssertEqual(r.y, 0.5, accuracy: 1e-9)
    }

    func testFileSizeTargetBitrate() {
        // 100 MB over 60 s with 192 kbit/s of sound: 98 MB of payload, minus the sound.
        let v = VideoExportMath.videoBitrate(targetBytes: 100_000_000, duration: 60, audioBitsPerSecond: 192_000)
        let payload: Double = 100_000_000 * 8 * 0.98
        let sound: Double = 192_000 * 60
        XCTAssertEqual(v, (payload - sound) / 60, accuracy: 1)
        // And the estimate turns it back into the target.
        XCTAssertEqual(VideoExportMath.estimatedBytes(videoBitsPerSecond: v, audioBitsPerSecond: 192_000, duration: 60),
                       100_000_000, accuracy: 1)
        // Sound alone over budget: no video bits, never negative.
        XCTAssertEqual(VideoExportMath.videoBitrate(targetBytes: 1000, duration: 60, audioBitsPerSecond: 192_000), 0)
        XCTAssertEqual(VideoExportMath.videoBitrate(targetBytes: 1000, duration: 0, audioBitsPerSecond: 0), 0)
    }

    func testRateModes() {
        var s = VideoExportSettings()
        s.codec = .h264
        s.rateMode = .quality
        XCTAssertNil(VideoExportMath.videoBitrate(s, duration: 10))
        s.rateMode = .bitrate
        s.bitrateMbps = 12
        XCTAssertEqual(VideoExportMath.videoBitrate(s, duration: 10), 12_000_000)
        s.rateMode = .fileSize
        s.targetMB = 25
        XCTAssertEqual(VideoExportMath.videoBitrate(s, duration: 10)!,
                       VideoExportMath.videoBitrate(targetBytes: 25_000_000, duration: 10, audioBitsPerSecond: 192_000))
        s.codec = .proRes422HQ
        XCTAssertNil(VideoExportMath.videoBitrate(s, duration: 10))
        XCTAssertGreaterThan(VideoExportMath.minimumSensibleBitrate(width: 1920, height: 1080, fps: 30, codec: .h264), 3_000_000)
    }

    // MARK: Transitions, speed, photos, markers, range

    func testTransitionsOverlapClipsByTheirLengthCappedAtHalfAClip() {
        var p = project([4, 2, 3])
        p.clips[1].transition = VideoTransition(kind: .fade, duration: 0.5)
        p.clips[2].transition = VideoTransition(kind: .dip, duration: 5)  // capped at half of the 2 s clip
        XCTAssertEqual(p.overlap(0), 0)
        XCTAssertEqual(p.overlap(1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(p.overlap(2), 1, accuracy: 1e-9)
        XCTAssertEqual(p.starts[1], 3.5, accuracy: 1e-9)
        XCTAssertEqual(p.starts[2], 4.5, accuracy: 1e-9)
        XCTAssertEqual(p.duration, 7.5, accuracy: 1e-9)
        // Inside a transition the later clip is the one under the playhead.
        XCTAssertEqual(p.locate(3.75)?.index, 1)
        XCTAssertEqual(p.locate(3.75)!.sourceTime, 0.25, accuracy: 1e-9)
        // A cut overlaps nothing, whatever its length.
        p.clips[1].transition = VideoTransition(kind: .cut, duration: 1)
        XCTAssertEqual(p.overlap(1), 0)
    }

    func testSpeedChangesTheClipsLengthAndItsSourceTimes() {
        var p = project([4, 2])
        p.clips[0].speed = 2
        XCTAssertEqual(p.clips[0].duration, 2, accuracy: 1e-9)
        XCTAssertEqual(p.duration, 4, accuracy: 1e-9)
        XCTAssertEqual(p.locate(1)!.sourceTime, 2, accuracy: 1e-9)
        XCTAssertTrue(p.split(at: 1))
        XCTAssertEqual(p.clips[0].sourceOut, 2, accuracy: 1e-9)
        XCTAssertEqual(p.clips[1].sourceIn, 2, accuracy: 1e-9)
        XCTAssertEqual(p.duration, 4, accuracy: 1e-9)
    }

    func testPhotoClipsAndSplittingAMove() {
        var p = VideoProject()
        var photo = VideoClip(photo: "/p/a.jpg", seconds: 4)
        photo.motion = VideoMotion(from: VideoRect(x: 0, y: 0, w: 1, h: 1), to: VideoRect(x: 0.2, y: 0.2, w: 0.5, h: 0.5))
        photo.fadeIn = 0.5
        photo.fadeOut = 0.5
        p.clips = [photo]
        XCTAssertTrue(p.clips[0].isPhoto)
        XCTAssertEqual(p.clips[0].volume, 0)
        XCTAssertEqual(p.duration, 4)
        // Photos can be lengthened as far as wanted.
        p.trimEnd(0, to: 60)
        XCTAssertEqual(p.duration, 60)
        p.trimEnd(0, to: 4)
        XCTAssertTrue(p.split(at: 1))
        let a = p.clips[0], b = p.clips[1]
        XCTAssertEqual(a.motion!.to, b.motion!.from)
        XCTAssertEqual(a.motion!.to.x, 0.05, accuracy: 1e-9)
        XCTAssertEqual(a.motion!.to.w, 0.875, accuracy: 1e-9)
        XCTAssertEqual(b.motion!.to, photo.motion!.to)
        // The fades stay at the outer ends.
        XCTAssertEqual(a.fadeIn, 0.5)
        XCTAssertEqual(a.fadeOut, 0)
        XCTAssertEqual(b.fadeIn, 0)
        XCTAssertEqual(b.fadeOut, 0.5)
    }

    func testMotionInterpolates() {
        let m = VideoMotion(from: VideoRect(x: 0, y: 0, w: 1, h: 1), to: VideoRect(x: 0.5, y: 0.25, w: 0.5, h: 0.5))
        XCTAssertEqual(m.at(0), m.from)
        XCTAssertEqual(m.at(1), m.to)
        XCTAssertEqual(m.at(2), m.to)
    }

    func testMarkersAndStops() {
        var p = project([4, 2])
        p.toggleMarker(at: 1)
        p.toggleMarker(at: 5)
        XCTAssertEqual(p.markers, [1, 5])
        p.toggleMarker(at: 1 + 0.4 / 30)  // within half a frame: removes it
        XCTAssertEqual(p.markers, [5])
        p.toggleMarker(at: 1)
        XCTAssertEqual(p.nextStop(after: 0, forward: true), 1)
        XCTAssertEqual(p.nextStop(after: 1, forward: true), 4)
        XCTAssertEqual(p.nextStop(after: 4, forward: true), 5)
        XCTAssertEqual(p.nextStop(after: 5, forward: true), 6)
        XCTAssertNil(p.nextStop(after: 6, forward: true))
        XCTAssertEqual(p.nextStop(after: 4.5, forward: false), 4)
        XCTAssertEqual(p.nextStop(after: 0.5, forward: false), 0)
        XCTAssertNil(p.nextStop(after: 0, forward: false))
    }

    func testExportRange() {
        var p = project([4, 2])
        XCTAssertEqual(p.exportRange.start, 0)
        XCTAssertEqual(p.exportRange.end, 6)
        p.rangeIn = 1
        p.rangeOut = 3
        XCTAssertEqual(p.exportRange.start, 1)
        XCTAssertEqual(p.exportRange.end, 3)
        p.rangeOut = 99
        XCTAssertEqual(p.exportRange.end, 6)
        // Out before In: the whole timeline.
        p.rangeIn = 5
        p.rangeOut = 2
        XCTAssertEqual(p.exportRange.start, 0)
        XCTAssertEqual(p.exportRange.end, 6)
    }

    // MARK: Sound

    func testSoundEnvelopeFadesAndDucks() {
        let lv = { (t: Double) in
            VideoSoundEnvelope.level(at: t, start: 0, end: 10, volume: 0.8, fadeIn: 1, fadeOut: 2, duck: 0.25,
                                     duckIntervals: [(4, 6)], duckRamp: 0.5)
        }
        XCTAssertEqual(lv(0), 0, accuracy: 1e-9)
        XCTAssertEqual(lv(0.5), 0.4, accuracy: 1e-9)
        XCTAssertEqual(lv(2), 0.8, accuracy: 1e-9)
        XCTAssertEqual(lv(3.75), 0.8 * 0.625, accuracy: 1e-9)
        XCTAssertEqual(lv(5), 0.2, accuracy: 1e-9)
        XCTAssertEqual(lv(7), 0.8, accuracy: 1e-9)
        XCTAssertEqual(lv(9), 0.4, accuracy: 1e-9)
        XCTAssertEqual(lv(10), 0, accuracy: 1e-9)
        XCTAssertEqual(lv(11), 0)
        // The keys hold every corner, in order, and linear ramps between them give back the envelope.
        let keys = VideoSoundEnvelope.keys(start: 0, end: 10, volume: 0.8, fadeIn: 1, fadeOut: 2, duck: 0.25,
                                           duckIntervals: [(4, 6)], duckRamp: 0.5)
        XCTAssertEqual(keys.map(\.time), [0, 1, 3.5, 4, 6, 6.5, 8, 10])
        for t in stride(from: 0.0, through: 10, by: 0.1) {
            let j = keys.lastIndex { $0.time <= t + 1e-9 }!
            let k = min(j + 1, keys.count - 1)
            let a = keys[j], b = keys[k]
            let v = b.time > a.time ? a.level + (b.level - a.level) * (t - a.time) / (b.time - a.time) : a.level
            XCTAssertEqual(v, lv(t), accuracy: 1e-9, "at \(t)")
        }
        // Fades longer than the track meet in the middle.
        XCTAssertEqual(VideoSoundEnvelope.level(at: 1, start: 0, end: 2, volume: 1, fadeIn: 5, fadeOut: 5), 1, accuracy: 1e-9)
        XCTAssertEqual(VideoSoundEnvelope.keys(start: 0, end: 2, volume: 1, fadeIn: 5, fadeOut: 5).count, 3)
    }

    // MARK: Export

    func testSecondPassCorrectsTheBitrateTowardsTheTarget() {
        // First pass came out 20% over on the video part: the second asks for that much less.
        let duration = 60.0, audio = 192_000.0
        let target = 100_000_000.0
        let first = VideoExportMath.videoBitrate(targetBytes: target, duration: duration, audioBitsPerSecond: audio)
        let videoBits = first * duration * 1.2
        let actual = (videoBits + audio * duration) / 8 / 0.98
        let second = VideoExportMath.correctedBitrate(previous: first, actualBytes: actual, targetBytes: target,
                                                      duration: duration, audioBitsPerSecond: audio)
        XCTAssertEqual(second, first / 1.2, accuracy: 1)
        // Spot on: unchanged; nonsense input: unchanged.
        XCTAssertEqual(VideoExportMath.correctedBitrate(previous: first, actualBytes: target, targetBytes: target,
                                                        duration: duration, audioBitsPerSecond: audio), first, accuracy: 1)
        XCTAssertEqual(VideoExportMath.correctedBitrate(previous: 5e6, actualBytes: 0, targetBytes: target,
                                                        duration: duration, audioBitsPerSecond: audio), 5e6)
    }

    func testExportSettingsDecodeWithoutMultiPass() throws {
        let s = try JSONDecoder().decode(VideoExportSettings.self, from: Data(#"{"codec":"h264"}"#.utf8))
        XCTAssertFalse(s.multiPass)
        XCTAssertEqual(s.codec, .h264)
        XCTAssertFalse(VideoExportPreset.builtIn.isEmpty)
    }

    // MARK: Montage (the web's plan.test.ts and beats.test.ts)

    private func photos(_ n: Int, _ w: Double = 6000, _ h: Double = 4000) -> [MontageItem] {
        (0..<n).map { _ in MontageItem(kind: .photo, width: w, height: h) }
    }

    private func clip(_ duration: Double) -> MontageItem { MontageItem(kind: .clip, width: 1920, height: 1080, duration: duration) }

    func testBeatsPerShot() {
        XCTAssertEqual(MontagePlanner.beatsPerShot(bpm: 120, pace: .fast), 2)
        XCTAssertEqual(MontagePlanner.beatsPerShot(bpm: 120, pace: .medium), 4)
        XCTAssertEqual(MontagePlanner.beatsPerShot(bpm: 120, pace: .slow), 8)
        XCTAssertEqual(MontagePlanner.beatsPerShot(bpm: 60, pace: .fast), 1)
    }

    func testMontageCutsOnTheBeatLongShotsOnBarLines() {
        var grid = MontageBeats.steady(bpm: 120, duration: 120, offset: 0.25)
        grid.downbeat = 1
        let plan = MontagePlanner.plan(photos(6), grid: grid, pace: .medium, style: .cuts, width: 1920, height: 1080)
        XCTAssertEqual(plan.segments.count, 6)
        for s in plan.segments.dropFirst() {
            let i = grid.beats.firstIndex { abs($0 - s.start) < 1e-9 }
            XCTAssertNotNil(i)
            XCTAssertEqual(((i! - grid.downbeat) % 4 + 4) % 4, 0)
        }
        for i in 1..<plan.segments.count {
            XCTAssertEqual(plan.segments[i].start, plan.segments[i - 1].end, accuracy: 1e-9)
        }
        XCTAssertEqual(plan.duration, plan.segments[5].end, accuracy: 1e-9)
    }

    func testMontageOverlapsShotsByTheirCrossfades() {
        let plan = MontagePlanner.plan(photos(4), grid: MontageBeats.steady(bpm: 100, duration: 120), pace: .medium,
                                       style: .smooth, width: 1920, height: 1080)
        for i in 1..<4 {
            let a = plan.segments[i - 1], b = plan.segments[i]
            XCTAssertEqual(b.transition.kind, .fade)
            XCTAssertEqual(a.end - b.start, b.transition.duration, accuracy: 1e-9)
            XCTAssertEqual(MontagePlanner.activeAt(plan, b.start + b.transition.duration / 2), [a, b])
        }
    }

    func testMontageKeepsClipsWithinTheirLengthAndTakesTheirMiddle() {
        let items = [MontageItem(kind: .photo, width: 3, height: 2), clip(3), MontageItem(kind: .photo, width: 3, height: 2)]
        let plan = MontagePlanner.plan(items, grid: MontageBeats.steady(bpm: 120, duration: 60), pace: .slow, style: .cuts,
                                       width: 1920, height: 1080)
        let c = plan.segments[1]
        XCTAssertLessThanOrEqual(c.end - c.start, 3 + 1e-9)
        XCTAssertEqual(c.clipFrom!, (3 - (c.end - c.start)) / 2, accuracy: 1e-9)
        XCTAssertNil(c.motion)
    }

    func testMontageNeverShowsThreeShotsAtOnce() {
        for style in [MontageStyle.smooth, .mixed] {
            for bpm in [70.0, 100, 140] {
                let items = (0..<16).map { i in
                    i % 3 == 1 ? clip(0.9 + Double(i % 5) * 0.7) : MontageItem(kind: .photo, width: 3, height: 2)
                }
                let plan = MontagePlanner.plan(items, grid: MontageBeats.steady(bpm: bpm, duration: 600), pace: .slow,
                                               style: style, width: 1920, height: 1080, seed: UInt32(bpm))
                for t in stride(from: 0.0, to: plan.duration, by: 0.01) {
                    XCTAssertLessThanOrEqual(MontagePlanner.activeAt(plan, t).count, 2)
                }
            }
        }
    }

    func testMontageKeepsEveryClipWithinItsLength() {
        for style in [MontageStyle.cuts, .smooth, .mixed] {
            for bpm in [80.0, 117, 150] {
                for dur in [1.5, 2.6, 4.1, 6.3, 20] {
                    let photo = MontageItem(kind: .photo, width: 3, height: 2)
                    let items = [photo, clip(dur), photo, clip(dur)]
                    var grid = MontageBeats.steady(bpm: bpm, duration: 600, offset: 0.1)
                    grid.downbeat = 2
                    let plan = MontagePlanner.plan(items, grid: grid, pace: .slow, style: style, width: 1920, height: 1080)
                    for (k, s) in plan.segments.enumerated() where items[s.item].kind == .clip {
                        let last = k == plan.segments.count - 1
                        if dur < (60 / bpm) * (style == .cuts ? 1 : 1.5) + (last ? plan.fadeOut : 0) { continue }
                        XCTAssertLessThanOrEqual((s.clipFrom ?? 0) + s.end - s.start, dur + 1e-6, "\(style) \(bpm) \(dur)")
                    }
                }
            }
        }
    }

    func testMontageIsTheSameForTheSameSeed() {
        let grid = MontageBeats.steady(bpm: 120, duration: 120)
        let a = MontagePlanner.plan(photos(12), grid: grid, pace: .medium, style: .mixed, width: 1080, height: 1920, seed: 5)
        let b = MontagePlanner.plan(photos(12), grid: grid, pace: .medium, style: .mixed, width: 1080, height: 1920, seed: 5)
        XCTAssertEqual(a, b)
    }

    func testKenBurnsCoversTheFrameFromInsideThePhoto() {
        let cover = MontagePlanner.coverRect(6000, 4000, 1920, 1080)
        XCTAssertEqual(cover.x, 0)
        XCTAssertEqual(cover.w, 1)
        XCTAssertEqual(cover.h, 1.5 / (16.0 / 9), accuracy: 1e-9)
        XCTAssertEqual(cover.y, (1 - 1.5 / (16.0 / 9)) / 2, accuracy: 1e-9)
        let plan = MontagePlanner.plan(photos(20) + photos(20, 4000, 6000), grid: MontageBeats.steady(bpm: 120, duration: 300),
                                       pace: .medium, style: .mixed, width: 1920, height: 1080, seed: 3)
        for s in plan.segments {
            for p in [0, 0.3, 1] {
                let r = s.motion!.at(p)
                XCTAssertGreaterThanOrEqual(r.x, -1e-9)
                XCTAssertGreaterThanOrEqual(r.y, -1e-9)
                XCTAssertLessThanOrEqual(r.x + r.w, 1 + 1e-9)
                XCTAssertLessThanOrEqual(r.y + r.h, 1 + 1e-9)
                let size: (Double, Double) = s.item < 20 ? (6000, 4000) : (4000, 6000)
                XCTAssertEqual((r.w * size.0) / (r.h * size.1), 16.0 / 9, accuracy: 1e-6)
            }
        }
    }

    func testPhotosLoadBigEnoughForTheirTightestRect() {
        let plan = MontagePlanner.plan(photos(3), grid: MontageBeats.steady(bpm: 120, duration: 60), pace: .medium,
                                       style: .cuts, width: 1920, height: 1080, seed: 2)
        for s in plan.segments {
            let side = MontagePlanner.photoLoadSide(s, plan: plan)
            let w = min(s.motion!.from.w, s.motion!.to.w)
            XCTAssertGreaterThanOrEqual(Double(side) * w, 1920 - 1)
        }
    }

    func testMusicGain() {
        XCTAssertEqual(MontagePlanner.musicGain(0, total: 10, fade: 2), 1)
        XCTAssertEqual(MontagePlanner.musicGain(9, total: 10, fade: 2), 0.25, accuracy: 1e-9)
        XCTAssertEqual(MontagePlanner.musicGain(10, total: 10, fade: 2), 0)
    }

    func testMontageBecomesAnEditableTimelineWithTheSameTiming() {
        let items = photos(3) + [clip(6)] + photos(2)
        let paths = items.indices.map { "/m/\($0)" + (items[$0].kind == .clip ? ".mov" : ".jpg") }
        let plan = MontagePlanner.plan(items, grid: MontageBeats.steady(bpm: 110, duration: 300), pace: .medium,
                                       style: .smooth, width: 1920, height: 1080, seed: 9)
        let p = MontagePlanner.project(plan, items: items, paths: paths, music: "/m/song.mp3", fps: 30)
        XCTAssertEqual(p.clips.count, plan.segments.count)
        XCTAssertEqual(p.duration, plan.duration, accuracy: 1e-6)
        for (k, s) in plan.segments.enumerated() {
            XCTAssertEqual(p.starts[k], s.start, accuracy: 1e-6)
            XCTAssertEqual(p.clips[k].path, paths[s.item])
            XCTAssertEqual(p.clips[k].isPhoto, items[s.item].kind == .photo)
        }
        XCTAssertEqual(p.clips[3].volume, 0)  // the music carries the sound
        XCTAssertEqual(p.audio.map(\.path), ["/m/song.mp3"])
        XCTAssertEqual(p.fadeOut, plan.fadeOut)
    }

    /** A synthetic song (web beats.test.ts): a kick on every beat, accented each bar, a hi-hat between, a hum under it. */
    private func song(bpm: Double, seconds: Double, hats: Float = 0.15, sampleRate: Double = 48000, offset: Double = 0.37)
        -> [Float]
    {
        let n = Int((seconds * sampleRate).rounded())
        var x = [Float](repeating: 0, count: n)
        var seed: Int64 = 7
        func noise() -> Float {
            seed = (seed &* 1_103_515_245 &+ 12345) & 0x7fff_ffff
            return Float(Double(seed) / Double(0x7fff_ffff)) * 2 - 1
        }
        for i in 0..<n { x[i] = Float(0.05 * sin(2 * .pi * 110 * Double(i) / sampleRate)) }
        let beat = 60 / bpm
        var k = 0
        var t = offset
        while t < seconds {
            let amp: Float = k % 4 == 0 ? 1 : 0.6
            let s0 = Int((t * sampleRate).rounded())
            for i in 0..<Int(sampleRate * 0.15) where s0 + i < n {
                x[s0 + i] += amp * Float(exp(-Double(i) / (sampleRate * 0.03)) * sin(2 * .pi * 60 * Double(i) / sampleRate))
            }
            let h0 = Int(((t + beat / 2) * sampleRate).rounded())
            for i in 0..<Int(sampleRate * 0.04) where h0 + i < n {
                x[h0 + i] += hats * Float(exp(-Double(i) / (sampleRate * 0.008))) * noise()
            }
            t += beat
            k += 1
        }
        return x
    }

    func testBeatDetectionFindsTheTempoAndTheBeats() {
        for (bpm, hats) in [(90.0, Float(0.15)), (128, 0.15), (140, 0)] {
            let g = MontageBeats.detect([song(bpm: bpm, seconds: 30, hats: hats)], sampleRate: 48000)
            XCTAssertLessThan(abs(g.bpm - bpm), 2, "\(bpm)")
            let period = 60 / bpm
            var t = 0.37
            while t < 28 {
                if t >= 2 {
                    let near = g.beats.map { abs($0 - t) }.min() ?? .infinity
                    XCTAssertLessThan(near, 0.03, "\(bpm) at \(t)")
                }
                t += period
            }
        }
    }

    func testBeatDetectionFindsTheDownbeatAndFallsBackOnSilence() {
        let g = MontageBeats.detect([song(bpm: 120, seconds: 30)], sampleRate: 48000)
        let i = g.beats.firstIndex { abs($0 - (0.37 + 4 * 0.5)) < 0.03 }
        XCTAssertNotNil(i)
        XCTAssertEqual(((i! - g.downbeat) % 4 + 4) % 4, 0)
        XCTAssertEqual(MontageBeats.detect([[Float](repeating: 0, count: 48000 * 5)], sampleRate: 48000).bpm, 120, accuracy: 1e-6)
        XCTAssertEqual(MontageBeats.detect([[Float](repeating: 0, count: 100)], sampleRate: 48000).bpm, 120, accuracy: 1e-6)
        XCTAssertEqual(MontageBeats.steady(bpm: 120, duration: 2).beats, [0, 0.5, 1, 1.5])
    }

    func testTrimBoundsAtHighSpeedStayInRange() {
        var p = project([0.1])
        p.fps = 30
        p.clips[0].speed = 4  // minimumClip * speed = 0.133s > sourceDuration (0.1s)
        p.trimStart(0, to: 0.05)
        XCTAssertGreaterThanOrEqual(p.clips[0].sourceIn, 0)
        p.trimEnd(0, to: 0.05)
        XCTAssertLessThanOrEqual(p.clips[0].sourceOut, p.clips[0].sourceDuration)
    }

    func testMontageProjectSetsAutomaticSizeFalse() {
        let items = photos(1, 4000, 3000)
        let grid = MontageBeats.steady(bpm: 120, duration: 60)
        let plan = MontagePlanner.plan(items, grid: grid, pace: .medium, style: .cuts, width: 1080, height: 1920, seed: 1)
        let p = MontagePlanner.project(plan, items: items, paths: ["/p/a.jpg"], music: nil, fps: 30)
        XCTAssertFalse(p.automaticSize)
        XCTAssertEqual(p.width, 1080)
        XCTAssertEqual(p.height, 1920)
    }
}
