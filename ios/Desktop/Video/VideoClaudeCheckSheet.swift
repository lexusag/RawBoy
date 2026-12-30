import AVFoundation
import RawBoyEngine
import SwiftUI

/**
 * Owns the isolated player and inspection progress for `VideoClaudeCheckSheet`.
 * Never touches `VideoEditorModel.player`, playhead, selection or active version.
 */
@MainActor
final class VideoClaudeCheckSession: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ineligible(String)
        case photo
        case doubt(Int)
        case wholeClip
    }

    let player = AVPlayer()
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var clipName = ""
    @Published private(set) var versionName = "Main"
    @Published private(set) var duration = 0.0
    @Published private(set) var currentTime = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var doubts: [VideoCoverDoubt] = []
    @Published private(set) var seenDoubts = Set<Int>()
    @Published private(set) var reachedEnd = false
    @Published private(set) var photoImage: CGImage?
    @Published private(set) var photoShown = false
    @Published private(set) var changedMessage: String?
    @Published private(set) var soloAspect = 16.0 / 9.0
    @Published private(set) var confirming = false

    private var target: VideoClaudeCheckTarget?
    private var startToken: UUID?
    private var expectedCheck: VideoClaudeCheck?
    private var soloFps = 30.0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var rateObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    /** Seeks on their way: until they land the player still reports the old place, which must not count as seen. */
    private var seeking = 0

    var allDoubtsSeen: Bool {
        doubts.indices.allSatisfy { seenDoubts.contains($0) }
    }

    var canApprove: Bool {
        guard expectedCheck != nil, changedMessage == nil, !confirming else { return false }
        switch phase {
        case .loading, .ineligible:
            return false
        case .photo:
            return photoShown
        case .doubt, .wholeClip:
            return allDoubtsSeen && reachedEnd
        }
    }

    var statusText: String {
        if let changedMessage { return changedMessage }
        switch phase {
        case .loading:
            return "Preparing clip…"
        case .ineligible(let reason):
            return reason
        case .photo:
            return photoShown ? "Photo shown as Claude would see it." : "Loading photo…"
        case .doubt(let i):
            guard doubts.indices.contains(i) else { return "" }
            let d = doubts[i]
            let done = seenDoubts.contains(i)
            return "Unsure stretch \(i + 1) of \(doubts.count) (\(VideoEditBar.clock(d.start)) – \(VideoEditBar.clock(d.end)))"
                + (done ? " · checked" : " · play or scrub through")
        case .wholeClip:
            if reachedEnd {
                return "Clip reached its end. Ready to mark OK for Claude."
            }
            return "Play or scrub to the end of the clip to enable OK for Claude."
        }
    }

    func start(model: VideoEditorModel, target: VideoClaudeCheckTarget) {
        stop()
        self.target = target
        self.startToken = model.projectToken
        self.versionName = model.versionName(target.versionID)
        let snapshotProject = model.project
        let applied = snapshotProject.applied(target.versionID)
        let foundClip: VideoClip? = target.isOverlay
            ? applied.overlays.first(where: { $0.light == nil && $0.clip.id == target.clipID })?.clip
            : applied.clips.first(where: { $0.id == target.clipID })
        guard let clip = foundClip else {
            phase = .ineligible("This clip is no longer in the project.")
            return
        }
        clipName = clip.name
        let trouble = model.coverTrouble
        let macID = model.macID
        let mediaSize = model.pictureSize(clip)
        let solo = VideoClaudeCheck.soloProject(
            for: clip,
            in: snapshotProject,
            versionID: target.versionID,
            isOverlay: target.isOverlay,
            mediaSize: mediaSize
        )
        soloFps = VideoRate.exact(solo.fps)
        soloAspect = Double(max(1, solo.width)) / Double(max(1, solo.height))
        duration = solo.duration
        doubts = (clip.isPhoto || clip.hold != nil) ? [] : solo.coverDoubts

        loadTask = Task { [weak self] in
            guard let self else { return }
            _ = await model.openAll()
            guard !Task.isCancelled else { return }
            let stamp = await Task.detached(priority: .userInitiated) {
                VideoFileStamp.read(atPath: clip.path)
            }.value
            guard !Task.isCancelled else { return }
            model.updateFileStamp(stamp, for: clip.path)

            if let reason = VideoClaudeCheck.ineligibilityReason(
                for: clip,
                in: snapshotProject,
                versionID: target.versionID,
                coverTrouble: trouble,
                stamp: stamp
            ) {
                self.phase = .ineligible(reason)
                return
            }
            guard let stamp else {
                self.phase = .ineligible("This clip's file isn't available on this Mac.")
                return
            }

            let check = VideoClaudeCheck.make(
                for: clip,
                in: snapshotProject,
                versionID: target.versionID,
                isOverlay: target.isOverlay,
                stamp: stamp,
                macID: macID
            )
            self.expectedCheck = check
            self.checkForProjectChange(model: model)
            if self.changedMessage != nil { return }

            var mat = model.material
            if clip.stabilise, !clip.isPhoto, !target.isOverlay, mat.steady[clip.path] == nil {
                self.phase = .ineligible("This clip is still being steadied. Check it once that is done.")
                return
            }
            // Opened anew, after its stamp was read: a file replaced since the project was opened would play as it was before,
            // and the mark would be for something else than what was seen.
            mat.media[clip.path] = nil
            mat.stills[clip.path] = nil
            if !clip.isPhoto {
                do {
                    mat.media[clip.path] = try await VideoMedia.load(URL(fileURLWithPath: clip.path))
                } catch {
                    if !Task.isCancelled {
                        self.phase = .ineligible("Could not open this clip: \(error.localizedDescription)")
                    }
                    return
                }
                guard !Task.isCancelled else { return }
            }
            let material = mat
            if clip.isPhoto {
                self.phase = .photo
                do {
                    let img = try await Task.detached(priority: .userInitiated) {
                        try await VideoEditorModel.renderFrame(project: solo, material: material, at: 0, maxLongSide: 1200)
                    }.value
                    guard !Task.isCancelled else { return }
                    self.photoImage = img
                    self.photoShown = true
                } catch {
                    if !Task.isCancelled {
                        self.phase = .ineligible("Could not show this photo: \(error.localizedDescription)")
                    }
                }
                return
            }

            do {
                let built = try await Task.detached(priority: .userInitiated) {
                    try VideoTimeline.build(solo, material, allowStaleBetween: true)
                }.value
                guard !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                item.audioTimePitchAlgorithm = .spectral
                self.duration = max(solo.duration, built.duration.seconds)
                self.installPlayerObservers(item: item)
                self.player.replaceCurrentItem(with: item)
                if !self.doubts.isEmpty {
                    self.enterDoubt(0, autoplay: true)
                } else {
                    self.enterWholeClip(autoplay: false)
                }
            } catch {
                if !Task.isCancelled {
                    self.phase = .ineligible("Could not play this clip: \(error.localizedDescription)")
                }
            }
        }
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        rateObserver?.invalidate()
        rateObserver = nil
        player.replaceCurrentItem(with: nil)
        isPlaying = false
    }

    func togglePlay() {
        guard phase == .wholeClip || isDoubtPhase else { return }
        if player.rate != 0 {
            player.pause()
            return
        }
        switch phase {
        case .doubt(let i) where doubts.indices.contains(i):
            let d = doubts[i]
            if currentTime >= d.end - 0.04 || currentTime < d.start - 0.04 {
                seek(to: d.start)
            }
            player.play()
        case .wholeClip:
            if currentTime >= max(0, duration - 0.05) {
                seek(to: 0)
            }
            player.play()
        default:
            break
        }
    }

    func step(_ frames: Int) {
        guard phase == .wholeClip || isDoubtPhase else { return }
        player.pause()
        let next = currentTime + Double(frames) / max(1, soloFps)
        seek(to: next)
    }

    func seek(to seconds: Double) {
        let clamped = min(max(0, seconds), max(0, duration))
        currentTime = clamped
        seeking += 1
        player.seek(to: VideoTimeline.time(clamped), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in self?.seeking -= 1 }
        }
        recordProgress(at: clamped)
    }

    func nextStep() {
        guard case .doubt(let i) = phase else { return }
        player.pause()
        if i + 1 < doubts.count {
            enterDoubt(i + 1, autoplay: true)
        } else {
            enterWholeClip(autoplay: false)
        }
    }

    func previousStep() {
        switch phase {
        case .doubt(let i) where i > 0:
            player.pause()
            enterDoubt(i - 1, autoplay: false)
        case .wholeClip where !doubts.isEmpty:
            player.pause()
            enterDoubt(doubts.count - 1, autoplay: false)
        default:
            break
        }
    }

    private var isDoubtPhase: Bool {
        if case .doubt = phase { return true }
        return false
    }

    private func enterDoubt(_ index: Int, autoplay: Bool) {
        guard doubts.indices.contains(index) else { return }
        phase = .doubt(index)
        let d = doubts[index]
        seek(to: d.start)
        if d.end - d.start <= 0.06 {
            seenDoubts.insert(index)
        } else if autoplay {
            player.play()
        }
    }

    private func enterWholeClip(autoplay: Bool) {
        phase = .wholeClip
        seek(to: 0)
        if duration <= 0.06 {
            reachedEnd = true
        } else if autoplay {
            player.play()
        }
    }

    private func installPlayerObservers(item: AVPlayerItem) {
        rateObserver = player.observe(\.rate, options: [.new]) { [weak self] p, _ in
            let playing = p.rate != 0
            Task { @MainActor [weak self] in self?.isPlaying = playing }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.seeking == 0, t.isValid, t.seconds.isFinite else { return }
                let s = min(max(0, t.seconds), max(0, self.duration))
                self.currentTime = s
                self.recordProgress(at: s)
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = self.duration
                if case .doubt(let i) = self.phase {
                    self.seenDoubts.insert(i)
                } else if self.phase == .wholeClip {
                    self.reachedEnd = true
                }
            }
        }
    }

    private func recordProgress(at t: Double) {
        let endMargin = max(0.08, 1.5 / max(1, soloFps))
        switch phase {
        case .doubt(let i) where doubts.indices.contains(i):
            let d = doubts[i]
            if t >= d.end - endMargin {
                seenDoubts.insert(i)
                if player.rate != 0 && t >= d.end {
                    player.pause()
                }
            }
        case .wholeClip:
            if t >= max(0, duration - endMargin) {
                reachedEnd = true
            }
        default:
            break
        }
    }

    /** Re-checks whether the live project changed in any way that invalidates the snapshot being shown. */
    func checkForProjectChange(model: VideoEditorModel) {
        guard let target, let expectedCheck, let startToken else { return }
        guard model.projectToken == startToken else {
            changedMessage = "A different project was opened. Close and check again."
            return
        }
        let applied = model.project.applied(target.versionID)
        let liveClip: VideoClip? = target.isOverlay
            ? applied.overlays.first(where: { $0.light == nil && $0.clip.id == target.clipID })?.clip
            : applied.clips.first(where: { $0.id == target.clipID })
        guard let liveClip else {
            changedMessage = "This clip was removed while you were checking it."
            return
        }
        if let reason = VideoClaudeCheck.ineligibilityReason(
            for: liveClip,
            in: model.project,
            versionID: target.versionID,
            coverTrouble: model.coverTrouble,
            stamp: nil,
            requireStamp: false
        ) {
            changedMessage = "This clip changed while you were checking it: \(reason)"
            return
        }
        guard expectedCheck.matchesIgnoringStamp(
            clip: liveClip,
            in: model.project,
            versionID: target.versionID,
            macID: model.macID,
            isOverlay: target.isOverlay
        ) else {
            changedMessage = "This clip changed while you were checking it. Close and check it again."
            return
        }
    }

    /**
     * Re-reads the file stamp off-main and verifies the live project matches the exact state shown in the sheet.
     * Records the check and returns true on success; marks nothing and sets `changedMessage` if anything changed.
     */
    func approve(model: VideoEditorModel) async -> Bool {
        guard canApprove, let target, let expectedCheck, let startToken else { return false }
        confirming = true
        defer { confirming = false }
        player.pause()

        let path = expectedCheck.path
        let freshStamp = await Task.detached(priority: .userInitiated) {
            VideoFileStamp.read(atPath: path)
        }.value
        model.updateFileStamp(freshStamp, for: path)

        guard model.projectToken == startToken else {
            changedMessage = "A different project was opened. Nothing was marked."
            return false
        }
        let applied = model.project.applied(target.versionID)
        let liveClip: VideoClip? = target.isOverlay
            ? applied.overlays.first(where: { $0.light == nil && $0.clip.id == target.clipID })?.clip
            : applied.clips.first(where: { $0.id == target.clipID })
        guard let liveClip else {
            changedMessage = "This clip was removed while you were checking it. Nothing was marked."
            return false
        }
        if let reason = VideoClaudeCheck.ineligibilityReason(
            for: liveClip,
            in: model.project,
            versionID: target.versionID,
            coverTrouble: model.coverTrouble,
            stamp: freshStamp
        ) {
            changedMessage = "Nothing was marked: \(reason)"
            return false
        }
        guard expectedCheck.matches(
            clip: liveClip,
            in: model.project,
            versionID: target.versionID,
            stamp: freshStamp,
            macID: model.macID,
            isOverlay: target.isOverlay
        ) else {
            changedMessage = "This clip or its file changed while you were checking it. Nothing was marked — close and check it again."
            return false
        }

        model.addClaudeCheck(expectedCheck)
        return true
    }
}

