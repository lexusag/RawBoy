# Face Parsing Model Export (512×512 CelebAMask-HQ)

RawBoy's skin segmenter (`web/src/engine/retouch/FaceParser.ts` and `ios/Engine/app/rawboy/retouch/FaceParser.swift`)
automatically upgrades per-face skin masks whenever an optional 512×512 19-class semantic face-parsing model is
present:

- **Web Pro**: `web/public/models/face_parsing.onnx` (loaded lazily by ONNX Runtime Web WASM)
- **macOS Desktop / iOS**: `ios/models/FaceParsing.mlpackage` (compiled to `FaceParsing.mlmodelc` in the engine bundle)

Without these optional files, both platforms transparently fall back to MediaPipe / Apple Vision refined by RawBoy's
3-channel RGB colour guided filter.

## Canonical 19-Class Output Schema

Both Web and Swift expect output tensor shape `[1, 19, H, W]` (typically `512×512` or `128×128`) in standard
CelebAMask-HQ channel order:

| Index | Label | RawBoy Handling |
|---|---|---|
| 0 | background | Excluded |
| 1 | skin | **Face skin** |
| 2, 3 | left/right brow | Excluded |
| 4, 5 | left/right eye | Excluded |
| 6 | eyeglasses | Excluded |
| 7, 8 | left/right ear | **Face skin** |
| 9 | earring | Excluded |
| 10 | nose | **Face skin** (nostrils still landmark-protected) |
| 11, 12, 13 | inner mouth, upper/lower lip | Excluded |
| 14 | neck | **Neck skin** |
| 15, 16 | necklace, cloth | Excluded |
| 17, 18 | hair, hat | Excluded |

## Exporting `jonathandinu/face-parsing` (SegFormer-B5 / MIT-style weights) or BiSeNet

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install torch transformers onnx onnxruntime coremltools
python3 tools/face_parsing/export_model.py \
  --model jonathandinu/face-parsing \
  --onnx web/public/models/face_parsing.onnx \
  --coreml ios/models/FaceParsing.mlpackage
```

`export_model.py` automatically permutes the model's label channels (using `config.id2label`) into RawBoy's canonical
CelebAMask-HQ order above and upsamples logits to `512×512` inside the graph so Web and Core ML share identical
post-processing.

> **Licensing note**: don't bundle weights before their licence is checked. CelebAMask-HQ, the dataset these 19
> classes come from, is released for non-commercial research use, and models trained on it (SegFormer and BiSeNet
> ports included) may carry that restriction or their own (SegFormer's code and weights come under NVIDIA's licence).
> RawBoy's apps are under the PolyForm Shield licence, so only weights whose terms allow that use may ship; add their
> attribution to `licenses/THIRD_PARTY_NOTICES.txt`.
