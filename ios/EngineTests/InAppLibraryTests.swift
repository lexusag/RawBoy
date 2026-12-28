import XCTest
@testable import RawBoyEngine

/** The shots that stay in RawBoy: none is lost on the way in, and none goes to Photos by itself. */
final class InAppLibraryTests: XCTestCase {
    private var root: URL!
    private var savedRoot: URL!
    private var savedLibrary: InAppLibrary!
    private var library: InAppLibrary { InAppLibrary.shared }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rb-inapp-\(UUID().uuidString)", isDirectory: true)
        savedRoot = UnsavedStore.root
        savedLibrary = InAppLibrary.shared
        UnsavedStore.root = root.appendingPathComponent("Unsaved", isDirectory: true)
        restart()
        UnsavedStore.resetHandedOutNames()
    }

    override func tearDown() {
        UnsavedStore.root = savedRoot
        InAppLibrary.shared = savedLibrary
        try? FileManager.default.removeItem(at: root)
    }

    /** As a new start of the app: only what is on disk is known. */
    private func restart() {
        InAppLibrary.shared = InAppLibrary(folder: root.appendingPathComponent("Documents"), index: root.appendingPathComponent("Support/InApp.json"))
    }

    private func file(_ name: String, _ bytes: [UInt8] = [1, 2, 3]) throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    private func names(_ folder: URL) -> [String] { UnsavedStore.files(in: folder).map(\.lastPathComponent) }

    // MARK: - The library

    func testAPairIsOneShotAndSurvivesAStart() throws {
        let shot = try library.add([file("IMG_20261225_101500.dng"), file("IMG_20261225_101500-camera.jpg")])
        let video = try library.add([file("VID_20261225_101501-camera.mp4")])
        library.setSeconds(video.id, 4.5)
        library.setCopies(shot.id, ["A/L0/001"], done: true)
        restart()
        XCTAssertEqual(library.shots().count, 2)
        let again = try XCTUnwrap(library.shot(shot.id))
        XCTAssertEqual(again.photo?.lastPathComponent, "IMG_20261225_101500-camera.jpg")
        XCTAssertEqual(again.raw?.lastPathComponent, "IMG_20261225_101500.dng")
        XCTAssertEqual(again.copies, ["A/L0/001"])
        XCTAssertTrue(again.copied)
        XCTAssertEqual(again.date, shot.date)
        XCTAssertEqual(library.shot(video.id)?.seconds, 4.5)
        let c = Calendar.current.dateComponents([.year, .day, .hour, .minute], from: shot.date)
        XCTAssertEqual([c.year, c.day, c.hour, c.minute], [2026, 25, 10, 15])
    }

    func testNothingIsEverReplaced() throws {
        _ = try library.add([file("IMG_1.dng", [1]), file("IMG_1-camera.jpg", [1])])
        // The same name again: a clock turned back.
        let second = try library.add([file("IMG_1.dng", [2]), file("IMG_1-camera.jpg", [2])])
        XCTAssertEqual(library.shots().count, 2)
        XCTAssertEqual(second.files.map(\.lastPathComponent).sorted(), ["IMG_1-001.dng", "IMG_1-camera-001.jpg"])
        for (name, byte) in [("IMG_1.dng", UInt8(1)), ("IMG_1-camera.jpg", 1), ("IMG_1-001.dng", 2), ("IMG_1-camera-001.jpg", 2)] {
            XCTAssertEqual(try Data(contentsOf: library.folder.appendingPathComponent(name)), Data([byte]), name)
        }
    }

    func testAPairThatCantMoveWholeStaysWhereItWas() throws {
        let raw = try file("IMG_2.dng")
        XCTAssertThrowsError(try library.add([raw, root.appendingPathComponent("IMG_2-camera.jpg")]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: raw.path))
        XCTAssertTrue(library.shots().isEmpty)
    }

    func testTheFolderWinsOverTheIndex() throws {
        let shot = try library.add([file("IMG_3.dng"), file("IMG_3-camera.jpg")])
        library.setCopies(shot.id, ["C"], done: true)
        // The photo deleted in Files: the RAW is the same shot still.
        try FileManager.default.removeItem(at: XCTUnwrap(shot.photo))
        XCTAssertEqual(library.shot(shot.id)?.copies, ["C"])
        XCTAssertNil(library.shot(shot.id)?.photo)
        try FileManager.default.removeItem(at: XCTUnwrap(shot.raw))
        XCTAssertTrue(library.shots().isEmpty)
        // A folder, and what isn't a photo, are not the gallery's.
        try FileManager.default.createDirectory(at: library.folder.appendingPathComponent("debug.jpg"), withIntermediateDirectories: true)
        try Data([1]).write(to: library.folder.appendingPathComponent("log.txt"))
        XCTAssertTrue(library.shots().isEmpty)
        // Without its index nothing is lost but what only the index knew.
        _ = try library.add([file("IMG_4-camera.heic")])
        try FileManager.default.removeItem(at: root.appendingPathComponent("Support/InApp.json"))
        restart()
        XCTAssertEqual(library.shots().map(\.main.lastPathComponent), ["IMG_4-camera.heic"])
    }

    func testACopyIsTheCallersToChange() throws {
        let shot = try library.add([file("IMG_5-camera.jpg", [5, 5])])
        let copy = try InAppLibrary.copy(of: shot.main, into: root)
        try Data([6]).write(to: copy)
        try FileManager.default.removeItem(at: copy)
        XCTAssertEqual(try Data(contentsOf: shot.main), Data([5, 5]))
    }

    // MARK: - From the shutter, over a crash

    func testWhereAFileIsSaysWhereItGoes() throws {
        XCTAssertTrue(UnsavedStore.staysInApp(try UnsavedStore.store(Data([1]), name: "IMG_6", inApp: true)))
        XCTAssertFalse(UnsavedStore.staysInApp(try UnsavedStore.store(Data([1]), name: "IMG_7", inApp: false)))
        XCTAssertTrue(UnsavedStore.staysInApp(UnsavedStore.recordingInApp.appendingPathComponent("VID_1.mp4")))
        XCTAssertFalse(UnsavedStore.staysInApp(FileManager.default.temporaryDirectory.appendingPathComponent("TL_1.mp4")))
    }

    func testAKillBeforeTheDevelopKeepsEachWhereItWasMeantToGo() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_8", inApp: true)
        _ = try UnsavedStore.store(Data([2]), name: "IMG_9", inApp: false)
        restart()
        XCTAssertEqual(UnsavedStore.recoverQueued(), 2)
        XCTAssertEqual(library.shots().flatMap(\.files).map(\.lastPathComponent), ["IMG_8.dng"])
        XCTAssertEqual(names(UnsavedStore.ready), ["IMG_9.dng"], "what waits for Photos is never a shot that stays here")
        XCTAssertTrue(names(UnsavedStore.queuedInApp).isEmpty)
    }

    func testAKillAfterTheDevelopKeepsTheDevelopedRaw() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_10", inApp: true)
        try Data([7, 7]).write(to: UnsavedStore.developedURL(name: "IMG_10", ext: "dng"))
        XCTAssertEqual(UnsavedStore.recoverQueued(), 1)
        XCTAssertEqual(try library.shots().first.map { try Data(contentsOf: $0.main) }, Data([7, 7]))
        XCTAssertTrue(names(UnsavedStore.ready).isEmpty)
    }

    func testAKillBetweenTheMoveAndTheCleanUpMakesNoSecondCopy() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_11", inApp: true)
        _ = try library.add([file("IMG_11.dng", [7])])
        XCTAssertEqual(UnsavedStore.recoverQueued(), 0)
        XCTAssertEqual(library.shots().count, 1)
        XCTAssertEqual(try Data(contentsOf: library.shots()[0].main), Data([7]))
    }

    /** Only the photo got in: its raw must not be taken for one that is here already. */
    func testAKillWithOnlyThePhotoInKeepsTheRaw() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_12", inApp: true)
        _ = try library.add([file("IMG_12-camera.jpg")])
        XCTAssertEqual(UnsavedStore.recoverQueued(), 1)
        XCTAssertEqual(library.shots().count, 1)
        XCTAssertEqual(library.shots()[0].files.count, 2)
    }

    /** A full disk, or whatever else stops the move: the shot waits where it is, and the next start brings it in. */
    func testAShotThatCantMoveInWaitsForTheNextStart() throws {
        let queued = try UnsavedStore.store(Data([1, 2]), name: "IMG_20", inApp: true)
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: library.folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.folder.path) }
        XCTAssertEqual(UnsavedStore.recoverQueued(), 0)
        XCTAssertEqual(try Data(contentsOf: queued), Data([1, 2]))
        XCTAssertTrue(names(UnsavedStore.ready).isEmpty)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: library.folder.path)
        XCTAssertEqual(UnsavedStore.recoverQueued(), 1)
        XCTAssertEqual(library.shots().map(\.main.lastPathComponent), ["IMG_20.dng"])
        XCTAssertFalse(fm.fileExists(atPath: queued.path))
    }

    /** Photos may not be used and the user says Keep here: what waited for it comes in, pairs as pairs. */
    func testWhatWaitedForPhotosCanStayHere() throws {
        for name in ["IMG_21.dng", "IMG_21-camera.jpg", "VID_21-camera.mp4"] { _ = try UnsavedStore.stage(file(name)) }
        for group in UnsavedStore.retryGroups(UnsavedStore.files(in: UnsavedStore.ready), jpegSuffix: "camera") { _ = try library.add(group) }
        XCTAssertTrue(names(UnsavedStore.ready).isEmpty)
        XCTAssertEqual(library.shots().map(\.files.count).sorted(), [1, 2])
    }

    /** The waiting room is left out of the phone's backup; a shot that has come in from it is not. */
    func testAShotHereIsInTheBackup() throws {
        _ = try UnsavedStore.store(Data([1]), name: "IMG_22", inApp: true)
        XCTAssertEqual(UnsavedStore.recoverQueued(), 1)
        for url in [library.shots()[0].main, library.folder] {
            XCTAssertNotEqual(try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        }
    }

    func testANewShotStaysClearOfTheNamesHere() throws {
        _ = try library.add([file("IMG_13-camera.jpg")])
        XCTAssertEqual(UnsavedStore.uniqueName("IMG_13"), "IMG_13_2")
        try Data([1]).write(to: UnsavedStore.recordingInApp.appendingPathComponent("VID_13-camera.mp4"))
        XCTAssertEqual(UnsavedStore.uniqueName("VID_13-camera"), "VID_13-camera_2")
    }

    // MARK: - In the gallery

    private func asset(_ id: String, _ name: String, raw: Bool = false, at: Double = 1) -> GalleryRawEntry {
        GalleryRawEntry(id: id, displayName: name, dateAddedSeconds: at, isRaw: raw, isVideo: false, fileExtension: (name as NSString).pathExtension)
    }

    func testOneTileAfterToPhotosAndTheMarkBackWithoutTheCopy() throws {
        let shot = try library.add([file("IMG_14.dng"), file("IMG_14-camera.jpg")])
        let others = [asset("P", "IMG_15-camera.jpg")]
        var items = GalleryPairing.merge(others, library.shots(), found: [])
        XCTAssertEqual(items.map(\.id), [shot.id, "P"])
        XCTAssertEqual(items.map(\.onlyInRawBoy), [true, false])
        XCTAssertEqual(items[0].kind, .rawPlusPhoto)
        XCTAssertEqual(GalleryPairing.filter(items, by: .onlyInRawBoy).map(\.id), [shot.id])

        library.setCopies(shot.id, ["C"], done: true)
        items = GalleryPairing.merge(others + [asset("C", "IMG_14-camera.jpg")], library.shots(), found: ["C"])
        XCTAssertEqual(items.map(\.id), [shot.id, "P"], "one tile, and it is the one here")
        XCTAssertFalse(items[0].onlyInRawBoy)
        XCTAssertTrue(items[0].inApp)

        items = GalleryPairing.merge(others, library.shots(), found: [])
        XCTAssertTrue(items[0].onlyInRawBoy, "deleted in Photos")
        // Deleted here: the copy in Photos is a photo like any other.
        try library.delete(XCTUnwrap(library.shot(shot.id)))
        items = GalleryPairing.merge(others + [asset("C", "IMG_14-camera.jpg", at: 2)], library.shots(), found: ["C"])
        XCTAssertEqual(items.map(\.id), ["C", "P"])
    }

    /** The RAW is saved and the photo isn't yet when the app is killed: that Photos has the RAW doesn't make a copy of the shot. */
    func testHalfOfAShotInPhotosIsNoCopy() throws {
        let shot = try library.add([file("IMG_17.dng"), file("IMG_17-camera.jpg")])
        library.setCopies(shot.id, ["C"], done: false, partial: true)
        for found in [["C"], nil] as [Set<String>?] {
            XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: found)[0].onlyInRawBoy)
        }
        library.setCopied(shot.id, of: ["C"], true)
        XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: ["C"])[0].onlyInRawBoy)
        XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
        // The rest came too.
        library.setCopies(shot.id, ["C", "D"], done: true)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: ["C", "D"])[0].onlyInRawBoy)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
    }

    func testACopyCountsOnlyOncePhotosHasItAll() throws {
        let shot = try library.add([file("IMG_16.dng"), file("IMG_16-camera.jpg")])
        // Killed while Photos was taking it, and Photos can't be asked.
        library.setCopies(shot.id, ["C"], done: false)
        XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: ["C"])[0].onlyInRawBoy)
        // Seen in Photos, then gone from it, and now Photos can't be asked again.
        library.setCopied(shot.id, of: ["C"], true)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
        library.setCopied(shot.id, of: ["B"], false)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy, "not the copies asked about")
        library.setCopied(shot.id, of: ["C"], false)
        XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: ["C"])[0].onlyInRawBoy, "back from Recently Deleted")
        // Two assets of one shot, one of them gone.
        library.setCopies(shot.id, ["C", "D"], done: true)
        XCTAssertTrue(GalleryPairing.merge([], library.shots(), found: ["C"])[0].onlyInRawBoy)
        XCTAssertFalse(GalleryPairing.merge([], library.shots(), found: nil)[0].onlyInRawBoy)
    }

    func testFilesHereAndInPhotosNeverPair() throws {
        let shot = try library.add([file("IMG_17.dng")])
        let items = GalleryPairing.merge([asset("P", "IMG_17-camera.jpg")], library.shots(), found: [])
        XCTAssertEqual(Set(items.map(\.id)), [shot.id, "P"])
        XCTAssertEqual(Set(items.map(\.kind)), [.raw, .photo])
    }

    func testEditsOfAShotHereOutliveThePruning() throws {
        let store = PhotoEditStore(dir: root.appendingPathComponent("edits"))
        let shot = try library.add([file("IMG_18.dng"), file("IMG_18-camera.jpg")])
        let here = EditKey.photo(shot.id, raw: true), there = EditKey.photo("P", raw: true)
        XCTAssertEqual(there, .asset(id: "P", raw: true))
        XCTAssertEqual(here.photoId, shot.id)
        var p = DevelopParams()
        p.exposure = 1
        for key in [here, there] { try store.save(key, p, shot: DevelopParams()) }
        let start = Date(timeIntervalSince1970: 1e9), day: TimeInterval = 24 * 3600
        for at in [0, 31, 62] as [Double] { store.prune(now: start + at * day) { _ in [] } }
        XCTAssertTrue(store.isEdited(here))
        XCTAssertFalse(store.isEdited(there))
        store.forget(here)
        XCTAssertFalse(store.isEdited(here))
    }
}
