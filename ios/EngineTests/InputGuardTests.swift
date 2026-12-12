import XCTest
@testable import RawBoyEngine

/** Damaged or hostile input (sidecars, LUT ids and files) is refused or clamped instead of trapping. */
final class InputGuardTests: XCTestCase {
    private func rotation(_ value: String) -> Int? {
        let json = #"{"format":"rawboy-edit","version":1,"values":{"rotation":"# + value + "}}"
        return Edits.decode(json, defaults: DevelopParams())?.rotation
    }

    func testEditsRotationOutOfIntRange() {
        XCTAssertEqual(rotation("1e300"), 0)
        XCTAssertEqual(rotation("-1e300"), 0)
        XCTAssertNotNil(rotation("1.7976931348623157e308"))
    }

    func testEditsRotationKeepsQuarterTurns() {
        XCTAssertEqual(rotation("1"), 1)
        XCTAssertEqual(rotation("5"), 1)
        XCTAssertEqual(rotation("-1"), 3)
        XCTAssertEqual(rotation("2.6"), 3)
    }

    func testUserLutStaysInsideFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("InputGuardTests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("LUTs", isDirectory: true)
        try fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("LUT_3D_SIZE 2\n".utf8).write(to: folder.appendingPathComponent("look.cube"))
        try Data("secret".utf8).write(to: root.appendingPathComponent("outside.cube"))

        XCTAssertEqual(LutRepository.userFile("look.cube", in: folder)?.lastPathComponent, "look.cube")
        XCTAssertNil(LutRepository.userFile("../outside.cube", in: folder))
        XCTAssertNil(LutRepository.userFile("..", in: folder))
        XCTAssertNil(LutRepository.userFile(".", in: folder))
        XCTAssertNil(LutRepository.userFile("", in: folder))
        XCTAssertNil(LutRepository.userFile("sub", in: folder))  // a folder, not a LUT
        XCTAssertNil(LutRepository.userFile("missing.cube", in: folder))
        XCTAssertNil(LutRepository.userFile(root.appendingPathComponent("outside.cube").path, in: folder))
    }

    func testLutOpenRefusesTraversalId() {
        XCTAssertThrowsError(try LutRepository.open("file:../../../../etc/hosts"))
    }

    func testCubeSizeCap() {
        let big = Data("LUT_3D_SIZE 256\n0 0 0\n".utf8)
        XCTAssertThrowsError(try LutLoader.parseCube("big", big)) { error in
            XCTAssertEqual((error as? LutError)?.message, "Unsupported LUT size")
        }
        // The cap itself is still accepted (here it fails only for its missing entries).
        let atCap = Data("LUT_3D_SIZE \(LutLoader.maxCubeSize)\n0 0 0\n".utf8)
        XCTAssertThrowsError(try LutLoader.parseCube("cap", atCap)) { error in
            XCTAssertNotEqual((error as? LutError)?.message, "Unsupported LUT size")
        }
    }
}
