import Foundation
import XCTest
@testable import RawBoyEngine

/**
 * Verifies `DngPreview.rewrite` (`rb_dng_rewrite` -> `dng_transcode.cpp` `rewriteDng`):
 * - Shifts DNG `BaselineExposure` by `+1.0` and `+2.0` EV without requiring a preview JPEG or lossy JXL,
 * - Scales decoded linear pixels accordingly while keeping pixel data valid,
 * - Preserves IFD0 `Orientation` and any appended RawBoy Camera `"RBDP"` depth map trailer,
 * - Returns `nil` when no modification is requested (backlog T1.1).
 */
final class DngRewriteTests: XCTestCase {
    private static let rawDir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".raw")

    func testNoOpRewriteReturnsNil() throws {
        let pixels = [UInt16](repeating: 16384, count: 16 * 16 * 3)
        let dng = SyntheticLinearDng.build(width: 16, height: 16, pixels: pixels)
        XCTAssertNil(try DngPreview.rewrite(dng: dng, previewJpeg: nil, baselineExposureDelta: 0))
        XCTAssertNil(try DngPreview.rewrite(dng: dng, previewJpeg: Data(), baselineExposureDelta: 0))
    }

    func testBaselineExposureDeltaPlus1AndPlus2() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let width = 32
        let height = 24
        let rawVal = UInt16((0.125 * 65535).rounded())
        let pixels = [UInt16](repeating: rawVal, count: width * height * 3)
        let initialEv: Float = 0.25
        let original = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: initialEv)

        let origImg = try RawImage.open(data: original)
        defer { origImg.close() }
        XCTAssertEqual(origImg.baselineExposure, initialEv, accuracy: 1e-3)
        var origPx = [UInt16](repeating: 0, count: 3)
        XCTAssertTrue(origPx.withUnsafeMutableBufferPointer {
            origImg.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!)
        })
        let origMean = origPx.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3

        for delta: Float in [1.0, 2.0] {
            let rewritten = try XCTUnwrap(
                DngPreview.rewrite(dng: original, previewJpeg: nil, baselineExposureDelta: delta),
                "rewrite should return patched DNG for +\(delta) EV"
            )
            let img = try RawImage.open(data: rewritten)
            defer { img.close() }

            XCTAssertFalse(img.displayReferred)
            XCTAssertEqual(img.width, width)
            XCTAssertEqual(img.height, height)
            XCTAssertEqual(img.baselineExposure, initialEv + delta, accuracy: 1e-3, "BaselineExposure +\(delta) EV")

            var px = [UInt16](repeating: 0, count: 3)
            XCTAssertTrue(px.withUnsafeMutableBufferPointer {
                img.copyTile(x: width / 2, y: height / 2, w: 1, h: 1, out: $0.baseAddress!)
            })
            let gotMean = px.map { Float(Float16(bitPattern: $0)) }.reduce(0, +) / 3
            let expectedMean = origMean * exp2f(delta)
            XCTAssertTrue(gotMean.isFinite && gotMean > 0)
            XCTAssertEqual(gotMean, expectedMean, accuracy: max(0.01, expectedMean * 0.03), "pixel scale at +\(delta) EV")
        }
        // Adobe DNG SDK's dng_negative::SetBaselineExposure quantises to 0.01 EV (Set_real64(ev, 100)).
        let nonHundredth = SyntheticLinearDng.build(width: width, height: height, pixels: pixels, baselineExposure: 0.6923)
        let rounded = try XCTUnwrap(DngPreview.rewrite(dng: nonHundredth, previewJpeg: nil, baselineExposureDelta: 1.0))
        let roundedImg = try RawImage.open(data: rounded)
        defer { roundedImg.close() }
        XCTAssertEqual(roundedImg.baselineExposure, 1.6923, accuracy: 0.006, "0.01 EV DNG SDK quantisation")
    }

    func testPreservesOrientationAndDepthTrailer() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")

        let sensorW = 32
        let sensorH = 24
        let pixels = [UInt16](repeating: 12000, count: sensorW * sensorH * 3)
        let baseDng = SyntheticLinearDng.build(
            width: sensorW, height: sensorH, pixels: pixels, baselineExposure: 0, orientation: 6
        )
        let withDepth = SyntheticLinearDng.appendingDepthTrailer(to: baseDng, width: 8, height: 6, focusDepth: 0.4)

        let rewritten = try XCTUnwrap(
            DngPreview.rewrite(dng: withDepth, previewJpeg: nil, baselineExposureDelta: 1.5)
        )
        let img = try RawImage.open(data: rewritten)
        defer { img.close() }

        XCTAssertEqual(img.baselineExposure, 1.5, accuracy: 1e-3)
        XCTAssertEqual(img.lens.orientation, 6, "IFD0 Orientation must survive DNG rewrite")
        XCTAssertEqual(img.width, sensorH, "Orientation 6 swaps width and height")
        XCTAssertEqual(img.height, sensorW)

        let depth = try XCTUnwrap(img.depth, "RBDP depth trailer must be preserved")
        XCTAssertEqual(depth.width, 8)
        XCTAssertEqual(depth.height, 6)
        XCTAssertTrue(depth.hardware)
        XCTAssertTrue(depth.subjectDetected)
        XCTAssertEqual(depth.focusDepth, 0.4, accuracy: 1e-3)
    }

    func testRewritesRealFixtureDngIfPresent() throws {
        try XCTSkipUnless(RawImage.hasDngSdk, "built without Adobe DNG SDK")
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.rawDir, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension.lowercased() == "dng" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        guard let fixture = files.first else {
            throw XCTSkip("no .dng fixtures in \(Self.rawDir.path)")
        }
        let original = try Data(contentsOf: fixture)
        let origImg = try RawImage.open(data: original)
        let origEv = origImg.baselineExposure.isFinite ? origImg.baselineExposure : 0
        let origOrientation = origImg.lens.orientation
        let origW = origImg.width
        let origH = origImg.height
        origImg.close()

        for delta: Float in [1.0, 2.0] {
            let rewritten = try XCTUnwrap(DngPreview.rewrite(dng: original, previewJpeg: nil, baselineExposureDelta: delta))
            let img = try RawImage.open(data: rewritten)
            defer { img.close() }
            XCTAssertEqual(img.width, origW)
            XCTAssertEqual(img.height, origH)
            XCTAssertEqual(img.lens.orientation, origOrientation)
            // DNG SDK stores BaselineExposure quantised to 0.01 EV (max rounding error 0.005 EV).
            XCTAssertEqual(img.baselineExposure, origEv + delta, accuracy: 0.006, "\(fixture.lastPathComponent) +\(delta) EV")
        }
    }
}
