import Foundation

/**
 * How much the phone shakes right now, 0 (steady) to 1 (shaking hard), for the shutter ring's shake reference. The
 * same measure as `ShakeDetector` (rotation about its own mean, user acceleration, RMS over a short window), but a
 * level instead of a yes/no, and without its sustain time: the ring should follow the hand as it settles.
 */
struct ShakeMeter: Sendable {
    /** The window is short so the ring closes again about a third of a second after the hand steadies. */
    static let windowSeconds = 0.3
    /** RMS at which the level reaches 1: twice `ShakeDetector`'s thresholds. */
    static let gyroFull = ShakeDetector.gyroThreshold * 2
    static let accelFull = ShakeDetector.accelThreshold * 2
    /** Levels come in steps of 1/8, so the screen redraws only when the picture would change. */
    static let steps = 8.0
    private static let minSamples = 3

    private var samples: [(time: Double, rx: Double, ry: Double, rz: Double, accelSq: Double)] = []
    private(set) var level = 0.0

    mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        level = 0
    }

    /** Appends one sample (rad/s, G, seconds); the new level (a step of 1/8) when it changed, else nil. */
    mutating func update(time: Double, rx: Double, ry: Double, rz: Double, ax: Double, ay: Double, az: Double) -> Double? {
        guard [time, rx, ry, rz, ax, ay, az].allSatisfy(\.isFinite) else { return nil }
        if let last = samples.last?.time, time < last || time - last > Self.windowSeconds { reset() }
        samples.append((time, rx, ry, rz, ax * ax + ay * ay + az * az))
        samples.removeAll { $0.time < time - Self.windowSeconds }
        guard samples.count >= Self.minSamples else { return nil }

        let n = Double(samples.count)
        let mx = samples.reduce(0) { $0 + $1.rx } / n
        let my = samples.reduce(0) { $0 + $1.ry } / n
        let mz = samples.reduce(0) { $0 + $1.rz } / n
        let gyroSq = samples.reduce(0.0) {
            let dx = $1.rx - mx, dy = $1.ry - my, dz = $1.rz - mz
            return $0 + dx * dx + dy * dy + dz * dz
        } / n
        let accelSq = samples.reduce(0) { $0 + $1.accelSq } / n
        let raw = max(sqrt(gyroSq) / Self.gyroFull, sqrt(accelSq) / Self.accelFull)
        let next = (min(max(raw, 0), 1) * Self.steps).rounded() / Self.steps
        guard next != level else { return nil }
        level = next
        return next
    }

    /**
     * Where the ring's i-th arc sits (points) and how far the gap between arcs opens (degrees) at [level] and time
     * [t]. Steady: all zero, a closed circle. The offsets are sums of sines at unrelated rates, not random, so a
     * frame is the same however often it is drawn.
     */
    static func arcs(level: Double, time t: Double, radius: Double = 6) -> (offsets: [(x: Double, y: Double)], gapDegrees: Double) {
        let l = min(max(level, 0), 1)
        guard l > 0 else { return ([(0, 0), (0, 0), (0, 0)], 0) }
        let offsets = (0..<3).map { i -> (x: Double, y: Double) in
            let p = Double(i) * 2.1
            return (x: l * radius * sin(t * 23 + p) * cos(t * 7 + p),
                    y: l * radius * sin(t * 19 + p * 1.7))
        }
        return (offsets, 6 + l * 24)
    }
}
