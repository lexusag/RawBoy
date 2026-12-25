**RawBoy Camera and RawBoy Video: less work per frame (Android, 2026-12-25)**

- The live picture looks the same and takes less GPU time and memory traffic, which should leave a hot phone more room before it slows the viewfinder down or drops frames. Not yet measured on a phone.
- While RAW video records, the viewfinder uses the recorder's copy of each frame instead of making its own (25 MB a frame at 12 MP).
- The viewfinder no longer develops the same camera frame again when only its automatic settings changed.
