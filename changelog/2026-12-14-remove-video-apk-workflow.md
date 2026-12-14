**Removed the manual Video APK workflow (CI, 2026-12-14)**

- Deleted `.github/workflows/video-apk.yml`. Release builds still build and attach `RawBoy-Video-<tag>.apk` in `release.yml`, and `ci.yml` still compiles and tests `:app-video`.
