"""Fits a DNG camera profile (ProfileToneCurve + ProfileLookTableData) to a RawBoy look (AgX + a .cube LUT).

The experiment behind docs/camera.md's "Film look in Lightroom" note: can a DNG's embedded profile carry
RawBoy Camera's look into Lightroom / Camera Raw? Both renders are modelled here on the same scene colours:

- RawBoy: scene-linear Rec.2020 x exposure -> AgX (as tools/film_luts/generate.py, contrast 1) -> the look's LUT
  (trilinear, as applyLut) -> sRGB.
- DNG profile, the DNG SDK's reference render order: linear ProPhoto (D50) -> LookTable (HSV, value axis sRGB
  encoded, ProfileLookTableEncoding 1) -> RGB tone curve (RefBaselineRGBTone: hue-preserving on max/min) -> sRGB.
  No HueSatMap, DefaultBlackRender = None (no automatic black subtraction), exposure 0 (the shot's exposure is
  baked into the curve, so one profile is fitted per shot).

At every table node the LookTable is exact (the RGB tone curve has an exact inverse); what is left is the
interpolation between nodes, colours the table can't make (a tint on greys: a saturation scale of 0 stays 0) and
the ProPhoto gamut. Lightroom's own process version may add to this; this only models the DNG SDK reference.

Usage: python3 -I profile_fit.py --lut "luts/Yellow Portrait 400.cube" [--ev 1.58] [--dims 90,30,32]
Pure numpy. Own code: the colour maths are the published sRGB / ProPhoto / Bradford / CIEDE2000 definitions.
"""

import argparse
import json

import numpy as np

# --- RawBoy's AgX (shaders/develop.glsl via tools/film_luts/generate.py; keep in step).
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
AGX_MIN_EV = -12.47393
AGX_MAX_EV = 4.026069


def agx_sigmoid(x):
    x2 = x * x
    x4 = x2 * x2
    return (15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4
            - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232)


def srgb_encode(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.0031308, 12.92 * c, 1.055 * np.power(c, 1 / 2.4) - 0.055)


def srgb_decode(c):
    c = np.clip(c, 0.0, 1.0)
    return np.where(c <= 0.04045, c / 12.92, np.power((c + 0.055) / 1.055, 2.4))


def agx_forward(rec2020):
    """Scene-linear Rec.2020 -> RawBoy's sRGB output (contrast 1, no levels)."""
    c = np.log2(np.maximum(rec2020 @ AGX_INSET.T, 1e-10))
    c = np.clip((c - AGX_MIN_EV) / (AGX_MAX_EV - AGX_MIN_EV), 0.0, 1.0)
    c = agx_sigmoid(c) @ AGX_OUTSET.T
    c = np.clip(np.maximum(c, 0.0) ** 2.2 @ REC2020_TO_REC709.T, 0.0, 1.0)
    return srgb_encode(c)


def read_cube(path):
    size = None
    rows = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            t = line.split()
            if not t or t[0].startswith("#"):
                continue
            if t[0] == "LUT_3D_SIZE":
                size = int(t[1])
            elif t[0][0].isdigit() or t[0][0] in "-.":
                rows.append([float(v) for v in t[:3]])
    lut = np.array(rows).reshape(size, size, size, 3)  # [b][g][r]: red changes fastest
    return lut


def apply_cube(lut, c, amount=1.0):
    n = lut.shape[0]
    t = np.clip(c, 0.0, 1.0) * (n - 1)
    i = np.minimum(t.astype(int), n - 2)
    f = t - i
    r, g, b = i[..., 0], i[..., 1], i[..., 2]
    fr, fg, fb = f[..., 0:1], f[..., 1:2], f[..., 2:3]
    out = 0
    for db in (0, 1):
        for dg in (0, 1):
            for dr in (0, 1):
                w = (fr if dr else 1 - fr) * (fg if dg else 1 - fg) * (fb if db else 1 - fb)
                out = out + w * lut[b + db, g + dg, r + dr]
    return c + (out - c) * amount


# --- Colour spaces. ProPhoto (ROMM) primaries, D50; Rec.2020 and sRGB, D65; Bradford adaptation.
def rgb_to_xyz(primaries, white):
    xy = np.array(primaries)
    xyz = np.stack([xy[:, 0] / xy[:, 1], np.ones(3), (1 - xy[:, 0] - xy[:, 1]) / xy[:, 1]])
    w = np.array([white[0] / white[1], 1.0, (1 - white[0] - white[1]) / white[1]])
    return xyz * np.linalg.solve(xyz, w)


