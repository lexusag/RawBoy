**Camera uses less battery (Android; RawBoy Camera, 2026-12-06)**

- **Lossy JPEG XL DNG › Compress while charging** (on by default): the lossy re-save of kept DNGs waits until the phone is on a charger; the DNG is saved uncompressed with its preview at once. When it runs at once, it uses the big cores once the camera has left the screen, so the phone can sleep sooner.
- Settings and the gallery stop the camera's stream (sensor, ISP, raw copies) while they cover the viewfinder; it comes back at once when they close.
- With the raw viewfinder and the ZSL burst both on, a frame is copied once instead of twice: the viewfinder uploads the ring's copy. The ZSL burst ring takes every 2nd frame (15 fps, its 8 frames span ~0.5 s).
- Unused camera (no touch, key or movement): after 10 s the ZSL ring stops, after 60 s the screen dims, after 90 s the camera's stream stops and the screen may turn off at the phone's own timeout. Any touch or movement brings it back.
- Code: `DngCompressQueue`/`DngCompressJob`, `CameraController.holdPreview`/`setRawRingIdle`/`RING_STRIDE`, `RawRingBuffer::pin`, `RawPreviewFrames.offerShared`, `IdlePolicy`. Tests: `IdlePolicyTest`, `tools/burst_merge` (pinning). See `docs/camera.md` › Battery.
