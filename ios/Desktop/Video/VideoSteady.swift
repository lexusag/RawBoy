import Foundation

/**
 * How far the picture's content moved from one frame to the next: [dx], [dy] in fractions of the picture, [turn] in
 * radians round its middle (clockwise on the screen). Not [measured] = nothing in the two frames told.
 */
struct VideoShakeStep: Equatable, Sendable {
    var dx = 0.0
    var dy = 0.0
    var turn = 0.0
    var measured = true

    static let unknown = VideoShakeStep(measured: false)

    /** The same in the picture turned by [turns] clockwise quarter turns. */
    func turned(_ turns: Int) -> VideoShakeStep {
        var out = self
        for _ in 0..<(((turns % 4) + 4) % 4) { (out.dx, out.dy) = (-out.dy, out.dx) }
        return out
    }
}

/**
 * Steadies a hand-held clip: the path its picture takes (from the phone's motion data, [VideoMotion], or from the picture
 * itself, [VideoShakeFinder]) is smoothed, and the difference taken out of the frame's place and turn, inside the margin a
 * small zoom leaves. It doesn't undo rolling shutter.
 */
struct VideoStabiliser: Codable, Equatable, Sendable {
    static let zoom = 1.1
    static let smoothSeconds = 0.5
    /** Seconds over which the frame gives in where the shake is larger than the margin. */
    static let easeSeconds = 0.4
    static var margin: Double { (1 - 1 / zoom) / 2 }

    /** Source times of the frames, how far to shift the sampled rect in fractions of the picture, and its turn in radians (clockwise). */
    var times: [Double]
    var x: [Double]
    var y: [Double]
    var turn: [Double]

    /** From each frame's motion against the last ([steps]; the first is ignored) in a picture of width / height [aspect]. */
    init(times: [Double], steps: [VideoShakeStep], aspect: Double) {
        let n = min(times.count, steps.count)
        self.times = Array(times.prefix(n))
        x = [Double](repeating: 0, count: n)
        y = x
        turn = x
        guard n > 2, times[n - 1] > times[0] else { return }
        let known = Self.bridged(self.times, steps)
        func off(_ of: (VideoShakeStep) -> Double) -> [Double] {
            var path = [Double](repeating: 0, count: n)
            for i in 1..<n { path[i] = path[i - 1] + of(known[i]) }
            return zip(path, Self.smooth(self.times, path, seconds: Self.smoothSeconds)).map { $0 - $1 }
        }
        // What is at P should be at S, so the sampled rect moves by P - S.
        x = off(\.dx)
        y = off(\.dy)
        turn = off(\.turn)
        // Where that is more than the margin holds, the frame follows the camera, easing in and out: held at the margin's
        // edge instead it would stop and start with a jolt.
        let room = (0..<n).map { i in
            let t = abs(sin(turn[i])), a = max(0.1, aspect)
            return min(1, Self.margin / max(1e-9, abs(x[i]) + 0.5 * t / a, abs(y[i]) + 0.5 * t * a))
        }
        guard room.contains(where: { $0 < 1 }) else { return }
        let ease = Self.eased(self.times, room, seconds: Self.easeSeconds)
        for i in 0..<n {
            x[i] *= ease[i]
            y[i] *= ease[i]
            turn[i] *= ease[i]
        }
    }

    /** [steps] with those that weren't measured filled in at the speed of the ones around: taken as standing still they would jolt a pan. */
    private static func bridged(_ times: [Double], _ steps: [VideoShakeStep]) -> [VideoShakeStep] {
        var out = Array(steps.prefix(times.count))
        let sure = (1..<times.count).filter { steps[$0].measured && times[$0] > times[$0 - 1] }
        guard !sure.isEmpty else { return out.map { _ in VideoShakeStep() } }
        var next = 0
        for i in 1..<times.count where !steps[i].measured {
            while next < sure.count, sure[next] < i { next += 1 }
            let a = sure[max(0, next - 1)], b = sure[min(sure.count - 1, next)]
            let k = b > a ? min(1, max(0, Double(i - a) / Double(b - a))) : 0, dt = times[i] - times[i - 1]
            func rate(_ of: (VideoShakeStep) -> Double) -> Double {
                let p = of(steps[a]) / (times[a] - times[a - 1]), q = of(steps[b]) / (times[b] - times[b - 1])
                return (p + (q - p) * k) * dt
            }
            out[i] = VideoShakeStep(dx: rate(\.dx), dy: rate(\.dy), turn: rate(\.turn))
        }
        return out
    }

