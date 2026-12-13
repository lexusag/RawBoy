**AI denoise, experimental (macOS, web, 2026-12-13)**

- RawBoy Pro (Detail) and RawBoy Auto (Adjust) on RawBoy Desktop and RawBoy Web (browsers with WebGPU) have an **AI denoise** slider (0–100): a neural denoiser (RawNIND Linear Rec.2020, CC BY 4.0 weights) run after Luma and Color denoise and blended in by the slider, so 0 is the photo exactly as without it.
- Switching it on while Luma and Color denoise are both 0 turns Auto denoise on, since it is tuned to sit on top of RawBoy's own denoise.
- It shows in the 100% view and in exports (seamless across export tiles), not in the fit view. It is not carried over to the next photo; presets (Denoise & sharpening group) and sidecars keep it.
