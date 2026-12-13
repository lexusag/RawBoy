#!/usr/bin/env python3
"""
Clean-room exporter for the RawNIND Linear Rec.2020 U-Net denoiser (Brummer & De Vleeschouwer, 2025;
pretrained weights dual-licensed GPL-3.0 + CC-BY-4.0, used here under CC-BY-4.0).

Exports two artifacts, both with FP32 compute (required: the network's activations and its output, about -3.2e9
times the input, are far beyond FP16's 65504 range):
  1. web/models/rawnind_linear_fp16.onnx     (ONNX, opset 17, FP16-stored weights, float32 I/O [1, 3, 512, 512], ~15.5 MB)
  2. ios/models/RawNindLinear.mlpackage      (Core ML MLProgram, macOS 14+, FP32 weights and compute, ~31 MB)

The apps undo the output's scale and offset with fixed per-channel constants (AiDenoiser.ts/.swift): re-measure them
with measure_gain.py after any re-export. Provenance and the measurement: README.md here.

Usage:
  python3 tools/ai_denoise/export_rawnind.py <source_weights.onnx_or_pth>
"""

import os
import sys
import numpy as np
import onnx
from onnx import helper, numpy_helper, TensorProto
import onnxruntime as ort
import torch
import torch.nn as nn
import coremltools as ct


class LinearUNet(nn.Module):
    """4-pool U-Net (3 -> 32 -> 64 -> 128 -> 256 -> 512 -> 32 -> 3) with LeakyReLU(0.2)."""

    def __init__(self) -> None:
        super().__init__()
        self.convs1 = self._block(3, 32)
        self.convs2 = self._block(32, 64)
        self.convs3 = self._block(64, 128)
        self.convs4 = self._block(128, 256)
        self.bottom = self._block(256, 512)
        self.pool = nn.MaxPool2d(2, 2)
        self.up1 = nn.ConvTranspose2d(512, 256, 2, stride=2)
        self.tconvs1 = self._block(512, 256)
        self.up2 = nn.ConvTranspose2d(256, 128, 2, stride=2)
        self.tconvs2 = self._block(256, 128)
        self.up3 = nn.ConvTranspose2d(128, 64, 2, stride=2)
        self.tconvs3 = self._block(128, 64)
        self.up4 = nn.ConvTranspose2d(64, 32, 2, stride=2)
        self.tconvs4 = self._block(64, 32)
        self.output_module = nn.Sequential(nn.Conv2d(32, 3, 1))

    @staticmethod
    def _block(c_in: int, c_out: int) -> nn.Sequential:
        return nn.Sequential(
            nn.Conv2d(c_in, c_out, 3, padding=1),
            nn.LeakyReLU(0.2, inplace=False),
            nn.Conv2d(c_out, c_out, 3, padding=1),
            nn.LeakyReLU(0.2, inplace=False),
        )

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        e1 = self.convs1(x)
        e2 = self.convs2(self.pool(e1))
        e3 = self.convs3(self.pool(e2))
        e4 = self.convs4(self.pool(e3))
        b = self.bottom(self.pool(e4))
        d1 = self.tconvs1(torch.cat([self.up1(b), e4], dim=1))
        d2 = self.tconvs2(torch.cat([self.up2(d1), e3], dim=1))
        d3 = self.tconvs3(torch.cat([self.up3(d2), e2], dim=1))
        d4 = self.tconvs4(torch.cat([self.up4(d3), e1], dim=1))
        return self.output_module(d4)


def load_weights(model: LinearUNet, src: str) -> None:
    if src.endswith(".onnx"):
        m = onnx.load(src)
        sd = {i.name: torch.from_numpy(numpy_helper.to_array(i).copy()) for i in m.graph.initializer}
    else:
        ckpt = torch.load(src, map_location="cpu", weights_only=True)
        sd = ckpt.get("state_dict", ckpt.get("model", ckpt))
    model.load_state_dict(sd, strict=True)