    /**
     * A Gaussian over [seconds] of [path], by the frames' [times]: frames the camera left out don't pull it. Past its ends
     * the path goes on as it came (mirrored through the end), so a pan that is cut off isn't slowed down.
     */
    static func smooth(_ times: [Double], _ path: [Double], seconds: Double) -> [Double] {
        let n = min(times.count, path.count)
        guard n > 1, seconds > 0, times[n - 1] > times[0] else { return path }
        let steps = zip(times.dropFirst(), times).map { $0 - $1 }.sorted()
        // Evenly spaced first.
        let length = times[n - 1] - times[0], count = min(1_000_000, max(2, Int((length / max(1e-3, steps[steps.count / 4])).rounded()) + 1))
        let step = length / Double(count - 1)
        var even = [Double](repeating: 0, count: count), k = 0
        for i in 0..<count {
            let t = times[0] + Double(i) * step
            while k < n - 2, times[k + 1] < t { k += 1 }
            let d = times[k + 1] - times[k]
            even[i] = path[k] + (path[k + 1] - path[k]) * (d > 0 ? min(1, max(0, (t - times[k]) / d)) : 0)
        }
        let sigma = seconds / step, radius = max(1, Int((sigma * 3).rounded(.up)))
        let weights = (0...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let total = weights[0] + 2 * weights.dropFirst().reduce(0, +)
        func at(_ i: Int) -> Double {
            if i < 0 { return 2 * even[0] - even[min(count - 1, -i)] }
            if i >= count { return 2 * even[count - 1] - even[max(0, 2 * (count - 1) - i)] }
            return even[i]
        }
        let soft = (0..<count).map { i in
            var s = weights[0] * even[i]
            for k in 1...radius { s += weights[k] * (at(i - k) + at(i + k)) }
            return s / total
        }
        return (0..<n).map { i in
            let p = min(Double(count - 1), max(0, (times[i] - times[0]) / step)), a = min(count - 2, Int(p))
            return soft[a] + (soft[a + 1] - soft[a]) * (p - Double(a))
        }
    }

    /** [limit] (0..1) approached gently from [seconds] before to [seconds] after, and exceeded nowhere. */
    static func eased(_ times: [Double], _ limit: [Double], seconds: Double) -> [Double] {
        let n = limit.count
        /** The frames within [seconds] of [i]. */
        func near(_ i: Int) -> ClosedRange<Int> {
            var a = i, b = i
            while a > 0, times[i] - times[a - 1] <= seconds { a -= 1 }
            while b < n - 1, times[b + 1] - times[i] <= seconds { b += 1 }
            return a...b
        }
        let spans = (0..<n).map(near), least = spans.map { limit[$0].min() ?? 1 }
        // Each of the least values averaged at [i] is at most the limit there, so the average is too.
        return (0..<n).map { i in
            var sum = 0.0, all = 0.0
            for k in spans[i] {
                let w = 0.5 + 0.5 * cos(.pi * min(1, abs(times[k] - times[i]) / seconds)) + 1e-6
                sum += w * least[k]
                all += w
            }
            return sum / all
        }
    }

    /** The analysis is made on the file's upright frames; this is it for a clip turned and mirrored by the person. */
    func displayed(turns: Int, flip: Bool) -> VideoStabiliser {
        var out = self
        for _ in 0..<(((turns % 4) + 4) % 4) { (out.x, out.y) = (out.y.map { -$0 }, out.x) }
        if flip {
            out.x = out.x.map { -$0 }
            out.turn = out.turn.map { -$0 }
        }
        return out
    }

    /**
     * What to do to the picture at source time [t]: what the frame shown then needs, which is the last one that had begun
     * (where the camera left frames out it stands still, and so must its shift). [between]: the file has pictures
     * for the moments between the recorded ones, which lie between their places.
     */
    func shift(at t: Double, between: Bool = false) -> (x: Double, y: Double, turn: Double) {
        let n = times.count
        guard n > 0, x.count == n, y.count == n, turn.count == n else { return (0, 0, 0) }
        // The timeline's ticks and the file's differ by a rounding.
        let t = t + (between ? 0 : 2e-3)
        var lo = 0, hi = n
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        guard between, lo + 1 < n, times[lo + 1] > times[lo] else { return (x[lo], y[lo], turn[lo]) }
        let k = min(1, max(0, (t - times[lo]) / (times[lo + 1] - times[lo])))
        func mix(_ v: [Double]) -> Double { v[lo] + (v[lo + 1] - v[lo]) * k }
        return (mix(x), mix(y), mix(turn))
    }

    /** [p] (a frame filled from a picture of width / height [aspect], zoomed in by at least [zoom]) moved and turned against the shake at [t]. */
    func steadied(_ p: VideoPlacement, at t: Double, between: Bool, aspect: Double) -> VideoPlacement {
        var out = p
        let s = shift(at: t, between: between), m = Self.margin
        // Room to move on both sides, also where the frame was put at the picture's edge.
        out.source.x = min(max(p.source.x, m), max(m, 1 - m - p.source.w))
        out.source.y = min(max(p.source.y, m), max(m, 1 - m - p.source.h))
        // The picture turns round its middle, the frame round its own.
        let cx = (out.source.x + out.source.w / 2 - 0.5) * aspect, cy = out.source.y + out.source.h / 2 - 0.5
        let c = cos(s.turn), k = sin(s.turn)
        out.source.x += s.x + ((c - 1) * cx - k * cy) / aspect
        out.source.y += s.y + k * cx + (c - 1) * cy
        out.turn = s.turn
        return out
    }
}

/** Finds out from two frames how the camera moved, for clips without motion data. */
enum VideoShakeFinder {
    /** The long side of the grey copies it works on. */
    static let side = 320
    private static let coarse = 4, reach = 10, patch = 24, fine = 5, least = 6

