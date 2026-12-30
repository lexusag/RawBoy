import RawBoyEngine
import SwiftUI

/** The words of a series' numbers. */
enum IntervalText {
    /** "5 s", "1 min" stays "60 s" as on the design. */
    static func step(_ seconds: Int) -> String { tr("%s s", seconds) }
    static func total(_ seconds: Int) -> String {
        seconds == 0 ? "∞" : seconds < 3600 ? tr("%s min", seconds / 60) : tr("%s h", seconds / 3600)
    }
    static func name(_ f: IntervalFormat) -> String {
        switch f {
        case .heic: "HEIC"
        case .jpeg: "JPEG"
        case .compressed: "RAW"
        case .proRaw: "ProRAW"
        }
    }
    /** What it is good for. */
    static func about(_ f: IntervalFormat) -> String {
        switch f {
        case .heic: tr("A finished photo, the lightest")
        case .jpeg: tr("A finished photo for any app")
        case .compressed: tr("For edits: night, sky")
        case .proRaw: tr("The most detail")
        }
    }
    /** "32 s", "2 min", "2 min 30 s". */
    static func length(_ seconds: Int) -> String {
        guard seconds >= 60 else { return step(seconds) }
        return tr("%s min", seconds / 60) + (seconds % 60 == 0 ? "" : " " + step(seconds % 60))
    }
    /** "≈ 3 min": how long an export takes. */
    static func time(_ seconds: Int) -> String {
        seconds < 60 ? tr("under 1 min") : seconds >= 3600 ? "≈ " + FreeSpaceWidget.span(seconds) : tr("≈ %s min", max(1, Int((Double(seconds) / 60).rounded(.up))))
    }

    static func size(_ bytes: Int64) -> String { "≈ " + FreeSpaceWidget.size(bytes) }
}

/** Quick | Interval, over the shutter. */
struct IntervalSwitch: View {
    @ObservedObject var vm: CameraViewModel

    var body: some View {
        HStack(spacing: 0) {
            part(tr("Quick"), on: !vm.intervalMode, id: "quick") { vm.setIntervalMode(false) }
            part(tr("Interval"), on: vm.intervalMode, id: "interval") { vm.setIntervalMode(true) }
        }
        .padding(2)
        .background(Color(white: 0.16), in: Capsule())
        .disabled(vm.switchingLens || vm.status != .ready)
    }

    private func part(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.weight(.semibold))
                .foregroundStyle(on ? Color.black : .white)
                .padding(.horizontal, 14)
                .frame(minWidth: 72, minHeight: 28)
                .background(Capsule().fill(on ? Color.white : .clear))
                .padding(.vertical, 8)
                .contentShape(Rectangle())
                .padding(.vertical, -8)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("cam.timelapse.\(id)")
    }
}

/**
 Under the lenses, everything that is chosen before a series: how often, how long and in what each frame is kept, and under it what
 comes of it: frames, clip, size and the free space of the disk it goes to. A tap on the first two pills puts their choices in the
 pills' place; the third opens `SeriesFormatMenu`.
 */
struct IntervalSetup: View {
    @ObservedObject var vm: CameraViewModel
    @ObservedObject var interval: IntervalRecorder
    @Binding var formats: Bool
    @State private var open: Row?
    private enum Row { case step, total }
    /** No charger: a long series may outlast the battery. */
    @State private var unplugged = false