D50 = (0.3457, 0.3585)
D65 = (0.3127, 0.3290)
PROPHOTO_XYZ = rgb_to_xyz([(0.7347, 0.2653), (0.1596, 0.8404), (0.0366, 0.0001)], D50)
REC2020_XYZ = rgb_to_xyz([(0.708, 0.292), (0.170, 0.797), (0.131, 0.046)], D65)
SRGB_XYZ = rgb_to_xyz([(0.64, 0.33), (0.30, 0.60), (0.15, 0.06)], D65)
BRADFORD = np.array([[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]])


def adapt(src, dst):
    ws = BRADFORD @ np.array([src[0] / src[1], 1, (1 - src[0] - src[1]) / src[1]])
    wd = BRADFORD @ np.array([dst[0] / dst[1], 1, (1 - dst[0] - dst[1]) / dst[1]])
    return np.linalg.inv(BRADFORD) @ np.diag(wd / ws) @ BRADFORD


PROPHOTO_TO_REC2020 = np.linalg.inv(REC2020_XYZ) @ adapt(D50, D65) @ PROPHOTO_XYZ
PROPHOTO_TO_SRGB = np.linalg.inv(SRGB_XYZ) @ adapt(D50, D65) @ PROPHOTO_XYZ
SRGB_TO_PROPHOTO = np.linalg.inv(PROPHOTO_TO_SRGB)
PROPHOTO_Y = PROPHOTO_XYZ[1]


def rawboy_render(prophoto, lut, exposure):
    """RawBoy's sRGB output for linear ProPhoto scene colours (1.0 = sensor clip, as in ACR at exposure 0)."""
    rec2020 = prophoto @ PROPHOTO_TO_REC2020.T * exposure
    return apply_cube(lut, agx_forward(rec2020))


# --- The DNG SDK's HSV (h in [0, 6)), RGB tone and table lookup, written from the DNG specification.
def rgb_to_hsv(c):
    r, g, b = c[..., 0], c[..., 1], c[..., 2]
    v = np.max(c, axis=-1)
    mn = np.min(c, axis=-1)
    gap = v - mn
    s = np.where(v > 0, gap / np.maximum(v, 1e-30), 0.0)
    safe = np.maximum(gap, 1e-30)
    h = np.where(v == r, (g - b) / safe, np.where(v == g, 2 + (b - r) / safe, 4 + (r - g) / safe))
    h = np.where(gap > 0, np.mod(h, 6.0), 0.0)
    return h, s, v


def hsv_to_rgb(h, s, v):
    h = np.mod(h, 6.0)
    i = np.floor(h)
    f = h - i
    p = v * (1 - s)
    q = v * (1 - s * f)
    t = v * (1 - s * (1 - f))
    i = i.astype(int) % 6
    r = np.choose(i, [v, q, p, p, t, v])
    g = np.choose(i, [t, v, v, q, p, p])
    b = np.choose(i, [p, p, t, v, v, q])
    return np.stack([r, g, b], axis=-1)


def rgb_tone(c, curve):
    """RefBaselineRGBTone: the curve on the largest and smallest channel, the middle one keeps its place between."""
    c = np.clip(c, 0.0, 1.0)
    order = np.argsort(c, axis=-1)
    lo = np.take_along_axis(c, order[..., 0:1], -1)
    mid = np.take_along_axis(c, order[..., 1:2], -1)
    hi = np.take_along_axis(c, order[..., 2:3], -1)
    lo2, hi2 = curve(lo), curve(hi)
    mid2 = lo2 + (hi2 - lo2) * np.where(hi > lo, (mid - lo) / np.maximum(hi - lo, 1e-30), 0.0)
    out = np.empty_like(c)
    np.put_along_axis(out, order[..., 0:1], lo2, -1)
    np.put_along_axis(out, order[..., 1:2], mid2, -1)
    np.put_along_axis(out, order[..., 2:3], hi2, -1)
    return out


