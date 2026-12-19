import RawBoyEngine
import SwiftUI

/**
 * Free space and what it holds, on the viewfinder's top right under the histogram, in video and timelapse (design page
 * 22): "128 GB free", and under it how long a take can still be. It reads the disk every 5 s, and only while it is
 * on screen (the `.task` ends with the view), off the main thread.
 */
struct FreeSpaceWidget: View {
    /** A timelapse take: capped at 5 minutes, with no sound. */
    let timelapse: Bool
    /** Seconds recorded so far, nil when not recording. */
    let elapsed: Int?
    /** What a second of the recording costs, as the bitrate of the chosen quality. */
    let bitrate: Int

    /** Read off the main thread by the `.task` below; hidden until the first reading is in. */
    @State private var free: Int64 = 0
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(tr("%s free", Self.size(free)))
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundColor(.white)
            Text(detail)
                .font(.caption2)
                .foregroundColor(low ? NoticeColors.warning : .white.opacity(0.7))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
        .opacity(loaded ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .task {
            while !Task.isCancelled {
                let bytes = await Task.detached(priority: .utility) { UnsavedStore.freeBytes() }.value
                if bytes != free { free = bytes }
                loaded = true
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    /** Seconds the free space still holds, above the floor the app keeps. */
    private var seconds: Int {
        let room = max(0, free - TimelapseLimits.freeFloor)
        return Int(room / max(1, TimelapseLimits.bytesPerSecond(bitrate: bitrate)))
    }

    /** What is left to record: a timelapse also stops at its 5 minutes. */
    private var left: Int {
        timelapse ? TimelapseLimits.secondsLeft(freeBytes: free, bitrate: bitrate, elapsed: elapsed ?? 0) : seconds
    }

    private var low: Bool { left < 120 }

    private var detail: String {
        if elapsed != nil {
            return tr("%s left", Self.span(left))
        }
        if timelapse {
            return seconds >= TimelapseLimits.maxSeconds ? tr("up to 5 min, no sound") : tr("room for %s", Self.span(seconds))
        }
        return tr("about %s of video", Self.span(seconds))
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /** "3 h 20 min", "12 min", "0:45". */
    static func span(_ seconds: Int) -> String {
        if seconds >= 3600 { return tr("%s h %s min", seconds / 3600, seconds % 3600 / 60) }
        if seconds >= 120 { return tr("%s min", seconds / 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