    var body: some View {
        let s = interval.settings
        VStack(spacing: 8) {
            Group {
                switch open {
                case .step:
                    choices(IntervalSettings.intervals.filter { $0 >= s.format.minInterval }, picked: s.step, text: IntervalText.step, id: "step") {
                        interval.settings.interval = $0
                    }
                case .total:
                    choices(IntervalSettings.totals, picked: s.total, text: IntervalText.total, id: "total") { interval.settings.total = $0 }
                case nil:
                    HStack(spacing: 8) {
                        pill(tr("every %s", IntervalText.step(s.step)), id: "step") { open = .step }
                        pill(s.endless ? tr("until stopped") : IntervalText.total(s.total), id: "total") { open = .total }
                        // Orange with a sign: this lens doesn't have the format.
                        pill(formatName, id: "format", color: missingFormat ? NoticeColors.warning : .white,
                             icon: missingFormat ? "exclamationmark.triangle.fill" : nil) { formats.toggle() }
                            .accessibilityLabel(tr("How each frame is kept"))
                            .accessibilityValue(formatName)
                    }
                }
            }
            .frame(height: 32)
            VStack(spacing: 3) {
                line(frames, .white)
                line(space, interval.blocked ? NoticeColors.warning : .white)
                if let rest { line(rest, interval.blocked ? NoticeColors.warning : .white.opacity(0.72)) }
                if let warning { line(warning.text, warning.urgent ? NoticeColors.warning : .white.opacity(0.72)) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cam.interval.forecast")
        }
        .padding(.horizontal, 12)
        .task(id: s.format) {
            while !Task.isCancelled {
                unplugged = !vm.charging
                interval.findDrive()
                await interval.refreshFree()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification).receive(on: DispatchQueue.main)) { _ in
            unplugged = !vm.charging
        }
    }

    private var missingFormat: Bool { vm.seriesFormatRefusal != nil }

    /** "RAW · JXL" when the series will be compressed. */
    private var formatName: String {
        let name: String = IntervalText.name(interval.settings.format)
        return vm.compressesSeries(interval.settings.format) ? name + " · JXL" : name
    }

    /** One warning under the forecast, the most pressing one; too little space says its own in `rest`. */
    private var warning: (text: String, urgent: Bool)? {
        let s = interval.settings
        if interval.blocked { return nil }
        if let refusal = vm.seriesFormatRefusal { return (refusal, true) }
        if unplugged, s.endless || s.total >= 3600 { return (tr("Not charging · locking or leaving ends the series"), true) }
        return (tr("Locking or leaving RawBoy ends the series"), false)
    }

    private func line(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    /** "3600 frames · video 2 min". */
    private var frames: String {
        guard let frames = interval.settings.frames else {
            return tr("an hour gives %s of video", IntervalText.length(IntervalForecast.clipSeconds(frames: 3600 / interval.settings.step)))
        }
        return trFrames(frames) + " · " + tr("video %s", IntervalText.length(IntervalForecast.clipSeconds(frames: frames)))
    }

    /** "RAW ≈ 35 GB · 128 GB free on the iPhone"; compressed afterwards: "RAW ≈ 35 GB, compressed ≈ 18 GB · 128 GB free". */
    private var space: String {
        let s = interval.settings
        let size = IntervalText.name(s.format) + " " + IntervalText.size(s.bytes(s.format)) + (s.endless ? " " + tr("an hour") : "")
        guard let free = interval.free else { return size }
        let bytes = FreeSpaceWidget.size(free)
        // The whole series has to fit as it is shot: it is compressed only afterwards.
        if interval.blocked { return tr("%s, but only %s free", size, bytes) }
        if vm.compressesSeries(s.format) {
            let small: String = IntervalText.size(s.compressedBytes(s.bytes(s.format), s.format))
            return tr("%s, compressed %s", size, small) + " · " + tr("%s free", bytes)
        }
        return size + " · " + (interval.drive == nil ? tr("%s free on the iPhone", bytes) : tr("%s free on the SSD", bytes))
    }

    /** What is missing and how long there is room for, when it doesn't fit; without an end always how long. */
    private var rest: String? {
        guard let free = interval.free else { return nil }
        let s = interval.settings
        let fit = IntervalForecast.framesThatFit(freeBytes: free, bytesPerFrame: s.bytesPerFrame(s.format))
        if interval.blocked {
            let missing = tr("%s missing", FreeSpaceWidget.size(interval.missing))
            return fit == 0 ? missing : missing + " · " + tr("room for %s", FreeSpaceWidget.span(fit * s.step))
        }
        return s.endless ? tr("ends by itself when the space does, in %s", FreeSpaceWidget.span(fit * s.step)) : nil
    }

    private func pill(_ text: String, id: String, color: Color = .white, icon: String? = nil, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.easeOut(duration: 0.15), action) } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
                Text(text).lineLimit(1).minimumScaleFactor(0.8)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .background(Color(white: 0.12).opacity(0.9), in: Capsule())
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .padding(.vertical, -6)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cam.interval.\(id)")
    }

    private func choices(_ values: [Int], picked: Int, text: @escaping (Int) -> String, id: String, set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            ForEach(values, id: \.self) { v in
                let on = v == picked
                Button {
                    set(v)
                    UISelectionFeedbackGenerator().selectionChanged()
                    withAnimation(.easeOut(duration: 0.15)) { open = nil }
                } label: {
                    Text(text(v)).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? Color.black : .white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background(Capsule().fill(on ? Color.white : Color(white: 0.12).opacity(0.9)))
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .padding(.vertical, -6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(v == 0 ? tr("until stopped") : text(v))
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("cam.interval.\(id).\(v)")
            }
        }
        .frame(maxWidth: 420)
    }
}

/** Smooth exposure: off unless asked for. Switching it on says what it will do, until ✕, off, or the series' start. */
struct SmoothExposureSwitch: View {
    @ObservedObject var vm: CameraViewModel
    @ObservedObject var interval: IntervalRecorder

    var body: some View {
        let can = vm.smoothAvailable, on = interval.settings.smooth && can
        VStack(alignment: .leading, spacing: 8) {
            Button(action: interval.toggleSmooth) {
                HStack(spacing: 6) {
                    SmoothCurve().stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(width: 13, height: 9)
                    Text(tr("Smooth exposure")).lineLimit(1)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(on ? Color.black : .white)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(on ? Color.white : Color.black.opacity(0.65)))
                .opacity(can ? 1 : 0.4)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
                .padding(.vertical, -10)
            }
            .buttonStyle(.plain)
            .disabled(!can)
            .accessibilityValue(on ? tr("On") : tr("Off"))
            .accessibilityHint(can ? "" : tr("ISO or shutter is set by hand"))
            .accessibilityIdentifier("cam.interval.smooth")
            if !can {
                Text(tr("ISO or shutter is set by hand"))
                    .font(.caption2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.65), in: Capsule())
                    .accessibilityHidden(true)
            }
            if interval.smoothHint, on {
                HStack(alignment: .top, spacing: 0) {
                    Text(tr("When it gets dark, the camera adds light little by little. The brightness doesn't jump."))
                        .font(.caption)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 12)
                        .padding(.vertical, 10)
                    Button { withAnimation(.easeOut(duration: 0.16)) { interval.smoothHint = false } } label: {
                        Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.85))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Close the hint"))
                    .accessibilityIdentifier("cam.interval.smooth.close")
                }
                .frame(maxWidth: 270)
                .background(Color(white: 0.08).opacity(0.94), in: RoundedRectangle(cornerRadius: 12))
                .transition(.opacity)
                .accessibilityElement(children: .contain)
            }
        }
    }
}

