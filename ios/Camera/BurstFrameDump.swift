#if DEBUG
import AVFoundation
import Foundation

/**
 * Debug builds: every frame of a Bayer burst, as it reached the merger, written to Documents/debug/burst-<time>/ for
 * replay on the Mac (reference choice, gyroscope thresholds, merge quality) without going out and shooting again:
 * `template.dng` (frame 0's DNG, which carries black/white/CFA/neutral/noise), `frame-<n>.bayer16` (the raw Bayer
 * plane, little-endian UInt16, width x height from burst.json) and `burst.json` (per frame: gain, exposure, host-clock
 * start, the gyroscope's smear estimate; per burst: the motion rate at the shutter).
 * Off with `defaults write app.rawboy.camera debug.burstDump -bool NO` (on by default in debug builds).
 * Writing goes through one serial queue and copies the plane first, so the capture never waits on the disk.
 */
final class BurstFrameDump: @unchecked Sendable {
    static let enabled = UserDefaults.standard.object(forKey: "debug.burstDump") as? Bool ?? true
    private static let lock = NSLock()
    private static var active: BurstFrameDump?

    /** Starts a dump for the burst now running; nil when switched off. */
    static func begin(motionRate: Double?) -> BurstFrameDump? {
        guard enabled else { return nil }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("debug/burst-\(stamp)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let d = BurstFrameDump(dir: dir, motionRate: motionRate)
        lock.withLock { active = d }
        return d
    }

    static var current: BurstFrameDump? { lock.withLock { active } }

    private struct FrameInfo {
        let index: Int
        let gain: Double
        let exposureSeconds: Double
        let startSeconds: Double
        let blurPx: Double?
    }

    private let dir: URL
    private let motionRate: Double?
    private let queue = DispatchQueue(label: "RawBoy-burstdump", qos: .utility)
    private let state = NSLock()
    private var frames: [FrameInfo] = []
    private var width = 0
    private var height = 0

    private init(dir: URL, motionRate: Double?) {
        self.dir = dir
        self.motionRate = motionRate
    }

    /** Copies the frame's Bayer plane (pixel buffer) and queues the write; frame 0 also writes the template DNG. */
    func add(photo: AVCapturePhoto, gain: Double, exposureSeconds: Double, blurPx: Double?) {
        let start = photo.timestamp.isValid ? photo.timestamp.seconds : 0
        let n: Int = state.withLock {
            frames.append(FrameInfo(index: frames.count, gain: gain, exposureSeconds: exposureSeconds,
                                    startSeconds: start, blurPx: blurPx))
            return frames.count - 1
        }
        var plane: Data?
        if let pb = photo.pixelBuffer {
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
            let stride = CVPixelBufferGetBytesPerRow(pb)
            if let base = CVPixelBufferGetBaseAddress(pb), stride >= w * 2 {
                var d = Data(count: w * h * 2)
                d.withUnsafeMutableBytes { out in
                    for y in 0..<h { memcpy(out.baseAddress! + y * w * 2, base + y * stride, w * 2) }
                }
                plane = d
                state.withLock { width = w; height = h }
            }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        }
        let template = n == 0 ? photo.fileDataRepresentation() : nil
        queue.async { [dir] in
            if let template { try? template.write(to: dir.appendingPathComponent("template.dng")) }
            if let plane { try? plane.write(to: dir.appendingPathComponent("frame-\(n).bayer16")) }
        }
    }

    /** Writes burst.json and releases the burst. */
    func finish(framesRequested: Int) {
        Self.lock.withLock { if Self.active === self { Self.active = nil } }
        let (infos, w, h) = state.withLock { (frames, width, height) }
        let json: [String: Any] = [
            "format": 1,
            "width": w, "height": h,
            "framesRequested": framesRequested,
            "motionRateRadPerSec": motionRate as Any? ?? NSNull(),
            "frames": infos.map { f -> [String: Any] in
                ["index": f.index, "gain": f.gain, "exposureSeconds": f.exposureSeconds,
                 "startSeconds": f.startSeconds, "blurPx": f.blurPx as Any? ?? NSNull()]
            },
        ]
        queue.async { [dir] in
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("burst.json"))
            }
        }
    }
}
#endif
