"""
Makes ios/models/SelfieMulticlass.mlpackage, the Core ML form of MediaPipe's selfie multiclass segmenter that the other
apps use as it is (engine/src/main/assets/models/selfie_multiclass_256x256.tflite, Apache 2.0): background, hair, body
skin, face skin, clothes, other things worn. Video mode's Auto Cover asks it what is bare (VideoFabricFinder.swift).

    python3 -m venv venv && venv/bin/pip install coremltools ai-edge-litert tflite
    venv/bin/python tools/clothes_parsing/export_model.py

The graph is written over operator by operator, no weight is changed except for rounding to 16 bits. Also prints what
TensorFlow Lite sees in the test's picture, for VideoPipelineTests.
"""

import pathlib

import coremltools as ct
import numpy as np
import tflite
from coremltools.converters.mil import Builder as mb

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = ROOT / "engine/src/main/assets/models/selfie_multiclass_256x256.tflite"
TARGET = ROOT / "ios/models/SelfieMulticlass.mlpackage"
SIZE = 256

OPS = {v: k for k, v in vars(tflite.BuiltinOperator).items() if isinstance(v, int)}
ACTIVATIONS = {v: k for k, v in vars(tflite.ActivationFunctionType).items() if isinstance(v, int)}
PADDING = {tflite.Padding.SAME: "same", tflite.Padding.VALID: "valid"}
TYPES = {tflite.TensorType.FLOAT32: np.float32, tflite.TensorType.INT32: np.int32}


class Graph:
    """The TensorFlow Lite graph, and its tensors as they are made: channels first where they are pictures."""

    def __init__(self, data: bytes):
        self.model = tflite.Model.GetRootAsModel(data, 0)
        self.graph = self.model.Subgraphs(0)
        self.made = {}  # tensor -> (variable, whether its channels come first)

    def constant(self, t: int):
        tensor = self.graph.Tensors(t)
        buffer = self.model.Buffers(tensor.Buffer())
        if buffer.DataLength() == 0:
            return None
        return np.frombuffer(buffer.DataAsNumpy().tobytes(), TYPES[tensor.Type()]).reshape(tensor.ShapeAsNumpy())

    def first(self, t: int):
        """Tensor [t] with its channels first."""
        if t not in self.made:
            c = self.constant(t)
            return np.transpose(c, (0, 3, 1, 2)) if c.ndim == 4 else c.reshape((1, -1, 1, 1)) if c.ndim == 1 else c
        v, first = self.made[t]
        return v if first else mb.transpose(x=v, perm=[0, 3, 1, 2])

    def last(self, t: int):
        """Tensor [t] as TensorFlow has it."""
        if t not in self.made:
            return self.constant(t)
        v, first = self.made[t]
        return mb.transpose(x=v, perm=[0, 2, 3, 1]) if first else v

    def shape(self, t: int):
        return [int(n) for n in self.graph.Tensors(t).ShapeAsNumpy()]


def activated(x, kind: int):
    name = ACTIVATIONS[kind]
    if name == "NONE":
        return x
    if name == "RELU":
        return mb.relu(x=x)
    if name == "RELU6":
        return mb.relu6(x=x)
    raise ValueError(name)


def options(op, kind):
    o = kind()
    o.Init(op.BuiltinOptions().Bytes, op.BuiltinOptions().Pos)
    return o


def sampling(o) -> str:
    if o.AlignCorners():
        return "STRICT_ALIGN_CORNERS"
    return "UNALIGN_CORNERS" if o.HalfPixelCenters() else "DEFAULT"


