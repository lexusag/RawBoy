**RawBoy Video: 4K and bitrate choices for MP4 export, stabilized export with recorded motion data (Android, 2026-12-05)**

- **Export sheet:** the MP4 button (Clips and player) now asks for size (1080p or 4K), bitrate (Low / Standard / High: 12 / 24 / 48 Mbit/s at 1080p, 50 / 100 / 150 at 4K) and stabilization. File names carry the size (`…_4K.mp4`).
- **Motion data with every take:** each take records gyro, accelerometer, per-frame timing, intrinsics and OIS samples beside the raw file as `take.motion` (RawBoy Camera's `.motion` format; `HIGH_SAMPLING_RATE_SENSORS`, `STATISTICS_OIS_DATA_MODE`).
- **Stabilized export:** the graded picture goes through the same stabilizer RawBoy Camera uses (`Stabilizer`: `StabPlan` + `StabRenderer`, now in `:engine` with `MotionFormat`, `MotionSensors` and `MotionRecording`), saved as `…-stab.mp4`. Takes without usable motion data export as plain MP4s with the reason shown.
