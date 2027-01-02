@testable import RawBoyEngine
import XCTest

/** The healing brush in Auto (web's autostore.test.ts, "Auto healing brush"): whose strokes they are, undo and the sidecar. */
@MainActor
final class AutoHealTests: XCTestCase {
    private func stroke(_ x: Float) -> HealSpot { HealSpot(x: x, y: 0.5, radius: 0.01) }

    /** A batch of [count] photos whose files don't exist: nothing is analysed, the edits work all the same. */
    private func batch(_ count: Int = 1) async -> (AutoViewModel, [String]) {
        let vm = AutoViewModel()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("auto-heal-\(UUID().uuidString)")
        let added = await vm.addNow((0..<count).map { dir.appendingPathComponent("photo\($0).jpg") })
        return (vm, added.map(\.path))
    }

    func testAPaintedStrokeIsOneUndoStep() async throws {
        let (vm, ids) = await batch()
        let id = try XCTUnwrap(ids.first)
        let spot = try XCTUnwrap(vm.addHeal(id, stroke(0.2)))
        vm.extendHeal(id, spot, [0.3, 0.5])
        vm.extendHeal(id, spot, [0.4, 0.5])
        XCTAssertEqual(vm.photo(id)?.healSpots.first?.path, [0.3, 0.5, 0.4, 0.5])
        vm.undo(id)
        XCTAssertEqual(vm.photo(id)?.healSpots, [])
        vm.redo(id)
        XCTAssertEqual(vm.photo(id)?.healSpots.first?.path.count, 4)
        vm.updateHeal(id, spot, force: true) { $0.mode = .clone }
        XCTAssertEqual(vm.photo(id)?.healSpots.first?.mode, .clone)
        vm.removeHeal(id, spot)
        XCTAssertEqual(vm.photo(id)?.healSpots, [])
        vm.undo(id)
        XCTAssertEqual(vm.photo(id)?.healSpots.first?.mode, .clone)
        vm.clearHeal(id)
        XCTAssertEqual(vm.photo(id)?.healSpots, [])
    }

    func testAStrokeThatBecameAPinchLeavesNothingToUndo() async throws {
        let (vm, ids) = await batch()
        let id = try XCTUnwrap(ids.first)
        let spot = try XCTUnwrap(vm.addHeal(id, stroke(0.2)))
        vm.cancelHeal(id, spot)
        XCTAssertEqual(vm.photo(id)?.healSpots, [])
        XCTAssertFalse(vm.canUndo(id))
        XCTAssertFalse(vm.canRedo(id))
    }

    func testStrokesStopAtTheLimit() async throws {
        let (vm, ids) = await batch()
        let id = try XCTUnwrap(ids.first)
        for _ in 0..<HealSpots.maxSpots { XCTAssertNotNil(vm.addHeal(id, stroke(0.2))) }
        XCTAssertNil(vm.addHeal(id, stroke(0.3)))
        XCTAssertEqual(vm.photo(id)?.healSpots.count, HealSpots.maxSpots)
    }

    func testStrokesOfAPhotoWithRawBoyEditsAreInTheEdits() async throws {
        let (vm, ids) = await batch()
        let id = try XCTUnwrap(ids.first)
        _ = vm.addHeal(id, stroke(0.2))
        var edits = DevelopParams()
        edits.healSpots = [stroke(0.6)]
        XCTAssertTrue(vm.receiveEdits(URL(fileURLWithPath: id), edits))
        XCTAssertEqual(vm.photo(id)?.healSpots, [], "Pro's edits hold every stroke the photo has")
        _ = vm.addHeal(id, stroke(0.7))
        XCTAssertEqual(vm.photo(id)?.edits?.healSpots.map(\.x), [0.6, 0.7])
        XCTAssertEqual(vm.photo(id)?.healSpots, [])
    }

    func testStrokesKeepAPhotoFromCountingAsUnedited() {
        var photo = AutoPhoto(url: URL(fileURLWithPath: "/a.jpg"), name: "a.jpg")
        photo.plain = true
        photo.look = Looks.natural
        photo.mode = .looks
        XCTAssertTrue(photo.isUnedited)
        photo.healSpots = [stroke(0.2)]
        XCTAssertFalse(photo.isUnedited)
        XCTAssertEqual(photo.saved.healSpots.count, 1)
    }
}
