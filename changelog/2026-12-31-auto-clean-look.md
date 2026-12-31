**Clean look (RawBoy Auto on Web & Desktop, 2026-12-31)**

- Added the **Clean** look right after **Natural** in RawBoy Auto's Color section (Web, RawBoy Desktop for Windows, and RawBoy Desktop for Mac; planned for RawBoy Camera next).
- Targets a studio / architectural 3D-render aesthetic: zero film grain, Khronos PBR Neutral–inspired `Clean.cube` LUT (`tools/render3d_luts/generate.py`) with strictly achromatic neutral tracking and gamut-safe Oklab albedo polish, luminance-only contrast, gentle GI shadow lift with crisp contact blacks, subtle specular bloom, and edge-preserving micro-surface cleanliness (`localContrast`, `denoiseBoost`, `sharpening`).
- Display sources (JPEG/HEIC/PNG/TIFF) get zero grain and the Clean tone/colour/clarity polish without double-denoising or double-sharpening.
