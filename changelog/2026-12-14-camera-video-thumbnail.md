**Graded RAW video thumbnails in Google Photos (Android Camera, 2026-12-14)**

- Graded video from RAW (Enhanced and the other RAW video modes) now records 8-bit HEVC, so Google Photos shows a preview for the original file, not a grey tile. The 10-bit HEVC Main10 files it wrote before had no thumbnail there, while the 8-bit stabilized copies did. Flat (Apple Log) takes stay 10-bit.
- Code: `RawVideoTake.start`; Docs: `docs/camera.md`.
