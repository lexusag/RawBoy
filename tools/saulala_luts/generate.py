# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy"]
# ///
"""
Generates <repo>/luts/Movie Green V2.cube and Redscale V2.cube.

They are two sauces of Saulala (https://app.saulala.com/, AgX picture formation by Troy James Sobotka and Oleksii
Mitskevych): "Confusing Circularity" and "Juicy Watermelon", as a 33-point LUT from sRGB to sRGB.

Redscale V2 is then boosted with RawBoy's Exposure +1.5, Contrast +100 and Saturation +100: each node goes back
through RawBoy's AgX (the inverse of `develop()` in shaders/develop.glsl) to scene-linear light, is adjusted as the
shader does it, and is rendered again. The constants below are the shader's at the time of the boost: the files stay
reproducible even if the shader changes.

    uv run tools/saulala_luts/generate.py
"""

from pathlib import Path

import numpy as np

LUT_DIR = Path(__file__).resolve().parents[2] / "luts"
LUT_SIZE = 33
LUMA_709 = np.array([0.2126, 0.7152, 0.0722])


def matrix(values):
    """Row-major, as the Saulala app writes its matrices."""
    return np.array([float(v) for v in values.split()]).reshape(3, 3)


def srgb_to_linear(x):
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(x):
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * x ** (1 / 2.4) - 0.055)


# --- Saulala

IDENTITY = "1 0 0 0 1 0 0 0 1"

SAUCES = {
    "Movie Green V2": dict(
        title="Confusing Circularity",
        description="A strong, cool tint with a bit of warmth",
        m2="0.980392 0.0196078 0.0 0.0909091 0.454545 0.454545 0.0 0.0 1.0",
        m3="1.0 0.0 0.0 0.0909091 0.909091 0.0 0.0909091 0.0 0.909091",
        post=lambda c: np.maximum(c * [0.6, 1.0, 0.9], 0.0) ** [1.2, 1.05, 0.98],
        offset=[0.0, 0.003, 0.003],
    ),
    "Redscale V2": dict(
        title="Juicy Watermelon",
        description="A familiar red with a special tint",
        pre=lambda c: np.stack([c[:, 0] + c[:, 1] + c[:, 2] * 0.25, c[:, 1] * 0.3, c[:, 2] * 0.2], axis=1),
        m0="1.0 0.0 0.0 0.0 0.666667 0.333333 0.0 0.166667 0.833333",
        m2="0.944954 0.0275229 0.0275229 0.0275229 0.944954 0.0275229 0.0275229 0.0275229 0.944954",
        post=lambda c: c * [0.55, 0.9, 0.55],
        offset=[0.0, 0.0, 0.02],
        boost=dict(exposure=1.5, contrast=100, saturation=100),
    ),
}

SRGB_TO_XYZ = np.array([
    [0.4124564, 0.3575761, 0.1804375],
    [0.2126729, 0.7151522, 0.0721750],
    [0.0193339, 0.1191920, 0.9503041],
])
XYZ_TO_EGAMUT = np.array([
    [1.9321369, -0.64595693, -0.17487784],
    [-0.5287638, 1.3492264, 0.14079998],
    [0.06574403, 0.13226964, 0.7393939],
])
SAULALA_INSET = matrix("0.980583 0.00970874 0.00970874 0.00970874 0.980583 0.00970874 0.00970874 0.00970874 0.980583")
TWIST = matrix("1 0 0 0.0291262 0.970874 0 0 0 1")