def compress_onnx_weights_fp16(fp32_path: str, fp16_path: str) -> None:
    """Stores float32 initializers as float16 and inserts Cast(to=FLOAT) so compute stays float32."""
    m = onnx.load(fp32_path)
    cast_nodes = []
    new_inits = []
    cast_map: dict[str, str] = {}

    for init in m.graph.initializer:
        if init.data_type == TensorProto.FLOAT:
            arr = numpy_helper.to_array(init).astype(np.float16)
            fp16_name = init.name + "_f16"
            new_inits.append(numpy_helper.from_array(arr, name=fp16_name))
            cast_out = init.name + "_f32"
            cast_nodes.append(helper.make_node("Cast", [fp16_name], [cast_out], to=TensorProto.FLOAT))
            cast_map[init.name] = cast_out
        else:
            new_inits.append(init)

    del m.graph.initializer[:]
    m.graph.initializer.extend(new_inits)
    for node in m.graph.node:
        for idx, inp in enumerate(node.input):
            if inp in cast_map:
                node.input[idx] = cast_map[inp]
    # Prepend Cast nodes before compute nodes.
    orig_nodes = list(m.graph.node)
    del m.graph.node[:]
    m.graph.node.extend(cast_nodes)
    m.graph.node.extend(orig_nodes)
    onnx.checker.check_model(m)
    onnx.save(m, fp16_path)


def main() -> None:
    if len(sys.argv) < 2:
        raise SystemExit("Usage: export_rawnind.py <source_weights.onnx_or_pth>")
    src = sys.argv[1]
    repo = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
    web_out = os.path.join(repo, "web", "models", "rawnind_linear_fp16.onnx")
    ios_out = os.path.join(repo, "ios", "models", "RawNindLinear.mlpackage")
    os.makedirs(os.path.dirname(web_out), exist_ok=True)
    os.makedirs(os.path.dirname(ios_out), exist_ok=True)

    model = LinearUNet().eval()
    load_weights(model, src)

    dummy = torch.full((1, 3, 512, 512), 0.18, dtype=torch.float32)
    with torch.no_grad():
        ref = model(dummy).numpy()

    # 1. Export FP32 ONNX then compress weights to FP16 (FP32 compute).
    tmp_fp32 = "/tmp/rawnind_linear_fp32.onnx"
    torch.onnx.export(
        model,
        dummy,
        tmp_fp32,
        input_names=["input"],
        output_names=["output"],
        opset_version=17,
        dynamo=False,
    )
    compress_onnx_weights_fp16(tmp_fp32, web_out)

    sess = ort.InferenceSession(web_out, providers=["CPUExecutionProvider"])
    out_onnx = sess.run(None, {"input": dummy.numpy()})[0]
    gain_ref = float(dummy.numpy().mean() / ref.mean())
    gain_onnx = float(dummy.numpy().mean() / out_onnx.mean())
    mae = float(np.mean(np.abs(ref * gain_ref - out_onnx * gain_onnx)))
    print(f"ONNX FP16-weights: {os.path.getsize(web_out) / 1e6:.2f} MB, gain-matched MAE vs PyTorch FP32: {mae:.6f}")
    assert np.isfinite(out_onnx).all(), "Non-finite values in ONNX output!"
    assert mae < 1e-3, f"ONNX FP16 weight error too large: {mae}"

    # 2. Export Core ML MLProgram (FP32 compute so intermediate decoder activations never overflow FP16).
    traced = torch.jit.trace(model, dummy)
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input", shape=(1, 3, 512, 512), dtype=np.float32)],
        outputs=[ct.TensorType(name="output", dtype=np.float32)],
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS14,
        compute_precision=ct.precision.FLOAT32,
    )
    mlmodel.author = "RawNIND (Benoit Brummer & Christophe De Vleeschouwer, 2025)"
    mlmodel.license = "CC-BY-4.0"
    mlmodel.short_description = "Linear Rec.2020 raw image denoiser (UtNet2, 512x512, FP32 compute)"
    mlmodel.save(ios_out)

    # Check weight size on disk
    weight_bin = os.path.join(ios_out, "Data", "com.apple.CoreML", "weights", "weight.bin")
    print(f"CoreML weight.bin: {os.path.getsize(weight_bin) / 1e6:.2f} MB")


if __name__ == "__main__":
    main()
