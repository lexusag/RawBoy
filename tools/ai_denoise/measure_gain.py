#!/usr/bin/env python3
"""
Measures the exported RawNIND network's output scale and offset per channel (AI_DENOISE_OUT_SCALE / _BIAS in
web/src/engine/retouch/AiDenoiser.ts and ios/Engine/app/rawboy/retouch/AiDenoiser.swift).

The network's output is a linear function of its input (about -3.2e9 times it) plus a small per-channel offset:
the offset is its response to a black frame (middle of the tile), the scale a least-squares fit of the 17x17
box-filtered output against the box-filtered input over 512 px tiles of real photos at 0.5x and 2x exposure.

Usage:
  python3 tools/ai_denoise/measure_gain.py web/models/rawnind_linear_fp16.onnx crop1.npy [crop2.npy ...]
Each .npy is an H x W x 3 float32 linear Rec.2020 crop (1.0 = clip), at least 512 x 512 (e.g. rawpy's XYZ output,
gamma (1, 1), converted to Rec.2020).
"""

import sys
import numpy as np
import onnxruntime as ort
from numpy.lib.stride_tricks import sliding_window_view


def box(a: np.ndarray, r: int = 8) -> np.ndarray:
    p = np.pad(a, ((r, r), (r, r), (0, 0)), mode="reflect")
    return sliding_window_view(p, (2 * r + 1, 2 * r + 1), axis=(0, 1)).mean(axis=(-1, -2))


def main() -> None:
    if len(sys.argv) < 3:
        raise SystemExit(__doc__)
    sess = ort.InferenceSession(sys.argv[1], providers=["CPUExecutionProvider"])

    def run(t: np.ndarray) -> np.ndarray:
        out = sess.run(None, {"input": t.transpose(2, 0, 1)[None].astype(np.float32)})[0][0]
        return out.transpose(1, 2, 0).astype(np.float64)

    bias = run(np.zeros((512, 512, 3), np.float32))[64:-64, 64:-64].reshape(-1, 3).mean(0)
    scales = []
    for path in sys.argv[2:]:
        crop = np.load(path)
        for y in range(0, crop.shape[0] - 511, 512):
            for x in range(0, crop.shape[1] - 511, 512):
                for k in (0.5, 2.0):
                    t = crop[y:y + 512, x:x + 512] * k
                    o = run(t) - bias
                    li = box(t.astype(np.float64))[64:-64, 64:-64].reshape(-1, 3)
                    lo = box(o)[64:-64, 64:-64].reshape(-1, 3)
                    scales.append((li * lo).sum(0) / (li * li).sum(0))
    scales = np.array(scales)
    print("scale", scales.mean(0), "relative spread", scales.std(0) / np.abs(scales.mean(0)))
    print("bias ", bias)


if __name__ == "__main__":
    main()
