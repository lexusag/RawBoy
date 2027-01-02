import RawBoyEngine
import XCTest

/** Unit tests for film-stock grouping, notes, look stepping/neighbors, and viewfinder swipe orientation math. */
final class StockSelectionTests: XCTestCase {
    func testFilmStocksAreGroupedByFamilyWithNotes() {
        let sections = FilmLooks.sections(FilmLooks.all)
        XCTAssertEqual(sections.map(\.group), [.natural, .colorNegative, .cinema, .slide])
        XCTAssertEqual(sections.map { $0.looks.count }, [1, 6, 2, 4])
        XCTAssertEqual(sections.reduce(0) { $0 + $1.looks.count }, FilmLooks.all.count)

        let picker = Looks.pickerSections(FilmLooks.all)
        XCTAssertEqual(picker.map(\.label), ["Natural", "Colour negative", "Cinema print", "Slide"])
        XCTAssertEqual(Looks.categoryLabel(FilmLooks.byId("vision500t")), "Cinema print")
        XCTAssertEqual(Looks.categoryLabel(FilmLooks.byId("velvia100")), "Slide")
        XCTAssertEqual(Looks.categoryLabel(Looks.natural), "Natural")

        for look in FilmLooks.all + Looks.all {
            XCTAssertFalse((look.note ?? "").isEmpty, "Missing note on \(look.id)")
        }
    }

    func testCleanLookAppliesSpatialCleanliness() {
        XCTAssertEqual(Looks.byId("clean"), Looks.clean)
        XCTAssertEqual(Looks.lutGroup("asset:luts/Clean.cube"), .color)
        XCTAssertTrue(Looks.clean.noCameraPunch)

        var rawBase = DevelopParams()
        rawBase.contrast = 15
        rawBase.saturation = 30
        rawBase.grain = 5
        rawBase.denoise = 10
        rawBase.colorDenoise = 25
        rawBase.sharpening = 15

        let full = LookApplier.apply(rawBase, look: Looks.clean, strength: 100, adjust: .none, hasFace: true)
        XCTAssertEqual(full.lut, "asset:luts/Clean.cube")
        XCTAssertEqual(full.grain, 0)
        XCTAssertEqual(full.contrast, 24)
        XCTAssertEqual(full.saturation, 52)
        XCTAssertEqual(full.lumaContrast, 14)
        XCTAssertEqual(full.shadows, 15)
        XCTAssertEqual(full.localContrast, -14)
        XCTAssertEqual(full.sharpening, 23)
        XCTAssertEqual(full.denoise, 19.6, accuracy: 1e-3)
        XCTAssertEqual(full.colorDenoise ?? -1, 89, accuracy: 1e-3)

        var displayBase = DevelopParams()
        displayBase.displaySource = true
        displayBase.grain = 5
        let display = LookApplier.apply(displayBase, look: Looks.clean, strength: 100, adjust: .none, hasFace: false)
        XCTAssertEqual(display.grain, 0)
        XCTAssertEqual(display.denoise, 0)
        XCTAssertNil(display.colorDenoise)
        XCTAssertEqual(display.sharpening, 0)
    }

    func testStepAndNeighborsWrapCleanly() {
        let list = FilmLooks.all
        XCTAssertEqual(Looks.step(list, currentId: list[0].id, delta: 1)?.id, list[1].id)
        XCTAssertEqual(Looks.step(list, currentId: list[0].id, delta: -1, wrap: true)?.id, list.last?.id)
        XCTAssertNil(Looks.step(list, currentId: list[0].id, delta: -1, wrap: false))
        XCTAssertEqual(Looks.step(list, currentId: list.last!.id, delta: 1, wrap: true)?.id, list[0].id)
        XCTAssertNil(Looks.step(list, currentId: list.last!.id, delta: 1, wrap: false))
        XCTAssertNil(Looks.step([Looks.natural], currentId: Looks.natural.id, delta: 1))
        XCTAssertNil(Looks.step(list, currentId: list[0].id, delta: 0))

        let neighbors = Looks.neighbors(list, currentId: list[0].id)
        XCTAssertEqual(neighbors.map(\.id), [list[1].id, list.last!.id])
        XCTAssertTrue(Looks.neighbors([Looks.natural], currentId: Looks.natural.id).isEmpty)
    }

    /** A pick in the tray slides the name by list order: the ends don't wrap, as a swipe does. */
    func testPickDirectionFollowsListOrder() {
        let list = FilmLooks.all
        let first = list[0].id, third = list[2].id, last = list.last!.id
        XCTAssertEqual(Looks.direction(list, from: first, to: third), 1)
        XCTAssertEqual(Looks.direction(list, from: third, to: first), -1)
        XCTAssertEqual(Looks.direction(list, from: first, to: last), 1)
        XCTAssertEqual(Looks.direction(list, from: last, to: first), -1)
        XCTAssertEqual(Looks.direction(list, from: third, to: third), 0)
        XCTAssertEqual(Looks.direction(list, from: first, to: "no-such-look"), 0)
    }