private struct SmoothCurve: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY), control1: CGPoint(x: r.midX, y: r.maxY), control2: CGPoint(x: r.midX, y: r.minY))
        return p
    }
}

/** While a series runs: free space, and what the rest of the series takes of it. */
struct SeriesSpaceWidget: View {
    @ObservedObject var interval: IntervalRecorder

    var body: some View {
        if let free = interval.free, let run = interval.run {
            VStack(alignment: .trailing, spacing: 1) {
                Text(interval.drive == nil ? tr("%s free", FreeSpaceWidget.size(free)) : "SSD · " + FreeSpaceWidget.size(free))
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
                Text(detail(run)).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
        }
    }

    private func detail(_ run: IntervalRecorder.Run) -> String {
        guard let planned = run.planned else { return tr("taken %s", FreeSpaceWidget.size(run.bytes)) }
        let each = run.taken > 0 ? run.bytes / Int64(run.taken) : run.bytesPerFrame
        return tr("%s more needed", IntervalText.size(Int64(max(0, planned - run.taken)) * each))
    }
}

/** How each frame is kept: what every format is good for, and what the whole series takes and its export lasts in it. */
struct SeriesFormatMenu: View {
    @ObservedObject var vm: CameraViewModel
    @ObservedObject var interval: IntervalRecorder
    let close: () -> Void
    /** Opens the picker of a folder on a drive. */
    let pickDrive: () -> Void

    private func about(_ f: IntervalFormat) -> String {
        let about: String = IntervalText.about(f)
        return vm.compressesSeries(f) ? about + " · JPEG XL" : about
    }

    var body: some View {
        let s = interval.settings
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(tr("How each frame is kept"))
                Spacer(minLength: 8)
                Text(s.endless ? tr("an hour") : tr("the whole series"))
            }
            .font(.caption2).foregroundStyle(.white.opacity(0.6)).padding(.horizontal, 12).padding(.vertical, 10)
            ForEach(IntervalFormat.allCases, id: \.self) { f in
                let on = f == s.format
                // A camera without RAW (a lens shooting the phone's JPEG) has finished photos only.
                let unavailable = f.isRaw && vm.isJpegOnly
                Button {
                    vm.setSeriesFormat(f)
                    close()
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(NoticeColors.lock).opacity(on ? 1 : 0)
                            .padding(.top, 3)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(IntervalText.name(f)).font(.subheadline.weight(.semibold))
                                Spacer(minLength: 8)
                                Text(IntervalText.size(s.bytes(f))).font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.7))
                            }
                            HStack(alignment: .top) {
                                Text(unavailable ? tr("This camera has no RAW") : about(f)).fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                if !unavailable {
                                    Text(tr("4K export %s", IntervalText.time(SeriesPace().seconds(f, .final, frames: s.frameCount(f))))).monospacedDigit().fixedSize()
                                }
                            }
                            // Brighter where the row is off: the system dims it, and the reason has to stay readable.
                            .font(.caption2).foregroundStyle(.white.opacity(unavailable ? 1 : 0.6))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(unavailable)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("cam.interval.format.\(f.rawValue)")
            }
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 12)
            Button {
                close()
                if interval.drive == nil { pickDrive() } else { interval.setDrive(nil) }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive").font(.system(size: 13, weight: .semibold))
                    Text(interval.drive.map { tr("On %s: back to the phone", $0.name) } ?? tr("Save to an SSD…")).font(.footnote.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cam.interval.drive")
        }
        .padding(.bottom, 6)
        .frame(width: 304)
        .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.5), radius: 12)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape, close)
    }
}

