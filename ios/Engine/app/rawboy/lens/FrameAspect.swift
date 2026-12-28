import Foundation

/// The shape RawBoy Camera crops its developed photo to (the DNG stays the whole sensor). Port of `FrameAspect.kt`:
/// `ratio` is the long side over the short side, so a choice keeps the photo's own orientation (16:9 held upright is
/// 9:16). `.full` is the sensor's own shape (no crop). Raw values are stored in the settings: never rename one.
public enum FrameAspect: String, CaseIterable, Sendable {
    case full = "full"
    case square = "1:1"
    case fourFive = "4:5"
    case threeTwo = "3:2"
    case sixteenNine = "16:9"
    case cinema = "2.39:1"
    case xpan = "65:24"

    public var label: String { self == .full ? "Full" : rawValue }

    /// The shapes as the manual panel offers them: the everyday ones first.
    public static let panelOrder: [FrameAspect] = [.full, .square, .sixteenNine, .threeTwo, .fourFive, .cinema, .xpan]

    /// The panel names the whole frame by its shape: every iPhone sensor is 4:3.
    public var panelLabel: String { self == .full ? "4:3" : rawValue }

    /// Long side over short side; 0 for `.full`.
    public var ratio: Float {
        switch self {
        case .full: return 0
        case .square: return 1
        case .fourFive: return 5.0 / 4.0
        case .threeTwo: return 3.0 / 2.0
        case .sixteenNine: return 16.0 / 9.0
        case .cinema: return 2.39
        case .xpan: return 65.0 / 24.0
        }
    }

    /// Width over height of the frame after the crop, on a frame `frameAspect` (width over height); `.full` gives it back.
    public static func shown(_ aspect: FrameAspect, frameAspect: Float) -> Float {
        guard aspect != .full, frameAspect > 0 else { return frameAspect }
        return frameAspect >= 1 ? aspect.ratio : 1 / aspect.ratio
    }

    /// The largest centred rectangle of `aspect` in a frame `width` x `height`: what the photo keeps of the viewfinder.
    /// The shade and the grid both use it, whichever way the frame is turned.
    public static func shownRect(_ aspect: FrameAspect, width: Double, height: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        guard aspect != .full, width > 0, height > 0 else { return (0, 0, width, height) }
        let target = Double(shown(aspect, frameAspect: Float(width / height)))
        let w = min(width, height * target), h = min(height, width / target)
        return ((width - w) / 2, (height - h) / 2, w, h)
    }

    /// The shape a crop was made with, by its size: `keptWidth` x `keptHeight` are fractions of a frame `width` x `height`,
    /// wherever in it the crop was moved to. nil for a crop of any other size.
    public static func of(keptWidth: Float, keptHeight: Float, width: Int, height: Int) -> FrameAspect? {
        guard width > 0, height > 0 else { return nil }
        return allCases.first {
            let c = cropRect($0, width: width, height: height)
            return abs(c.right - c.left - keptWidth) < 0.004 && abs(c.bottom - c.top - keptHeight) < 0.004
        }
    }

    /// Crop edges in fractions of a `width` x `height` frame (the upright photo): the centre crop of `digitalZoom` (as
    /// `ZoomPolicy.cropRect`), then the largest centred rectangle of `aspect` inside it.
    public static func cropRect(_ aspect: FrameAspect, width: Int, height: Int, digitalZoom: Float = 1)
        -> (left: Float, top: Float, right: Float, bottom: Float) {
        let zoom = ZoomPolicy.cropRect(digitalZoom: digitalZoom)
        guard aspect != .full, width > 0, height > 0 else { return zoom }
        let frame = Float(width) / Float(height)
        let target = shown(aspect, frameAspect: frame)
        let keepW = min(1, target / frame)
        let keepH = min(1, frame / target)
        let halfW = (zoom.right - zoom.left) * keepW / 2
        let halfH = (zoom.bottom - zoom.top) * keepH / 2
        let cx = (zoom.left + zoom.right) / 2
        let cy = (zoom.top + zoom.bottom) / 2
        return (max(0, cx - halfW), max(0, cy - halfH), min(1, cx + halfW), min(1, cy + halfH))
    }
}
