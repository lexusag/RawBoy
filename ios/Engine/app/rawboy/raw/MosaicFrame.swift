import Foundation
import Metal
import RawBoyNative

/**
 * A plain Bayer DNG, lossless or one RawBoy Camera compressed (`DngPreview.rewrite(compress:)`), as the sensor's own samples
 * and everything needed to develop them on the GPU (FrameDeveloper), where the full decode would demosaic on the CPU. `image` has the size, lens, white and metadata but no picture: nothing that reads pixels may be
 * called on it.
 */
final class MosaicFrame {
    let image: RawImage
    let info: RBMosaic
    /** Lens shading, info.pointsV x info.pointsH x 3. */
    let gains: [Float]
    /** The file's whole sample plane, stride samples a row; the visible area starts at info.left, info.top. */
    let samples: MTLBuffer
    let stride: Int
    let rows: Int
    private let buffers: MetalPool
    /** The noise's variance is scale * x + offset, x: a sample as a fraction of the range between black and white. */
    let noise: (scale: Float, offset: Float)

    /** Nil for whatever isn't such a file. */
    init?(_ data: Data, exactBlack: Bool, blackPedestal: Float, buffers: MetalPool, priority: QualityOfService = .userInitiated) {
        var info = RBMosaic(), stage = RBDngStage1()
        /** Where the samples go: a buffer as large as they turn out to be. */
        final class Place {
            let buffers: MetalPool
            var buffer: MTLBuffer?
            init(_ buffers: MetalPool) { self.buffers = buffers }
        }
        let place = Place(buffers)
        // A compressed frame is read by the DNG SDK's JPEG XL decoder, which needs more stack than a queue's thread has.
        let handle: OpaquePointer? = RawImage.onLargeStack(priority: priority) { () -> OpaquePointer? in data.withUnsafeBytes { raw -> OpaquePointer? in
            guard let bytes = raw.bindMemory(to: UInt8.self).baseAddress,
                  let handle = rb_open_mosaic(bytes, raw.count, exactBlack, blackPedestal, &info, nil, 0) else { return nil }
            let read = rb_dng_extract_stage1_into(bytes, raw.count, &stage, { context, w, h in
                let place = Unmanaged<Place>.fromOpaque(context!).takeUnretainedValue()
                place.buffer = place.buffers.buffer(Int(w) * Int(h) * 2)
                return place.buffer?.contents().assumingMemoryBound(to: UInt16.self)
            }, Unmanaged.passUnretained(place).toOpaque(), nil, 0)
            guard read == 0 else {
                rb_close(handle)
                return nil
            }
            return handle
        } }
        let gains = info.gains.map { Array(UnsafeBufferPointer(start: $0, count: Int(info.pointsV * info.pointsH) * 3)) } ?? []
        rb_free_floats(info.gains)
        info.gains = nil
        guard let handle, let pixels = place.buffer else { return nil }
        guard info.left + info.width <= stage.width, info.top + info.height <= stage.height, !gains.isEmpty else {
            buffers.recycle(pixels)
            rb_close(handle)
            return nil
        }
        rb_mosaic_find_clip(handle, &info, pixels.contents().assumingMemoryBound(to: UInt16.self), stage.width)
        image = RawImage.withoutPicture(handle)
        self.info = info
        self.gains = gains
        samples = pixels
        self.buffers = buffers
        stride = Int(stage.width)
        rows = Int(stage.height)
        noise = (stage.noiseScale, stage.noiseOffset)
    }

    deinit { buffers.recycle(samples) }
}
