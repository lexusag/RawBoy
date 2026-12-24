# AI denoise model

RawBoy Pro's and Auto's **AI denoise** (RawBoy Desktop for the Mac and Windows, RawBoy Web with WebGPU) runs the RawNIND Linear Rec.2020
denoiser (Brummer & De Vleeschouwer, "Learning Joint Denoising, Demosaicing, and Compression from the Raw Natural Image
Noise Dataset", arXiv:2501.08924). Its pretrained weights are dual-licensed GPL-3.0 + CC BY 4.0
(github.com/trougnouf/rawnind_jddc README); RawBoy uses them under **CC BY 4.0** only, with the attribution and the
changes in `licenses/THIRD_PARTY_NOTICES.txt`. No RawNIND code is used: `export_rawnind.py` describes the plain U-Net
the checkpoint fits.

## Files

| File | What |
|---|---|
| `web/models/rawnind_linear_fp16.onnx` | ONNX, FP16-stored weights cast to FP32, FP32 compute, 15.5 MB; copied into the web build by `vite.config.ts`; RawBoy Desktop for Windows runs it in ONNX Runtime with DirectML (`windows/crates/rawboy-ai`) |
| `ios/models/RawNindLinear.mlpackage` | Core ML MLProgram, FP32 weights and compute, 31 MB; bundled in `RawBoyEngineMac` |
| `export_rawnind.py` | makes both from the checkpoint |
| `measure_gain.py` | measures the output scale and offset the apps undo |

**To fill in when the checkpoint is next exported:** the checkpoint's file name, its URL in the authors' Google Drive
folder and its SHA-256. They weren't recorded for the current files.

## Output scale

The exported network's output is its input times about **-3.2e9**, plus a small per-channel offset; it is linear to
within about 1% (measured 2026-12-13 on 512 px tiles of two GFX RAFs, `DSCF1837` and `DSCF3861` from the project
files, at 0.5x and 2x exposure: spread 0.6-1.5% between tiles). The apps undo it with fixed constants
(`AI_DENOISE_OUT_SCALE` / `_BIAS`, `AiDenoiser.outScale` / `outBias`):

| | R | G | B |
|---|---|---|---|
| scale | -3.15272e9 | -3.16258e9 | -3.18667e9 |
| offset | -2.93917e5 | -2.67516e5 | -1.36206e5 |

After that, the mean level of a tile stays within about 1% of the input's (3% in the blue of a very dark frame).
The first version matched each call's mean to its input instead. That gave every export tile its own brightness, and
it could not cope with the sign of the scale on dark tiles. Re-run `measure_gain.py` after any re-export.

## Tiling

The network's padding shows up to ~80 px inside a tile's edge: the result at a pixel differs by < 0.03% of the
signal's spread at 64 px from the edge and is identical from ~96 px. So the apps use 512 px tiles that discard 64 px at
inner edges and cross-fade over 32 px (overlap ≥ 160). Every region (export tile, 100% view) is fetched with
`AI_DENOISE_MARGIN` (96 px) more source pixels on top of the wavelet denoise's margin. The result is then the same
however the image is cut, which `AiDenoiser.test.ts` / `AiDenoiserTests.swift` check with a stand-in network.

## Order

The network runs on the output of RawBoy's wavelet (Luma/Colour) denoise. Run alone, on the raw decode, it looked bad
(the owner's test). Its result is blended with that output by the slider, and the develop then runs as usual with the
shader's fine colour stages (`uDenoisePre`). So 0 is exactly the render without AI.
