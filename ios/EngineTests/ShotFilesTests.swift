import XCTest
@testable import RawBoyEngine

/** What a shot's develop writes (`Camera/capture/ShotFiles.swift`): a RAW+JPEG pair's photo is the JPEG-only photo. */
final class ShotFilesTests: XCTestCase {
    private func export(_ maxLongSide: Int?, format: ExportFormat = .jpeg) -> ExportSettings {
        ExportSettings(format: format, jpegQuality: 92, jpegEncoder: .jpegli, maxLongSide: maxLongSide,
                       downscaleSharpen: 0.5, dateStamp: "", monochromeImprint: false)
    }

    func testPairPhotoIsTheJpegOnlyPhoto() {
        for size in [nil, 3000, 4000] as [Int?] {
            for format in [ExportFormat.jpeg, .heic] {
                for previewOn in [false, true] {
                    for previewSide in [nil, 3000, 4000] as [Int?] {
                        let e = export(size, format: format)
                        let jpegOnly = ShotFiles.plan(export: e, keepDng: false, rawWithJpeg: false, previewOn: previewOn,
                                                      previewMaxLongSide: previewSide, previewQuality: 85)
                        let pair = ShotFiles.plan(export: e, keepDng: true, rawWithJpeg: true, previewOn: previewOn,
                                                  previewMaxLongSide: previewSide, previewQuality: 85)
                        XCTAssertEqual(jpegOnly.photo, e)
                        XCTAssertEqual(pair.photo, jpegOnly.photo, "a pair's photo must be rendered as the JPEG-only one")
                        XCTAssertEqual(jpegOnly.preview, .none, "no DNG, no embedded preview")
                    }
                }
            }
        }
    }

    func testPairPreviewComesFromThePhotoUnlessThePhotoIsSmaller() {
        let full = ShotFiles.plan(export: export(nil), keepDng: true, rawWithJpeg: true, previewOn: true,
                                  previewMaxLongSide: 3000, previewQuality: 85)
        XCTAssertEqual(full.preview, .fromPhoto)
        XCTAssertEqual(full.previewSettings?.maxLongSide, 3000)
        XCTAssertEqual(full.previewSettings?.jpegQuality, 85)
        // The photo keeps its own quality and size; only the preview's change.
        XCTAssertEqual(full.photo?.jpegQuality, 92)
        XCTAssertNil(full.photo?.maxLongSide)

        let small = ShotFiles.plan(export: export(3000), keepDng: true, rawWithJpeg: true, previewOn: true,
                                   previewMaxLongSide: 4000, previewQuality: 85)
        XCTAssertEqual(small.preview, .ownRender)
        XCTAssertEqual(small.photo?.maxLongSide, 3000)

        let fullPreview = ShotFiles.plan(export: export(3000), keepDng: true, rawWithJpeg: true, previewOn: true,
                                         previewMaxLongSide: nil, previewQuality: 85)
        XCTAssertEqual(fullPreview.preview, .ownRender)
        XCTAssertNil(fullPreview.previewSettings?.maxLongSide)

        let noPreview = ShotFiles.plan(export: export(nil), keepDng: true, rawWithJpeg: true, previewOn: false,
                                       previewMaxLongSide: nil, previewQuality: 85)
        XCTAssertEqual(noPreview.preview, .none)
        XCTAssertNil(noPreview.previewSettings)
        XCTAssertNotNil(noPreview.photo)
    }

    func testRawOnlyAndPureRawUnchanged() {
        let rawOnly = ShotFiles.plan(export: export(nil), keepDng: true, rawWithJpeg: false, previewOn: true,
                                     previewMaxLongSide: 3000, previewQuality: 85)
        XCTAssertNil(rawOnly.photo)
        XCTAssertEqual(rawOnly.preview, .ownRender)
        XCTAssertEqual(rawOnly.previewSettings?.maxLongSide, 3000)

        let pure = ShotFiles.plan(export: export(nil), keepDng: true, rawWithJpeg: false, previewOn: false,
                                  previewMaxLongSide: nil, previewQuality: 85)
        XCTAssertNil(pure.photo)
        XCTAssertEqual(pure.preview, .none)
    }
}
