# AI denoise (Desktop & Web, Pro & Auto)

- Added **AI denoise** (`0–100`) to RawBoy Pro (Detail tab) and RawBoy Auto (detail view & batch export) on **RawBoy Desktop** (Core ML, `RawNindLinear.mlpackage`) and **RawBoy Web** (ONNX Runtime WebGPU/WASM, `rawnind_linear_fp16.onnx`, 15 MB).
- Runs RawNIND Linear Rec.2020 (CC-BY-4.0 weights, clean-room FP32-compute export) **stacked after RawBoy's wavelet/Auto denoise**, so coarse demosaiced colour blotches are cleared first and the neural model removes fine residual grain without turning textures waxy.
- Supports live fit preview, 100% zoom detail tiles (cached so dragging AI denoise blends instantly), full-resolution tiled export, presets (`Denoise & sharpening` group), and XMP sidecars. In Pro, raising AI denoise while Luma and Colour denoise are both 0 automatically enables Auto denoise underneath on RAW files.
