**RawBoy Video APK builds on release only (CI, 2026-12-10)**

- `video-apk.yml` no longer runs on push to `main`; it is manual (Run workflow). The release workflow still builds and attaches `RawBoy-Video-<tag>.apk`. `ci.yml` still compiles and tests `:app-video`.
