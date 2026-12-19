import CoreMedia
import CoreVideo
import Foundation

/**
 * Where the developed video frame is written while a video records: a pool of 10-bit bi-planar YUV (`x420`, when
 * [tenBit]) or 8-bit BGRA pixel buffers of the file's coded size, filled directly by the renderer on the GPU and
 * handed to [onFrame] with the camera frame's own presentation time. Port of the role of Android's `VideoSink`; the
 * encoder (`AVAssetWriter`) lives in the Camera app.
 */
public final class VideoSink: @unchecked Sendable {
    public let width: Int
    public let height: Int
    /** Clockwise quarter turns applied to the upright portrait develop frame into this sink's buffers (0..3). */
    public let turns: Int
    /** Flip each frame left to right (after the turn is chosen, in upright coordinates) as it is written. */
    public let mirror: Bool
    /** True when the pool allocates 10-bit 4:2:0 video-range YUV (`x420`) buffers for HEVC Main10, false for 32BGRA. */
    public let tenBit: Bool
    /** The CoreVideo pixel format of buffers allocated by this sink. */
    public var pixelFormat: OSType {
        tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
    }
    /** A developed frame, from a Metal completion thread: append it and let go quickly. */
    public var onFrame: ((CVPixelBuffer, CMTime) -> Void)? {
        get { lock.withLock { onFrameValue } }
        set { lock.withLock { onFrameValue = newValue } }
    }
    private var onFrameValue: ((CVPixelBuffer, CMTime) -> Void)?
    private var pool: CVPixelBufferPool?
    private let lock = NSLock()
    private var sentValue = 0
    private var droppedValue = 0

    /** Frames handed to [onFrame] so far. */
    public var framesSent: Int { lock.withLock { sentValue } }
    /** Frames the renderer skipped because every buffer was still in use (the encoder or the GPU was behind). */
    public var framesDropped: Int { lock.withLock { droppedValue } }

    public init(width: Int, height: Int, turns: Int = 0, tenBit: Bool = false, mirror: Bool = false) {
        self.width = width
        self.height = height
        self.turns = ((turns % 4) + 4) % 4
        self.tenBit = tenBit
        self.mirror = mirror
        let fmt: OSType = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: fmt,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        let poolAttributes: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 6]
        CVPixelBufferPoolCreate(nil, poolAttributes as CFDictionary, attributes as CFDictionary, &pool)
    }

    /** A free buffer, tagged with the colour space the file declares (BT.709), or nil while all are in use. */
    func makeBuffer() -> CVPixelBuffer? {
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        let aux: [String: Any] = [kCVPixelBufferPoolAllocationThresholdKey as String: 12]
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, aux as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            lock.withLock { droppedValue += 1 }
            return nil
        }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return buffer
    }

    func deliver(_ buffer: CVPixelBuffer, _ time: CMTime) {
        // Read under the lock (the recorder sets and clears it from another thread), call outside it.
        let handler = lock.withLock { () -> ((CVPixelBuffer, CMTime) -> Void)? in
            sentValue += 1
            return onFrameValue
        }
        handler?(buffer, time)
    }
}
