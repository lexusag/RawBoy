import CoreGraphics
import Foundation

/** Where the camera screen's picture and side columns lie (design page 20). Pure, so the mock's numbers are tested. */
enum CameraGeometry {
    /** The narrow column, on the Dynamic Island's side: flash, RAW, film, Settings. */
    static let sideColumn: CGFloat = 62
    static let shutterColumnWidths: ClosedRange<CGFloat> = 96...112

    struct Landscape: Equatable {
        /** The picture, as high as the screen. */
        var picture: CGRect
        /** The part of it the controls over the picture use: clear of both columns. */
        var overlay: CGRect
        var side: CGRect
        var shutter: CGRect
    }

    /**
     `size` is the whole screen, sideways; `aspect` is the picture's upright width over height. The shutter column takes
     what a 16:9 picture leaves, whatever the picture is now, so no button moves between photo and video. A screen too
     narrow for the picture between the columns lets them lie over it. `mirrored`: the island is on the right, and the
     columns change sides with it, so the shutter is never under it.
     */
    static func landscape(size: CGSize, aspect: CGFloat, mirrored: Bool) -> Landscape {
        let w = size.width, h = size.height
        let shutter = min(max(w - sideColumn - h * 16 / 9, shutterColumnWidths.lowerBound), shutterColumnWidths.upperBound)
        let left = mirrored ? shutter : sideColumn
        let right = mirrored ? sideColumn : shutter
        var width = h / aspect, height = h
        if width > w {
            width = w
            height = w * aspect
        }
        let x = min(max(left + (w - left - right - width) / 2, 0), w - width)
        let picture = CGRect(x: x, y: (h - height) / 2, width: width, height: height)
        let from = max(picture.minX, left), to = min(picture.maxX, w - right)
        let leftColumn = CGRect(x: 0, y: 0, width: left, height: h)
        let rightColumn = CGRect(x: w - right, y: 0, width: right, height: h)
        return Landscape(picture: picture,
                         overlay: CGRect(x: from, y: picture.minY, width: max(to - from, 0), height: height),
                         side: mirrored ? rightColumn : leftColumn, shutter: mirrored ? leftColumn : rightColumn)
    }

    /**
     A picture taller than the upright viewfinder zone (video's 9:16): at full width from under the bar, on under the
     buttons. Where the screen is too short below the bar (iPhone SE) it starts higher, and only a screen shorter than
     the frame narrows it. `size` is the safe area, which the result is relative to.
     */
    static func tallPicture(size: CGSize, barHeight: CGFloat, aspect: CGFloat, safeTop: CGFloat,
                            safeBottom: CGFloat) -> CGRect {
        let height = min(size.width / aspect, size.height + safeTop + safeBottom)
        let width = height * aspect
        let y = min(barHeight, size.height + safeBottom - height)
        return CGRect(x: (size.width - width) / 2, y: y, width: width, height: height)
    }
}

/** Two quick taps on one spot track the subject there. */
enum FocusTap {
    static let doubleSeconds: TimeInterval = 0.35

    /** Whether a tap [sinceLast] seconds after the one at [last] (points) is its second half. */
    static func isSecond(sinceLast: TimeInterval, last: CGPoint, tap: CGPoint, radius: CGFloat) -> Bool {
        sinceLast <= doubleSeconds && hypot(tap.x - last.x, tap.y - last.y) <= radius
    }
}
