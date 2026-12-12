import CoreGraphics
import XCTest

/** The camera screen's picture and column rects (`Camera/capture/CameraGeometry.swift`) against design page 20. */
final class CameraGeometryTests: XCTestCase {
    private let proMax = CGSize(width: 956, height: 440)

    private func assertEqual(_ a: CGRect, _ b: CGRect, file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] {
            XCTAssertEqual(x, y, accuracy: 0.6, "\(a) is not \(b)", file: file, line: line)
        }
    }

    func testLandscapeVideoFillsTheSpaceBetweenTheColumns() {
        let g = CameraGeometry.landscape(size: proMax, aspect: 9.0 / 16.0, mirrored: false)
        assertEqual(g.picture, CGRect(x: 62, y: 0, width: 782, height: 440))
        assertEqual(g.overlay, g.picture)
        assertEqual(g.side, CGRect(x: 0, y: 0, width: 62, height: 440))
        assertEqual(g.shutter, CGRect(x: 844, y: 0, width: 112, height: 440))
    }

    func testLandscapePhotoIsCentredAndTheColumnsStay() {
        let video = CameraGeometry.landscape(size: proMax, aspect: 9.0 / 16.0, mirrored: false)
        let photo = CameraGeometry.landscape(size: proMax, aspect: 3.0 / 4.0, mirrored: false)
        assertEqual(photo.picture, CGRect(x: 160, y: 0, width: 587, height: 440))
        XCTAssertEqual(photo.side, video.side)
        XCTAssertEqual(photo.shutter, video.shutter)
    }

    func testIslandOnTheRightSwapsTheColumns() {
        let g = CameraGeometry.landscape(size: proMax, aspect: 9.0 / 16.0, mirrored: true)
        assertEqual(g.shutter, CGRect(x: 0, y: 0, width: 112, height: 440))
        assertEqual(g.side, CGRect(x: 894, y: 0, width: 62, height: 440))
        assertEqual(g.picture, CGRect(x: 112, y: 0, width: 782, height: 440))
    }

    func testShortScreenLetsTheColumnsLieOverVideo() {
        let size = CGSize(width: 667, height: 375)
        let video = CameraGeometry.landscape(size: size, aspect: 9.0 / 16.0, mirrored: false)
        assertEqual(video.picture, CGRect(x: 0, y: 0, width: 667, height: 375))
        assertEqual(video.shutter, CGRect(x: 571, y: 0, width: 96, height: 375))
        // What lies over the picture stays clear of them.
        assertEqual(video.overlay, CGRect(x: 62, y: 0, width: 509, height: 375))
        let photo = CameraGeometry.landscape(size: size, aspect: 3.0 / 4.0, mirrored: false)
        assertEqual(photo.picture, CGRect(x: 66.5, y: 0, width: 500, height: 375))
    }

    func testTallPictureStartsUnderTheBar() {
        let r = CameraGeometry.tallPicture(size: CGSize(width: 430, height: 839), barHeight: 44, aspect: 9.0 / 16.0,
                                           safeTop: 59, safeBottom: 34)
        assertEqual(r, CGRect(x: 0, y: 44, width: 430, height: 764))
    }

    func testTallPictureRisesUnderTheBarOnAShortScreen() {
        // iPhone SE: 9:16 at full width is the whole screen.
        let r = CameraGeometry.tallPicture(size: CGSize(width: 375, height: 647), barHeight: 44, aspect: 9.0 / 16.0,
                                           safeTop: 20, safeBottom: 0)
        assertEqual(r, CGRect(x: 0, y: -20, width: 375, height: 667))
    }
}
