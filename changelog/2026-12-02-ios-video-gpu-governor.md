**iOS Camera: video steps its develop resolution down on slower GPUs (iOS, 2026-12-02)**

- Video mode now watches each frame's GPU time and, when it passes the frame budget, develops at 75% or 50% of the encoded size (scaled back up when encoding, so the file stays 1080p). An iPhone 11 Pro dropped 15-30% of a recording's frames at full size. A phone that keeps up is unchanged. The step is logged as `video quality` (category RawBoyViewfinder).
- Code: `ios/Engine/app/rawboy/metal/ViewfinderRenderer.swift`.
