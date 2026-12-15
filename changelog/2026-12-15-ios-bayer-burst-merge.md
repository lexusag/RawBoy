**Bayer burst merge, highlight bracket & stability advisor (iOS Camera, 2026-12-15)**

- Added **Burst merge** (4 or 8 frames, off by default) for Bayer RAW under **Settings › Saving › RAW** to merge multiple frames for cleaner shadows.
- Added experimental **Highlight bracket** (adds two −2 EV tail frames and extends 16-bit DNG highlight headroom).
- Added a radial shutter progress ring and top-bar frame/time counter during multi-frame captures; tapping the shutter again mid-burst (or reaching critical heat) stops after the current bracket chunk and saves all frames captured so far.
- Added a subtle CoreMotion stability hint (**Handheld** / **Braced** / **Tripod**) advising shutter ceiling and frame count when Bayer burst merge is active without overriding manual settings.
