import Foundation

/**
 * The motion data the phone apps keep beside a video (`.motion`, the engine's `motion/MotionFormat.kt`: gyro, frame times,
 * the lens's own shifts), and how the picture moved according to it. Nobody walking through the picture misleads it.
 */
struct VideoMotionData: Sendable {
    /** One camera frame: sensor time of its first row, exposure and first to last row, ns. */
    struct Frame: Sendable {
        var t: Int64
        var exposure: Int64
        var skew: Int64
        var ois: Int
        var focal: Double
    }

    /** What the header says of the video and the lens. */
    struct Header: Decodable, Sendable {
        struct Recording: Decodable, Sendable { var width: Int, height: Int, turns: Int }
        struct Lens: Decodable, Sendable { var facing: String?, sensorOrientation: Int?, activeArray: [Int]? }
        var recording: Recording
        var lens: Lens
    }

    var header: Header
    var gyroT: [Int64] = []
    /** Turning, rad/s round the device's axes, its drift taken out. */
    var gyro: [SIMD3<Double>] = []
    var frames: [Frame] = []
    /** Where optical stabilisation moved the picture to, in pixels of the active array. */
    var lensT: [Int64] = []
    var lens: [SIMD2<Double>] = []
    /** The frames in the video: sensor time, and time in the file (seconds). */
    var encoded: [(t: Int64, at: Double)] = []
    var zooms: [(t: Int64, zoom: Double)] = []

