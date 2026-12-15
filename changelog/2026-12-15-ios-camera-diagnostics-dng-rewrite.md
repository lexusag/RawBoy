**Device diagnostics and DNG BaselineExposure rewrite (iOS Camera, Engine, 2026-12-15)**

- Tuning data (`device.txt`) now reports the current lens's bracket limit (`currentMaxBracket`, `currentBracketOis`), supported `CIRAWFilter` decoder versions, and iOS 26 `VTFrameProcessor` motion blur availability; Debug builds add a per-lens raw bracket sweep, a Bayer burst benchmark probe, and a ProRAW AE target-bias A/B toggle.
- Native DNG rewriter gains `BaselineExposure` delta patching (`DngPreview.rewrite` / `rb_dng_rewrite`) while preserving orientation and `"RBDP"` depth trailers.
- Code: `ios/Camera/report/DeviceReport.swift`, `ios/Camera/capture/CameraController.swift`, `engine/src/main/cpp/dng_transcode.cpp`, `ios/Engine/app/rawboy/export/DngPreview.swift`, `tools/long_exposure/eval_video_avg.py`; Tests: `LinearDngDecodeTests`, `DngRewriteTests`.
