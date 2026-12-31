**Clean look (RawBoy Auto on web, Desktop and iPhone, 2026-12-31)**

- Added the **Clean** look right after **Natural** in RawBoy Auto's Color section (web, RawBoy Desktop for Windows and Mac, and iPhone; planned for RawBoy Camera and Android next).
- Targets a studio / architectural 3D-render aesthetic: zero film grain, Khronos PBR Neutral–inspired `Clean.cube` LUT (`tools/render3d_luts/generate.py`) with strictly achromatic neutral tracking and gamut-safe Oklab albedo polish, luminance-only contrast, gentle GI shadow lift with crisp contact blacks, subtle specular bloom, and edge-preserving micro-surface cleanliness (`localContrast`, `denoiseBoost`, `sharpening`).
- Display sources (JPEG/HEIC/PNG/TIFF) get zero grain and the Clean tone/colour/clarity polish without double-denoising or double-sharpening.