    /** Reads [data]; nil when it isn't a file of the version this knows. One cut short reads up to its last whole record. */
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        var at = 0
        func has(_ n: Int) -> Bool { n >= 0 && at + n <= bytes.count }
        func take<T: FixedWidthInteger>(_: T.Type) -> T {
            var v: T = 0
            for k in 0..<MemoryLayout<T>.size { v |= T(truncatingIfNeeded: UInt64(bytes[at + k]) << UInt64(8 * k)) }
            at += MemoryLayout<T>.size
            return v
        }
        func float() -> Double { Double(Float(bitPattern: take(UInt32.self))) }
        guard has(14), bytes.starts(with: Array("RBMOTION".utf8)) else { return nil }
        at = 8
        guard take(UInt16.self) == 1 else { return nil }
        let length = Int(take(UInt32.self))
        guard has(length), let h = try? JSONDecoder().decode(Header.self, from: Data(bytes[at..<(at + length)])) else { return nil }
        header = h
        at += length
        var shifts: [(t: Int64, by: SIMD2<Double>)] = []
        records: while has(1) {
            let tag = bytes[at]
            at += 1
            switch tag {
            case 1:
                guard has(32) else { break records }
                let t = take(Int64.self)
                let v = SIMD3(float(), float(), float()), drift = SIMD3(float(), float(), float())
                gyroT.append(t)
                gyro.append(drift.x.isFinite && drift.y.isFinite && drift.z.isFinite ? v - drift : v)
            case 2:
                guard has(20) else { break records }
                at += 20
            case 3:
                guard has(43) else { break records }
                let t = take(Int64.self), exposure = take(Int64.self)
                at += 8
                let skew = take(Int64.self)
                at += 8
                let ois = Int(Int8(bitPattern: take(UInt8.self))), id = Int(take(UInt16.self))
                guard has(id + 17) else { break records }
                at += id + 16
                let values = Int(take(UInt8.self))
                guard has(4 * values + 2) else { break records }
                let focal = values > 0 ? float() : 0
                at += 4 * max(0, values - 1)
                let samples = Int(take(UInt16.self))
                guard has(16 * samples) else { break records }
                for _ in 0..<samples {
                    let t = take(Int64.self)
                    shifts.append((t, SIMD2(float(), float())))
                }
                frames.append(Frame(t: t, exposure: exposure, skew: skew, ois: ois, focal: focal))
            case 4:
                guard has(16) else { break records }
                let t = take(Int64.self)
                encoded.append((t, Double(take(Int64.self)) * 1e-9))
            case 5:
                guard has(12) else { break records }
                let t = take(Int64.self)
                zooms.append((t, max(1, float())))
            default: break records
            }
        }
        frames.sort { $0.t < $1.t }
        shifts.sort { $0.t < $1.t }
        lensT = shifts.map(\.t)
        lens = shifts.map(\.by)
    }

    /** The motion data kept beside [video], when it is that video's: of its length and shape. */
    static func beside(_ video: URL, duration: Double, width: Double, height: Double) -> VideoMotionData? {
        for f in files(for: video) {
            guard let d = try? Data(contentsOf: f, options: .mappedIfSafe), let m = VideoMotionData(d) else { continue }
            if m.fits(duration: duration, width: width, height: height) { return m }
        }
        return nil
    }

    /** Where it may lie: `<name>.motion`; a converted take (`<name>-flat.mov`) has its take's, which may be called `take.motion`. */
    static func files(for video: URL) -> [URL] {
        let folder = video.deletingLastPathComponent(), name = video.deletingPathExtension().lastPathComponent
        var names = [name]
        if name.hasSuffix("-flat") {
            let base = String(name.dropLast(5))
            names.append(base)
            if base == folder.lastPathComponent { names.append("take") }
        }
        return names.map { folder.appendingPathComponent($0 + ".motion") }
    }

    /** Whether it can steady a video of this length and (upright) shape. The selfie camera's isn't used, as in the phone apps. */
    func fits(duration: Double, width: Double, height: Double) -> Bool {
        guard header.lens.facing != "front", gyroT.count > 1, frames.contains(where: { $0.focal > 0 }), encoded.count > 3,
              let a = encoded.first, let b = encoded.last, gyroT[0] <= a.t, gyroT[gyroT.count - 1] >= b.t, abs(b.at - duration) < 0.5,
              width > 0, height > 0, activeWidth > 0, header.recording.width > 0, header.recording.height > 0 else { return false }
        let shape = Double(header.recording.width) / Double(header.recording.height), other = width / height
        return min(abs(shape / other - 1), abs(1 / shape / other - 1)) < 0.02
    }

    private var activeWidth: Double {
        guard let a = header.lens.activeArray, a.count == 4 else { return 0 }
        return Double(a[2] - a[0])
    }

    /** The movement between the video's frames, which show at [times] in the file, in the picture as recorded (turned by the phone). */
    func steps(at times: [Double]) -> [VideoShakeStep] {
        guard !times.isEmpty, !encoded.isEmpty, activeWidth > 0 else { return times.map { _ in .unknown } }
        func middle<T: Comparable>(_ v: [T], _ none: T) -> T { v.isEmpty ? none : v.sorted()[v.count / 2] }
        let focal = middle(frames.map(\.focal).filter { $0 > 0 }, activeWidth * 0.75) / activeWidth
        let exposure = middle(frames.map(\.exposure).filter { $0 > 0 }, 0), skew = middle(frames.map(\.skew).filter { $0 > 0 }, 0)
        // The picture lies on the sensor's side: its quarter turns are taken back for the lens's directions.
        let turns = (((header.lens.sensorOrientation ?? 90) / 90 + header.recording.turns) % 4 + 4) % 4
        let r = header.recording, shape = turns % 2 == 0 ? Double(r.width) / Double(r.height) : Double(r.height) / Double(r.width)
        let path = turning(), shifts = lens.map { SIMD3($0.x, $0.y, 0) }
        /** When the middle row of the frame that shows at [t] was half exposed. */
        var k = 0, f = 0
        func moment(_ t: Double) -> (middle: Int64, start: Int64) {
            while k + 1 < encoded.count, abs(encoded[k + 1].at - t) <= abs(encoded[k].at - t) { k += 1 }
            let s = encoded[k].t
            while f + 1 < frames.count, frames[f + 1].t <= s { f += 1 }
            let own = frames.indices.contains(f) && frames[f].t == s ? frames[f] : nil
            return (s + (own.map { $0.exposure > 0 ? $0.exposure : exposure } ?? exposure) / 2 + (own.map { $0.skew > 0 ? $0.skew : skew } ?? skew) / 2, s)
        }
        var out = [VideoShakeStep()], z = 0
        var last = moment(times[0]).middle
        for t in times.dropFirst() {
            let now = moment(t)
            while z < zooms.count, zooms[z].t <= now.start { z += 1 }
            let zoom = z > 0 ? zooms[z - 1].zoom : 1
            let d = Self.at(gyroT, path, now.middle) - Self.at(gyroT, path, last)
            // The camera turning right moves the picture left, turning up moves it down, turning clockwise turns it back.
            var dx = -d.y * focal, dy = d.x * focal
            if !shifts.isEmpty {
                let o = Self.at(lensT, shifts, now.middle) - Self.at(lensT, shifts, last)
                dx += o.x / activeWidth
                dy += o.y / activeWidth
            }
            out.append(VideoShakeStep(dx: dx * zoom, dy: dy * zoom * shape, turn: -d.z).turned(turns))
            last = now.middle
        }
        return out
    }

    /**
     * How far the picture's camera has turned by each gyro sample, round its x (up), y (right) and z axes: small steps added
     * up, which is all a frame's step needs. A lens that was stabilised without saying how takes its share of each.
     */
    private func turning() -> [SIMD3<Double>] {
        let unread = lens.isEmpty && !frames.isEmpty && frames.map(\.ois).sorted()[frames.count / 2] == 1
        var out = [SIMD3<Double>.zero], moved = SIMD2<Double>.zero
        out.reserveCapacity(gyroT.count)
        for k in 1..<gyroT.count {
            let dt = Double(gyroT[k] - gyroT[k - 1]) * 1e-9, g = (gyro[k] + gyro[k - 1]) / 2
            var step = SIMD3(-g.y, -g.x, -g.z) * dt
            if unread {
                // The engine's OpticalModel: the lens takes up most of a small turn, and drifts back.
                let before = moved
                for a in 0..<2 { moved[a] = min(0.0115, max(-0.0115, before[a] * exp(-dt / 0.35) + 0.93 * step[a])) }
                step.x -= moved.x - before.x
                step.y -= moved.y - before.y
            }
            out.append(out[k - 1] + step)
        }
        return out
    }

    /** [values] at time [t] between their [times], held at the ends. */
    private static func at(_ times: [Int64], _ values: [SIMD3<Double>], _ t: Int64) -> SIMD3<Double> {
        guard let first = times.first, t > first else { return values.first ?? .zero }
        guard t < times[times.count - 1] else { return values[values.count - 1] }
        var lo = 0, hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        return values[lo] + (values[hi] - values[lo]) * (Double(t - times[lo]) / Double(max(1, times[hi] - times[lo])))
    }
}
