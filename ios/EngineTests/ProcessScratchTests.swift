import XCTest

#if os(macOS)
@testable import RawBoyEngine

final class ProcessScratchTests: XCTestCase {
    func testEachProcessHasItsOwnFolderAndEndedOnesAreRemoved() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("scratch-test-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let mine = ProcessScratch.directory(in: base)
        XCTAssertEqual(mine.lastPathComponent, "rawboy-pid-\(getpid())")
        // Above macOS's highest process id (99998): no such process.
        let ended = base.appendingPathComponent("rawboy-pid-999999", isDirectory: true)
        let other = base.appendingPathComponent("keep", isDirectory: true)
        try fm.createDirectory(at: ended, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)

        ProcessScratch.removeEnded(in: base)

        XCTAssertTrue(fm.fileExists(atPath: mine.path))
        XCTAssertFalse(fm.fileExists(atPath: ended.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))
    }
}
#endif
