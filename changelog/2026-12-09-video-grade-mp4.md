**RawBoy Video: grade recorded MP4s (Android, 2026-12-09)**

- Clips lists the MP4s in Movies/RawBoy Video (Log HEVC/AV1 recordings and graded exports) under Videos; Open video… picks any other clip.
- A video plays with sound through the same film looks, Exposure and Warmth as a RAW take, with an Input choice (Apple Log, Rec.709, HLG) guessed from the file.
- Export MP4 saves a graded H.264 copy (1080p or 4K, chosen bitrate) next to it in Movies/RawBoy Video, with the original sound.
- Code: engine `gl/VideoTransfer.kt`, `ViewfinderRenderer` (Apple Log input), `RawVideoFrameRenderer.renderExternalFrame`; app-video `playback/VideoClip*.kt`, `GradedClipExporter.kt`, `ui/ClipPlayerScreen.kt`, `ClipsScreen`, `ExportDialog`, `VideoViewModel`, `VideoActivity`; Tests: `VideoClipRulesTest`.
