**Video mode: a frame with the next one's picture (Desktop, 2026-12-29)**

- About once in a hundred thousand frames of an export, macOS hands over the picture of the frame after the one that was asked for, so that the video showed that picture twice. The export now notices and reads the frame again.
- Code: `VideoTimeline.swift` (`VideoGradeCompositor.isEarly`), `VideoExporter.swift` (`PassFrames`); Tests: `VideoPipelineTests.testAPictureOfALaterFrameIsReadAgain`.
