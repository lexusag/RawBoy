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
        p.music = VideoMusic(path: "/Music/song.mp3")
        let folder = URL(fileURLWithPath: "/Videos/trip")
        let saved = p.relativized(to: folder)
        XCTAssertEqual(saved.clips[0].path, "day1/a.mov")
        XCTAssertEqual(saved.music?.path, "/Music/song.mp3")  // outside the folder: stays absolute
        XCTAssertEqual(saved.resolved(from: folder), p)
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
}
