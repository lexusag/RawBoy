**RawBoy Video: direct /data I/O, lossless 10-bit Bayer compression, aspect ratio fix, and Release APK (Android, 2026-12-05)**

- Fixed stretched viewfinder and playback aspect ratio on rotated sensors (`90°`/`270°` on Pixel 9 Pro) by passing upright `fullWidth`/`fullHeight` to `ViewfinderRenderer.Frame` in `RawVideoCameraController` and `RawClipPlayer`.
- Moved new take writes from `getExternalFilesDir("takes")` (Android FUSE, capped at ~126 MB/s on Pixel 9 Pro) to direct `/data` (`filesDir/takes`, full F2FS/UFS 3.1 speed) while continuing to list and play earlier external takes; Diagnostics now benchmarks both `/data` and FUSE side-by-side.
- Added fast 4-thread bit-exact lossless 10-bit Bayer compression (`PIXEL_LOSSLESS10`, same-CFA horizontal DPCM + 16-pixel block bitpacking with per-row `PACKED10` fallback), enabled by default (`L10`/`P10` toggle), cutting 4K 24 fps bitrate from ~238 MB/s down to ~115–135 MB/s with full support in `RawVideoReader` and `tools/rbraw/unpack_cdng.py`.
- Applied Camera2's `CONTROL_POST_RAW_SENSITIVITY_BOOST` gain to live monitor and playback shader exposure so indoor AE scenes display at metered brightness while keeping untouched sensor RAW on disk.
- Added `:app-video` (`RawBoy-Video-<TAG>.apk`) to `.github/workflows/release.yml` so GitHub Releases build/reuse and attach the signed RawBoy Video APK directly alongside Pro, Auto, and Camera.
