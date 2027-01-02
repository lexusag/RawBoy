import AppKit
import AVFoundation
@testable import RawBoyEngine
import SwiftUI
import XCTest

/**
 * Video mode as a person uses it: the model with real files behind it, the timeline moved by its own mouse methods, and
 * its screens. `RAWBOY_VIDEO_SNAPSHOTS=<folder>` also keeps pictures of the screens there (the player's own picture is
 * missing in them: it is drawn by the system, not by the view).
 */
@MainActor
final class VideoEditorUITests: XCTestCase {
    private var folder: URL!
    private var store: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-video-ui-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = UserDefaults(suiteName: folder.lastPathComponent)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        store.removePersistentDomain(forName: folder.lastPathComponent)
    }

    private var recoveryFolder: URL { folder.appendingPathComponent("Autosave", isDirectory: true) }
    private func model() -> VideoEditorModel { VideoEditorModel(store: store, recovery: recoveryFolder) }

    private func wait(_ what: String, seconds: Double = 20, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { return XCTFail("Waited too long: \(what)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /** A gradient with a lighter shape in it that moves, so frames and clips differ. */
    private func clip(_ name: String, _ tint: SIMD3<Double>, width: Int = 480, height: Int = 270, seconds: Double = 2, volume: Float = 0,
                      without left: Set<Int> = []) async throws -> URL {
        try await VideoTestClip.make(in: folder, name, width: width, height: height, fps: 15, seconds: seconds, volume: volume, without: left) { x, y, t in
            let d = hypot(x - 0.3 - 0.2 * t, (y - 0.5) * Double(height) / Double(width))
            return tint * (0.25 + 0.5 * x) + (d < 0.12 ? SIMD3(0.35, 0.3, 0.25) : SIMD3(0, 0, 0))
        }
    }

    private func three(_ m: VideoEditorModel) async throws {
        let a = try await clip("Morning.mov", SIMD3(0.9, 0.7, 0.5)), b = try await clip("Rehearsal.mov", SIMD3(0.5, 0.7, 0.9), volume: 0.3)
        let c = try await clip("Portrait.mov", SIMD3(0.8, 0.5, 0.6), width: 270, height: 480)
        m.addFiles([a, b, c])
        try await wait("three clips") { m.project.clips.count == 3 }
        XCTAssertNil(m.message)
    }

    private func canvas(_ m: VideoEditorModel) -> VideoTimelineCanvas {
        let c = VideoTimelineCanvas(model: m)
        c.reload()
        return c
    }

    private func drag(_ c: VideoTimelineCanvas, from a: CGPoint, by dx: CGFloat, dy: CGFloat = 0, option: Bool = false) {
        c.press(a, option: option)
        for k in 1...8 { c.drag(to: CGPoint(x: a.x + dx * CGFloat(k) / 8, y: a.y + dy * CGFloat(k) / 8), snap: false) }
        c.release(CGPoint(x: a.x + dx, y: a.y + dy))
        c.reload()
    }

    private func rect(_ c: VideoTimelineCanvas, _ id: UUID) throws -> CGRect { try XCTUnwrap(c.layout.items.first { $0.id == id }?.rect) }

    func testTimelineByMouse() async throws {
        let m = model()
        try await three(m)
        XCTAssertEqual(m.project.duration, 6, accuracy: 0.05)
        let c = canvas(m), ids = m.project.clips.map(\.id)

        // An edge trims, the rest closes up, and it is one undo step.
        var r = try rect(c, ids[0])
        let scale = c.scale
        drag(c, from: CGPoint(x: r.maxX - 2, y: r.midY), by: -CGFloat(0.8 * scale))
        XCTAssertEqual(m.project.clips[0].duration, 1.2, accuracy: 0.05)
        XCTAssertEqual(m.project.starts[1], 1.2, accuracy: 0.05)
        m.undo()
        XCTAssertEqual(m.project.clips[0].duration, 2, accuracy: 0.02)
        c.reload()

        // The middle moves: the last clip to the front.
        r = try rect(c, ids[2])
        drag(c, from: CGPoint(x: r.midX, y: r.midY), by: -r.midX + 16)
        XCTAssertEqual(m.project.clips.map(\.id), [ids[2], ids[0], ids[1]])

        // ⌥ slips what a trimmed clip shows and leaves its place and length alone.
        m.selected = ids[0]
        m.editSelected { $0.sourceIn = 0.5; $0.sourceOut = 1.5 }
        c.reload()
        r = try rect(c, ids[0])
        drag(c, from: CGPoint(x: r.midX, y: r.midY), by: CGFloat(0.3 * c.scale), option: true)
        let slipped = try XCTUnwrap(m.project.clips.first { $0.id == ids[0] })
        XCTAssertEqual(slipped.duration, 1, accuracy: 0.02)
        XCTAssertEqual(slipped.sourceIn, 0.2, accuracy: 0.05)

        // ⌥ on an end changes the speed instead: the clip shows the same in more time.
        c.reload()
        r = try rect(c, ids[0])
        drag(c, from: CGPoint(x: r.maxX - 2, y: r.midY), by: CGFloat(1 * c.scale), option: true)
        let slowed = try XCTUnwrap(m.project.clips.first { $0.id == ids[0] })
        XCTAssertEqual(slowed.duration, 2, accuracy: 0.1)
        XCTAssertEqual(slowed.speed, 0.5, accuracy: 0.03)
        XCTAssertEqual(slowed.sourceOut - slowed.sourceIn, 1, accuracy: 0.001)

        // Esc gives up a drag.
        let before = m.project
        c.reload()
        r = try rect(c, ids[1])
        c.press(CGPoint(x: r.midX, y: r.midY))
        c.drag(to: CGPoint(x: r.midX - 200, y: r.midY))
        c.cancel()
        XCTAssertEqual(m.project, before)
    }

    func testSeveralClipsAtOnce() async throws {
        let m = model()
        try await three(m)
        let c = canvas(m), ids = m.project.clips.map(\.id)
        func middle(_ k: Int) throws -> CGPoint {
            let r = try rect(c, ids[k])
            return CGPoint(x: r.midX, y: r.midY)
        }
        c.press(try middle(0))
        c.release(try middle(0))
        c.press(try middle(1), adding: true)
        c.release(try middle(1))
        XCTAssertEqual(m.selection, [ids[0], ids[1]])

        // What is set goes to both, as one step.
        m.editSelected { $0.volume = 0.5 }
        XCTAssertEqual(m.project.clips.map(\.volume), [0.5, 0.5, 1])
        m.undo()
        XCTAssertEqual(m.project.clips.map(\.volume), [1, 1, 1])
        XCTAssertEqual(m.selection, [ids[0], ids[1]], "an undo keeps the selection")

        // One of them takes the other along.
        c.reload()
        drag(c, from: try middle(0), by: try rect(c, ids[2]).maxX - middle(0).x)
        XCTAssertEqual(m.project.clips.map(\.id), [ids[2], ids[0], ids[1]])
        XCTAssertEqual(m.selection, [ids[0], ids[1]])

        // A mere click on one of several selects it alone.
        c.press(try middle(1))
        c.release(try middle(1))
        XCTAssertEqual(m.selection, [ids[1]])

        m.copyGrade()
        m.editSelected { $0.grade.kind = .plain }
        m.copyGrade()
        m.selectAllClips()
        m.pasteGrade()
        XCTAssertTrue(m.project.clips.allSatisfy { $0.grade.kind == .plain })
        m.deleteSelected()
        XCTAssertTrue(m.project.clips.isEmpty)
        XCTAssertTrue(m.selection.isEmpty)
        m.undo()
        XCTAssertEqual(m.project.clips.count, 3)
    }

    /** Deleting a clip puts the playhead on the start of the next one (or the end); titles and hidden clips leave it where it is. */
    func testDeletingAClipMovesThePlayheadToTheNext() async throws {
        let m = model()
        try await three(m)
        try await wait("the player's timeline") { !m.isRebuilding && m.built != nil }

        // Middle clip: playhead jumps to the start of the clip that followed it, and stays there once rebuilt.
        m.seek(to: 0.5)
        m.selected = m.project.clips[1].id
        m.deleteSelected()
        XCTAssertEqual(m.currentTime, 2, accuracy: 0.001)
        try await wait("rebuilt after middle delete") { !m.isRebuilding }
        XCTAssertEqual(m.currentTime, 2, accuracy: 0.001)

        // Same while playing: the old timeline doesn't pull the playhead back during the rebuild.
        m.undo()
        try await wait("rebuilt after undo") { !m.isRebuilding }
        m.seek(to: 0.5)
        m.player.play()
        m.selected = m.project.clips[1].id
        m.deleteSelected()
        XCTAssertEqual(m.currentTime, 2, accuracy: 0.001)
        try await wait("rebuilt while playing") { !m.isRebuilding }
        m.pause()
        XCTAssertGreaterThanOrEqual(m.currentTime, 2 - 0.001)

        // Last clip: nothing follows, so the playhead goes to the end of the timeline.
        m.undo()
        try await wait("rebuilt before last delete") { !m.isRebuilding }
        m.seek(to: 0.5)
        m.selected = m.project.clips[2].id
        m.deleteSelected()
        XCTAssertEqual(m.currentTime, 4, accuracy: 0.001)
        try await wait("rebuilt after last delete") { !m.isRebuilding }
        XCTAssertEqual(m.currentTime, 4, accuracy: 0.001)

        // A title: playhead stays where it is.
        m.addTitle(.headline)
        m.typingTitle = nil
        m.seek(to: 1.2)
        m.selected = m.project.titles[0].id
        m.deleteSelected()
        XCTAssertEqual(m.currentTime, 1.2, accuracy: 0.001)
        try await wait("rebuilt after title delete") { !m.isRebuilding }
        XCTAssertEqual(m.currentTime, 1.2, accuracy: 0.001)

        // A hidden clip: playhead stays where it is.
        m.toggleHidden(m.project.clips[1].id)
        m.seek(to: 0.7)
        m.selected = m.project.clips[1].id
        m.deleteSelected()
        XCTAssertEqual(m.currentTime, 0.7, accuracy: 0.001)
        try await wait("rebuilt after hidden delete") { !m.isRebuilding }
        XCTAssertEqual(m.currentTime, 0.7, accuracy: 0.001)
    }

    /** Where two clips overlap in a transition, the end of the one that is selected is the one that is dragged. */
    func testTheSelectedClipsEndIsDraggedAtATransition() async throws {
        let m = model()
        try await three(m)
        let ids = m.project.clips.map(\.id)
        m.setTransition(.fade, of: [ids[1]])
        let c = canvas(m)
        XCTAssertEqual(c.layout.cuts.map(\.clip), [ids[1], ids[2]], "a mark at every cut")
        for (own, other) in [(0, 1), (1, 0)] {
            let before = m.project
            m.selected = ids[own]
            c.reload()
            let r = try rect(c, ids[own])
            let x = own == 0 ? r.maxX - 2 : r.minX + 2
            drag(c, from: CGPoint(x: x, y: r.midY), by: CGFloat((own == 0 ? -0.4 : 0.4) * c.scale))
            XCTAssertEqual(m.project.clips[own].duration, 1.6, accuracy: 0.05)
            XCTAssertEqual(m.project.clips[other].duration, 2, accuracy: 0.02)
            m.undo()
            XCTAssertEqual(m.project, before)
        }
    }

    func testThePanelKeepsItsPartAndGoesToTheWholeVideo() async throws {
        let m = model()
        try await three(m)
        m.selected = m.project.clips[0].id
        m.clipTab = .sound
        m.selected = m.project.clips[1].id
        XCTAssertEqual(m.tab(for: m.project.clips[1]), .sound)
        XCTAssertEqual(model().clipTab, .sound, "kept for the next time")
        var photo = m.project.clips[1]
        photo.kind = .photo
        XCTAssertEqual(m.tab(for: photo), .look, "a photo has no sound")
        m.showWholeVideo("Captions")
        XCTAssertTrue(m.wholeVideo)
        XCTAssertNotNil(m.selected, "the selection stays")
        m.selected = m.project.clips[2].id
        XCTAssertFalse(m.wholeVideo)
    }

    func testProjectsOpenedBeforeAreOffered() async throws {
        let m = model()
        try await three(m)
        let urls = (1...6).map { folder.appendingPathComponent("\($0).rbvideo") }
        for u in urls { XCTAssertTrue(m.write(to: u)) }
        XCTAssertEqual(m.recent.map(\.lastPathComponent), ["6.rbvideo", "5.rbvideo", "4.rbvideo", "3.rbvideo", "2.rbvideo"])
        try FileManager.default.removeItem(at: urls[4])
        m.open(urls[2])
        XCTAssertEqual(model().recent.map(\.lastPathComponent), ["3.rbvideo", "6.rbvideo", "4.rbvideo", "2.rbvideo"])
    }

    /** How bright [image] is at a place given as fractions of it. */
    private func brightness(_ image: CGImage, _ x: Double) throws -> CGFloat {
        let i = NSBitmapImageRep(cgImage: image)
        let c = try XCTUnwrap(i.colorAt(x: Int(x * Double(image.width)), y: image.height / 2)?.usingColorSpace(.sRGB))
        return (c.redComponent + c.greenComponent + c.blueComponent) / 3
    }

    /** While an edge is dragged the playhead is on it and the preview shows its frame, also while the mouse keeps moving. */
    func testPlayheadAndPictureGoWithADraggedEdge() async throws {
        let m = model()
        try await three(m)
        try await wait("the player's timeline") { !m.isRebuilding && m.built != nil }
        let c = canvas(m), id = m.project.clips[0].id, frame = m.project.minimumClip, scale = c.scale
        m.seek(to: 0.3)
        /** Drags the edge at [x] by [seconds] and gives the frame shown there while the mouse is still down. */
        func pull(_ x: CGFloat, _ seconds: Double) async throws -> CGImage {
            let y = c.layout.clipRow.midY, to = x + CGFloat(seconds * scale)
            c.press(CGPoint(x: x, y: y))
            var k = 0
            try await wait("a frame while the mouse moves") {
                k += 1
                c.drag(to: CGPoint(x: to + CGFloat(k % 2), y: y), snap: false)
                return m.peek != nil
            }
            c.drag(to: CGPoint(x: to, y: y), snap: false)
            c.reload()
            try await wait("the frame at the edge") { m.peekTask == nil }
            return try XCTUnwrap(m.peek?.image)
        }

        // The end: the playhead stands on the last frame that is left.
        var r = try rect(c, id)
        let last = try await pull(r.maxX - 2, -0.8)
        XCTAssertEqual(m.currentTime, 1.2 - frame, accuracy: 0.05)
        XCTAssertEqual(c.playheadX, try XCTUnwrap(c.drawn(id)).maxX, accuracy: CGFloat(2 * frame * scale))
        XCTAssertEqual(m.peek?.note.hasPrefix("Last frame"), true)
        XCTAssertEqual(Double(last.width) / Double(last.height), Double(m.project.width) / Double(m.project.height), accuracy: 0.02)
        c.release(CGPoint(x: r.maxX - 2 - CGFloat(0.8 * scale), y: r.midY))
        XCTAssertEqual(m.currentTime, 1.2 - frame, accuracy: 0.05)
        try await wait("the player with the new timeline") { m.peek == nil && !m.isRebuilding }
        XCTAssertEqual(m.currentTime, 1.2 - frame, accuracy: 0.05)
        m.undo()
        c.reload()

        // The start: it goes with the mouse, and its other end and the clips after it wait until the mouse is let go.
        r = try rect(c, id)
        let next = try rect(c, m.project.clips[1].id)
        let first = try await pull(r.minX + 2, 0.2)
        XCTAssertEqual(m.currentTime, 0, accuracy: 0.001)
        let drawn = try XCTUnwrap(c.drawn(id))
        XCTAssertEqual(drawn.minX, r.minX + CGFloat(0.2 * scale), accuracy: 2)
        XCTAssertEqual(drawn.maxX, r.maxX, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(c.drawn(m.project.clips[1].id)).minX, next.minX, accuracy: 1)
        XCTAssertEqual(c.playheadX, drawn.minX, accuracy: 2)
        // The shape in the clip moves to the right with time.
        XCTAssertGreaterThan(try brightness(first, 0.3), try brightness(last, 0.3) + 0.08)
        XCTAssertGreaterThan(try brightness(last, 0.6), try brightness(first, 0.6) + 0.08)
        c.release(CGPoint(x: r.minX + 2 + CGFloat(0.2 * scale), y: r.midY))
        XCTAssertEqual(try XCTUnwrap(c.drawn(id)).minX, r.minX, accuracy: 1)
        // Pulled out again there is no room before the first clip: it grows into the row.
        r = try rect(c, id)
        c.press(CGPoint(x: r.minX + 2, y: r.midY))
        c.drag(to: CGPoint(x: r.minX + 2 - CGFloat(0.1 * scale), y: r.midY), snap: false)
        c.reload()
        XCTAssertEqual(try XCTUnwrap(c.drawn(id)).minX, r.minX, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(c.drawn(id)).maxX, r.maxX + CGFloat(0.1 * scale), accuracy: 2)
        XCTAssertEqual(c.playheadX, r.minX, accuracy: 1)
        c.cancel()
        m.undo()
        c.reload()

        // Esc puts the playhead back as well.
        m.seek(to: 0.3)
        r = try rect(c, id)
        c.press(CGPoint(x: r.maxX - 2, y: r.midY))
        c.drag(to: CGPoint(x: r.maxX - 60, y: r.midY), snap: false)
        XCTAssertNotEqual(m.currentTime, 0.3, accuracy: 0.01)
        c.cancel()
        XCTAssertEqual(m.currentTime, 0.3, accuracy: 0.001)
        XCTAssertNil(m.peek)
    }

    /** The scroll bar stays while the timeline is longer than its view, can be moved, and goes when all of it shows. */
    func testScrollBarStaysWhileThereIsMoreToSee() async throws {
        let m = model()
        try await three(m)
        let scroll = VideoTimelineScroll(), c = VideoTimelineCanvas(model: m)
        scroll.frame = CGRect(x: 0, y: 0, width: 800, height: 210)
        scroll.documentView = c
        c.watch(scroll)
        c.reload()
        XCTAssertFalse(scroll.hasHorizontalScroller, "the whole video shows")
        XCTAssertFalse(scroll.hasVerticalScroller)
        for _ in 0..<4 { c.zoom(by: 1.5) }
        XCTAssertGreaterThan(c.frame.width, 1600)
        scroll.scrollerStyle = .overlay // what AppKit does when a trackpad is connected
        XCTAssertEqual(scroll.scrollerStyle, .legacy)
        let bar = try XCTUnwrap(scroll.horizontalScroller)
        XCTAssertTrue(scroll.hasHorizontalScroller)
        XCTAssertFalse(bar.isHidden)
        XCTAssertGreaterThan(bar.frame.height, 8)
        XCTAssertLessThanOrEqual(scroll.contentView.frame.maxY, bar.frame.minY + 0.5, "the bar lies beside the clips, not over them")
        XCTAssertLessThan(bar.knobProportion, 0.6)
        // Its knob can be seen, and moves with the timeline.
        func brightness(_ x: CGFloat) throws -> CGFloat {
            let picture = try XCTUnwrap(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: picture)
            let k = CGFloat(picture.pixelsWide) / bar.bounds.width
            return try XCTUnwrap(picture.colorAt(x: Int(x * k), y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB)).redComponent
        }
        let first = bar.rect(for: .knob)
        XCTAssertGreaterThan(try brightness(first.midX), try brightness(bar.bounds.width - 20) + 0.15)
        scroll.contentView.scroll(to: NSPoint(x: c.frame.width - scroll.contentView.bounds.width, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertGreaterThan(bar.rect(for: .knob).midX, first.midX + 100)
        XCTAssertGreaterThan(try brightness(bar.rect(for: .knob).midX), try brightness(20) + 0.15)
        // A short window needs the other one too.
        scroll.setFrameSize(CGSize(width: 800, height: 90))
        c.reload()
        XCTAssertTrue(scroll.hasVerticalScroller)
        scroll.setFrameSize(CGSize(width: 800, height: 210))
        c.zoom(by: nil)
        XCTAssertFalse(scroll.hasHorizontalScroller, "all of it shows again")
        XCTAssertFalse(scroll.hasVerticalScroller)
        XCTAssertLessThanOrEqual(c.layout.width, 800.5)
    }

    func testDropsAndPlayheadEdits() async throws {
        let m = model()
        try await three(m)
        let extra = try await clip("Extra.mov", SIMD3(0.6, 0.8, 0.5), seconds: 1)
        let c = canvas(m), ids = m.project.clips.map(\.id)
        let second = try rect(c, ids[1])
        XCTAssertTrue(c.drop([extra], at: CGPoint(x: second.minX + 1, y: second.midY), option: false))
        try await wait("the dropped clip") { m.project.clips.count == 4 }
        XCTAssertEqual(m.project.clips[1].path, extra.path)

        m.seek(to: 1)
        m.splitAtPlayhead()
        XCTAssertEqual(m.project.clips.count, 5)
        m.seek(to: 0.5)
        m.freezeFrame()
        XCTAssertTrue(m.project.clips.contains { $0.hold != nil })
        m.addTitle(.headline)
        XCTAssertEqual(m.project.titles.count, 1)
        XCTAssertEqual(m.typingTitle, m.selected)
        m.typingTitle = nil
        let title = m.project.titles[0].id
        c.reload()
        let r = try rect(c, title)
        drag(c, from: CGPoint(x: r.midX, y: r.midY), by: CGFloat(0.5 * c.scale))
        XCTAssertGreaterThan(m.project.titles[0].start, 0.5)
        try await wait("the player's timeline") { !m.isRebuilding && m.built != nil }
        XCTAssertNil(m.message)
    }

    func testSavesByItselfAndComesBackAfterACrash() async throws {
        let m = model()
        try await three(m)
        m.saveNow()
        XCTAssertNil(m.projectURL)
        // Nothing was saved and the app is gone: the next one offers the edit.
        let next = model()
        let kept = try XCTUnwrap(next.recovery)
        XCTAssertEqual(kept.project.clips.count, 3)
        next.openRecovery()
        XCTAssertEqual(next.project.clips.count, 3)
        // Saved once, changes go to the file by themselves.
        let file = folder.appendingPathComponent("Reel.rbvideo")
        XCTAssertTrue(next.write(to: file))
        next.selected = next.project.clips[0].id
        next.deleteSelected()
        next.saveNow()
        let read = model()
        read.open(file)
        XCTAssertEqual(read.project.clips.count, 2)
        XCTAssertFalse(next.dirty)
    }

    func testAFailedSaveAsksAndCanBeForced() async throws {
        let m = model()
        try await three(m)
        let gone = folder.appendingPathComponent("Gone", isDirectory: true)
        let file = gone.appendingPathComponent("Reel.rbvideo")
        XCTAssertFalse(m.write(to: file))
        XCTAssertEqual(m.saveFailure?.url, file)
        // A save by itself asks once, not after every change.
        m.saveFailure = nil
        XCTAssertFalse(m.write(to: file, quiet: true))
        XCTAssertNil(m.saveFailure)
        XCTAssertTrue(m.write(to: file, force: true))
        XCTAssertEqual(m.projectURL, file)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testFindsMovedAndRenamedFiles() async throws {
        let m = model()
        try await three(m)
        let file = folder.appendingPathComponent("Reel.rbvideo")
        XCTAssertTrue(m.write(to: file))
        let sub = folder.appendingPathComponent("Sorted", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: folder.appendingPathComponent("Morning.mov"), to: sub.appendingPathComponent("Morning.mov"))
        let next = model()
        next.open(file)
        try await wait("the moved clip") { next.missing.isEmpty && next.project.clips[0].path.contains("/Sorted/") }
    }

    func testEverySiteGetsItsFile() async throws {
        let m = model()
        try await three(m)
        m.addVersion("Vertical 9:16", 270, 480)
        m.versionID = nil
        var choice = VideoSiteChoice()
        choice.sites = ["youtube", "reels"]
        choice.withoutMusic = true
        let out = folder.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        m.exportForSites(choice, to: out)
        XCTAssertEqual(m.jobs.count, 3)
        m.runQueue()
        try await wait("three files", seconds: 90) { !m.exporting }
        let files = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).filter { $0.pathExtension == "mp4" }
        XCTAssertEqual(files.count, 3, "\(m.jobs.map { "\($0)" })")
        for f in files {
            let media = try await VideoMedia.load(f)
            XCTAssertEqual(media.duration, 6, accuracy: 0.15)
            let tall = f.lastPathComponent.contains("Reels")
            let v = try XCTUnwrap(media.video)
            let size = try await v.load(.naturalSize)
            XCTAssertEqual(size.height > size.width, tall, f.lastPathComponent)
        }
    }

    /** Stands in for the speech model: tells what it is doing, as that does, then answers. */
    private final class Writer: VideoCaptioning, @unchecked Sendable {
        func transcribe(_ url: URL, language: String?, work: VideoWork, status: @escaping @Sendable (String) -> Void) async throws -> VideoTranscript {
            for k in 1...3 {
                status("Step \(k) for \(url.lastPathComponent)")
                work.progress = Double(k) / 3
                try await Task.sleep(nanoseconds: 150_000_000)
                try work.check()
            }
            return VideoTranscript(language: language ?? "en", words: [VideoWord(from: 0.1, to: 0.9, text: url.lastPathComponent)])
        }
    }

    /** Each file's line in the corner tells what is going on, and goes when its captions are there. */
    func testCaptionProgressGoesWhenDone() async throws {
        let m = model(), writer = Writer()
        m.captioner = writer
        let a = try await clip("One.mov", SIMD3(0.9, 0.7, 0.5), volume: 0.3), b = try await clip("Two.mov", SIMD3(0.5, 0.7, 0.9), volume: 0.3)
        m.addFiles([a, b])
        try await wait("two clips") { m.project.clips.count == 2 }
        m.makeCaptions(language: "uk")
        try await wait("a line that says what it does") { m.works.first?.name.hasPrefix("Step") == true && m.works.count == 1 }
        try await wait("both captions") { m.project.transcripts.count == 2 }
        try await wait("an empty corner", seconds: 3) { m.works.isEmpty }
        // Cancel ends it too, and leaves the captions as they were.
        m.makeCaptions(language: "uk", again: true)
        try await wait("a line") { m.works.first?.name.hasPrefix("Step") == true }
        m.works[0].work.cancel()
        try await wait("an empty corner after Cancel", seconds: 3) { m.works.isEmpty }
        XCTAssertEqual(m.project.transcripts.count, 2)
        XCTAssertNil(m.message)
    }

    // MARK: Auto Cover

    /** Every clip is looked through once, later ones too, and nothing goes out before that. */
    func testAutoCoverCoversEveryClip() async throws {
        let m = model()
        var asked: [String] = [], slow = false
        m.coverFinder = { clip, parts in
            asked.append(clip.name + " " + parts.map(\.rawValue).sorted().joined(separator: "+"))
            if slow { try await Task.sleep(nanoseconds: 400_000_000) }
            let track = VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])
            return VideoCoverFinds(found: clip.name.hasPrefix("Rehearsal") ? [] : parts.sorted { $0.rawValue < $1.rawValue }.map { VideoFound(part: $0, track: track) }, from: 0, to: 2)
        }
        try await three(m)
        XCTAssertTrue(asked.isEmpty)
        m.setAutoCover(.intimate)
        try await wait("three clips to be looked through") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(asked, ["Morning.mov chest+groin", "Rehearsal.mov chest+groin", "Portrait.mov chest+groin"])
        XCTAssertEqual(m.project.clips.map(\.covers.count), [2, 0, 2])
        XCTAssertEqual(m.project.clips[0].covers.map(\.kind), [.leak, .leak])
        XCTAssertNil(m.message)

        // The look of all of them changes at once, but for the one that has its own.
        let own = m.project.clips[0].covers[0].id
        m.editCover(m.project.clips[0].id, own) { $0.kind = .blur }
        m.changeAutoLook { $0.kind = .flare }
        XCTAssertEqual(m.project.clips[0].covers.map(\.kind), [.blur, .flare])
        XCTAssertEqual(m.project.clips[2].covers.map(\.kind), [.flare, .flare])

        // One that was taken away isn't put back.
        m.removeCover(m.project.clips[2].id, m.project.clips[2].covers[0].id)
        try await wait("the preview") { !m.isRebuilding }
        XCTAssertEqual(m.project.clips[2].covers.count, 1)

        // Undoing to before the search finds the same again without looking.
        while m.canUndo { m.undo() }
        m.redo()
        while m.canRedo, m.project.autoCover == nil { m.redo() }
        try await wait("covers after undo and redo") { m.project.autoCover != nil && m.project.clips.count == 3 && m.project.unsearched.isEmpty }
        XCTAssertEqual(asked.count, 3)

        // A clip added now is covered in the export, however soon that starts.
        slow = true
        m.addFiles([try await clip("Late.mov", SIMD3(0.7, 0.7, 0.4))])
        try await wait("the clip") { m.project.clips.count == 4 }
        XCTAssertFalse(m.project.clips[3].covers.contains { $0.found != nil })
        let p = try await m.withCovers(m.project, m.material, work: VideoWork())
        XCTAssertTrue(p.unsearched.isEmpty)
        XCTAssertEqual(p.clips[3].covers.count, 2)
        try await wait("the same in the project") { m.project.unsearched.isEmpty }
        XCTAssertEqual(asked.filter { $0.hasPrefix("Late") }.count, 1)

        m.setAutoCover(nil)
        XCTAssertTrue(m.project.clips.allSatisfy { $0.covers.isEmpty })
        XCTAssertTrue(m.works.isEmpty)
    }

    /** Bare skin only: the clips are looked through once more, and only what isn't dressed is covered. */
    func testBareSkinOnlyLeavesWhatIsDressed() async throws {
        let m = model()
        var asked = 0
        m.coverFinder = { clip, parts in
            asked += 1
            let track = VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])
            return VideoCoverFinds(found: [VideoFound(part: .chest, track: track, fabric: [VideoFabric(t: 0, share: clip.name.hasPrefix("Morning") ? 0.1 : 1)])],
                                   from: 0, to: 2)
        }
        try await three(m)
        m.setAutoCover(.intimate)
        try await wait("the clips") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 1, 1])
        m.setBareOnly(true)
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 1, 1], "until it is known they stay covered")
        try await wait("the clips again") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 0, 0])
        XCTAssertEqual(asked, 6)
        m.setBareOnly(false)
        try await wait("all of them") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 1, 1])
        XCTAssertEqual(asked, 6, "known already")
        // The next video starts as this one ended.
        m.setBareOnly(true)
        m.setAutoCover(nil)
        m.setAutoCover(.intimate)
        XCTAssertEqual(m.project.autoCover?.bareOnly, true)
    }

    /** A clip that can't be looked through stops the export, not the editing. */
    func testAutoCoverLetsNothingOutThatItCouldNotSee() async throws {
        struct Broken: LocalizedError { var errorDescription: String? { "No picture." } }
        let m = model()
        var tries = 0
        m.coverFinder = { clip, _ in
            if clip.name.hasPrefix("Rehearsal") {
                tries += 1
                throw Broken()
            }
            return VideoCoverFinds(found: [], from: 0, to: 2)
        }
        try await three(m)
        m.setAutoCover(.faces)
        try await wait("the message") { m.message?.contains("Rehearsal") == true }
        try await wait("the others") { m.project.unsearched.count == 1 && !m.coveringByItself && !m.isRebuilding }
        XCTAssertEqual(tries, 1)
        XCTAssertNotNil(m.project.autoCover)
        let out = folder.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var choice = VideoSiteChoice()
        choice.sites = ["youtube"]
        m.exportForSites(choice, to: out)
        m.runQueue()
        try await wait("the export's end", seconds: 60) { !m.exporting }
        guard case .failed(let why)? = m.jobs.first?.state else { return XCTFail("\(m.jobs)") }
        XCTAssertTrue(why.contains("Rehearsal"), why)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".mp4") }.isEmpty)
        // Without that clip it goes out.
        m.toggleHidden(m.project.clips[1].id)
        m.exportForSites(choice, to: out)
        m.runQueue()
        try await wait("the second export", seconds: 60) { !m.exporting }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".mp4") }.count, 1)
    }

    /** Cancelled in the corner: off, and what is covered so far stays. */
    /** What can't be drawn would be left open, so nothing is written until there are fewer covers at once. */
    func testMoreCoversThanAreDrawnStopAnExport() async throws {
        let m = model()
        m.coverFinder = { clip, parts in
            let n = clip.name.hasPrefix("Morning") ? VideoCover.most + 1 : 1
            var found: [VideoFound] = []
            for i in 0..<n {
                let x: Double = 0.05 + 0.055 * Double(i)
                found.append(VideoFound(part: .face, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: x, y: 0.5, w: 0.03, h: 0.05)])))
            }
            return VideoCoverFinds(found: found, from: 0, to: 2)
        }
        try await three(m)
        m.setAutoCover(.faces)
        try await wait("three clips to be looked through") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [VideoCover.most + 1, 1, 1], "none is left out")
        let out = folder.appendingPathComponent("Out", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var choice = VideoSiteChoice()
        choice.sites = ["youtube"]
        m.exportForSites(choice, to: out)
        m.runQueue()
        try await wait("the export's end", seconds: 60) { !m.exporting }
        guard case .failed(let why)? = m.jobs.first?.state else { return XCTFail("\(m.jobs)") }
        XCTAssertTrue(why.contains("Morning"), why)
        await m.writeFrame(to: out.appendingPathComponent("frame.png"), quiet: false)
        XCTAssertTrue(m.message?.contains("Morning") == true, m.message ?? "")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: out.path).filter { !$0.hasPrefix(".") }.isEmpty)
        // With one fewer it goes out.
        m.edit { p in p.changeClip(p.clips[0].id) { $0.covers.removeLast() } }
        m.exportForSites(choice, to: out)
        m.runQueue()
        try await wait("the second export", seconds: 60) { !m.exporting }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasSuffix(".mp4") }.count, 1)
    }

    private func finds(_ parts: Set<VideoBodyPart>, x: Double = 0.5, y: Double = 0.5, from: Double = 0, to: Double = 2) -> VideoCoverFinds {
        let track = VideoTrack(points: [VideoTrackPoint(t: from, x: x, y: y, w: 0.2, h: 0.2)])
        return VideoCoverFinds(found: VideoBodyPart.allCases.filter(parts.contains).map { VideoFound(part: $0, track: track) }, from: from, to: to)
    }

    /** A frame that waits for Auto Cover isn't written when that is cancelled or switched off. */
    func testNoFrameIsSavedWhenAutoCoverEndsBeforeItIsDone() async throws {
        let m = model(), out = folder.appendingPathComponent("frame.png")
        for cancelled in [true, false] {
            var stop = false, asked = false
            m.coverFinder = { [unowned self] _, parts in
                asked = true
                while !stop { try await Task.sleep(nanoseconds: 10_000_000) }
                if cancelled { throw CancellationError() }
                return self.finds(parts)
            }
            if m.project.clips.isEmpty { try await three(m) }
            try await wait("the preview") { !m.isRebuilding }
            m.setAutoCover(.intimate)
            try await wait("the search") { asked }
            let frame = Task { await m.writeFrame(to: out, quiet: true) }
            try await Task.sleep(nanoseconds: 150_000_000)
            if !cancelled { m.setAutoCover(nil) }
            stop = true
            await frame.value
            XCTAssertNil(m.project.autoCover)
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
            XCTAssertTrue(m.message?.contains("isn't saved") == true, m.message ?? "")
            try await wait("the end of the search") { !m.coveringByItself }
        }
        // Without Auto Cover, or with all of it done, it is.
        m.coverFinder = { [unowned self] _, parts in self.finds(parts) }
        m.setAutoCover(.intimate)
        await m.writeFrame(to: out, quiet: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
        XCTAssertTrue(m.project.unsearched.isEmpty)
    }

    /** The covers go where the picture goes, mirrored or not. */
    func testTurningAMirroredClipTakesItsCoversAlong() async throws {
        let m = model()
        try await three(m)
        m.selected = m.project.clips[0].id
        /** Where a place in the stored frame is shown, as the renderer has it: turned, then mirrored. */
        func shown(_ x: Double, _ y: Double) -> (Double, Double) {
            var q = VideoTrack(points: [VideoTrackPoint(t: 0, x: x, y: y, w: 0, h: 0)]).turned(m.project.clips[0].turns)
            if m.project.clips[0].flip { q = q.mirrored }
            return (q.points[0].x, q.points[0].y)
        }
        let cover = VideoCover.new(.blur, VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.2, y: 0.3, w: 0.1, h: 0.1)]), at: 0)
        m.edit { $0.clips[0].covers = [cover] }
        let steps: [(String, () -> Void)] = [
            ("right", { m.rotateSelected(1) }), ("mirror", { m.flipSelected() }), ("right", { m.rotateSelected(1) }), ("left", { m.rotateSelected(-1) }),
            ("left", { m.rotateSelected(-1) }), ("left", { m.rotateSelected(-1) }), ("mirror", { m.flipSelected() }), ("right", { m.rotateSelected(1) }),
        ]
        for (i, (name, step)) in steps.enumerated() {
            let before = m.project.clips[0].covers[0].track.points[0]
            step()
            let p = m.project.clips[0].covers[0].track.points[0], place = shown(0.2, 0.3)
            XCTAssertEqual(p.x, place.0, accuracy: 1e-9, "\(i) \(name)")
            XCTAssertEqual(p.y, place.1, accuracy: 1e-9, "\(i) \(name)")
            if name == "right" {
                XCTAssertEqual(p.x, 1 - before.y, accuracy: 1e-9, "\(i): clockwise on the screen")
                XCTAssertEqual(p.y, before.x, accuracy: 1e-9, "\(i): clockwise on the screen")
            }
        }
    }

    /** A copy of something in the row above has covers of its own, also between the clips and with another part of the file. */
    func testACopyFromTheRowAboveIsCoveredByItself() async throws {
        let m = model()
        try await three(m)
        m.selected = m.project.clips[1].id
        m.liftSelected()
        m.duplicateSelected()
        XCTAssertEqual(m.project.overlays.count, 2)
        XCTAssertNotEqual(m.project.overlays[0].clip.id, m.project.overlays[1].clip.id)
        m.dropSelected()
        let below = try XCTUnwrap(m.selected), above = m.project.overlays[0].clip.id
        m.edit { p in
            p.changeClip(below) { $0.sourceIn = 1.2 }
            p.changeClip(above) { $0.sourceOut = 0.8 }
        }
        // Only what the clip shows is looked at, and what is found is somewhere else.
        m.coverFinder = { [unowned self] clip, parts in self.finds(parts, x: clip.sourceIn > 1 ? 0.8 : 0.2, from: clip.sourceIn, to: clip.sourceOut) }
        try await wait("the preview") { !m.isRebuilding }
        let bare = m.project
        m.setAutoCover(.faces)
        try await wait("all of them") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clip(below)?.covers.map { $0.track.points[0].x }, [0.8])
        XCTAssertEqual(m.project.clip(above)?.covers.map { $0.track.points[0].x }, [0.2])
        var p = bare
        p.autoCover = m.project.autoCover
        p = try await m.withCovers(p, m.material, work: VideoWork())
        XCTAssertEqual(p.clip(below)?.covers.map { $0.track.points[0].x }, [0.8])
        XCTAssertEqual(p.clip(above)?.covers.map { $0.track.points[0].x }, [0.2])
    }

    /** Clips that share an id all the same: nothing is written, and the app goes on. */
    func testClipsThatShareAnIdStopAnExportAndNotTheApp() async throws {
        let m = model()
        try await three(m)
        m.edit { p in
            var c = p.clips[0]
            c.sourceIn = 1.2
            p.clips[0].sourceOut = 0.8
            p.clips.append(c)
        }
        m.coverFinder = { [unowned self] clip, parts in self.finds(parts, from: clip.sourceIn, to: clip.sourceOut) }
        m.setAutoCover(.faces)
        // Were the main thread never let go, this wait would never end.
        try await Task.sleep(nanoseconds: 500_000_000)
        do {
            _ = try await m.withCovers(m.project, m.material, work: VideoWork())
            XCTFail("written")
        } catch { XCTAssertTrue(error.localizedDescription.contains("nothing was written"), error.localizedDescription) }
        m.setAutoCover(nil)
        try await wait("the end") { !m.coveringByItself }
    }

    /** Switched to faces while private parts are looked for: those aren't covered any more. */
    func testSwitchingWhatIsCoveredDropsTheSearchGoingOn() async throws {
        let m = model()
        var go = false, asked = 0
        m.coverFinder = { [unowned self] _, parts in
            asked += 1
            while !go { try await Task.sleep(nanoseconds: 10_000_000) }
            return self.finds(parts)
        }
        try await three(m)
        m.setAutoCover(.intimate)
        try await wait("the search") { asked == 1 }
        m.setAutoCover(.faces)
        go = true
        try await wait("faces") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clips.map { $0.covers.map(\.found) }, [[.face], [.face], [.face]])
        m.setAutoCover(nil)
        XCTAssertTrue(m.project.clips.allSatisfy { $0.covers.isEmpty })
    }

    /** What was found in a clip that was turned, mirrored or replaced meanwhile isn't put on it. */
    func testWhatWasFoundInAnotherPictureIsNotUsed() async throws {
        let m = model()
        var go = false, asked = 0
        m.coverFinder = { [unowned self] _, parts in
            asked += 1
            while !go { try await Task.sleep(nanoseconds: 10_000_000) }
            return self.finds(parts)
        }
        try await three(m)
        let id = m.project.clips[0].id, other = m.project.clips[1].path
        m.selected = id
        let changes: [() -> Void] = [{ m.rotateSelected(1) }, { m.flipSelected() }, { m.edit { $0.clips[0].path = other } }]
        for (i, change) in changes.enumerated() {
            for byHand in [false, true] {
                (go, asked, m.message) = (false, 0, nil)
                if byHand {
                    m.picking = .cover(.blur)
                    m.picked(VideoRect(x: 0.4, y: 0.4, w: 0.2, h: 0.2), .chest)
                } else {
                    m.coverFound(.intimate, in: id)
                }
                try await wait("the search") { asked == 1 }
                change()
                go = true
                try await wait("the message") { m.message?.contains("Try again") == true }
                XCTAssertTrue(m.project.clips[0].covers.isEmpty, "\(i) \(byHand)")
                XCTAssertNil(m.project.clips[0].searched, "\(i) \(byHand)")
                if i == 2 { m.undo() }
            }
        }
        // Left alone, it is.
        m.coverFound(.intimate, in: id)
        try await wait("the covers") { m.project.clips[0].covers.count == 2 }
    }

    func testCancellingSwitchesAutoCoverOff() async throws {
        let m = model()
        m.coverFinder = { clip, _ in
            if clip.name.hasPrefix("Rehearsal") { throw CancellationError() }
            return VideoCoverFinds(found: [VideoFound(part: .face, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)]))], from: 0, to: 2)
        }
        try await three(m)
        m.setAutoCover(.faces)
        try await wait("it to be off") { m.project.autoCover == nil && m.message != nil }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 0, 0])
    }

    /** Changing Detection re-searches, respects exports (withCovers), is undoable, and at 0% covers nothing automatically while keeping hand edits. */
    func testAutoCoverDetectionChangesSearchExportAndZeroCoversNothing() async throws {
        let m = model()
        var asked: [(name: String, level: Int)] = []
        m.coverFinderWithDetection = { clip, _, detection in
            asked.append((clip.name, detection.level))
            let count = detection.level < 70 ? 1 : detection.level == 70 ? 2 : 3
            let found = (0..<count).map { i in
                let x = 0.2 + 0.3 * Double(i)
                return VideoFound(part: .chest, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: x, y: 0.5, w: 0.1, h: 0.1)]))
            }
            return VideoCoverFinds(found: found, from: 0, to: 2)
        }
        try await three(m)
        m.setAutoCover(.intimate)
        XCTAssertEqual(m.project.autoCover?.detection, 70)
        try await wait("70% covers") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [2, 2, 2])
        XCTAssertEqual(asked.map(\.level), [70, 70, 70])

        // Raising detection re-searches at 90% and is undoable in one step.
        m.setAutoCoverDetection(90)
        try await wait("90% covers") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [3, 3, 3])
        XCTAssertEqual(asked.suffix(3).map(\.level), [90, 90, 90])
        m.undo()
        XCTAssertEqual(m.project.autoCover?.detection, 70)
        XCTAssertEqual(m.project.clips.map(\.covers.count), [2, 2, 2])

        // Changing level and exporting immediately via withCovers uses the new level, never stale covers.
        m.setAutoCoverDetection(40)
        let exported = try await m.withCovers(m.project, m.material, work: VideoWork())
        XCTAssertTrue(exported.unsearched.isEmpty)
        XCTAssertEqual(exported.clips.map(\.covers.count), [1, 1, 1])
        try await wait("40% settled") { m.project.unsearched.isEmpty && !m.coveringByItself && !m.isRebuilding }
        XCTAssertEqual(m.project.clips.map(\.covers.count), [1, 1, 1])

        // Add a hand-made cover and hand-adjust the automatic cover on clip 0, then drop to 0%.
        let hand = VideoCover.new(.blur, VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.8, y: 0.2, w: 0.1, h: 0.1)]), at: 0)
        m.edit { p in
            p.clips[0].covers[0].change(at: 0, dx: 0.05)
            p.clips[0].covers.append(hand)
        }
        let beforeZero = m.project
        let askedBeforeZero = asked.count
        m.setAutoCoverDetection(0)
        XCTAssertEqual(m.project.autoCover?.detection, 0)
        XCTAssertTrue(m.project.unsearched.isEmpty)
        XCTAssertEqual(m.project.clips[0].covers.count, 2, "hand-made and hand-changed covers stay at 0%")
        XCTAssertEqual(m.project.clips[1].covers.count, 0)
        XCTAssertEqual(m.project.clips[2].covers.count, 0)
        XCTAssertEqual(asked.count, askedBeforeZero, "0% runs no search")

        // At 0%, automatic covers are cleared only when the level changes to 0 (not by withCovers on an already-0% snapshot).
        var stale = beforeZero
        stale.autoCover?.detection = 0
        let kept = try await m.withCovers(stale, m.material, work: VideoWork())
        XCTAssertEqual(kept.clips.map(\.covers.count), beforeZero.clips.map(\.covers.count))

        // Saving a frame at 0% finishes cleanly.
        try await wait("preview at 0%") { !m.isRebuilding }
        let frame = folder.appendingPathComponent("zero.png")
        await m.writeFrame(to: frame, quiet: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame.path))

        // Raising back to 70% hits the cache and restores automatic covers.
        let beforeBack = asked.count
        m.setAutoCoverDetection(70)
        try await wait("back to 70%") { m.project.unsearched.isEmpty && !m.isRebuilding }
        XCTAssertEqual(asked.count, beforeBack, "70% comes from the cache")
        XCTAssertEqual(m.project.clips[1].covers.count, 2)
        XCTAssertEqual(m.project.clips[2].covers.count, 2)
    }

    /** Covers made by Find survive Auto Cover at 0%, lower levels, look changes and off; 0% clears only on transition to 0. */
    func testFindCoversSurviveAutoCoverAndZeroClearsOnlyOnChange() async throws {
        let m = model()
        m.addFiles([try await clip("Solo.mov", SIMD3(0.8, 0.7, 0.6))])
        try await wait("clip") { m.project.clips.count == 1 }
        let clipID = m.project.clips[0].id
        m.coverKind = .flare
        m.coverFinderWithDetection = { _, parts, detection in
            var out: [VideoFound] = []
            if parts.contains(.chest), detection.level >= 70 {
                out.append(VideoFound(part: .chest, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.3, y: 0.4, w: 0.15, h: 0.15)])))
            }
            if parts.contains(.groin), detection.level >= 70 {
                out.append(VideoFound(part: .groin, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.7, y: 0.65, w: 0.15, h: 0.15)])))
            }
            return VideoCoverFinds(found: out, from: 0, to: 2)
        }

        // Find on one clip marks the cover as the person's own.
        m.coverFound(.chests, in: clipID)
        try await wait("Find cover") { m.project.clips[0].covers.count == 1 }
        let findCover = try XCTUnwrap(m.project.clips[0].covers.first)
        XCTAssertTrue(findCover.own)
        XCTAssertEqual(findCover.found, .chest)
        XCTAssertEqual(findCover.kind, .flare)

        // Turning Auto Cover on covers the groin automatically; changing Auto Cover's look skips the Find cover.
        m.setAutoCover(.intimate)
        try await wait("Auto Cover groin") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clips[0].covers.count, 2)
        m.changeAutoLook { $0.kind = .blur }
        XCTAssertEqual(m.project.clips[0].covers.first { $0.id == findCover.id }?.kind, .flare)
        XCTAssertEqual(m.project.clips[0].covers.first { !$0.own }?.kind, .blur)

        // Lowering detection below 70% drops the automatic groin cover and keeps the Find cover.
        m.setAutoCoverDetection(40)
        try await wait("40% search") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clips[0].covers.map(\.id), [findCover.id])

        // Back to 70% restores the automatic cover, then dropping to 0% clears only the automatic cover.
        m.setAutoCoverDetection(70)
        try await wait("70% again") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clips[0].covers.count, 2)
        m.setAutoCoverDetection(0)
        XCTAssertEqual(m.project.clips[0].covers.map(\.id), [findCover.id])

        // While already at 0%, repeating 0%, coverByItself, withCovers and untilCovered do not delete covers.
        var extraAuto = VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.7, y: 0.65, w: 0.15, h: 0.15)]))
        extraAuto.found = .groin
        extraAuto.size = VideoBodyPart.groin.coverSize
        m.edit { $0.clips[0].covers.append(extraAuto) }
        m.setAutoCoverDetection(0)
        m.coverByItself()
        let exported = try await m.withCovers(m.project, m.material, work: VideoWork())
        try await m.untilCovered()
        XCTAssertEqual(m.project.clips[0].covers.count, 2)
        XCTAssertEqual(exported.clips[0].covers.count, 2)

        // Turning Auto Cover off leaves the Find cover intact.
        m.setAutoCover(nil)
        XCTAssertEqual(m.project.clips[0].covers.map(\.id), [findCover.id])
    }

    /** Dragging the Detection slider updates only on release, so dragging through 0% never clears covers mid-drag. */
    func testDetectionSliderCommitsOnlyWhenDragEnds() async throws {
        let m = model()
        m.addFiles([try await clip("Drag.mov", SIMD3(0.7, 0.7, 0.8))])
        try await wait("clip") { m.project.clips.count == 1 }
        m.coverFinderWithDetection = { _, parts, _ in
            VideoCoverFinds(found: parts.map { VideoFound(part: $0, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])) }, from: 0, to: 2)
        }
        m.setAutoCover(.faces)
        try await wait("initial cover") { m.project.unsearched.isEmpty && !m.coveringByItself }
        XCTAssertEqual(m.project.clips[0].covers.count, 1)

        let host = NSHostingView(rootView: VideoAutoCoverSection(model: m).frame(width: VideoEditorView.panelWidth))
        host.frame = CGRect(x: 0, y: 0, width: VideoEditorView.panelWidth, height: 420)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        func findDetectionSlider(_ v: NSView) -> MacSlider.Slider? {
            if let s = v as? MacSlider.Slider, s.maxValue == 100 { return s }
            for u in v.subviews { if let s = findDetectionSlider(u) { return s } }
            return nil
        }
        let s = try XCTUnwrap(findDetectionSlider(host))

        // Mid-drag through 0% and 90% must not commit or clear covers.
        s.tracking = true
        s.doubleValue = 0
        s.moved()
        XCTAssertEqual(m.project.autoCover?.detection, 70)
        XCTAssertEqual(m.project.clips[0].covers.count, 1, "dragging through 0% must not clear covers")
        s.doubleValue = 90
        s.moved()
        XCTAssertEqual(m.project.autoCover?.detection, 70)

        // Release commits once at the final level.
        s.endTracking()
        XCTAssertEqual(m.project.autoCover?.detection, 90)

        // Double-click reset commits the default 70%.
        s.onReset()
        XCTAssertEqual(m.project.autoCover?.detection, 70)

        // Non-tracking step (keyboard / VoiceOver) commits immediately.
        s.doubleValue = 55
        s.moved()
        XCTAssertEqual(m.project.autoCover?.detection, 55)
    }

    /** Switching Auto Cover off or cancelling remembers Detection, and never restores 0%. */
    func testAutoCoverRemembersDetectionAndNeverRestoresZero() async throws {
        let m = model()
        m.addFiles([try await clip("Memo.mov", SIMD3(0.6, 0.7, 0.8))])
        try await wait("clip") { m.project.clips.count == 1 }
        m.coverFinderWithDetection = { _, _, _ in VideoCoverFinds(found: [], from: 0, to: 2) }

        m.setAutoCover(.intimate)
        XCTAssertEqual(m.project.autoCover?.detection, 70)
        m.setAutoCoverDetection(85)
        try await wait("85%") { m.project.unsearched.isEmpty && !m.coveringByItself }

        // Switching off and back on restores 85%.
        m.setAutoCover(nil)
        m.setAutoCover(.faces)
        XCTAssertEqual(m.project.autoCover?.detection, 85)
        try await wait("faces 85%") { m.project.unsearched.isEmpty && !m.coveringByItself }

        // Cancelling a search switches Auto Cover off; turning it back on still restores 85%.
        m.coverFinderWithDetection = { _, _, _ in throw CancellationError() }
        m.addFiles([try await clip("Memo2.mov", SIMD3(0.5, 0.5, 0.6))])
        try await wait("cancelled") { m.project.autoCover == nil && !m.coveringByItself }
        m.coverFinderWithDetection = { _, _, _ in VideoCoverFinds(found: [], from: 0, to: 2) }
        m.setAutoCover(.intimate)
        XCTAssertEqual(m.project.autoCover?.detection, 85)

        // Setting 0% does not overwrite the remembered level: off and back on restores 85%, never 0%.
        m.setAutoCoverDetection(0)
        XCTAssertEqual(m.project.autoCover?.detection, 0)
        m.setAutoCover(nil)
        m.setAutoCover(.intimate)
        XCTAssertEqual(m.project.autoCover?.detection, 85)

        // Fresh store with no prior non-zero level: 0% -> off -> on restores 70%, never 0%.
        let freshSuite = folder.lastPathComponent + "-fresh"
        let freshStore = UserDefaults(suiteName: freshSuite)!
        defer { freshStore.removePersistentDomain(forName: freshSuite) }
        let m2 = VideoEditorModel(store: freshStore, recovery: recoveryFolder)
        m2.coverFinderWithDetection = { _, _, _ in VideoCoverFinds(found: [], from: 0, to: 2) }
        m2.setAutoCover(.intimate)
        m2.setAutoCoverDetection(0)
        m2.setAutoCover(nil)
        m2.setAutoCover(.intimate)
        XCTAssertEqual(m2.project.autoCover?.detection, 70)
    }

    /** Align Cuts to Beat is disabled on a version tab and tells the person to switch to Main. */
    func testAlignCutsToBeatDisabledOnVersionTab() async throws {
        let m = model()
        try await three(m)
        let musicPath = m.project.clips[1].path
        var song = VideoAudio(path: musicPath)
        song.loop = false
        m.edit { p in
            p.clips[0].sourceOut = 1.2
            p.audio = [song]
        }
        m.beatGrids[musicPath] = MontageBeats.steady(bpm: 120, duration: 10)
        m.beats[musicPath] = m.beatGrids[musicPath]?.beats ?? []
        XCTAssertTrue(m.canAlignBeats(for: song))

        m.addVersion("Vertical 9:16", 1080, 1920)
        XCTAssertNotNil(m.versionID)
        XCTAssertFalse(m.canAlignBeats(for: song))
        XCTAssertTrue(m.alignBeatsHelp(for: song).contains("Main"))

        // Context menu on the sound item disables Align Cuts to Beat on the version tab.
        let c = canvas(m)
        m.selected = song.id
        let item = try XCTUnwrap(c.layout.items.first { $0.id == song.id })
        let menuItem = try XCTUnwrap(c.menu(for: item).items.first { $0.title == "Align Cuts to Beat" })
        XCTAssertFalse(menuItem.isEnabled)

        // Calling alignCutsToBeat directly on a version tab refuses cleanly and leaves the edit untouched.
        let before = m.project
        m.alignCutsToBeat()
        XCTAssertEqual(m.project, before)
        XCTAssertTrue(m.message?.contains("Main") == true, m.message ?? "")

        // Back on the Main version, it works again.
        m.versionID = nil
        XCTAssertTrue(m.canAlignBeats(for: song))
        m.alignCutsToBeat()
        XCTAssertEqual(m.project.starts[1], 1.0, accuracy: 1e-6)
    }

    /** Saving a frame never uses a stale smooth copy even when the preview still shows one. */
    func testWriteFrameDoesNotUseStaleSmoothCopy() async throws {
        let m = model()
        // Alternating black (0.0) and white (1.0) frames at 10 fps.
        let url = try await VideoTestClip.make(in: folder, "Step10.mov", width: 160, height: 90, fps: 10, seconds: 1) { _, _, t in
            SIMD3(repeating: Int((t * 10).rounded()) % 2 == 0 ? 0.0 : 1.0)
        }
        m.addFiles([url])
        try await wait("clip") { m.project.clips.count == 1 }
        m.setFps(24)
        m.selected = m.project.clips[0].id
        m.editSelected { $0.speed = 0.5; $0.between = .blend }
        try await wait("24 fps blended copy") {
            let c = m.project.clips[0]
            return c.smooth?.recipe == c.betweenRecipe(fps: 24) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }

        func luma(at file: URL) throws -> Double {
            let rep = try XCTUnwrap(NSBitmapImageRep(data: try Data(contentsOf: file)))
            let color = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            return Double(color.redComponent)
        }

        // At t = 0.1 s (source 0.05 s, halfway between black frame 0 and white frame 1), the 24 fps blended copy is mid-grey.
        m.seek(to: 0.1)
        try await wait("preview at 24 fps") { !m.isRebuilding }
        let at24 = folder.appendingPathComponent("at24.png")
        await m.writeFrame(to: at24, quiet: true)
        XCTAssertGreaterThan(try luma(at: at24), 0.35, "fresh 24 fps blended copy blends frame 0 and frame 1")

        // Block rebuilding a new 30 fps copy, then raise fps to 30: preview keeps the stale 24 fps copy,
        // while writeFrame must ignore the stale copy and show recorded frame 0 (black).
        m.freeSpace = { _ in 1_000_000 }
        m.setFps(30)
        try await wait("preview at 30 fps") { !m.isRebuilding }
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.clips[0], m.material, fps: 30, allowStale: true))
        XCTAssertFalse(VideoTimeline.hasBetween(m.project.clips[0], m.material, fps: 30, allowStale: false))
        m.seek(to: 0.1)
        let at30 = folder.appendingPathComponent("at30.png")
        await m.writeFrame(to: at30, quiet: true)
        XCTAssertLessThan(try luma(at: at30), 0.15, "saved frame must not read the stale 24 fps blended copy")
    }

    /** A conformed/blended clip lifted to the row above keeps a stand-in and rebuilds its smooth copy after a rate change. */
    func testOverlaySmoothCopyRebuildsAfterFrameRateChange() async throws {
        let m = model()
        let base = try await clip("Base.mov", SIMD3(0.4, 0.5, 0.6), width: 160, height: 90, seconds: 3)
        let top = try await VideoTestClip.make(in: folder, "Top60.mov", width: 160, height: 90, fps: 60, seconds: 1) { _, _, t in
            SIMD3(repeating: 0.2 + 0.6 * t)
        }
        m.addFiles([base, top])
        try await wait("two clips") { m.project.clips.count == 2 }
        m.setFps(24)
        // Set blended slow motion on clip 1, then lift it to the row above.
        m.selected = m.project.clips[1].id
        m.editSelected { $0.speed = 0.2; $0.between = .blend }
        try await wait("24 fps copy before lift") {
            let c = m.project.clips[1]
            return c.smooth?.recipe == c.betweenRecipe(fps: 24) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }
        m.liftSelected()
        XCTAssertEqual(m.project.overlays.count, 1)
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.overlays[0].clip, m.material, fps: 24, allowStale: false))

        // Change fps to 30: preview keeps the old copy as a stand-in, and background makeBetween builds a new 30 fps copy.
        m.setFps(30)
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.overlays[0].clip, m.material, fps: 30, allowStale: true))
        XCTAssertFalse(VideoTimeline.hasBetween(m.project.overlays[0].clip, m.material, fps: 30, allowStale: false))
        try await wait("30 fps overlay copy") {
            let c = m.project.overlays[0].clip
            return c.smooth?.recipe == c.betweenRecipe(fps: 30) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.overlays[0].clip, m.material, fps: 30, allowStale: false))

        // Export path (withCopies) also builds and loads a missing overlay copy at a new rate.
        m.setFps(25)
        let (exported, exportedMaterial) = try await m.withCopies(m.project, m.material, work: VideoWork())
        let made = try XCTUnwrap(exported.overlays[0].clip.smooth)
        XCTAssertEqual(made.recipe, exported.overlays[0].clip.betweenRecipe(fps: 25))
        XCTAssertNotNil(exportedMaterial.media[made.path]?.video)
    }

    // MARK: Screens

    /** How wide [view] makes itself when it is offered [width]. */
    private func width<V: View>(of view: V, offered width: Double) -> Double {
        let host = NSHostingController(rootView: view.environment(\.colorScheme, .dark))
        return host.sizeThatFits(in: CGSize(width: width, height: 20_000)).width
    }

    /** Frames in between are made by themselves, again after the speed changed, and a cancelled job stays off. */
    func testFramesInBetweenFollowTheSpeed() async throws {
        let m = model()
        m.addFiles([try await clip("Walk.mov", SIMD3(0.8, 0.7, 0.6))])
        try await wait("the clip") { m.project.clips.count == 1 }
        m.edit { $0.fps = 30 }
        m.selected = m.project.clips[0].id
        m.editSelected { $0.speed = 0.5; $0.between = .blend }
        func isMade() -> Bool {
            let c = m.project.clips[0]
            guard let s = c.smooth, s.recipe == c.betweenRecipe(fps: 30), s.covers(c.sourceIn, c.sourceOut) else { return false }
            return m.material.media[s.path]?.video != nil && m.betweenJobs.isEmpty
        }
        try await wait("the first copy") { isMade() }
        let first = try XCTUnwrap(m.project.clips[0].smooth?.path)
        m.setLength(8)
        XCTAssertEqual(m.project.clips[0].speed, 0.25, accuracy: 0.01)
        XCTAssertFalse(isMade())
        try await wait("the second copy") { isMade() }
        XCTAssertNotEqual(m.project.clips[0].smooth?.path, first)
        // Trimmed shorter it still has all it needs.
        let second = m.project.clips[0].smooth
        m.editSelected { $0.sourceIn = 0.4 }
        try await wait("the preview") { !m.isRebuilding }
        XCTAssertEqual(m.project.clips[0].smooth, second)
        XCTAssertTrue(m.betweenJobs.isEmpty)
        // An export doesn't go out without its frames.
        m.editSelected { $0.speed = 0.4 }
        let (p, material) = try await m.withCopies(m.project, m.material, work: VideoWork())
        let made = try XCTUnwrap(p.clips[0].smooth)
        XCTAssertEqual(made.recipe, p.clips[0].betweenRecipe(fps: 30))
        XCTAssertNotNil(material.media[made.path]?.video)
        // Cancelled: the recorded frames, and nothing starts again.
        m.editSelected { $0.speed = 0.35 }
        // The export's speed had a job of its own, which this one replaces.
        let wanted = m.project.clips[0].betweenRecipe(fps: 30)
        try await wait("the job") { m.betweenJobs.values.contains { $0.copy.recipe == wanted } }
        m.betweenJobs.values.forEach { $0.work.cancel() }
        try await wait("the job's end") { m.betweenJobs.isEmpty && !m.isRebuilding }
        XCTAssertEqual(m.project.clips[0].between, .recorded)
        XCTAssertTrue(m.works.isEmpty)
        XCTAssertNil(m.message)
    }

    func testScratchFolderTakesTheCopies() throws {
        let scratch = folder.appendingPathComponent("Scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("A/clip.mov"), b = folder.appendingPathComponent("B/clip.mov")
        let first = VideoConverter.proxyURL(for: a, scratch: scratch)
        XCTAssertTrue(first.path.hasPrefix(scratch.path + "/RawBoy Proxies/"))
        // The same name from another card doesn't land on it.
        XCTAssertNotEqual(first, VideoConverter.proxyURL(for: b, scratch: scratch))
        // A disk that is gone: beside the clip, and nothing is made in its place.
        let gone = folder.appendingPathComponent("Gone", isDirectory: true)
        XCTAssertEqual(VideoConverter.proxyURL(for: a, scratch: gone), VideoConverter.localProxyURL(for: a))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.path))
    }

    /** Every long job takes a turn: one works, the rest are listed as queued in the order asked; a queued one can be cancelled. */
    func testJobsRunOneAtATime() async throws {
        let m = model()
        let works = (0..<3).map { _ in VideoWork() }
        let release = VideoWork()
        var jobs: [Task<Bool, Never>] = []
        for (i, work) in works.enumerated() {
            jobs.append(Task {
                await m.perform("Job \(i)", work: work) { _ -> Bool in
                    while i == 0, !release.isCancelled { try await Task.sleep(nanoseconds: 20_000_000) }
                    return true
                } == true
            })
            try await wait("job \(i) listed") { m.works.count == i + 1 }
        }
        XCTAssertEqual(m.works.map(\.waiting), [false, true, true])
        works[1].cancel()
        try await wait("the cancelled one to leave", seconds: 3) { m.works.map(\.name) == ["Job 0", "Job 2"] }
        release.cancel()
        var results: [Bool] = []
        for job in jobs { results.append(await job.value) }
        XCTAssertEqual(results, [true, false, true])
        XCTAssertTrue(m.works.isEmpty)
        XCTAssertTrue(m.jobLine.isEmpty)
    }

    func testFrameJobsRunOneAtATime() async throws {
        let m = model()
        let works = (0..<4).map { _ in VideoWork() }
        var running = 0, most = 0, ran: [Int] = []
        let jobs = works.indices.map { i in
            Task {
                await m.inTurn(works[i]) {
                    running += 1
                    most = max(most, running)
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    ran.append(i)
                    running -= 1
                }
            }
        }
        try await wait("all four to line up") { m.frameQueue.count == 4 }
        // Cancelled while waiting: it never runs, and the others still do.
        works[2].cancel()
        for job in jobs { _ = await job.value }
        XCTAssertEqual(most, 1)
        XCTAssertEqual(ran.sorted(), [0, 1, 3])
        XCTAssertTrue(m.frameQueue.isEmpty)
    }

    func testNoRoomKeepsTheSettingAndStopsAnExport() async throws {
        let m = model()
        m.freeSpace = { _ in 1_000_000 }
        m.addFiles([try await clip("Walk.mov", SIMD3(0.8, 0.7, 0.6))])
        try await wait("the clip") { m.project.clips.count == 1 }
        m.edit { $0.fps = 30 }
        m.selected = m.project.clips[0].id
        m.editSelected { $0.speed = 0.5; $0.between = .blend }
        try await wait("the message") { m.message?.contains("not enough free space") == true }
        XCTAssertEqual(m.project.clips[0].between, .blend)
        XCTAssertNil(m.project.clips[0].smooth)
        // Said once, not after every edit.
        m.message = nil
        m.editSelected { $0.volume = 0.5 }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertNil(m.message)
        do {
            _ = try await m.withCopies(m.project, m.material, work: VideoWork())
            XCTFail("The export went on")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("not enough free space"))
        }
        XCTAssertTrue(m.frameQueue.isEmpty)
    }

    /** Faces are looked for once retouch is on, an export waits for them, and a cancelled look switches it off. */
    func testSkinRetouchFindsTheFacesItself() async throws {
        let m = model()
        let face = VideoFacePose(middle: .init(0.5, 0.3), halfWidth: 0.1, halfHeight: 0.13)
        m.faceFinder = { _, from, to, known, work in
            try work.check()
            var f = known ?? VideoFaces()
            for part in f.missing(from: from, to: to) {
                f.add(from: part.from, to: part.to, stride(from: part.from, to: part.to, by: 1 / VideoFaces.rate).map { ($0, [face]) })
            }
            return f
        }
        m.addFiles([try await clip("One.mov", SIMD3(0.8, 0.7, 0.6)), try await clip("Two.mov", SIMD3(0.5, 0.7, 0.9))])
        try await wait("the clips") { m.project.clips.count == 2 }
        let one = m.project.clips[0], two = m.project.clips[1]
        m.selected = one.id
        XCTAssertNil(m.hasFaces(one))
        m.editSelected { $0.retouch = 0.5 }
        try await wait("the faces") { m.hasFaces(m.project.clips[0]) == true && !m.isRebuilding }
        XCTAssertNil(m.material.faces[two.path])
        // An export of the other clip finds its faces before it starts.
        var p = m.project
        p.clips[1].retouch = 0.3
        let (_, material) = try await m.withCopies(p, m.material, work: VideoWork())
        XCTAssertEqual(material.faces.count, 2)
        // Cancelled: off, and nothing starts again.
        m.faceFinder = { _, _, _, _, _ in throw CancellationError() }
        m.retouchAll(0.7)
        XCTAssertEqual(m.project.clips.map(\.retouch), [0.7, 0.7])
        try await wait("the end") { m.project.clips[1].retouch == 0 && !m.isRebuilding }
        XCTAssertEqual(m.project.clips[0].retouch, 0.7)
        XCTAssertTrue(m.works.isEmpty)
        XCTAssertNil(m.message)
    }

    /** Dropped frames are told of, patched when asked, and taken along by an export; one file serves both halves of a cut clip. */
    func testDroppedFramesArePatchedByThemselves() async throws {
        let m = model()
        m.addFiles([try await clip("Walk.mov", SIMD3(0.8, 0.7, 0.6), without: [8, 20, 21]), try await clip("Whole.mov", SIMD3(0.5, 0.7, 0.9))])
        try await wait("the clips") { m.project.clips.count == 2 }
        let path = m.project.clips[0].path
        try await wait("the times") { m.gaps.count == 2 }
        XCTAssertEqual(m.gaps[path]?.holes.map(\.missing), [1, 2])
        XCTAssertEqual(m.gaps[m.project.clips[1].path]?.holes, [])
        m.selected = m.project.clips[0].id
        // From place to place, and round.
        m.goToDrop(in: m.project.clips[0], forward: true)
        XCTAssertEqual(m.currentTime, 8.0 / 15, accuracy: 0.01)
        m.goToDrop(in: m.project.clips[0], forward: true)
        XCTAssertEqual(m.currentTime, 20.0 / 15, accuracy: 0.01)
        m.goToDrop(in: m.project.clips[0], forward: true)
        XCTAssertEqual(m.currentTime, 8.0 / 15, accuracy: 0.01)
        m.goToDrop(in: m.project.clips[0], forward: false)
        XCTAssertEqual(m.currentTime, 20.0 / 15, accuracy: 0.01)

        m.editSelected { $0.patches = true }
        XCTAssertFalse(m.hasPatch(m.project.clips[0]))
        try await wait("the patch") { m.project.clips[0].patched.map { m.material.media[$0.path]?.video != nil } == true && m.patchJobs.isEmpty && !m.isRebuilding }
        let copy = try XCTUnwrap(m.project.clips[0].patched)
        XCTAssertEqual(copy.holes.map(\.missing), [1, 2])
        XCTAssertTrue(m.hasPatch(m.project.clips[0]))
        // Another trim needs no other file, a clip that lacks nothing needs none.
        m.editSelected { $0.sourceIn = 0.4; $0.sourceOut = 1.2 }
        m.patchAll()
        try await wait("the other clip") { m.drops.count == 2 && !m.isRebuilding }
        XCTAssertEqual(m.project.clips[0].patched, copy)
        XCTAssertNil(m.project.clips[1].patched)
        XCTAssertTrue(m.hasPatch(m.project.clips[1]))
        XCTAssertTrue(m.patchJobs.isEmpty)
        // An export makes it when it isn't there.
        try FileManager.default.removeItem(atPath: copy.path)
        let (p, material) = try await m.withCopies(m.project, m.material, work: VideoWork())
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertNotNil(material.media[try XCTUnwrap(p.clips[0].patched).path]?.video)
        XCTAssertTrue(m.works.isEmpty)
        XCTAssertNil(m.message)
    }

    /** Sound whose pitch goes with the speed is worked out by itself and taken along by an export. */
    func testThePitchFollowsTheSpeed() async throws {
        let m = model()
        m.addFiles([try await clip("Talk.mov", SIMD3(0.8, 0.7, 0.6), volume: 0.3)])
        try await wait("the clip") { m.project.clips.count == 1 }
        m.selected = m.project.clips[0].id
        m.editSelected { $0.speed = 0.5; $0.keepPitch = false }
        func isThere(_ p: VideoProject, _ all: VideoMaterial) -> Bool {
            let w = VideoTape.wanted(p, all)
            return !w.isEmpty && w.allSatisfy { all.media[$0.tape.file(for: $0.source).path]?.audio != nil }
        }
        try await wait("the sound") { isThere(m.shown, m.material) && !m.isRebuilding }
        m.editSelected { $0.speed = 2 }
        let (p, material) = try await m.withCopies(m.project, m.material, work: VideoWork())
        XCTAssertTrue(isThere(p, material))
        m.editSelected { $0.keepPitch = true }
        XCTAssertTrue(VideoTape.wanted(m.project, m.material).isEmpty)
        try await wait("the preview") { !m.isRebuilding }
        XCTAssertNil(m.message)
    }

    func testTypedLengths() {
        XCTAssertEqual(VideoLengthField.read("4"), 4)
        XCTAssertEqual(VideoLengthField.read(" 4,5 "), 4.5)
        XCTAssertEqual(VideoLengthField.read("1:20"), 80)
        for wrong in ["", "0", "-3", "a", "1:", "inf", "1:2:3:4"] { XCTAssertNil(VideoLengthField.read(wrong), wrong) }
    }

    /** Detecting the rate from clips or using one clip's rate changes only fps in one undo step, and the menu matches. */
    func testDetectAndUseClipFrameRateUndo() async throws {
        let m = model()
        XCTAssertNil(m.detectedFps)
        let a = try await VideoTestClip.make(in: folder, "Slow.mov", width: 160, height: 90, fps: 24, seconds: 1) { _, _, _ in SIMD3(0.5, 0.5, 0.5) }
        let b = try await VideoTestClip.make(in: folder, "Fast.mov", width: 160, height: 90, fps: 60, seconds: 2) { _, _, _ in SIMD3(0.4, 0.6, 0.8) }
        m.addFiles([a, b])
        try await wait("two clips") { m.project.clips.count == 2 }
        m.setFrameSize(VideoFrameSize.presets[0])
        XCTAssertEqual(m.project.fps, 24)
        XCTAssertEqual(m.detectedFps, 60)

        // Detect from clips: only fps changes, one undo step restores it.
        m.detectFpsFromClips()
        XCTAssertEqual(m.project.fps, 60)
        XCTAssertEqual(m.project.width, 1920)
        XCTAssertEqual(m.project.height, 1080)
        XCTAssertFalse(m.project.automaticSize)
        m.undo()
        XCTAssertEqual(m.project.fps, 24)
        m.redo()
        XCTAssertEqual(m.project.fps, 60)

        // Use one clip's rate: only fps changes, one undo step restores it.
        let first = m.project.clips[0]
        XCTAssertEqual(m.detectedFps(for: first), 24)
        m.useClipFps(first)
        XCTAssertEqual(m.project.fps, 24)
        XCTAssertEqual(m.project.width, 1920)
        XCTAssertEqual(m.project.height, 1080)
        m.undo()
        XCTAssertEqual(m.project.fps, 60)

        // Context menu offers it on a video clip and on a freeze frame of it, not on a photo.
        m.edit { p in
            var hold = first
            hold.id = UUID()
            hold.hold = 2
            p.clips.append(hold)
            p.clips.append(VideoClip(photo: "/fake/photo.jpg", seconds: 3))
        }
        let c = canvas(m)
        func titles(for id: UUID) throws -> [String] {
            m.selected = id
            let item = try XCTUnwrap(c.layout.items.first { $0.id == id })
            return c.menu(for: item).items.map(\.title)
        }
        XCTAssertTrue(try titles(for: m.project.clips[0].id).contains("Use This Clip's Frame Rate (24 fps)"))
        XCTAssertTrue(try titles(for: m.project.clips[2].id).contains("Use This Clip's Frame Rate (24 fps)"))
        XCTAssertFalse(try titles(for: m.project.clips[3].id).contains { $0.hasPrefix("Use This Clip's Frame Rate") })
    }

    /** Align Cuts to Beat runs in one undo step, leaves the beat song in place, explains missing music/beats, and sits in the sound menu. */
    func testAlignCutsToBeatUndoContextMenuAndEmptyState() async throws {
        let m = model()
        try await three(m)
        // Without music, aligning explains why.
        XCTAssertNil(m.songForBeatAlign)
        m.alignCutsToBeat()
        XCTAssertTrue(m.message?.contains("music track") == true, m.message ?? "")
        m.message = nil

        // Trim clips off-beat, add a non-looped music track starting at 0.5 s and a title + voice-over after cut 1.
        let musicPath = m.project.clips[1].path
        var song = VideoAudio(path: musicPath)
        song.start = 0.5
        song.loop = false
        var voice = VideoAudio(path: musicPath)
        voice.isVoice = true
        voice.loop = false
        voice.start = 2.2
        m.edit { p in
            p.clips[0].sourceOut = 1.2
            p.clips[1].sourceOut = 1.65
            p.audio = [song, voice]
            p.titles = [VideoTitle(start: 2.2, text: "Mid")]
        }
        m.beatGrids[musicPath] = MontageBeats.steady(bpm: 120, duration: 10)
        m.beats[musicPath] = m.beatGrids[musicPath]?.beats ?? []

        // Context menu offers Align Cuts to Beat on music, disabled on voice.
        let c = canvas(m)
        m.selected = song.id
        let songItem = try XCTUnwrap(c.layout.items.first { $0.id == song.id })
        let songAlign = try XCTUnwrap(c.menu(for: songItem).items.first { $0.title == "Align Cuts to Beat" })
        XCTAssertTrue(songAlign.isEnabled)
        m.selected = voice.id
        let voiceItem = try XCTUnwrap(c.layout.items.first { $0.id == voice.id })
        let voiceAlign = try XCTUnwrap(c.menu(for: voiceItem).items.first { $0.title == "Align Cuts to Beat" })
        XCTAssertFalse(voiceAlign.isEnabled)

        // Align: cuts land on beats, song stays at 0.5 s, title and voice follow, and one undo restores everything.
        let before = m.project
        m.alignCutsToBeat()
        XCTAssertEqual(m.project.starts[1], 1.0, accuracy: 1e-6)
        XCTAssertEqual(m.project.audio[0].start, 0.5, accuracy: 1e-9)
        XCTAssertEqual(m.project.audio[1].start, 2.0, accuracy: 1e-6)
        XCTAssertEqual(m.project.titles[0].start, 2.0, accuracy: 1e-6)
        XCTAssertNotNil(m.message)
        let after = m.project
        m.undo()
        XCTAssertEqual(m.project, before)
        m.redo()
        XCTAssertEqual(m.project, after)

        // Running it twice changes nothing more.
        m.alignCutsToBeat()
        XCTAssertEqual(m.project, after)

        // Known-empty beats explain instead of editing.
        m.beatGrids[musicPath] = nil
        m.beats[musicPath] = []
        m.message = nil
        m.alignCutsToBeat()
        XCTAssertTrue(m.message?.contains("No beats") == true, m.message ?? "")
    }

    /** Conformed clips follow any fps change in one undo step, survive split/duplicate/paste, and leave manual speeds alone. */
    func testConformedClipsFollowFrameRateAndUndoTogether() async throws {
        let m = model()
        let a = try await VideoTestClip.make(in: folder, "Normal24.mov", width: 160, height: 90, fps: 24, seconds: 1) { _, _, _ in SIMD3(0.4, 0.5, 0.6) }
        let b = try await VideoTestClip.make(in: folder, "High60.mov", width: 160, height: 90, fps: 60, seconds: 2) { _, _, _ in SIMD3(0.7, 0.6, 0.5) }
        let c = try await VideoTestClip.make(in: folder, "Manual60.mov", width: 160, height: 90, fps: 60, seconds: 2) { _, _, _ in SIMD3(0.5, 0.7, 0.4) }
        m.addFiles([a, b, c])
        try await wait("three clips") { m.project.clips.count == 3 }
        XCTAssertEqual(m.project.fps, 24)

        // Conform clip 1 (60 fps at 24 fps -> 0.4x, muted); set clip 2 to the exact same speed by hand.
        let fps60 = m.sourceFps(m.project.clips[1])
        m.selected = m.project.clips[1].id
        m.conformSelected()
        m.selected = m.project.clips[2].id
        m.editSelected { $0.speed = VideoRate.exact(24) / fps60; $0.volume = 0 }
        XCTAssertTrue(m.project.clips[1].conformed)
        XCTAssertFalse(m.project.clips[2].conformed)

        // Add a title and marker inside clip 1 and clip 2 so carry(from:) is checked too.
        let c1Start = m.project.starts[1]
        m.edit { p in
            p.titles = [VideoTitle(start: c1Start + 2.5, text: "mid conformed"), VideoTitle(start: p.starts[2] + 1, text: "in manual")]
            p.markers = [VideoMarker(time: c1Start + 2.5), VideoMarker(time: p.starts[2] + 1)]
        }

        // Duplicate clip 1 (duplicate stays conformed); raise volume on the duplicate.
        m.selected = m.project.clips[1].id
        m.duplicateSelected()
        m.editSelected { $0.volume = 0.6 }
        XCTAssertTrue(m.project.clips[2].conformed)

        // Paste Speed from conformed clip 1 onto clip 3 (also 60 fps) -> becomes conformed; onto clip 0 (24 fps) -> does not.
        m.selected = m.project.clips[1].id
        m.copyGrade()
        m.selected = m.project.clips[3].id
        m.paste(VideoPasteParts(look: false, speed: true))
        XCTAssertTrue(m.project.clips[3].conformed)
        m.selected = m.project.clips[0].id
        m.paste(VideoPasteParts(look: false, speed: true))
        XCTAssertFalse(m.project.clips[0].conformed)
        m.undo() // restore clip 0
        m.undo() // restore clip 3 as hand-set
        XCTAssertFalse(m.project.clips[3].conformed)

        // Change fps via setFps (24 -> 30): clip 1 and its duplicate follow to 0.5x; clip 3 (manual) stays 0.4x; one undo restores all.
        let beforeSet = m.project
        m.setFps(30)
        XCTAssertEqual(m.project.fps, 30)
        XCTAssertEqual(m.project.clips[1].speed, VideoRate.exact(30) / fps60, accuracy: 1e-6)
        XCTAssertEqual(m.project.clips[1].volume, 0)
        XCTAssertEqual(m.project.clips[2].speed, VideoRate.exact(30) / fps60, accuracy: 1e-6)
        XCTAssertEqual(m.project.clips[2].volume, 0.6, accuracy: 1e-9)
        XCTAssertEqual(m.project.clips[3].speed, VideoRate.exact(24) / fps60, accuracy: 1e-6)
        XCTAssertEqual(m.project.titles[0].start, c1Start + 2.5 * (24.0 / 30.0), accuracy: 1e-5)
        m.undo()
        XCTAssertEqual(m.project, beforeSet)

        // Detect from clips (60 fps wins) and Use This Clip's Frame Rate (24 fps) both retime conformed clips in one undo step.
        m.detectFpsFromClips()
        XCTAssertEqual(m.project.fps, 60)
        XCTAssertEqual(m.project.clips[1].speed, VideoRate.exact(60) / fps60, accuracy: 1e-6)
        XCTAssertEqual(m.project.clips[2].speed, VideoRate.exact(60) / fps60, accuracy: 1e-6)
        XCTAssertEqual(m.project.clips[3].speed, VideoRate.exact(24) / fps60, accuracy: 1e-6)
        m.useClipFps(m.project.clips[0])
        XCTAssertEqual(m.project.fps, 24)
        XCTAssertEqual(m.project.clips[1].speed, VideoRate.exact(24) / fps60, accuracy: 1e-6)
        m.undo()
        XCTAssertEqual(m.project.fps, 60)
        XCTAssertEqual(m.project.clips[1].speed, VideoRate.exact(60) / fps60, accuracy: 1e-6)
    }

    /** Raising the project rate stops playing a stale blended copy when none is needed, and keeps a usable stand-in while remaking. */
    func testSmoothCopyUpdatesOrStopsWhenFrameRateChanges() async throws {
        let m = model()
        let fast = try await VideoTestClip.make(in: folder, "Fast60.mov", width: 160, height: 90, fps: 60, seconds: 1) { _, _, t in
            SIMD3(repeating: Int((t * 60).rounded()) % 2 == 0 ? 0.8 : 0.2)
        }
        m.addFiles([fast])
        try await wait("clip") { m.project.clips.count == 1 }
        m.setFps(30)
        m.selected = m.project.clips[0].id
        m.editSelected { $0.between = .blend }
        try await wait("30 fps blended copy") {
            let c = m.project.clips[0]
            return c.smooth?.recipe == c.betweenRecipe(fps: 30) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.clips[0], m.material, fps: 30, allowStale: true))

        // Raise to 60 fps: clip no longer gains, stale copy is not used in preview or export, and no job starts.
        m.useClipFps(m.project.clips[0])
        try await wait("rebuilt at 60 fps") { !m.isRebuilding }
        XCTAssertTrue(m.betweenJobs.isEmpty)
        XCTAssertFalse(VideoTimeline.hasBetween(m.project.clips[0], m.material, fps: 60, allowStale: true))
        let (exported, exportedMaterial) = try await m.withCopies(m.project, m.material, work: VideoWork())
        XCTAssertFalse(VideoTimeline.hasBetween(exported.clips[0], exportedMaterial, fps: 60, allowStale: false))

        // Slow-motion clip where raising fps still gains: old copy stands in for preview while the new one is built.
        let slow = try await clip("Slow15.mov", SIMD3(0.6, 0.7, 0.8), width: 160, height: 90, seconds: 1)
        m.addFiles([slow])
        try await wait("second clip") { m.project.clips.count == 2 }
        m.setFps(24)
        m.selected = m.project.clips[1].id
        m.editSelected { $0.speed = 0.5; $0.between = .blend }
        try await wait("24 fps slow copy") {
            let c = m.project.clips[1]
            return c.smooth?.recipe == c.betweenRecipe(fps: 24) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }
        m.setFps(30)
        XCTAssertTrue(VideoTimeline.hasBetween(m.project.clips[1], m.material, fps: 30, allowStale: true))
        XCTAssertFalse(VideoTimeline.hasBetween(m.project.clips[1], m.material, fps: 30, allowStale: false))
        try await wait("30 fps slow copy") {
            let c = m.project.clips[1]
            return c.smooth?.recipe == c.betweenRecipe(fps: 30) && m.material.media[c.smooth?.path ?? ""]?.video != nil && m.betweenJobs.isEmpty
        }
    }

    /** A side panel wider than its place slid over the picture and was cut off at the window's edge. */
    func testNothingIsWiderThanItsPlace() async throws {
        let m = model()
        try await three(m)
        m.addVersion("Vertical 9:16", 1000, 1920)
        m.versionID = nil
        m.addTitle(.lowerThird)
        m.typingTitle = nil
        let title = try XCTUnwrap(m.project.titles.first?.id), clip = m.project.clips[1].id
        m.addLight(.leak)
        let light = try XCTUnwrap(m.project.overlays.first?.id)
        m.edit { p in
            p.markers = [VideoMarker(time: 1, name: "A chapter with quite a long name for such a narrow panel")]
            p.transcripts[p.clips[1].path] = VideoTranscript(language: "en", words: [VideoWord(from: 0.1, to: 0.9, text: "Ready")])
            p.captions.burnIn = true
            p.audio = [VideoAudio(path: p.clips[1].path)]
        }
        let panel = VideoEditorView.panelWidth
        // The column never grows with a row, so each row is asked. With less room than there is: system controls are wider in
        // some versions of macOS than in the one that runs this.
        let tight = panel - 20
        var tooWide = 0.0
        VideoColumn.tooWide = { needs, has in tooWide = max(tooWide, needs - has) }
        defer { VideoColumn.tooWide = nil }
        func check(_ what: String, _ id: UUID?) {
            m.selected = id
            // Each part of a clip's settings; everything else has them all in one.
            for tab in m.selectedClip.map(VideoClipTab.of) ?? [.look] {
                m.clipTab = tab
                tooWide = 0
                XCTAssertLessThanOrEqual(width(of: VideoPanelHead(model: m), offered: tight), tight + 0.5, "\(what), the head")
                XCTAssertLessThanOrEqual(width(of: VideoInspector(model: m), offered: tight), tight + 0.5, "\(what), \(tab)")
                XCTAssertEqual(tooWide, 0, "\(what), \(tab): a row is wider than the panel")
            }
        }
        check("the video", nil)
        m.coverFinder = { _, parts in
            VideoCoverFinds(found: parts.map { VideoFound(part: $0, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])) }, from: 0, to: 60)
        }
        m.setAutoCover(.both)
        try await wait("Auto Cover") { m.project.unsearched.isEmpty }
        check("the video with Auto Cover", nil)
        m.setBareOnly(true)
        try await wait("bare skin only") { m.project.unsearched.isEmpty }
        check("the video with bare skin only", nil)
        m.setAutoCoverDetection(0)
        check("the video with Auto Cover at 0%", nil)
        m.setAutoCoverDetection(70)
        try await wait("Auto Cover back at 70%") { m.project.unsearched.isEmpty }
        for kind in VideoCoverKind.allCases {
            m.changeAutoLook { $0.kind = kind }
            check("the video with Auto Cover's \(kind)", nil)
            let look = try XCTUnwrap(m.project.autoCover?.look)
            XCTAssertLessThanOrEqual(width(of: VStack { VideoCoverLookPanel(cover: look) { _, _ in } }, offered: panel), panel + 0.5, "\(kind)'s settings")
        }
        check("a title", title)
        check("a light", light)
        check("a sound", m.project.audio[0].id)
        for source in VideoSourceFormat.allCases {
            m.selected = clip
            m.editSelected { $0.grade.source = source }
            check("recorded as \(source)", clip)
        }
        for fill in VideoFill.allCases {
            m.selected = clip
            m.frameSelected { $0.fill = fill }
            check("\(fill)", clip)
        }
        for kind in VideoLookKind.allCases {
            m.selected = clip
            m.editSelected { $0.grade.kind = kind; $0.grade.choice = kind == .film ? m.filmStocks.first?.id : m.looks.first?.id }
            check("\(kind)", clip)
        }
        m.selected = clip
        m.editSelected { c in
            VideoEditorModel.setRamp(&c, .slowMiddle, 0.3)
            c.transition = VideoTransition(kind: .leak, duration: 0.4)
        }
        check("a speed ramp and a transition", clip)
        for b in VideoBetween.allCases {
            m.editSelected { $0.between = b; $0.keepPitch = false }
            check("frames in between: \(b)", clip)
        }
        m.editSelected { $0.patches = true }
        check("dropped frames", clip)
        m.editSelected { $0.retouch = 0.5 }
        check("skin retouch", clip)
        m.versionID = m.project.versions.first?.id
        check("a clip in a version", clip)
        check("a version", nil)

        m.selected = clip
        m.selectAllClips()
        XCTAssertLessThanOrEqual(width(of: VideoPanelHead(model: m), offered: tight), tight + 0.5, "several clips")

        // The bar under the picture, in the smallest window (720 points).
        let room = 720 - VideoEditorView.sideWidth - 1
        XCTAssertLessThanOrEqual(width(of: VideoEditBar(model: m), offered: room), room + 0.5)
        // The whole mode never asks for more than the window has.
        XCTAssertLessThanOrEqual(width(of: VideoEditorView(model: m).frame(height: 700), offered: 720), 720.5)
        XCTAssertLessThanOrEqual(width(of: VideoEditorView(model: m).frame(height: 700).environment(\.interfaceScale, 1.5), offered: 720), 720.5)
    }

    /** A row that asks for more than the panel has is cut off alone; the sliders beside it once grew with it, past the window's edge. */
    func testAWideRowLeavesTheOthersInPlace() async throws {
        let panel = VideoEditorView.panelWidth
        let rows = VideoColumn {
            VideoSection("Rows") {
                Color.gray.frame(width: 344, height: 10)
                VideoSlider("Contrast", .constant(50), 0...100, reset: 50, format: VideoSlider.number)
            }
        }
        var heard = 0.0
        VideoColumn.tooWide = { needs, _ in heard = max(heard, needs) }
        defer { VideoColumn.tooWide = nil }
        let host = NSHostingView(rootView: rows.frame(width: panel, alignment: .leading))
        host.frame = CGRect(x: 0, y: 0, width: panel, height: 300)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        func slider(_ v: NSView) -> NSSlider? {
            if let s = v as? NSSlider { return s }
            for u in v.subviews { if let s = slider(u) { return s } }
            return nil
        }
        let s = try XCTUnwrap(slider(host))
        let place = s.convert(s.bounds, to: host)
        // A control's frame reaches a little past what it draws.
        XCTAssertEqual(place.minX, 0, accuracy: 4)
        XCTAssertEqual(place.maxX, panel, accuracy: 4)
        XCTAssertEqual(heard, 344, accuracy: 0.5)
        window.contentView = nil
        window.close()
    }

    /** Generate Music's sheet before the model is there and with a take to listen to. */
    func testMusicSheet() async throws {
        final class Silent: VideoMusicMaking, @unchecked Sendable {
            var unavailable: String? { nil }
            func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
                VideoMusicAudio(left: [], right: [])
            }
        }
        let m = model()
        m.musicMaker = Silent()
        m.musicFolder = folder.appendingPathComponent("Music", isDirectory: true)
        m.showMusic()
        m.music.description = VideoMusicRules.starts[1].text
        m.music.tempo = "85"
        try await show("10-music-first-time", CGSize(width: 500, height: 420), VideoMusicSheet(model: m))
        m.musicModel = VideoMusicModel(files: [])
        m.music.takes = [VideoMusicTake(engine: .stableAudio, url: folder.appendingPathComponent("take.wav"), seconds: 30,
                                        peaks: (0..<160).map { Float(0.25 + 0.75 * abs(sin(Double($0) / 11))) })]
        try await show("11-music-take", CGSize(width: 500, height: 420), VideoMusicSheet(model: m))
        // With ACE-Step too: a choice of model, and a take from each.
        m.aceMaker = Silent()
        m.aceModel = VideoMusicModel(files: [])
        m.music.choice = .both
        m.music.takes.append(VideoMusicTake(engine: .aceStep, url: folder.appendingPathComponent("take2.wav"), seconds: 30,
                                            peaks: (0..<160).map { Float(0.25 + 0.75 * abs(cos(Double($0) / 7))) }))
        try await show("11b-music-both", CGSize(width: 500, height: 520), VideoMusicSheet(model: m))
        // The app can draw every segment as wide as the widest one, which the test's windows don't: wider than the sheet's
        // 420 points of content, the picker pushes everything off both edges (the three models' names once did).
        func segmented(_ view: NSView) -> NSSegmentedControl? {
            view as? NSSegmentedControl ?? view.subviews.lazy.compactMap { segmented($0) }.first
        }
        let host = NSHostingView(rootView: VideoMusicSheet(model: m))
        host.frame = CGRect(x: 0, y: 0, width: 460, height: 520)
        host.layoutSubtreeIfNeeded()
        let picker = try XCTUnwrap(segmented(host))
        picker.segmentDistribution = .fillEqually
        XCTAssertLessThanOrEqual(picker.intrinsicContentSize.width, 420)
    }

    /** The line that says what Claude is doing, with Stop, and what it says once stopped. */
    func testClaudeLine() async throws {
        let m = model()
        try await three(m)
        m.assistantStatus = .working("Claude: cut 14 pauses")
        try await show("12-claude-working", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
        m.assistantStatus = .stopped
        try await show("13-claude-stopped", CGSize(width: 900, height: 600), VideoEditorView(model: m))
        m.assistantStatus = nil
        m.assistantFolderRequests = [
            VideoFolderRequest(id: UUID(), folderPath: "/Users/me/Movies/Trip", folderName: "Trip", parentName: "Movies"),
            VideoFolderRequest(id: UUID(), folderPath: "/Volumes/SSD/Everything from the long weekend by the sea in September", folderName: "Everything from the long weekend by the sea in September", parentName: "SSD"),
        ]
        try await show("14-claude-folder", CGSize(width: 900, height: 600), VideoEditorView(model: m))
        try await show("15-claude-settings", CGSize(width: 560, height: 960), AssistantSettingsView(
            listening: true, stoppedByUser: false, statusError: nil, approvedFolders: ["/Users/me/Movies/Trip", "/Volumes/SSD/Clips"],
            modelInstalled: false, modelDownloading: false, modelDownloadProgress: 0, modelUnavailableReason: nil, modelError: nil,
            picturesMode: .marked,
            onToggle: { _ in }, onPicturesMode: { _ in }, onAllowAgain: {}, onRemoveApprovedFolder: { _ in }, onDownloadModel: {}, onCancelDownload: {}, onRemoveModel: {}))
        m.store.set(AssistantPicturesMode.marked.rawValue, forKey: AssistantPreferences.picturesModeKey)
        m.syncClaudePicturesPreference()
        let firstClip = m.project.clips[0]
        if let stamp = VideoFileStamp.read(atPath: firstClip.path) {
            m.updateFileStamp(stamp, for: firstClip.path)
            m.addClaudeCheck(VideoClaudeCheck.make(for: firstClip, in: m.project, versionID: nil, stamp: stamp, macID: m.macID))
        }
        m.clipTab = .covers
        m.selected = firstClip.id
        try await show("16-claude-cover-panel", CGSize(width: 310, height: 620), VideoInspectorOf(m, firstClip.id))
        try await show("17-claude-check-sheet", CGSize(width: 680, height: 540), VideoClaudeCheckSheet(
            model: m, target: VideoClaudeCheckTarget(clipID: firstClip.id, isOverlay: false, versionID: nil)
        ))
        m.assistantFolderRequests = []
        try await show("18-claude-timeline-ok", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
    }

    private func show<V: View>(_ name: String, _ size: CGSize, _ view: V, then act: () -> Void = {}) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark).tint(RawBoyColors.amber))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.frame = CGRect(origin: .zero, size: size)
        for _ in 0..<15 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        act()
        try await Task.sleep(nanoseconds: 300_000_000)
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        XCTAssertGreaterThan(bitmap.pixelsWide, 0)
        if let to = ProcessInfo.processInfo.environment["RAWBOY_VIDEO_SNAPSHOTS"] {
            try FileManager.default.createDirectory(atPath: to, withIntermediateDirectories: true)
            let jpeg = try XCTUnwrap(bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.6]))
            try jpeg.write(to: URL(fileURLWithPath: to).appendingPathComponent("\(name).jpg"))
        }
        window.contentView = nil
        window.close()
    }

    func testScreens() async throws {
        let empty = model()
        try await show("1-start", CGSize(width: 1280, height: 800), VideoEditorView(model: empty))

        let m = model()
        try await three(m)
        m.edit { p in
            p.clips[1].transition = VideoTransition(kind: .fade, duration: 0.4)
            p.markers = [VideoMarker(time: 0, name: "Start"), VideoMarker(time: 3, name: "On stage")]
            p.transcripts[p.clips[1].path] = VideoTranscript(language: "en", words: [
                VideoWord(from: 0.1, to: 0.5, text: "We"), VideoWord(from: 0.5, to: 0.9, text: "are"), VideoWord(from: 0.9, to: 1.6, text: "ready."),
            ])
            p.captions.burnIn = true
        }
        m.addVersion("Vertical 9:16", 1080, 1920)
        m.versionID = nil
        m.seek(to: 0.4)
        m.addTitle(.lowerThird)
        m.typingTitle = nil
        try await show("2-title", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
        m.selected = m.project.clips[0].id
        try await show("3-clip", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
        try await show("3-clip-zoomed", CGSize(width: 1280, height: 800), VideoEditorView(model: m)) { m.timelineZoom(4) }
        try await show("3-clip-small", CGSize(width: 720, height: 620), VideoEditorView(model: m))
        m.coverFinder = { _, parts in
            let at: [VideoBodyPart: Double] = [.chest: 0.4, .groin: 0.65]
            return VideoCoverFinds(found: parts.map { VideoFound(part: $0, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.45, y: at[$0] ?? 0.2, w: 0.2, h: 0.15)])) }, from: 0, to: 60)
        }
        m.setAutoCover(.intimate)
        try await wait("Auto Cover") { m.project.unsearched.isEmpty }
        m.selected = nil
        try await show("3-auto-cover", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
        m.versionID = m.project.versions.first?.id
        m.safeAreaOf = "reels"
        m.selected = nil
        try await show("4-vertical", CGSize(width: 1280, height: 800), VideoEditorView(model: m))
        for tab in VideoClipTab.allCases {
            m.clipTab = tab
            try await show("5-clip-\(tab)", CGSize(width: 310, height: 1000), VideoInspectorOf(m, m.project.clips[0].id))
        }
        m.clipTab = .look
        try await show("6-video-panel", CGSize(width: 310, height: 1700), VideoInspectorOf(m, nil))
        try await show("7-export", CGSize(width: 560, height: 760), VideoExportSheet(model: m))
        m.copiedClip = m.project.clips[0]
        try await show("8-paste", CGSize(width: 420, height: 380), VideoPasteSheet(model: m))
        m.versionID = nil
        m.selectAllClips()
        try await show("9-large", CGSize(width: 1440, height: 900), VideoEditorView(model: m).environment(\.interfaceScale, 1.25))
        try await show("9-montage", CGSize(width: 500, height: 560), VideoMontageSheet(model: m))
    }

    private func VideoInspectorOf(_ m: VideoEditorModel, _ id: UUID?) -> some View {
        m.selected = id
        return VStack(spacing: 6) {
            VideoPanelHead(model: m)
            VideoInspector(model: m)
            Spacer(minLength: 0)
        }
        .padding(14).background(Color(white: 0.11))
    }
}
