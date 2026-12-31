# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=1.24"]
# ///
"""
Generates RawBoy's bundled "Clean" 3D-render look LUT (<repo>/luts/Clean.cube).

Targets a Studio / Archviz photorealistic 3D render aesthetic (inspired by Khronos PBR Neutral):
  - Strictly achromatic neutral ramp from pure black (0) through middle grey (0.50) to spotless white (1.0).
  - Crisp Fresnel-style deep black anchor (removes veiled shadow haze) with clean lower-mid GI bounce
    and airy, luminous studio whites while preserving AgX's full highlight latitude (no blown skin/skies).
  - Pure PBR albedo separation in Oklab: restores the clean midtone material purity that AgX's inset
    slightly softens, keeps deep ambient-occlusion shadows neutral (zero mud), rolls extreme speculars
    smoothly to pure white, and keeps skin natural and clean.
  - Hue-preserving gamut clamping in linear sRGB so saturated primaries and yellows never hue-shift.

Input and output are display sRGB [0, 1], as with every bundled LUT (applied after AgX).

Usage:
    uv run tools/render3d_luts/generate.py
"""

from pathlib import Path
import numpy as np

LUT_DIR = Path(__file__).resolve().parents[2] / "luts"
LUT_SIZE = 33


def srgb_to_linear(x: np.ndarray) -> np.ndarray:
    return np.where(x <= 0.04045, x / 12.92, ((x + 0.055) / 1.055) ** 2.4)


def linear_to_srgb(x: np.ndarray) -> np.ndarray:
    x = np.maximum(x, 0.0)
    return np.where(x <= 0.0031308, x * 12.92, 1.055 * (x ** (1.0 / 2.4)) - 0.055)


def linear_srgb_to_oklab(lin: np.ndarray) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    l_lms = 0.4122214708 * lin[..., 0] + 0.5363325363 * lin[..., 1] + 0.0514459929 * lin[..., 2]
    m_lms = 0.2119034982 * lin[..., 0] + 0.6806995451 * lin[..., 1] + 0.1073969566 * lin[..., 2]
    s_lms = 0.0883024619 * lin[..., 0] + 0.2817188376 * lin[..., 1] + 0.6299787005 * lin[..., 2]
    l_ = np.cbrt(np.maximum(l_lms, 0.0))
    m_ = np.cbrt(np.maximum(m_lms, 0.0))
    s_ = np.cbrt(np.maximum(s_lms, 0.0))
    L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
    a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
    b = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    return L, a, b


def oklab_to_linear_srgb(L: np.ndarray, a: np.ndarray, b: np.ndarray) -> np.ndarray:
    l_ = L + 0.3963377774 * a + 0.2158037573 * b
    m_ = L - 0.1055613458 * a - 0.0638541728 * b
    s_ = L - 0.0894841775 * a - 1.2914855480 * b
    l_lin = np.maximum(l_, 0.0) ** 3
    m_lin = np.maximum(m_, 0.0) ** 3
    s_lin = np.maximum(s_, 0.0) ** 3
    r = +4.0767416621 * l_lin - 3.3077115913 * m_lin + 0.2309699292 * s_lin
    g = -1.2684380046 * l_lin + 2.6097574011 * m_lin - 0.3413193965 * s_lin
    bl = -0.0041960863 * l_lin - 0.7034186147 * m_lin + 1.7076147010 * s_lin
    return np.stack([r, g, bl], axis=-1)


def smoothstep(e0: float, e1: float, x: np.ndarray) -> np.ndarray:
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def angular_gauss(h_deg: np.ndarray, center: float, width: float) -> np.ndarray:
    d = ((h_deg - center + 180.0) % 360.0) - 180.0
    return np.exp(-((d / width) ** 2))