/** Sheet that plays a clip by itself (covers, framing, grade, 1x speed, no overlays/titles/neighbours) before marking it OK for Claude. */
struct VideoClaudeCheckSheet: View {
    @ObservedObject var model: VideoEditorModel
    let target: VideoClaudeCheckTarget
    @StateObject private var session = VideoClaudeCheckSession()

    private var showsPlayerControls: Bool {
        switch session.phase {
        case .doubt, .wholeClip: true
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Check for Claude").font(.headline)
                Text("\(session.clipName.isEmpty ? "Clip" : session.clipName) · \(session.versionName) · shown by itself with covers and framing")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            previewBox

            if showsPlayerControls {
                controls
            }

            HStack(spacing: 6) {
                if session.changedMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RawBoyColors.danger)
                } else if case .ineligible = session.phase {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(RawBoyColors.danger)
                } else if session.canApprove {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(RawBoyColors.ok)
                }
                Text(session.statusText)
                    .font(.caption)
                    .foregroundStyle(session.changedMessage != nil ? RawBoyColors.danger : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Only for \(session.versionName). Another version shows other parts of the picture and needs its own check.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                if !session.doubts.isEmpty && showsPlayerControls {
                    stepButtons
                }
                Spacer()
                Button("Cancel") {
                    session.stop()
                    model.claudeCheckTarget = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("OK for Claude") {
                    Task {
                        if await session.approve(model: model) {
                            session.stop()
                            model.claudeCheckTarget = nil
                        }
                    }
                }
                .buttonStyle(.rawboyPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!session.canApprove)
            }
        }
        .padding(18)
        .frame(width: 640)
        .onAppear { session.start(model: model, target: target) }
        .onDisappear { session.stop() }
        .onChange(of: model.project) { _, _ in session.checkForProjectChange(model: model) }
        .onChange(of: model.coverTrouble) { _, _ in session.checkForProjectChange(model: model) }
    }