    /** Goes through a clip's frames in order. */
    struct Follower {
        private var before: [UInt8] = []
        private var at = 0.0
        /** The last movement found, a second. */
        private var speed = VideoShakeStep.unknown

        /** How the picture moved to the frame [grey] ([w] x [h]) at [t] from the one before. */
        mutating func step(to grey: [UInt8], _ w: Int, _ h: Int, at t: Double) -> VideoShakeStep {
            defer { (before, at) = (grey, t) }
            guard before.count == grey.count, t > at else { return .unknown }
            func times(_ s: VideoShakeStep, _ k: Double) -> VideoShakeStep {
                VideoShakeStep(dx: s.dx * k, dy: s.dy * k, turn: s.turn * k, measured: s.measured)
            }
            let found = VideoShakeFinder.step(before, grey, w, h, last: times(speed, t - at))
            if found.measured { speed = times(found, 1 / (t - at)) }
            return found
        }
    }

    /**
     * Where the content of [a] went in [b] (both [w] x [h] grey, row by row). [last]: what it did before, at this frame's
     * length. Where the camera walks round somebody, they and the background move apart, and it stays with the one it had.
     */
    static func step(_ a: [UInt8], _ b: [UInt8], _ w: Int, _ h: Int, last: VideoShakeStep = .unknown) -> VideoShakeStep {
        guard min(w, h) >= 2 * patch + 4 * fine, a.count >= w * h, b.count >= w * h else { return .unknown }
        return a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in step(a, b, w, h, last) } }
    }

    private static func step(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>, _ w: Int, _ h: Int,
                             _ last: VideoShakeStep) -> VideoShakeStep {
        // Roughly first, the whole picture on small copies.
        let sw = w / coarse, sh = h / coarse
        let ca = shrink(a, w, sw, sh), cb = shrink(b, w, sw, sh)
        let g = rough(ca, cb, sw, sh)
        let gx = g.dx * coarse, gy = g.dy * coarse
        // Then each patch with something on it by itself.
        struct Patch { var x, y, u, v: Double }
        var found: [Patch] = []
        let columns = w >= h ? 9 : 6, rows = w >= h ? 6 : 9, edge = fine + 1
        let roomX = w - 2 * edge - 2 * abs(gx) - patch, roomY = h - 2 * edge - 2 * abs(gy) - patch
        guard roomX > 0, roomY > 0 else { return .unknown }
        for r in 0..<rows {
            for c in 0..<columns {
                let x = edge + abs(gx) + roomX * c / (columns - 1), y = edge + abs(gy) + roomY * r / (rows - 1)
                guard let m = match(a, b, w, x, y, gx, gy) else { continue }
                found.append(Patch(x: Double(x) + Double(patch - w) / 2, y: Double(y) + Double(patch - h) / 2, u: m.dx, v: m.dy))
            }
        }
        guard found.count >= least else { return .unknown }
        /** Least squares of u = dx - turn * y, v = dy + turn * x. */
        func fit(_ p: [Patch]) -> (dx: Double, dy: Double, turn: Double) {
            let n = Double(p.count)
            let mx = p.reduce(0) { $0 + $1.x } / n, my = p.reduce(0) { $0 + $1.y } / n
            let mu = p.reduce(0) { $0 + $1.u } / n, mv = p.reduce(0) { $0 + $1.v } / n
            var top = 0.0, bottom = 0.0
            for q in p {
                top += (q.x - mx) * (q.v - mv) - (q.y - my) * (q.u - mu)
                bottom += (q.x - mx) * (q.x - mx) + (q.y - my) * (q.y - my)
            }
            let turn = bottom > 0 ? top / bottom : 0
            return (mu + turn * my, mv - turn * mx, turn)
        }
        // Somebody who moves covers many patches, but the background more, and it lies further out: the shift that most
        // patches agree with, those near the edges counting double, is where the fit begins.
        func weight(_ p: Patch) -> Double { 1 + min(1, max(abs(p.x) / Double(w), abs(p.y) / Double(h)) * 2.2) }
        var best = -1.0, kept: [Patch] = []
        for p in found {
            let near = found.filter { hypot($0.u - p.u, $0.v - p.v) <= 1 }
            var n = near.reduce(0) { $0 + weight($1) }
            if last.measured { n *= 1 + 2 * exp(-pow(hypot(p.u - last.dx * Double(w), p.v - last.dy * Double(h)) / 2.5, 2)) }
            if n > best { (best, kept) = (n, near) }
        }
        guard kept.count >= least else { return .unknown }
        for _ in 0..<3 {
            let f = fit(kept)
            let next = found.filter { hypot($0.u - f.dx + f.turn * $0.y, $0.v - f.dy - f.turn * $0.x) <= 0.75 }
            guard next.count >= least else { break }
            kept = next
        }
        let f = fit(kept)
        return VideoShakeStep(dx: f.dx / Double(w), dy: f.dy / Double(h), turn: f.turn)
    }

    private static func shrink(_ p: UnsafeBufferPointer<UInt8>, _ w: Int, _ sw: Int, _ sh: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh {
            for x in 0..<sw {
                var sum = 0
                for j in 0..<coarse { for i in 0..<coarse { sum += Int(p[(y * coarse + j) * w + x * coarse + i]) } }
                out[y * sw + x] = UInt8(sum / (coarse * coarse))
            }
        }
        return out
    }

    /** The whole-pixel shift of [q] against [p] with the least mean difference. */
    private static func rough(_ p: [UInt8], _ q: [UInt8], _ w: Int, _ h: Int) -> (dx: Int, dy: Int) {
        let s = min(reach, min(w, h) / 4)
        var best = (c: Double.infinity, dx: 0, dy: 0)
        p.withUnsafeBufferPointer { p in
            q.withUnsafeBufferPointer { q in
                for dy in -s...s {
                    for dx in -s...s {
                        var sum: Int32 = 0
                        for y in s..<(h - s) {
                            let a = y * w, b = (y + dy) * w + dx
                            for x in s..<(w - s) { sum &+= abs(Int32(p[a + x]) - Int32(q[b + x])) }
                        }
                        // A flat picture matches everywhere: staying put wins a tie.
                        let c = Double(sum) / Double((w - 2 * s) * (h - 2 * s)) + 0.002 * Double(abs(dx) + abs(dy))
                        if c < best.c { best = (c, dx, dy) }
                    }
                }
            }
        }
        return (best.dx, best.dy)
    }

    /** Where the patch at ([x], [y]) went, near ([gx], [gy]), to a fraction of a pixel; nil when that isn't clear. */
    private static func match(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>, _ w: Int, _ x: Int, _ y: Int, _ gx: Int, _ gy: Int)
        -> (dx: Double, dy: Double)? {
        var sum = 0, squares = 0
        for j in 0..<patch {
            for i in 0..<patch {
                let v = Int(a[(y + j) * w + x + i])
                sum += v
                squares += v * v
            }
        }
        let n = patch * patch
        // Plain walls match anywhere.
        guard Double(squares) / Double(n) - pow(Double(sum) / Double(n), 2) >= 9 else { return nil }
        let side = 2 * fine + 1
        var cost = [Int32](repeating: 0, count: side * side), best = 0
        for j in 0..<side {
            for i in 0..<side {
                let dx = gx + i - fine, dy = gy + j - fine
                var c: Int32 = 0
                for q in 0..<patch {
                    let p = (y + q) * w + x, r = (y + q + dy) * w + x + dx
                    for k in 0..<patch { c &+= abs(Int32(a[p + k]) - Int32(b[r + k])) }
                }
                cost[j * side + i] = c
                if c < cost[best] { best = j * side + i }
            }
        }
        let i = best % side, j = best / side
        // At the search's edge the true place may lie past it.
        guard i > 0, j > 0, i < side - 1, j < side - 1 else { return nil }
        /** Where between its neighbours the least lies; nil along an edge, which looks the same all the way. */
        func between(_ l: Int32, _ m: Int32, _ r: Int32) -> Double? {
            let bend = Double(l) - 2 * Double(m) + Double(r)
            return bend > Double(n) * 0.15 ? min(0.5, max(-0.5, 0.5 * Double(l - r) / bend)) : nil
        }
        guard let ox = between(cost[best - 1], cost[best], cost[best + 1]),
              let oy = between(cost[best - side], cost[best], cost[best + side]) else { return nil }
        return (Double(gx + i - fine) + ox, Double(gy + j - fine) + oy)
    }
}