def look_table(c, table, dims):
    """RefBaselineHueSatMap with sRGB-encoded value: trilinear over (hue wraps, sat, value)."""
    hd, sd, vd = dims
    h, s, v = rgb_to_hsv(c)
    hs = h * hd / 6.0
    ss = s * (sd - 1)
    vs = srgb_encode(np.clip(v, 0, 1)) * (vd - 1)
    h0 = np.floor(hs).astype(int) % hd
    h1 = (h0 + 1) % hd
    s0 = np.minimum(ss.astype(int), sd - 2)
    v0 = np.minimum(vs.astype(int), vd - 2)
    fh, fs, fv = hs - np.floor(hs), ss - s0, vs - v0
    out = 0
    for dv in (0, 1):
        for dh in (0, 1):
            for ds in (0, 1):
                w = (fv if dv else 1 - fv) * (fh if dh else 1 - fh) * (fs if ds else 1 - fs)
                out = out + w[..., None] * table[v0 + dv, (h1 if dh else h0), s0 + ds]
    h2 = h + out[..., 0] * 6.0 / 360.0
    s2 = np.minimum(s * out[..., 1], 1.0)
    v2 = np.minimum(v * out[..., 2], 1.0)
    return hsv_to_rgb(h2, s2, v2)


def profile_render(prophoto, curve, table, dims):
    c = look_table(np.clip(prophoto, 0, 1), table, dims)
    c = rgb_tone(c, curve)
    return srgb_encode(c @ PROPHOTO_TO_SRGB.T)


# --- Fitting.
def fit(lut, exposure, dims, curve_points=257):
    # Tone curve: the look's luminance along the neutral axis, as linear output, pinned to (0,0) and (1,1) as the
    # DNG specification asks; the LookTable's value scale takes up the rest.
    x = srgb_decode(np.linspace(0, 1, curve_points))
    grey = rawboy_render(np.repeat(x[:, None], 3, 1), lut, exposure)
    y = srgb_decode(grey) @ SRGB_TO_PROPHOTO.T @ PROPHOTO_Y
    y = np.maximum.accumulate(np.clip(y, 0, 1))
    y[0], y[-1] = 0.0, 1.0
    y = np.maximum.accumulate(y + np.arange(curve_points) * 1e-7)  # strictly rising, so it inverts
    y = y / y[-1]
    curve = lambda v: np.interp(v, x, y)  # noqa: E731
    inverse = lambda v: np.interp(v, y, x)  # noqa: E731

    hd, sd, vd = dims
    hh, ss, vv = np.meshgrid(np.arange(hd) * 6.0 / hd, np.arange(sd) / (sd - 1),
                             srgb_decode(np.arange(vd) / (vd - 1)), indexing="ij")
    p = hsv_to_rgb(hh, ss, vv)  # [hue][sat][val][rgb]
    target = srgb_decode(rawboy_render(p, lut, exposure)) @ SRGB_TO_PROPHOTO.T
    q = rgb_tone(np.clip(target, 0, 1), inverse)
    hq, sq, vq = rgb_to_hsv(q)
    shift = np.mod((hq - hh) * 60.0 + 180.0, 360.0) - 180.0
    sat = np.where(ss > 0, sq / np.maximum(ss, 1e-30), 1.0)
    val = np.where(vv > 0, vq / np.maximum(vv, 1e-30), 1.0)
    # Greys: no hue to shift or scale; the value scale still matches their luminance.
    gq = inverse(np.clip(srgb_decode(rawboy_render(p, lut, exposure)) @ SRGB_TO_PROPHOTO.T @ PROPHOTO_Y, 0, 1))
    shift = np.where(ss > 0, shift, 0.0)
    sat = np.where(ss > 0, sat, 1.0)
    val = np.where(ss > 0, val, np.where(vv > 0, gq / np.maximum(vv, 1e-30), 1.0))
    # Neighbouring nodes with near-zero chroma in the output give wild hue shifts: keep sat scale finite.
    sat = np.clip(sat, 0.0, 16.0)
    val = np.clip(val, 0.0, 64.0)
    table = np.stack([shift, sat, val], -1).transpose(2, 0, 1, 3)  # [val][hue][sat]: the DNG's storage order
    return (x, y), table, curve


# --- CIEDE2000 on sRGB.
def srgb_to_lab(c):
    xyz = srgb_decode(c) @ SRGB_XYZ.T
    w = SRGB_XYZ.sum(1)
    t = xyz / w
    f = np.where(t > (6 / 29) ** 3, np.cbrt(t), t / (3 * (6 / 29) ** 2) + 4 / 29)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], -1)


