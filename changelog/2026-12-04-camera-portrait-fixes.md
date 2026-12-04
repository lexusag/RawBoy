**Camera portrait & depth map fixes (Android Camera, 2026-12-04)**

- Fixed AI depth focus fallback when no person is in the frame: `AiDepth.applyPerson` sampled `depth[depth.size / 2]` (the left edge `(0, h/2)` on even-sized outputs) instead of the center `(w/2, h/2)`, which could focus on the background and blur centered non-person subjects.
- Saved dual-pixel and AI depth maps in Pure RAW mode when **Save depth map in DNG** is enabled (previously only hardware `DEPTH16` frames were written in Pure RAW).
- Reused MediaPipe's person mask from `AutoAnalysis` during AI depth estimation instead of running segmentation twice per portrait shot, and released the cached ONNX session on low-memory signals when idle.
- Code: `app-camera/.../depth/AiDepth.kt`, `app-camera/.../ShotSaver.kt`, `engine/.../retouch/SkinSegmenter.kt`, `engine/.../auto/AutoAnalysis.kt`, `app-camera/.../CameraSettings.kt`, `app-camera/.../CameraViewModel.kt`; Tests: `app-camera/.../depth/AiDepthTest.kt`.
