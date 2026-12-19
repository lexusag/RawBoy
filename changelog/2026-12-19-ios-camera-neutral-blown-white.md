**Blown highlights stay white (iOS Camera, 2026-12-19)**

- A lamp that clipped in a Night or DR burst came out pink or violet: merged shots clip every channel at one lower raw level, which the white balance turns magenta, and the highlight blend never fired because it looked for the camera's nominal clip. The decoder now finds each channel's real clip from the pixels (a pile of equal values with nothing above it) and blends blown pixels to neutral from there. Camera shots only; Pro, Auto and Desktop decode as before. Host test: `tools/clip_plateau/run.sh`.
