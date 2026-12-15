import Foundation
import RawBoyNative

/**
 * Re-saves a DNG through the Adobe DNG SDK (`dng_transcode.cpp`), optionally embedding an sRGB JPEG preview (in the
 * negative's native/sensor orientation, matching IFD0's Orientation tag) and/or shifting `BaselineExposure` by a delta
 * in EV. Preserves orientation and any RawBoy Camera `"RBDP"` depth trailer.
 */
public enum DngPreview {
    public struct Error: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /**
     * Rewrites [dng], optionally embedding [previewJpeg] (native/sensor orientation) and/or shifting DNG
     * `BaselineExposure` by [baselineExposureDelta] EV (quantised by the DNG SDK to 0.01 EV).
     *
     * Note: `WriteDNG` re-encodes stage-1 raw data and drops any previously embedded previews unless [previewJpeg]
     * is supplied in the same call. Callers shifting `BaselineExposure` should pass the freshly rendered preview in
     * the same rewrite so the embedded preview is preserved and matches the new brightness.
     *
     * Returns `nil` when unchanged or when built without the Adobe DNG SDK (callers keep the original DNG).
     */
    public static func rewrite(
        dng: Data,
        previewJpeg: Data? = nil,
        baselineExposureDelta: Float = 0
    ) throws -> Data? {
        let hasPreview = previewJpeg.map { !$0.isEmpty } ?? false
        let hasBaseline = baselineExposureDelta.isFinite && baselineExposureDelta != 0
        guard !dng.isEmpty, hasPreview || hasBaseline else { return nil }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outSize: Int = 0
        var errBuf = [CChar](repeating: 0, count: 256)
        let rc: Int32 = dng.withUnsafeBytes { dngRaw in
            let dngPtr = dngRaw.bindMemory(to: UInt8.self).baseAddress
            if let previewJpeg, !previewJpeg.isEmpty {
                return previewJpeg.withUnsafeBytes { jpgRaw in
                    rb_dng_rewrite(
                        dngPtr, dng.count,
                        jpgRaw.bindMemory(to: UInt8.self).baseAddress, previewJpeg.count,
                        baselineExposureDelta,
                        &outPtr, &outSize, &errBuf, errBuf.count
                    )
                }
            }
            return rb_dng_rewrite(
                dngPtr, dng.count,
                nil, 0,
                baselineExposureDelta,
                &outPtr, &outSize, &errBuf, errBuf.count
            )
        }
        if rc == 1 || rc == 2 { return nil }
        if rc != 0 {
            let msg = String(cString: errBuf)
            throw Error(message: msg.isEmpty ? "DNG rewrite failed" : msg)
        }
        guard let ptr = outPtr, outSize > 0 else { return nil }
        defer { rb_dng_free(ptr) }
        return Data(bytes: ptr, count: outSize)
    }

    /**
     * Embeds [previewJpeg] as the primary DNG preview inside [dng] and returns the rewritten DNG bytes.
     * Returns `nil` when unchanged or when built without the Adobe DNG SDK (callers keep the original DNG).
     */
    public static func embed(_ previewJpeg: Data, in dng: Data) throws -> Data? {
        guard !previewJpeg.isEmpty else { return nil }
        return try rewrite(dng: dng, previewJpeg: previewJpeg, baselineExposureDelta: 0)
    }
}
