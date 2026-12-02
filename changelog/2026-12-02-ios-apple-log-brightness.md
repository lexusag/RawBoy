**iOS Camera: Apple Log video no longer too bright (iOS, 2026-12-02)**

- Apple Log video is developed 1 EV darker at Exposure 0 (`VideoDevelopPolicy.appleLogExposureOffsetEv`), so a scene sits where the same scene does as a photo instead of about a stop brighter with clipped whites. The Exposure dial still adds to it; HLG and SDR video are unchanged.
- Code: `ios/Camera/capture/VideoFormatSelection.swift`; Tests: `ios/EngineTests/VideoPipelineTests.swift`.