def convert(g: Graph, op):
    code = g.model.OperatorCodes(op.OpcodeIndex())
    name = OPS[max(code.BuiltinCode(), code.DeprecatedBuiltinCode())]
    i = [int(t) for t in op.InputsAsNumpy()]
    out = int(op.Outputs(0))
    if name in ("CONV_2D", "DEPTHWISE_CONV_2D"):
        deep = name == "DEPTHWISE_CONV_2D"
        o = options(op, tflite.DepthwiseConv2DOptions if deep else tflite.Conv2DOptions)
        # O H W I; a depthwise one 1 H W O.
        w = np.transpose(g.constant(i[1]), (3, 0, 1, 2) if deep else (0, 3, 1, 2))
        extra = {"bias": g.constant(i[2])} if len(i) > 2 and i[2] >= 0 else {}
        v = mb.conv(x=g.first(i[0]), weight=w, strides=[o.StrideH(), o.StrideW()], dilations=[o.DilationHFactor(), o.DilationWFactor()],
                    pad_type=PADDING[o.Padding()], groups=w.shape[0] if deep else 1, **extra)
        g.made[out] = (activated(v, o.FusedActivationFunction()), True)
    elif name == "TRANSPOSE_CONV":
        o = options(op, tflite.TransposeConvOptions)
        n, h, w, c = g.shape(out)
        extra = {"bias": g.constant(i[3])} if len(i) > 3 and i[3] >= 0 else {}
        v = mb.conv_transpose(x=g.first(i[2]), weight=np.transpose(g.constant(i[1]), (3, 0, 1, 2)), strides=[o.StrideH(), o.StrideW()],
                              pad_type=PADDING[o.Padding()], output_shape=[n, c, h, w], **extra)
        g.made[out] = (v, True)
    elif name in ("ADD", "MUL"):
        o = options(op, tflite.AddOptions if name == "ADD" else tflite.MulOptions)
        picture = len(g.shape(out)) == 4
        a, b = ((g.first if picture else g.last)(t) for t in i)
        v = (mb.add if name == "ADD" else mb.mul)(x=a, y=b)
        g.made[out] = (activated(v, o.FusedActivationFunction()), picture)
    elif name == "RESHAPE":
        g.made[out] = (mb.reshape(x=g.last(i[0]), shape=g.shape(out)), False)
    elif name == "TRANSPOSE":
        g.made[out] = (mb.transpose(x=g.last(i[0]), perm=[int(n) for n in g.constant(i[1])]), False)
    elif name == "SOFTMAX":
        assert options(op, tflite.SoftmaxOptions).Beta() == 1
        g.made[out] = (mb.softmax(x=g.last(i[0]), axis=-1), False)
    elif name == "SUM":
        o = options(op, tflite.ReducerOptions)
        g.made[out] = (mb.reduce_sum(x=g.last(i[0]), axes=[int(n) for n in np.atleast_1d(g.constant(i[1]))], keep_dims=o.KeepDims()), False)
    elif name in ("RESIZE_BILINEAR", "RESIZE_NEAREST_NEIGHBOR"):
        _, h, w, _ = g.shape(out)
        x = g.first(i[0])
        if name == "RESIZE_BILINEAR":
            v = mb.resize_bilinear(x=x, target_size_height=h, target_size_width=w, sampling_mode=sampling(options(op, tflite.ResizeBilinearOptions)))
        else:
            assert h % x.shape[2] == 0 and w % x.shape[3] == 0
            v = mb.upsample_nearest_neighbor(x=x, scale_factor_height=h // x.shape[2], scale_factor_width=w // x.shape[3])
        g.made[out] = (v, True)
    else:
        raise ValueError(name)


def test_picture() -> np.ndarray:
    """The figure that testTheModelTellsSkinFromClothes draws: a head, a neck, bare arms and a blue shirt."""
    y, x = (np.mgrid[0:SIZE, 0:SIZE].astype(np.float32) + 0.5) / SIZE
    picture = np.stack([0.55 + 0.2 * y, 0.62 + 0.15 * y, 0.7 + 0.1 * x], -1)

    def disc(cx, cy, rx, ry):
        return ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2 < 1

    def put(where, colour):
        picture[where] = np.array(colour)[None] * (0.85 + 0.3 * (1 - x[where]))[:, None]

    skin = (0.85, 0.62, 0.5)
    put(disc(0.5, 0.25, 0.15, 0.19), (0.22, 0.13, 0.08))
    put((abs(x - 0.5) < 0.06) & (y > 0.35) & (y < 0.55), skin)
    put(disc(0.5, 0.82, 0.33, 0.36) & (y > 0.46), (0.15, 0.25, 0.55))
    put(disc(0.5, 0.46, 0.1, 0.09), skin)
    put(disc(0.5, 0.27, 0.105, 0.145), skin)
    for side in (-1, 1):
        put(disc(0.5 + side * 0.04, 0.25, 0.016, 0.009), (0.1, 0.08, 0.08))
        put(disc(0.5 + side * 0.04, 0.225, 0.022, 0.005), (0.2, 0.12, 0.08))
        put(disc(0.5 + side * 0.3, 0.75, 0.05, 0.25), skin)
    put(disc(0.5, 0.345, 0.035, 0.01), (0.7, 0.25, 0.25))
    put(disc(0.5, 0.3, 0.012, 0.02), (0.75, 0.5, 0.4))
    return (np.clip(np.round(picture * 255), 0, 255) / 255).astype(np.float32)[None]


def main():
    data = SOURCE.read_bytes()

    @mb.program(input_specs=[mb.TensorSpec(shape=(1, 3, SIZE, SIZE))], opset_version=ct.target.macOS13)
    def program(picture):
        g = Graph(data)
        g.made[int(g.graph.Inputs(0))] = (picture, True)
        for k in range(g.graph.OperatorsLength()):
            convert(g, g.graph.Operators(k))
        return mb.identity(x=g.first(int(g.graph.Outputs(0))), name="classes")

    model = ct.convert(program, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS13, compute_precision=ct.precision.FLOAT16,
                       inputs=[ct.ImageType(name="picture", shape=(1, 3, SIZE, SIZE), scale=1 / 255, color_layout=ct.colorlayout.RGB)])
    model.author = "Google (MediaPipe), Apache 2.0"
    model.short_description = "Selfie multiclass segmenter: background, hair, body skin, face skin, clothes, others"
    model.save(str(TARGET))

    from ai_edge_litert.interpreter import Interpreter

    lite = Interpreter(model_content=data)
    lite.allocate_tensors()
    lite.set_tensor(lite.get_input_details()[0]["index"], test_picture())
    lite.invoke()
    out = lite.get_tensor(lite.get_output_details()[0]["index"])[0]
    kinds = out.argmax(-1)
    print("shares", (np.bincount(kinds.ravel(), minlength=6) / kinds.size).round(3).tolist())
    for row in range(8, SIZE, 16):
        print("".join(str(k) for k in kinds[row, 8::16]))


if __name__ == "__main__":
    main()
