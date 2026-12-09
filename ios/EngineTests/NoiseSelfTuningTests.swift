import XCTest
@testable import RawBoyEngine

/** Camera's self-tuned noise scale for untested iPhones (`Camera/capture/NoiseSelfTuning.swift`, pure). */
final class NoiseSelfTuningTests: XCTestCase {
    /** Colour noise std whose measured colour denoise at exposure 0 is [value] (2600 x std x 2^(0.7 / 2)). */
    private func chroma(for value: Float) -> Float { value / (2600 * exp2f(0.35)) }

    func testTheTableInvertsWhereItSlopes() {
        XCTAssertEqual(NoiseSelfTuning.tableIso(for: 20)!, 1600, accuracy: 1600 * 0.05)
        XCTAssertEqual(NoiseSelfTuning.tableIso(for: 45)!, 6400, accuracy: 6400 * 0.05)
        // Flat parts say nothing about the ISO.
        XCTAssertNil(NoiseSelfTuning.tableIso(for: 0))
        XCTAssertNil(NoiseSelfTuning.tableIso(for: 65))
    }

    func testAShotEstimatesHowManyTimesNoisierItsIsoIs() {
        // Noise the table puts at ISO 1600, shot at ISO 400: 4x (the hand-set back-camera guess).
        let e = NoiseSelfTuning.estimate(NoiseLevel(luma: 0.01, chroma: chroma(for: 20)), iso: 400)!
        XCTAssertEqual(e, 4, accuracy: 0.2)
        // Noisier: ISO 6400's noise at ISO 400 is 16x.
        XCTAssertEqual(NoiseSelfTuning.estimate(NoiseLevel(luma: 0.02, chroma: chroma(for: 45)), iso: 400)!, 16, accuracy: 0.8)
        XCTAssertNil(NoiseSelfTuning.estimate(.none, iso: 400))
        XCTAssertNil(NoiseSelfTuning.estimate(NoiseLevel(luma: 0.01, chroma: chroma(for: 20)), iso: 0))
        // Clean daylight (below the table's first step): no estimate.
        XCTAssertNil(NoiseSelfTuning.estimate(NoiseLevel(luma: 0.001, chroma: chroma(for: 1)), iso: 50))
    }

    func testTheScaleMovesInStopsAndSettles() {
        // First shot: halfway (in stops) from the default 4 to 16 = 8.
        var e = NoiseSelfTuning.update(nil, estimate: 16, defaultScale: 4)
        XCTAssertEqual(e.scale, 8, accuracy: 0.01)
        XCTAssertEqual(e.shots, 1)
        // A third of the way from 8 to 16 next, then never less than a fifth.
        e = NoiseSelfTuning.update(e, estimate: 16, defaultScale: 4)
        XCTAssertEqual(log2f(e.scale), 3 + 1.0 / 3, accuracy: 0.01)
        for _ in 0..<40 { e = NoiseSelfTuning.update(e, estimate: 16, defaultScale: 4) }
        XCTAssertEqual(e.scale, 16, accuracy: 0.1)
        // One odd scene moves it by a fifth only.
        let odd = NoiseSelfTuning.update(e, estimate: 1, defaultScale: 4)
        XCTAssertEqual(log2f(odd.scale), 4 * 0.8, accuracy: 0.05)
    }

    func testTheOwnersPhoneAndProRawKeepTheDefaults() {
        XCTAssertFalse(NoiseSelfTuning.applies(model: "iPhone18,2", proRaw: false))
        XCTAssertFalse(NoiseSelfTuning.applies(model: "iPhone12,1", proRaw: true))
        XCTAssertTrue(NoiseSelfTuning.applies(model: "iPhone12,1", proRaw: false))
        XCTAssertEqual(NoiseSelfTuning.scale(lensKey: "PW", front: false, model: "iPhone12,1", proRaw: true), 4)
        XCTAssertEqual(NoiseSelfTuning.scale(lensKey: "FW", front: true, model: "iPhone18,2", proRaw: false), 8)
    }

    func testAFittedPhoneStartsFromItsZipAndKeepsLearning() {
        // iPhone 11 Pro (iPhone12,3): W and T fitted from its tuning zip; the selfie camera wasn't in it.
        XCTAssertEqual(NoiseSelfTuning.seed(lensKey: "W", front: false, model: "iPhone12,3"), .init(scale: 16, shots: 8))
        XCTAssertEqual(NoiseSelfTuning.seed(lensKey: "T", front: false, model: "iPhone12,3").scale, 24)
        XCTAssertEqual(NoiseSelfTuning.seed(lensKey: "FW", front: true, model: "iPhone12,3"), .init(scale: 8, shots: 0))
        XCTAssertEqual(NoiseSelfTuning.seed(lensKey: "W", front: false, model: "iPhone12,1"), .init(scale: 4, shots: 0))
        XCTAssertTrue(NoiseSelfTuning.applies(model: "iPhone12,3", proRaw: false))
        // A shot moves a seeded lens by a fifth (it counts as 8 shots already), not halfway.
        let seed = NoiseSelfTuning.seed(lensKey: "W", front: false, model: "iPhone12,3")
        let e = NoiseSelfTuning.update(nil, estimate: 32, start: seed)
        XCTAssertEqual(log2f(e.scale), 4 * 0.8 + 5 * 0.2, accuracy: 0.01)
        XCTAssertEqual(e.shots, 9)
    }

    func testLumaScaleIsTheLearnedOneOnlyWhereAZipFittedIt() {
        // An untuned lens (iPhone 17) keeps the default however high it learned: a clean low-ISO shot reads 32x.
        XCTAssertEqual(NoiseSelfTuning.lumaScale(lensKey: "W", front: false, model: "iPhone18,3", proRaw: false, learned: 20), 4)
        XCTAssertEqual(NoiseSelfTuning.lumaScale(lensKey: "FW", front: true, model: "iPhone18,3", proRaw: false, learned: 20), 8)
        // The fitted iPhone 11 Pro lenses, ProRAW and the owner's phone: as before.
        XCTAssertEqual(NoiseSelfTuning.lumaScale(lensKey: "W", front: false, model: "iPhone12,3", proRaw: false, learned: 18), 18)
        XCTAssertEqual(NoiseSelfTuning.lumaScale(lensKey: "PW", front: false, model: "iPhone18,3", proRaw: true, learned: 4), 4)
        XCTAssertEqual(NoiseSelfTuning.lumaScale(lensKey: "W", front: false, model: "iPhone18,2", proRaw: false, learned: 4), 4)
    }

    func testLumaDenoiseFollowsTheMeasuredNoiseWhereTheTableIsLow() {
        // IMG_2239.DNG (iPhone 17, ISO 640): luma 0.0147 measures 10 at exposure 0; the table at 640 x 4 gives 0.
        let noise = NoiseLevel(luma: 0.0147, chroma: 0.022)
        XCTAssertEqual(NoiseSelfTuning.lumaDenoise(table: 0, noise: noise, exposure: 0), 10, accuracy: 1)
        // A noisy shot keeps what the table gives; an unmeasured one is the table.
        XCTAssertEqual(NoiseSelfTuning.lumaDenoise(table: 60, noise: noise, exposure: 0), 60)
        XCTAssertEqual(NoiseSelfTuning.lumaDenoise(table: 20, noise: .none, exposure: 0), 20)
    }
}