def de2000(lab1, lab2):
    L1, a1, b1 = lab1[..., 0], lab1[..., 1], lab1[..., 2]
    L2, a2, b2 = lab2[..., 0], lab2[..., 1], lab2[..., 2]
    C1, C2 = np.hypot(a1, b1), np.hypot(a2, b2)
    Cm = (C1 + C2) / 2
    G = 0.5 * (1 - np.sqrt(Cm ** 7 / (Cm ** 7 + 25 ** 7)))
    a1p, a2p = a1 * (1 + G), a2 * (1 + G)
    C1p, C2p = np.hypot(a1p, b1), np.hypot(a2p, b2)
    h1p = np.degrees(np.arctan2(b1, a1p)) % 360
    h2p = np.degrees(np.arctan2(b2, a2p)) % 360
    dLp = L2 - L1
    dCp = C2p - C1p
    dh = h2p - h1p
    dh = np.where(C1p * C2p == 0, 0, np.where(dh > 180, dh - 360, np.where(dh < -180, dh + 360, dh)))
    dHp = 2 * np.sqrt(C1p * C2p) * np.sin(np.radians(dh / 2))
    Lpm = (L1 + L2) / 2
    Cpm = (C1p + C2p) / 2
    hs = h1p + h2p
    hpm = np.where(C1p * C2p == 0, hs, np.where(np.abs(h1p - h2p) <= 180, hs / 2,
                                                 np.where(hs < 360, (hs + 360) / 2, (hs - 360) / 2)))
    T = (1 - 0.17 * np.cos(np.radians(hpm - 30)) + 0.24 * np.cos(np.radians(2 * hpm))
         + 0.32 * np.cos(np.radians(3 * hpm + 6)) - 0.20 * np.cos(np.radians(4 * hpm - 63)))
    dtheta = 30 * np.exp(-(((hpm - 275) / 25) ** 2))
    Rc = 2 * np.sqrt(Cpm ** 7 / (Cpm ** 7 + 25 ** 7))
    Sl = 1 + 0.015 * (Lpm - 50) ** 2 / np.sqrt(20 + (Lpm - 50) ** 2)
    Sc = 1 + 0.045 * Cpm
    Sh = 1 + 0.015 * Cpm * T
    Rt = -np.sin(np.radians(2 * dtheta)) * Rc
    return np.sqrt((dLp / Sl) ** 2 + (dCp / Sc) ** 2 + (dHp / Sh) ** 2 + Rt * (dCp / Sc) * (dHp / Sh))


def evaluate(lut, exposure, curve, table, dims, n=60000, seed=1):
    rng = np.random.default_rng(seed)
    # Scene colours a camera records: sRGB-gamut chromaticities (a third of them muted), lit from 9 stops under
    # sensor clip up to clip.
    chroma = rng.random((n, 3)) ** rng.choice([1.0, 3.0], (n, 1))
    chroma /= np.maximum(chroma.max(1, keepdims=True), 1e-9)
    level = np.exp2(-9 * rng.random((n, 1)))
    scene = (chroma * level) @ SRGB_TO_PROPHOTO.T
    ours = rawboy_render(scene, lut, exposure)
    theirs = profile_render(scene, curve, table, dims)
    de = de2000(srgb_to_lab(ours), srgb_to_lab(theirs))
    greys = np.repeat(np.exp2(-9 * np.linspace(0, 1, 200))[:, None], 3, 1) @ SRGB_TO_PROPHOTO.T
    de_grey = de2000(srgb_to_lab(rawboy_render(greys, lut, exposure)),
                     srgb_to_lab(profile_render(greys, curve, table, dims)))
    q = lambda a, p: float(np.percentile(a, p))  # noqa: E731
    return {
        "colours": {"median": q(de, 50), "p90": q(de, 90), "p99": q(de, 99), "max": float(de.max())},
        "greys": {"median": q(de_grey, 50), "max": float(de_grey.max())},
        "share_over_2": float(np.mean(de > 2)),
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lut", required=True)
    ap.add_argument("--ev", type=float, default=1.58, help="RawBoy's exposure over the decoded raw, in stops")
    ap.add_argument("--dims", default="90,30,32")
    ap.add_argument("--out", help="write the fitted curve and table as JSON (for dng_profile_embed.py)")
    a = ap.parse_args()
    dims = tuple(int(v) for v in a.dims.split(","))
    lut = read_cube(a.lut)
    exposure = 2.0 ** a.ev
    (x, y), table, curve = fit(lut, exposure, dims)
    report = evaluate(lut, exposure, curve, table, dims)
    report["lut"] = a.lut
    report["ev"] = a.ev
    report["dims"] = dims
    print(json.dumps(report, indent=1))
    if a.out:
        with open(a.out, "w", encoding="utf-8") as f:
            json.dump({"name": a.lut.rsplit("/", 1)[-1].removesuffix(".cube"), "dims": dims,
                       "curve": np.stack([x, y], 1).tolist(), "table": table.reshape(-1, 3).tolist()}, f)


if __name__ == "__main__":
    main()
