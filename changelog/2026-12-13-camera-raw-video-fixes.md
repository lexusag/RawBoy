**Camera: RAW video review fixes (Android, 2026-12-13)**

- Graded RAW video: fixed double-cropping in portrait 16:9 and aspect-ratio stretching in landscape when `RawVideoFrameRenderer` developed from the viewfinder's `ShaderParams`.
- Manual ISO/shutter in RAW video: takeover now holds the video's current brightness instead of jumping on `postRawBoost` or EV compensation.
- RAW video fallback: a failed RAW session now falls back cleanly to the full ISP video configuration (16:9, HLG10, 4K) in a single start instead of racing or staying on the 4:3 photo stream.
- RAW video now writes geotag coordinates when Geotag is enabled, pairs per-frame levels by sensor timestamp, sheds viewfinder resolution to 0.5× alongside the ≥ 12 fps cap when recording under load, and refreshes the internal gallery and thumbnail when Enhanced stabilization finishes (including in Stabilized only mode).
