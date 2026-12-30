import RawBoyEngine
import SwiftUI

/** Where the white balance's dropper is held. View pixels and pixels of the photo as it is cut. */
struct LoupeSpot {
    let finger: (Float, Float)
    let at: (Float, Float)
    let photo: (width: Int, height: Int)
    /** View pixels per pixel of the photo in the loupe. */
    let scale: Float

    /** Half the side of the square whose average is taken: about 5 pt of the whole photo on a phone. */
    var half: Float { ColorPick.share * Float(min(photo.width, photo.height)) }

    /** That square as fractions of the photo. */
    var sample: CropRect {
        let w = Float(photo.width), h = Float(photo.height)
        return CropRect(max(at.0 - half, 0) / w, max(at.1 - half, 0) / h, min(at.0 + half, w) / w, min(at.1 + half, h) / h)
    }

    /** The middle of the piece drawn for a loupe [side] view pixels wide: it stops at the photo's edges. */
    func center(_ side: Int) -> (Float, Float) {
        ZoomMath.clampCenter(cx: at.0, cy: at.1, viewW: side, viewH: side, imgW: photo.width, imgH: photo.height, scale: scale)
    }

    /** The middle of a loupe of [size] in a view of [room], points: over the finger, or beside it where there is no room above. */
    static func place(_ finger: CGPoint, in room: CGSize, size: CGFloat) -> CGPoint {
        let half = size / 2, above = finger.y - half - 36
        func within(_ x: CGFloat, _ length: CGFloat) -> CGFloat { min(max(x, half), max(length - half, half)) }
        if above >= half { return CGPoint(x: within(finger.x, room.width), y: above) }
        let aside = half + 36
        return CGPoint(x: finger.x > room.width / 2 ? finger.x - aside : finger.x + aside, y: within(finger.y, room.height))
    }
}

/**
 * The dropper's loupe: the photo under the finger, four times as large, with the square that is measured. It draws the photo's own
 * develop, so it shows the white as it changes. Made when the dropper is switched on, or the first touch would wait for its textures.
 */
struct WhiteLoupe: View {
    let image: PreviewImage
    let shader: ShaderParams?
    let spot: LoupeSpot?
    /** View pixels per point. */
    let unit: CGFloat
    /** The colour's dropper: a wide ring in the colour that will be taken. */
    var ring: Color?

    private static let size: CGFloat = 112
    private static let patch: CGFloat = 104

    /** From the middle of the drawn piece to the place under the finger, points. */
    private func shift(_ center: (Float, Float)) -> CGSize {
        guard let spot else { return .zero }
        let dx: Float = (center.0 - spot.at.0) * spot.scale, dy: Float = (center.1 - spot.at.1) * spot.scale
        return CGSize(width: CGFloat(dx) / unit, height: CGFloat(dy) / unit)
    }

    var body: some View {
        GeometryReader { geo in
            let side = Int(Self.patch * unit)
            let center = spot?.center(side) ?? (0, 0)
            ZStack {
                Circle().fill(.black)
                DevelopPreview(image: image, params: shader, zoomCenter: center, zoomScale: spot?.scale ?? 0.5, staged: true, backdrop: 0)
                    .frame(width: Self.patch, height: Self.patch)
                    // The drawn piece stops at the photo's edge; the place under the finger stays in the middle all the same.
                    .offset(shift(center))
                    .frame(width: Self.patch, height: Self.patch)
                    .clipShape(Circle())
                if let ring {
                    Circle().strokeBorder(ring, lineWidth: 16).padding(1.5)
                    Circle().strokeBorder(.white, lineWidth: 2).padding(17.5)
                    Circle().strokeBorder(.black, lineWidth: 1.5)
                } else {
                    Circle().strokeBorder(.white, lineWidth: 3).padding(1.5)
                }
                if let spot {
                    let box = max(CGFloat(spot.half * 2 * spot.scale) / unit, 8)
                    RoundedRectangle(cornerRadius: 4).strokeBorder(NoticeColors.lock, lineWidth: 2.5)
                        .frame(width: min(box, Self.patch * 0.6), height: min(box, Self.patch * 0.6))
                }
            }
            .frame(width: Self.size, height: Self.size)
            .clipShape(Circle())
            .position(spot.map { LoupeSpot.place(CGPoint(x: CGFloat($0.finger.0) / unit, y: CGFloat($0.finger.1) / unit), in: geo.size, size: Self.size) }
                ?? CGPoint(x: geo.size.width / 2, y: geo.size.height / 2))
            // Not quite nothing: a view that can't be seen at all isn't drawn, and has nothing ready.
            .opacity(spot == nil ? 0.01 : 1)
            .transaction { $0.animation = nil }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
