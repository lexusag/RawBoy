**RawBoy Video: gyro stabilization matches RawBoy Camera's Enhanced mode (Android, 2026-12-18)**

- Capture requests go to the lens's physical camera, with OIS, OIS samples and the shading map set on it as in RawBoy Camera.
- Turning **Gyro data** on switches to Open Gate 4:3 (the headroom for the 16:9 crop) and turning it off restores the previous crop unless it was changed by hand.
- **Gyro data** now also works with HW Log (HEVC / AV1) takes: the `.motion` file is saved beside the MP4, and exporting that clip can stabilize it.
- Intermediate MP4s have no B-frames, so their times match the motion data; the lens gain is read from the `.motion` header first.