def gamut_clip_oklab(L: np.ndarray, a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """
    Maps Oklab (L, a, b) into display linear sRGB [0, 1]^3 by scaling chroma toward
    the achromatic axis at constant L whenever a channel would leave [0, 1].
    Prevents per-channel clipping hue shifts on saturated primaries and yellows.
    """
    lin = oklab_to_linear_srgb(L, a, b)
    out_of_gamut = (np.min(lin, axis=-1) < 0.0) | (np.max(lin, axis=-1) > 1.0)
    if not np.any(out_of_gamut):
        return np.clip(lin, 0.0, 1.0)

    lo = np.zeros_like(L)
    hi = np.ones_like(L)
    mask = out_of_gamut
    for _ in range(14):
        mid = 0.5 * (lo + hi)
        test = oklab_to_linear_srgb(L, a * mid, b * mid)
        inside = (np.min(test, axis=-1) >= 0.0) & (np.max(test, axis=-1) <= 1.0)
        lo = np.where(mask & inside, mid, lo)
        hi = np.where(mask & ~inside, mid, hi)

    scale = np.where(mask, lo, 1.0)
    return np.clip(oklab_to_linear_srgb(L, a * scale, b * scale), 0.0, 1.0)


def build_lut(n: int = LUT_SIZE) -> np.ndarray:
    """Builds the (n, n, n, 3) Clean LUT in [b][g][r] order (R fastest when flattened)."""
    v = np.linspace(0.0, 1.0, n, dtype=np.float64)
    grid_b, grid_g, grid_r = np.meshgrid(v, v, v, indexing="ij")
    srgb = np.stack([grid_r, grid_g, grid_b], axis=-1)

    lin = srgb_to_linear(srgb)
    L, a, b = linear_srgb_to_oklab(lin)
    C = np.sqrt(a * a + b * b)
    h_deg = np.degrees(np.arctan2(b, a)) % 360.0

    # --- 1. Studio / PBR Neutral perceptual lightness curve in Oklab L ---
    # Middle grey in sRGB 0.50 sits at linear ~0.214 -> Oklab L ~ 0.598.
    # Anchor black (0), middle grey (~0.60), and pure white (1.0) exactly:
    # - Very deep blacks (L < 0.24): gentle Fresnel-style crisp black anchor (removes veiled film haze).
    # - Upper-mids / whites (L ~ 0.68..0.94): clean, airy studio brightness lift (+0.024 peak)
    #   with smooth roll-off to exact 1.0 so bright skin and skies never blow out.
    toe_dip = -0.024 * np.exp(-((L - 0.14) / 0.10) ** 2) * smoothstep(0.0, 0.08, L)
    studio_hi = +0.022 * np.exp(-((L - 0.80) / 0.13) ** 2) * (1.0 - smoothstep(0.94, 1.0, L))
    L_out = np.clip(L + toe_dip + studio_hi, 0.0, 1.0)

    # --- 2. PBR Neutral chroma & albedo clarity ---
    # a) Clean achromatic ambient-occlusion darks (tame shadow colour mud below L ~ 0.30).
    shadow_clean = 0.78 + 0.22 * smoothstep(0.08, 0.34, L)
    # b) Clean neutral specular roll-off near display white (PBR Neutral white glints).
    specular_clean = 1.0 - 0.26 * smoothstep(0.86, 0.99, L)
    # c) Gently restore pure PBR albedo vibrancy in midtones & upper-mids where AgX's inset
    #    softens saturation, scaled down on already-saturated colours (natural vibrance curve).
    mid_band = smoothstep(0.30, 0.52, L) * (1.0 - smoothstep(0.84, 0.97, L))
    vibrance_headroom = 1.0 - smoothstep(0.10, 0.24, C)
    pbr_purity = 1.0 + 0.09 * mid_band * vibrance_headroom

    # d) Subtle hue-targeted studio cleanliness:
    #    - Tame muddy yellow-olive/brown cast in low-mids (indoor bounce / warm-green shadows).
    #    - Keep skin (h ~ 45 deg, low-to-moderate chroma) natural and clean (never over-boosted).
    #    - Keep architectural/sky blues crisp and clean (tiny nudge away from AgX's slight purple drift).
    w_mud = angular_gauss(h_deg, 92.0, 26.0) * smoothstep(0.14, 0.30, L) * (1.0 - smoothstep(0.48, 0.72, L))
    w_skin = angular_gauss(h_deg, 46.0, 22.0) * (1.0 - smoothstep(0.07, 0.14, C)) * smoothstep(0.35, 0.55, L)
    w_blue = angular_gauss(h_deg, 258.0, 30.0) * smoothstep(0.35, 0.55, L) * smoothstep(0.02, 0.07, C)
    w_red = angular_gauss(h_deg, 28.0, 20.0) * smoothstep(0.35, 0.55, L) * smoothstep(0.09, 0.16, C)

    chroma_scale = shadow_clean * specular_clean * pbr_purity
    chroma_scale *= (1.0 - 0.10 * w_mud * smoothstep(0.015, 0.06, C))
    # Prevent skin from picking up extra pbr_purity boost
    chroma_scale *= (1.0 - 0.06 * w_skin)
    # Slight clean red purity for bright studio accents without neon oversaturation
    chroma_scale *= (1.0 + 0.04 * w_red * (1.0 - smoothstep(0.84, 0.96, L)))

    # Subtle hue clean-up (degrees): crisp sky blue (-3 deg toward pure azure), zero shift on neutrals
    h_shift_deg = -3.0 * w_blue
    h_rad = np.radians(h_deg + h_shift_deg)

    C_out = C * chroma_scale
    a_out = C_out * np.cos(h_rad)
    b_out = C_out * np.sin(h_rad)

    # Preserve exact achromatic axis (C == 0 -> exact a_out = b_out = 0)
    is_neutral = C < 1e-9
    a_out = np.where(is_neutral, 0.0, a_out)
    b_out = np.where(is_neutral, 0.0, b_out)

    lin_out = gamut_clip_oklab(L_out, a_out, b_out)
    return np.clip(linear_to_srgb(lin_out), 0.0, 1.0).astype(np.float32)


def verify_lut(table: np.ndarray) -> None:
    """Sanity-checks neutral tracking, white point, black anchor, smoothness, and monotonicity."""
    n = table.shape[0]
    diag = np.array([table[i, i, i] for i in range(n)], dtype=np.float64)
    # 1. Neutral ramp must stay strictly achromatic
    max_chroma_err = float(np.max(np.max(diag, axis=1) - np.min(diag, axis=1)))
    assert max_chroma_err < 1e-5, f"Neutral ramp drifted: max channel diff = {max_chroma_err}"
    # 2. Pure white and pure black endpoints
    assert float(diag[-1].min()) >= 0.999, f"White dimmed: {diag[-1]}"
    assert float(diag[0].max()) <= 0.001, f"Black lifted: {diag[0]}"
    # 3. Strictly non-decreasing luminance along neutral ramp
    luma = diag @ np.array([0.2126, 0.7152, 0.0722])
    diffs = np.diff(luma)
    assert np.all(diffs > 0.0), f"Non-monotonic neutral ramp: min diff = {diffs.min()}"
    # 4. Middle grey stays right on ~0.50 (no exposure jump)
    mid = float(luma[n // 2])
    assert 0.49 <= mid <= 0.515, f"Middle grey out of range: {mid}"
    # 5. Upper-midtone (0.75) stays well below clip (preserves bright skin / highlights)
    hi75 = float(luma[3 * (n - 1) // 4])
    assert 0.75 <= hi75 <= 0.81, f"0.75 ramp out of range: {hi75}"
    # 6. Finite values in [0, 1]
    assert np.all(np.isfinite(table)) and table.min() >= 0.0 and table.max() <= 1.0
    print(
        f"Verified {n}x{n}x{n} Clean LUT: "
        f"black={diag[0, 0]:.4f}, mid={mid:.4f}, hi75={hi75:.4f}, white={diag[-1, 0]:.4f}, "
        f"max_neutral_err={max_chroma_err:.2e}"
    )


def save_cube(table: np.ndarray, path: Path, title: str) -> None:
    n = table.shape[0]
    header = [
        "# Generated by tools/render3d_luts/generate.py",
        "# Studio / Archviz 3D Render Clean LUT (Khronos PBR Neutral inspired, Oklab gamut-safe)",
        f'TITLE "{title}"',
        f"LUT_3D_SIZE {n}",
        "DOMAIN_MIN 0.0 0.0 0.0",
        "DOMAIN_MAX 1.0 1.0 1.0",
        "",
    ]
    rows = [f"{r:.6f} {g:.6f} {b:.6f}" for r, g, b in table.reshape(-1, 3)]
    path.write_text("\n".join(header + rows) + "\n", newline="\n")
    print(f"Saved {path}")


def main() -> None:
    LUT_DIR.mkdir(parents=True, exist_ok=True)
    table = build_lut(LUT_SIZE)
    verify_lut(table)
    save_cube(table, LUT_DIR / "Clean.cube", "Clean")


if __name__ == "__main__":
    main()
