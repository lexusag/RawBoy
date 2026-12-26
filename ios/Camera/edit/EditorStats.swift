#if DEBUG
import Foundation
import QuartzCore
import UIKit
import RawBoyEngine

/**
 * Measurements of the photo editor on a phone, one line each in Documents/debug/shots.txt: time to open, GPU time and
 * intervals of the frames of each drag, frames drawn while nobody touched anything, memory and heat.
 */
@MainActor
enum EditorStats {
    private static var opened = CACurrentMediaTime()
    private static var dragging = false
    private static var gpu: [Double] = []
    private static var ends: [CFTimeInterval] = []
    private static var idle = 0

    static func start() {
        opened = CACurrentMediaTime()
        DevelopRenderer.onFrame = { ms, end in
            MainActor.assumeIsolated {
                guard dragging else {
                    idle += 1
                    return
                }
                gpu.append(ms)
                ends.append(end)
            }
        }
        note("open")
    }

    static func note(_ what: String) {
        let mb = footprintMB()
        DebugSnapshots.log("editor \(what): \(Int((CACurrentMediaTime() - opened) * 1000)) ms since open, \(mb) MB used, "
            + "\(CameraController.procAvailableMemoryMB()) MB free, heat \(ProcessInfo.processInfo.thermalState.rawValue), "
            + "\(idle) frames without a finger")
        idle = 0
    }

    /**
     * Whether the look a photo was shot with is what the editor shows: the recorded pick, the camera's own pick now, the look of
     * [params], and how far the editor's picture is from [picture], the gallery's (made by the camera), in levels of 255.
     */
    static func look(_ when: String, _ photo: EditablePhoto, _ params: DevelopParams, picture: UIImage?, editing: PhotoEditing) {
        func name(_ p: CaptureRecipe.Pick) -> String {
            "\(p.mono ? "mono" : p.film ? "film" : "look") \(p.lookId) \(Int(p.strength))%"
        }
        let pick = photo.recipe.map { name($0.pick) } ?? "no record"
        let develop = "film \(params.film ?? "-") \(Int(params.filmAmount))%, lut \(params.lut ?? "-") \(Int(params.lutAmount))%, exposure \(params.exposure)"
        Task {
            var far = "no picture to compare"
            if let picture = picture?.cgImage, let looks = try? await editing.looks(for: params),
               let mine = try? await photo.copy.image(params, lut: looks.lut, film: looks.film, maxDimension: 512, renderer: editing.renderer) {
                far = distance(mine, picture)
            }
            DebugSnapshots.log("editor look \(when): recorded \(pick); camera now \(name(CameraSettingsStore.load().capturePick)); develop \(develop); "
                + "as shot \(params == photo.shot); against the gallery's picture \(far)")
        }
    }

    private static func distance(_ a: CGImage, _ b: CGImage) -> String {
        func small(_ i: CGImage) -> [UInt8] {
            var px = [UInt8](repeating: 0, count: 64 * 64 * 4)
            px.withUnsafeMutableBytes {
                let c = CGContext(data: $0.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                c?.interpolationQuality = .high
                c?.draw(i, in: CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            return px
        }
        let x = small(a), y = small(b)
        let d = (0..<x.count).filter { $0 % 4 != 3 }.map { abs(Int(x[$0]) - Int(y[$0])) }.sorted()
        return String(format: "mean %.1f, p95 %d", Double(d.reduce(0, +)) / Double(d.count), d[d.count * 95 / 100])
    }

    /** A touch of a drag; only those that change the value draw. */
    static func touch(changed: Bool) {
        touches += 1
        if changed { changes += 1 }
    }

    static func dragBegan() {
        if idle > 0 { note("rested") }
        dragging = true
        touches = 0
        changes = 0
        gpu = []
        ends = []
        DevelopRenderer.work = (0, 0, 0, 0, 0)
    }

    static func dragEnded() {
        dragging = false
        guard gpu.count > 2 else { return }
        let g = gpu.sorted()
        let gaps = zip(ends.dropFirst(), ends).map { ($0 - $1) * 1000 }.sorted()
        func at(_ v: [Double], _ q: Double) -> String { String(format: "%.1f", v[min(v.count - 1, Int(Double(v.count) * q))]) }
        let w = DevelopRenderer.work, n = Double(gpu.count)
        let work = "detail \(w.detail), halation \(w.halation), skipped \(w.skipped), wait \(String(format: "%.1f", w.wait / n)), encode \(String(format: "%.1f", w.encode / n)) ms"
        note("drag of \(gpu.count) frames (\(touches) touches, \(changes) values; \(work)), GPU \(at(g, 0.5)) / p95 \(at(g, 0.95)) ms, between frames \(at(gaps, 0.5)) / p95 \(at(gaps, 0.95)) ms")
    }

    /** Watches the screen's frames through the move into or out of the editor: the longest gap shows a hitch. */
    static func watchMove(_ name: String) {
        watch?.stop(nil)
        watch = FrameWatch(name)
    }

    private static var touches = 0
    private static var changes = 0

    private static var watch: FrameWatch?

    @MainActor
    private final class FrameWatch: NSObject {
        private let name: String
        private var link: CADisplayLink?
        private var times: [CFTimeInterval] = []

        init(_ name: String) {
            self.name = name
            super.init()
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.add(to: .main, forMode: .common)
            link = l
        }

        @objc private func tick(_ l: CADisplayLink) {
            times.append(l.timestamp)
            guard let first = times.first, l.timestamp - first > 0.6 else { return }
            let gaps = zip(times.dropFirst(), times).map { Int(($0 - $1) * 1000) }
            stop("\(name): \(times.count) screen frames in 0.6 s, longest gaps \(gaps.sorted().suffix(3)) ms")
        }

        func stop(_ line: String?) {
            link?.invalidate()
            link = nil
            if let line { note(line) }
        }
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return ok == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}
#endif