def smoothstep(edge0, edge1, x):
    t = np.clip((x - edge0) / (edge1 - edge0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def saturation_mask(c):
    high = c.max(axis=1, keepdims=True)
    low = c.min(axis=1, keepdims=True)
    return np.where(high > 1e-10, (high - low) / np.where(high > 1e-10, high, 1.0), 0.0)


def pre_saturation(c, amount):
    luma = (c * LUMA_709).sum(axis=1, keepdims=True)
    ratio = c / (luma + 1e-6)
    return np.where(ratio >= 1.0, 1.0 + amount * (ratio - 1.0), np.maximum(ratio, 0.0) ** amount) * luma


def saulala(linear, sauce):
    """Linear sRGB (n, 3) -> the sauce's picture, display encoded with gamma 2.2."""
    c = np.maximum(linear @ (XYZ_TO_EGAMUT @ SRGB_TO_XYZ).T, 0.0)
    c = pre_saturation(c, 1.5)
    # Twist the reds, more the brighter the pixel
    average = np.maximum((c * 0.33333333).sum(axis=1, keepdims=True), 0.0)
    weight = (average / (average + 1.16820931127)) ** 1.1
    c = (1.0 - weight) * c + weight * (c @ TWIST.T)
    if "pre" in sauce:
        c = sauce["pre"](c)
    c = c @ matrix(sauce.get("m0", IDENTITY)).T
    c = c @ SAULALA_INSET.T

    formed = np.maximum(c * 13.0 + 0.001, 0.0) ** 0.2
    # Saturation shaping, from the values before compression
    luma = (c * LUMA_709).sum(axis=1, keepdims=True)
    chroma = saturation_mask(c)
    amount = np.clip((1.0 - chroma) * (smoothstep(0.0, 1.0, luma) ** 0.1 - (1.0 - chroma)) * 0.95 + 0.05, 0.0, 1.0)
    grey = (formed * LUMA_709).sum(axis=1, keepdims=True)
    formed = (1.0 - amount) * formed + amount * (-1.5 * grey + 2.5 * formed)

    c = 10.0 / 10.0 ** np.clip(formed, 0.0, 1e9)  # log inversion
    c = c @ matrix(sauce["m2"]).T
    c = c @ matrix(sauce.get("m3", IDENTITY)).T
    c = 1.0 / 10.0 ** c
    c = np.clip(sauce["post"](c), 0.0, 1.0)
    offset = np.array(sauce["offset"])
    c = np.clip((c + offset) * (1.0 - offset), 0.0, 1.0)
    return np.clip(c ** (1 / 2.2), 0.0, 1.0)


# --- RawBoy's AgX, from shaders/develop.glsl. GLSL mat3s are column-major, so each inner list is one column.

AGX_INSET = np.array([
    [0.856627153315983, 0.137318972929847, 0.11189821299995],
    [0.0951212405381588, 0.761241990602591, 0.0767994186031903],
    [0.0482516061458583, 0.101439036467562, 0.811302368396859],
]).T
AGX_OUTSET = np.array([
    [1.1271005818144368, -0.1413297634984383, -0.14132976349843826],
    [-0.11060664309660323, 1.157823702216272, -0.11060664309660294],
    [-0.016493938717834573, -0.016493938717834257, 1.2519364065950405],
]).T
REC2020_TO_REC709 = np.array([
    [1.6604910021, -0.1245504745, -0.0181507634],
    [-0.5876411388, 1.1328998971, -0.1005788980],
    [-0.0728498633, -0.0083494226, 1.1187296614],
]).T
LUMA_2020 = np.array([0.2627, 0.6780, 0.0593])
AGX_MIN_EV = -12.47393
AGX_MAX_EV = 4.026069
AGX_PIVOT = (np.log2(0.18) - AGX_MIN_EV) / (AGX_MAX_EV - AGX_MIN_EV)
GAMUT_THRESHOLD = np.array([0.8, 0.85, 0.85])
GAMUT_LIMIT = np.array([1.6, 1.1, 1.15])
GAMUT_POWER = 1.2


def agx_sigmoid(x):
    x2 = x * x
    x4 = x2 * x2
    return (15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4
            - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232)


SIGMOID_X = np.linspace(0.0, 1.0, 100000)  # fine enough to give the file back to the last digit
SIGMOID_Y = agx_sigmoid(SIGMOID_X)


def agx_inverse(srgb):
    """RawBoy's sRGB output -> scene-linear Rec.2020, at default settings."""
    c = srgb_to_linear(srgb) @ np.linalg.inv(REC2020_TO_REC709).T
    c = np.maximum(c, 0.0) ** (1 / 2.2)
    c = c @ np.linalg.inv(AGX_OUTSET).T
    c = np.interp(np.clip(c, SIGMOID_Y[0], SIGMOID_Y[-1]), SIGMOID_Y, SIGMOID_X)
    c = np.exp2(c * (AGX_MAX_EV - AGX_MIN_EV) + AGX_MIN_EV)
    return c @ np.linalg.inv(AGX_INSET).T


def saturate_by_purity(c, amount):
    """Saturation that stops short of pushing a channel below zero."""
    y = (c @ LUMA_2020)[:, None]
    low = c.min(axis=1, keepdims=True)
    headroom = np.maximum(y / np.maximum(y - low, 1e-10) - 1.0, 0.0)
    extra = amount - 1.0
    knee = 0.8 * headroom
    rest = np.maximum(headroom - knee, 1e-10)
    limited = np.where(extra > knee, knee + rest * (1.0 - np.exp(-(extra - knee) / rest)), extra)
    return np.maximum(y + (c - y) * (1.0 + limited), 0.0)


def compress_gamut(c):
    achromatic = c.max(axis=1, keepdims=True)
    distance = (achromatic - c) / np.where(achromatic <= 0.0, 1.0, achromatic)
    reach = ((1.0 - GAMUT_THRESHOLD) / (GAMUT_LIMIT - GAMUT_THRESHOLD)) ** -GAMUT_POWER - 1.0
    scale = (GAMUT_LIMIT - GAMUT_THRESHOLD) / reach ** (1.0 / GAMUT_POWER)
    n = np.maximum(distance - GAMUT_THRESHOLD, 0.0) / scale
    compressed = GAMUT_THRESHOLD + scale * n / (1.0 + n ** GAMUT_POWER) ** (1.0 / GAMUT_POWER)
    distance = np.where(distance >= GAMUT_THRESHOLD, compressed, distance)
    return np.where(achromatic > 0.0, achromatic - distance * achromatic, c)


def boost(srgb, exposure, contrast, saturation):
    """RawBoy's Exposure, Contrast and Saturation sliders applied to a finished sRGB picture."""
    c = agx_inverse(srgb) * 2.0 ** exposure
    c = saturate_by_purity(c, 1.0 + saturation / 100.0)
    c = np.log2(np.maximum(c @ AGX_INSET.T, 1e-10))
    c = np.clip((c - AGX_MIN_EV) / (AGX_MAX_EV - AGX_MIN_EV), 0.0, 1.0)
    c = np.clip((c - AGX_PIVOT) * 2.0 ** (contrast / 100.0 * 0.7) + AGX_PIVOT, 0.0, 1.0)
    c = agx_sigmoid(c) @ AGX_OUTSET.T
    c = np.maximum(c, 0.0) ** 2.2 @ REC2020_TO_REC709.T
    return linear_to_srgb(np.clip(compress_gamut(c), 0.0, 1.0))


def make_table(sauce):
    v = np.linspace(0.0, 1.0, LUT_SIZE)
    b, g, r = np.meshgrid(v, v, v, indexing="ij")
    grid = np.stack([r, g, b], axis=-1).reshape(-1, 3)  # red changes fastest, as .cube wants
    table = saulala(srgb_to_linear(grid), sauce)
    if "boost" in sauce:
        # The boost was applied to the written LUT, so it starts from the values as the file holds them.
        table = boost(np.round(table, 6), **sauce["boost"])
    return table


def write_cube(path, table, sauce):
    title = f"{sauce['title']} (Rec.709 / sRGB)"
    header = [
        f"# Created by Antigravity for {title}",
        "# AgX Picture Formation LUT based on Troy James Sobotka & Oleksii Mitskevych (Saulala)",
        "# Author: Oleksii Mitskevych",
        f"# Description: {sauce['description']}",
        "# Input: Standard Rec.709 / sRGB (0-1)",
        "# Output: AgX Display sRGB (Gamma 2.2)",
        f'TITLE "{title}"',
        f"LUT_3D_SIZE {LUT_SIZE}",
        "DOMAIN_MIN 0.0 0.0 0.0",
        "DOMAIN_MAX 1.0 1.0 1.0",
        "",
    ]
    rows = [f"{r:.6f} {g:.6f} {b:.6f}" for r, g, b in table]
    path.write_text("\n".join(header + rows) + "\n", newline="\n")


def main():
    for name, sauce in SAUCES.items():
        path = LUT_DIR / f"{name}.cube"
        write_cube(path, make_table(sauce), sauce)
        print(path)


if __name__ == "__main__":
    main()
