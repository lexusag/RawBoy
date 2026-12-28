**Video: deleting a clip moves the playhead to the next clip (macOS, 2026-12-28)**

- Removing a visible main-row clip from the timeline now moves the playhead to the start of the first remaining visible clip that followed it (or to the end of the timeline when nothing follows), using the version on screen. Removing only titles, overlays, sounds or hidden clips leaves the playhead where it is (clamped to the duration).
- Kept the old composition's time observer and playback from pulling the playhead back while a structural rebuild replaces the player item (including when deleting while playing).
- Code: `ios/Desktop/Video/VideoEditing.swift`, `ios/Desktop/Video/VideoEditorModel.swift`; Tests: `ios/EngineTests/VideoEditorUITests.swift` (`testDeletingAClipMovesThePlayheadToTheNext`).
