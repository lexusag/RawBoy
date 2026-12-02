#!/usr/bin/env python3
"""
Export a HuggingFace semantic face-parsing model (e.g. jonathandinu/face-parsing SegFormer)
to RawBoy's canonical 19-class CelebAMask-HQ schema for both Web (ONNX) and macOS/iOS (Core ML).

Usage:
  python3 tools/face_parsing/export_model.py \
    --model jonathandinu/face-parsing \
    --onnx web/public/models/face_parsing.onnx \
    --coreml ios/models/FaceParsing.mlpackage
"""

import argparse
from pathlib import Path
import torch
import torch.nn as nn
import torch.nn.functional as F

CANONICAL_LABELS = [
    "background",
    "skin",
    "l_brow",
    "r_brow",
    "l_eye",
    "r_eye",
    "eye_g",
    "l_ear",
    "r_ear",
    "ear_r",
    "nose",
    "mouth",
    "u_lip",
    "l_lip",
    "neck",
    "neck_l",
    "cloth",
    "hair",
    "hat",
]

ALIASES = {
    "bg": "background",
    "eyeglasses": "eye_g",
    "glasses": "eye_g",
    "earring": "ear_r",
    "ear_ring": "ear_r",
    "necklace": "neck_l",
    "upper_lip": "u_lip",
    "lower_lip": "l_lip",
    "inner_mouth": "mouth",
}


def build_channel_permutation(id2label: dict[int, str]) -> list[int]:
    """Maps canonical CelebAMask-HQ indices -> source model channel indices."""
    norm_to_src: dict[str, int] = {}
    for idx, name in id2label.items():
        key = name.strip().lower().replace(" ", "_")
        key = ALIASES.get(key, key)
        norm_to_src[key] = int(idx)
    perm = []
    for target in CANONICAL_LABELS:
        if target not in norm_to_src:
            raise ValueError(f"Source model id2label missing required class '{target}': {id2label}")
        perm.append(norm_to_src[target])
    return perm


class CanonicalFaceParserWrapper(nn.Module):
    def __init__(self, base_model: nn.Module, perm: list[int], out_size: int = 512):
        super().__init__()
        self.base_model = base_model
        self.register_buffer("perm", torch.tensor(perm, dtype=torch.long))
        self.out_size = out_size

    def forward(self, pixel_values: torch.Tensor) -> torch.Tensor:
        logits = self.base_model(pixel_values=pixel_values).logits
        logits = logits.index_select(1, self.perm)
        if logits.shape[-2] != self.out_size or logits.shape[-1] != self.out_size:
            logits = F.interpolate(logits, size=(self.out_size, self.out_size), mode="bilinear", align_corners=False)
        return logits


def main() -> None:
    parser = argparse.ArgumentParser(description="Export canonical 19-class 512x512 face parser for RawBoy.")
    parser.add_argument("--model", default="jonathandinu/face-parsing", help="HuggingFace model repo or local path")
    parser.add_argument("--size", type=int, default=512, help="Square input/output resolution (default: 512)")
    parser.add_argument("--onnx", type=Path, help="Output ONNX path (e.g. web/public/models/face_parsing.onnx)")
    parser.add_argument("--coreml", type=Path, help="Output Core ML path (e.g. ios/models/FaceParsing.mlpackage)")
    args = parser.parse_args()

    from transformers import AutoModelForSemanticSegmentation

    base = AutoModelForSemanticSegmentation.from_pretrained(args.model)
    base.eval()
    perm = build_channel_permutation(base.config.id2label)
    wrapper = CanonicalFaceParserWrapper(base, perm, out_size=args.size).eval()
    dummy = torch.randn(1, 3, args.size, args.size)

    if args.onnx:
        args.onnx.parent.mkdir(parents=True, exist_ok=True)
        torch.onnx.export(
            wrapper,
            dummy,
            str(args.onnx),
            input_names=["pixel_values"],
            output_names=["logits"],
            opset_version=17,
            do_constant_folding=True,
        )
        print(f"Wrote ONNX model to {args.onnx}")

    if args.coreml:
        import coremltools as ct

        args.coreml.parent.mkdir(parents=True, exist_ok=True)
        traced = torch.jit.trace(wrapper, dummy)
        mlmodel = ct.convert(
            traced,
            inputs=[ct.TensorType(name="pixel_values", shape=dummy.shape)],
            outputs=[ct.TensorType(name="logits")],
            compute_precision=ct.precision.FLOAT16,
            minimum_deployment_target=ct.target.macOS14,
        )
        mlmodel.save(str(args.coreml))
        print(f"Wrote Core ML package to {args.coreml}")


if __name__ == "__main__":
    main()
