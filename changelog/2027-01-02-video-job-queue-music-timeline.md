**Video mode: one job at a time, and a timeline in Generate Music (Desktop, 2027-01-02)**

- Long jobs (exports, looking through clips, frames in between, captions, music, converting imports, Claude's video jobs) run one at a time; the progress button lists the running one and the queued ones, each with Cancel.
- Generate Music shows the take as a loudness timeline with a playhead; click or drag to hear it from there, and pause.
- Code: `ios/Desktop/Video/VideoStudio.swift`, `VideoExporting.swift`, `VideoEditorView.swift`, `VideoMusicSheet.swift`, `ios/Desktop/Assistant/AssistantHandler.swift`; Tests: `VideoEditorUITests.testJobsRunOneAtATime`, `VideoMusicTests.testTrackPeaksFollowTheLoudness`.