    func testSwipeStockDeltaAcrossAllTurns() {
        let threshold = 44.0
        // Portrait (turns = 0)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: -80, dy: 10, turns: 0, threshold: threshold), 1)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 80, dy: -10, turns: 0, threshold: threshold), -1)
        // 90° CW (turns = 1): screenDx = -dy
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 8, dy: 80, turns: 1, threshold: threshold), 1)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: -8, dy: -80, turns: 1, threshold: threshold), -1)
        // 180° (turns = 2): screenDx = -dx
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 80, dy: 5, turns: 2, threshold: threshold), 1)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: -80, dy: 5, turns: 2, threshold: threshold), -1)
        // 270° CW (turns = 3): screenDx = dy
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 5, dy: -80, turns: 3, threshold: threshold), 1)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 5, dy: 80, turns: 3, threshold: threshold), -1)

        // Rejected: short, vertical, diagonal
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: -30, dy: 0, turns: 0, threshold: threshold), 0)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: 0, dy: -120, turns: 0, threshold: threshold), 0)
        XCTAssertEqual(CameraOrientation.swipeStockDelta(dx: -70, dy: 60, turns: 0, threshold: threshold), 0)
    }

    func testSwipeAxisLocksAfterTheFirstPoints() {
        XCTAssertNil(ViewfinderSwipe.axis(dx: 10, dy: 10))
        XCTAssertEqual(ViewfinderSwipe.axis(dx: 2, dy: -16), .vertical)
        XCTAssertEqual(ViewfinderSwipe.axis(dx: -17, dy: 3), .horizontal)
        XCTAssertEqual(ViewfinderSwipe.axis(dx: 12, dy: 12), .horizontal)
    }

    /** Vertical is as the user sees it, however the picture is turned. */
    func testSwipeUpIsUpAtEveryTurn() {
        for (turns, dx, dy) in [(0, 0.0, -50.0), (1, -50, 0), (2, 0, 50), (3, 50, 0)] {
            let t = CameraOrientation.screenTranslation(dx: dx, dy: dy, turns: turns)
            XCTAssertEqual(t.dx, 0, "turns \(turns)")
            XCTAssertEqual(t.dy, -50, "turns \(turns)")
        }
    }

    func testSwipeStepsAndLimits() {
        let step = ViewfinderSwipe.pointsPerStep
        XCTAssertEqual(ViewfinderSwipe.steps(travel: 0), 0)
        XCTAssertEqual(ViewfinderSwipe.steps(travel: -0.4 * step), 0)
        XCTAssertEqual(ViewfinderSwipe.steps(travel: -2 * step), 2)
        XCTAssertEqual(ViewfinderSwipe.steps(travel: 3 * step), -3)
        XCTAssertEqual(ViewfinderSwipe.steps(travel: -56, pointsPerStep: 28), 2)
        XCTAssertEqual(ViewfinderSwipe.value(start: 7, steps: 5, range: -9...9), 9)
        XCTAssertEqual(ViewfinderSwipe.value(start: -7, steps: -5, range: -9...9), -9)
        XCTAssertEqual(ViewfinderSwipe.value(start: 2, steps: -5, range: -9...9), -3)
    }

    func testSwipeTicks() {
        XCTAssertEqual(ViewfinderSwipe.tick(from: 2, to: 2, detent: 0), .none)
        XCTAssertEqual(ViewfinderSwipe.tick(from: 1, to: 2, detent: 0), .light)
        XCTAssertEqual(ViewfinderSwipe.tick(from: 1, to: 0, detent: 0), .strong)
        XCTAssertEqual(ViewfinderSwipe.tick(from: 2, to: -1, detent: 0), .strong)
        XCTAssertEqual(ViewfinderSwipe.tick(from: 0, to: -1, detent: 0), .light)
        XCTAssertEqual(ViewfinderSwipe.tick(from: 0, to: 1, detent: nil), .light)
    }

    func testNearestShutterStop() {
        let stops = ManualExposure.shutterStopsNs
        for (i, stop) in stops.enumerated() { XCTAssertEqual(ViewfinderSwipe.nearestStop(stop, in: stops), i) }
        XCTAssertEqual(stops[ViewfinderSwipe.nearestStop(16_700_000, in: stops)], stops[stops.firstIndex { $0 >= 16_000_000 }!])
        XCTAssertEqual(ViewfinderSwipe.nearestStop(1, in: stops), 0)
        XCTAssertEqual(ViewfinderSwipe.nearestStop(30_000_000_000, in: stops), stops.count - 1)
    }
}