/** Over the picture's foot while a series runs: frames, what is left, what the clip would be now. No animations: they heat the phone. */
struct SeriesProgress: View {
    let run: IntervalRecorder.Run
    let free: Int64?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 5) {
                Text(SeriesProgress.count(run)).font(.headline.monospacedDigit())
                Text(detail).font(.footnote.monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                if let done = run.done { SeriesBar(done: done).frame(width: 210, height: 3).padding(.top, 5) }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 3)
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("cam.series.progress")
        }
    }

    static func count(_ run: IntervalRecorder.Run) -> String {
        run.planned.map { tr("%s of %s frames", run.taken, $0) } ?? trFrames(run.taken)
    }

    private var detail: String {
        let clip = tr("clip now %s", IntervalForecast.clock(run.clipSeconds))
        if let left = run.left(now: IntervalRecorder.now) { return tr("%s left", FreeSpaceWidget.span(left)) + " · " + clip }
        return (free.map { tr("%s free", FreeSpaceWidget.size($0)) + " · " } ?? "") + clip
    }
}

struct SeriesBar: View {
    let done: Double
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.25)).overlay(alignment: .leading) { Capsule().fill(.white).frame(width: geo.size.width * done) }
        }
        .accessibilityHidden(true)
    }
}

/** ● and the time since the series began. */
struct SeriesTimer: View {
    let run: IntervalRecorder.Run

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let s = max(0, Int(IntervalRecorder.now - run.start))
            Text("● " + (s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(RawBoyColors.danger)
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/** The shutter while a series runs: a ring that fills up to the next frame around the stop square. */
struct SeriesStopButton: View {
    @ObservedObject var vm: CameraViewModel
    let run: IntervalRecorder.Run
    let size: CGFloat
    /** Sideways the column is narrow: "frame in 3 s". */
    let narrow: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let left = max(0, run.nextAt - IntervalRecorder.now)
            VStack(spacing: 6) {
                Button(action: vm.shutter) {
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 4)
                        Circle().trim(from: 0, to: min(1, max(0, 1 - left / Double(max(1, run.step)))))
                            .stroke(.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        RoundedRectangle(cornerRadius: 6).fill(NoticeColors.critical).frame(width: size * 0.36, height: size * 0.36)
                    }
                    .padding(2)
                    .frame(width: size, height: size)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("Stop the series"))
                .accessibilityIdentifier("cam.shutter")
                Text(tr(narrow ? "frame in %s s" : "next frame in %s s", Int(left.rounded(.up))))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

/** The black screen of a long series: a few dim numbers that move about, so that they don't burn in. A touch lights the screen. */
struct SeriesDarkScreen: View {
    let run: IntervalRecorder.Run
    let wake: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { time in
            let turn = Int(time.date.timeIntervalSinceReferenceDate / 60)
            ZStack {
                Color.black
                VStack(spacing: 8) {
                    Text(run.planned.map { "\(run.taken) / \($0)" } ?? "\(run.taken)").font(.title3.monospacedDigit())
                    if let left = run.left(now: IntervalRecorder.now) { Text(tr("%s left", FreeSpaceWidget.span(left))).font(.footnote.monospacedDigit()) }
                    if let done = run.done { SeriesBar(done: done).frame(width: 180, height: 2).padding(.top, 6) }
                    Text(tr("Touch to light the screen")).font(.caption2).padding(.top, 60)
                    // The side button is what people press to wake a dark phone, and it locks it.
                    Text(tr("Don't press the side button: it ends the series")).font(.caption2)
                }
                .foregroundStyle(.white)
                .opacity(0.35)
                .offset(x: CGFloat(turn % 5 - 2) * 9, y: CGFloat(turn % 7 - 3) * 14)
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: wake)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, wake)
        .accessibilityIdentifier("cam.series.dark")
    }
}

/** "The screen goes dark in 10 s", counted down. */
struct SeriesDarkNote: View {
    let at: TimeInterval

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            VStack(spacing: 3) {
                Text(tr("The screen goes dark in %s s. The series goes on.", max(0, Int((at - IntervalRecorder.now).rounded(.up)))))
                Text(tr("Locking or leaving RawBoy ends the series"))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }
}