    private var previewBox: some View {
        ZStack {
            Color(white: 0.07)
            switch session.phase {
            case .loading:
                ProgressView()
            case .ineligible:
                Image(systemName: "eye.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            case .photo:
                if let img = session.photoImage {
                    Image(decorative: img, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    ProgressView()
                }
            case .doubt, .wholeClip:
                VideoPlayerSurface(player: session.player)
            }
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of \(session.clipName) in \(session.versionName)")
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                session.togglePlay()
            } label: {
                Image(systemName: session.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(session.isPlaying ? "Pause" : "Play")

            Button { session.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.leftArrow, modifiers: [])
                .accessibilityLabel("Previous frame")

            Button { session.step(1) } label: { Image(systemName: "forward.frame.fill") }
                .buttonStyle(.borderless)
                .keyboardShortcut(.rightArrow, modifiers: [])
                .accessibilityLabel("Next frame")

            Slider(
                value: Binding(
                    get: { session.currentTime },
                    set: { session.player.pause(); session.seek(to: $0) }
                ),
                in: 0...max(0.01, session.duration)
            )
            .accessibilityLabel("Clip position")
            .accessibilityValue("\(VideoEditBar.clock(session.currentTime)) of \(VideoEditBar.clock(session.duration))")

            Text("\(VideoEditBar.clock(session.currentTime)) / \(VideoEditBar.clock(session.duration))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 105, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var stepButtons: some View {
        switch session.phase {
        case .doubt(let i):
            if i > 0 {
                Button("Previous") { session.previousStep() }
            }
            Button(i + 1 < session.doubts.count ? "Next Stretch" : "Whole Clip") {
                session.nextStep()
            }
            .disabled(!session.seenDoubts.contains(i))
        case .wholeClip:
            Button("Unsure Stretches") { session.previousStep() }
        default:
            EmptyView()
        }
    }
}
