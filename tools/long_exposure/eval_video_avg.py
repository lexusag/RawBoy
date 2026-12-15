#!/usr/bin/env python3
"""Offline 30 fps vs 5 fps long-exposure comparison on an Apple Log video clip (backlog T0.3).

Streams frames from an Apple Log .mov/.mp4 via ffmpeg, linearizes them with Apple's published
Apple Log inverse curve (matching RawBoy's VideoTransferMath / Helpers.metal), accumulates:
  - full-rate linear average (e.g. 30 fps)
  - subsampled linear average (every --stride frames, default 6 -> 5 fps)
and writes side-by-side PNG comparisons, a 100% centre crop, and a 10x amplified difference map.

Dependencies: Python 3.9+, numpy, ffmpeg + ffprobe on PATH. (No Pillow required: uses a built-in
PNG writer.)
"""

from __future__ import annotations

import argparse
import json
import math
import shutil
import struct
import subprocess
import sys
import zlib
from pathlib import Path

# Apple Log Profile white paper (2023) constants — kept in step with VideoFormatSelection.swift & Helpers.metal.
APPLE_LOG_R0 = -0.05641088
APPLE_LOG_RT = 0.01
APPLE_LOG_C = 47.28711236
APPLE_LOG_B = 0.00964052
APPLE_LOG_G = 0.08550479
APPLE_LOG_BETA = 0.69336945
APPLE_LOG_PT = APPLE_LOG_C * (APPLE_LOG_RT - APPLE_LOG_R0) ** 2

# Linear Rec.2020 (D65) -> linear sRGB (D65), exact inverse of kSrgbToRec2020 in decoder_libraw.cpp.
REC2020_TO_SRGB = (
    (1.66049100, -0.58764114, -0.07284986),
    (-0.12455047, 1.13289990, -0.00834942),
    (-0.01815076, -0.10057890, 1.11872966),
)


def apple_log_decode_scalar(p: float) -> float:
    """Scalar Apple Log decode ([0, 1] -> scene-linear reflectance, 0.18 = middle grey)."""
    if p <= 0.0:
        return APPLE_LOG_R0
    if p < APPLE_LOG_PT:
        return math.sqrt(p / APPLE_LOG_C) + APPLE_LOG_R0
    return (2.0 ** ((p - APPLE_LOG_BETA) / APPLE_LOG_G)) - APPLE_LOG_B


def apple_log_encode_scalar(x: float) -> float:
    """Scalar Apple Log encode (scene-linear reflectance -> [0, 1])."""
    if x < APPLE_LOG_R0:
        return 0.0
    if x < APPLE_LOG_RT:
        return APPLE_LOG_C * (x - APPLE_LOG_R0) ** 2
    return APPLE_LOG_G * math.log2(x + APPLE_LOG_B) + APPLE_LOG_BETA


def write_png_rgb8(path: Path, width: int, height: int, rgb_bytes: bytes) -> None:
    """Writes an 8-bit RGB PNG using only Python's standard library (zlib + struct)."""
    stride = width * 3
    if len(rgb_bytes) != stride * height:
        raise ValueError(f"Expected {stride * height} RGB bytes, got {len(rgb_bytes)}")

    raw = bytearray()
    for y in range(height):
        raw.append(0)  # filter type 0 (None)
        start = y * stride
        raw.extend(rgb_bytes[start : start + stride])

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag)
        crc = zlib.crc32(data, crc) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), level=6)) + chunk(b"IEND", b"")
    path.write_bytes(png)


def write_png_rgb16(path: Path, width: int, height: int, rgb16_be_bytes: bytes) -> None:
    """Writes a 16-bit big-endian RGB PNG using only Python's standard library."""
    stride = width * 6
    if len(rgb16_be_bytes) != stride * height:
        raise ValueError(f"Expected {stride * height} RGB16 bytes, got {len(rgb16_be_bytes)}")

    raw = bytearray()
    for y in range(height):
        raw.append(0)
        start = y * stride
        raw.extend(rgb16_be_bytes[start : start + stride])

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag)
        crc = zlib.crc32(data, crc) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 16, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(bytes(raw), level=6)) + chunk(b"IEND", b"")
    path.write_bytes(png)


def probe_video(path: Path) -> tuple[int, int, float, str]:
    """Returns (width, height, fps, color_range) from ffprobe."""
    cmd = [
        "ffprobe",
        "-v", "error",
        "-select_streams", "v:0",
        "-show_entries", "stream=width,height,r_frame_rate,avg_frame_rate,color_range",
        "-of", "json",
        str(path),
    ]
    out = subprocess.check_output(cmd, text=True)
    streams = json.loads(out).get("streams", [])
    if not streams:
        raise RuntimeError(f"No video stream found in {path}")
    s = streams[0]
    width = int(s["width"])
    height = int(s["height"])
    rate_str = s.get("avg_frame_rate") or s.get("r_frame_rate") or "30/1"
    num, _, den = rate_str.partition("/")
    fps = float(num) / float(den) if den and float(den) > 0 else float(num)
    color_range = s.get("color_range") or "tv"
    return width, height, fps, color_range


def apple_log_decode_np(np, p):
    """Vectorized Apple Log decode matching VideoTransferMath.appleLogDecode."""
    out = np.empty_like(p, dtype=np.float32)
    low = p <= 0.0
    mid = (~low) & (p < APPLE_LOG_PT)
    high = p >= APPLE_LOG_PT
    out[low] = APPLE_LOG_R0
    if np.any(mid):
        out[mid] = np.sqrt(p[mid] / APPLE_LOG_C) + APPLE_LOG_R0
    if np.any(high):
        out[high] = np.exp2((p[high] - APPLE_LOG_BETA) / APPLE_LOG_G) - APPLE_LOG_B
    np.maximum(out, 0.0, out=out)
    return out


def srgb_decode_np(np, p):
    """Vectorized sRGB EOTF for non-Apple-Log fallback comparisons."""
    return np.where(p <= 0.04045, p / 12.92, np.power((p + 0.055) / 1.055, 2.4)).astype(np.float32)


def linear_rec2020_to_srgb_u8(np, lin_rec2020, exposure_ev: float, is_rec2020: bool):
    """Converts linear scene values to display-encoded 8-bit sRGB with a soft Reinhard shoulder."""
    gain = float(2.0 ** exposure_ev)
    x = lin_rec2020 * gain
    if is_rec2020:
        m = np.array(REC2020_TO_SRGB, dtype=np.float64)
        x = x @ m.T
    x = np.maximum(x, 0.0)
    # Soft highlight shoulder (Reinhard-like above 0.8) so moving water foam/speculars stay comparable.
    x = x / (1.0 + x * 0.25)
    x = np.clip(x, 0.0, 1.0)
    srgb = np.where(x <= 0.0031308, 12.92 * x, 1.055 * np.power(x, 1.0 / 2.4) - 0.055)
    return np.clip(np.rint(srgb * 255.0), 0, 255).astype(np.uint8)


def run_self_test() -> int:
    """Verifies Apple Log round-trip math and pure-stdlib PNG writer without needing ffmpeg or numpy."""
    for x in (0.0, 0.005, 0.01, 0.18, 0.5, 1.0, 4.0):
        enc = apple_log_encode_scalar(x)
        dec = apple_log_decode_scalar(enc)
        if abs(dec - x) > 1e-6:
            print(f"FAIL: Apple Log round-trip at {x}: got {dec}", file=sys.stderr)
            return 1
    grey = apple_log_encode_scalar(0.18)
    if abs(grey - 0.488272) > 1e-4:
        print(f"FAIL: 18% grey Apple Log expected ~0.488272, got {grey}", file=sys.stderr)
        return 1
    import tempfile
    with tempfile.TemporaryDirectory() as tmp:
        p8 = Path(tmp) / "test8.png"
        write_png_rgb8(p8, 4, 2, bytes([128] * (4 * 2 * 3)))
        assert p8.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
        p16 = Path(tmp) / "test16.png"
        write_png_rgb16(p16, 4, 2, bytes([0x40, 0x00] * (4 * 2 * 3)))
        assert p16.read_bytes()[:8] == b"\x89PNG\r\n\x1a\n"
    print("self-test ok: Apple Log math + PNG8/PNG16 writers verified.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Compare full-fps vs subsampled linear averages of an Apple Log clip.")
    parser.add_argument("input", nargs="?", help="Path to Apple Log .mov/.mp4 video clip")
    parser.add_argument("-o", "--out-dir", type=Path, default=None, help="Output directory (default: <stem>_eval/)")
    parser.add_argument("--stride", type=int, default=6, help="Subsampling stride (default: 6 -> 5 fps from 30 fps)")
    parser.add_argument("--start", type=float, default=None, help="Optional start time in seconds")
    parser.add_argument("--duration", type=float, default=None, help="Optional duration in seconds")
    parser.add_argument("--exposure", type=float, default=0.0, help="Display exposure shift in EV (default: 0.0)")
    parser.add_argument("--srgb", action="store_true", help="Treat input as sRGB/BT.709 instead of Apple Log BT.2020")
    parser.add_argument("--linear16", action="store_true", help="Also write 16-bit linear RGB PNGs of both averages")
    parser.add_argument("--self-test", action="store_true", help="Run internal math/PNG self-test and exit")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.input:
        parser.error("input video path is required (or pass --self-test)")
    if args.stride < 2:
        parser.error("--stride must be >= 2")

    try:
        import numpy as np
    except ImportError:
        print("Error: numpy is required (`pip install numpy`).", file=sys.stderr)
        return 2

    for tool in ("ffmpeg", "ffprobe"):
        if shutil.which(tool) is None:
            print(f"Error: {tool} not found on PATH.", file=sys.stderr)
            return 2

    in_path = Path(args.input)
    if not in_path.is_file():
        print(f"Error: file not found: {in_path}", file=sys.stderr)
        return 2

    out_dir = args.out_dir or in_path.with_name(in_path.stem + "_eval")
    out_dir.mkdir(parents=True, exist_ok=True)

    width, height, fps, color_range = probe_video(in_path)
    in_range = "full" if color_range == "pc" else "tv"
    matrix = "bt709" if args.srgb else "bt2020"
    print(f"Input: {in_path.name} ({width}x{height} @ {fps:.2f} fps, range={color_range}, transfer={'sRGB' if args.srgb else 'Apple Log'})")

    ff_cmd = ["ffmpeg", "-v", "error"]
    if args.start is not None:
        ff_cmd += ["-ss", str(args.start)]
    ff_cmd += ["-i", str(in_path)]
    if args.duration is not None:
        ff_cmd += ["-t", str(args.duration)]
    # Keep the log transfer untouched: only convert YCbCr -> RGB using the source matrix and range.
    ff_cmd += [
        "-vf", f"scale=in_color_matrix={matrix}:in_range={in_range}:out_range=full",
        "-sws_flags", "accurate_rnd+full_chroma_int",
        "-f", "rawvideo",
        "-pix_fmt", "rgb48le",
        "-",
    ]

    frame_bytes = width * height * 3 * 2
    sum_full = np.zeros((height, width, 3), dtype=np.float64)
    sum_sub = np.zeros((height, width, 3), dtype=np.float64)
    count_full = 0
    count_sub = 0

    proc = subprocess.Popen(ff_cmd, stdout=subprocess.PIPE)
    assert proc.stdout is not None
    try:
        while True:
            buf = proc.stdout.read(frame_bytes)
            if len(buf) < frame_bytes:
                break
            p = np.frombuffer(buf, dtype="<u2").reshape((height, width, 3)).astype(np.float32) * (1.0 / 65535.0)
            lin = srgb_decode_np(np, p) if args.srgb else apple_log_decode_np(np, p)
            sum_full += lin
            if count_full % args.stride == 0:
                sum_sub += lin
                count_sub += 1
            count_full += 1
            if count_full % 60 == 0:
                print(f"  accumulated {count_full} frames ({count_sub} subsampled)...", flush=True)
    finally:
        proc.stdout.close()
        rc = proc.wait()
        if rc != 0:
            print(f"Error: ffmpeg exited with status {rc}", file=sys.stderr)
            return rc

    if count_full == 0 or count_sub == 0:
        print("Error: no frames decoded.", file=sys.stderr)
        return 1

    avg_full = sum_full / count_full
    avg_sub = sum_sub / count_sub
    sub_fps = fps / args.stride

    img_full = linear_rec2020_to_srgb_u8(np, avg_full, args.exposure, is_rec2020=not args.srgb)
    img_sub = linear_rec2020_to_srgb_u8(np, avg_sub, args.exposure, is_rec2020=not args.srgb)

    full_name = f"avg_full_{fps:.0f}fps.png"
    sub_name = f"avg_sub_{sub_fps:.0f}fps.png"
    write_png_rgb8(out_dir / full_name, width, height, img_full.tobytes())
    write_png_rgb8(out_dir / sub_name, width, height, img_sub.tobytes())

    # Side-by-side full frame (left: full fps, right: subsampled) with a 2 px white divider.
    divider = np.full((height, 2, 3), 255, dtype=np.uint8)
    side_by_side = np.concatenate([img_full, divider, img_sub], axis=1)
    write_png_rgb8(out_dir / "compare_side_by_side.png", side_by_side.shape[1], side_by_side.shape[0], side_by_side.tobytes())

    # 100% centre crop side-by-side (up to 640x640 per half) to inspect water stepping/banding closely.
    cw = min(640, width)
    ch = min(640, height)
    x0 = (width - cw) // 2
    y0 = (height - ch) // 2
    crop_div = np.full((ch, 2, 3), 255, dtype=np.uint8)
    crop_sbs = np.concatenate([img_full[y0 : y0 + ch, x0 : x0 + cw], crop_div, img_sub[y0 : y0 + ch, x0 : x0 + cw]], axis=1)
    write_png_rgb8(out_dir / "compare_crop_100pct.png", crop_sbs.shape[1], crop_sbs.shape[0], crop_sbs.tobytes())

    # 10x amplified absolute difference in display sRGB levels.
    diff_f = np.abs(img_full.astype(np.float32) - img_sub.astype(np.float32))
    diff_vis = np.clip(np.rint(diff_f * 10.0), 0, 255).astype(np.uint8)
    write_png_rgb8(out_dir / "diff_amplified_10x.png", width, height, diff_vis.tobytes())

    if args.linear16:
        for name, arr in (("avg_full_linear16.png", avg_full), ("avg_sub_linear16.png", avg_sub)):
            u16 = np.clip(np.rint(arr * 65535.0), 0, 65535).astype(">u2")
            write_png_rgb16(out_dir / name, width, height, u16.tobytes())

    # High-frequency spatial energy (Laplacian RMS) compares smoothness directly.
    def hf_rms(arr):
        luma = 0.2627 * arr[:, :, 0] + 0.6780 * arr[:, :, 1] + 0.0593 * arr[:, :, 2]
        lap = 4.0 * luma[1:-1, 1:-1] - luma[:-2, 1:-1] - luma[2:, 1:-1] - luma[1:-1, :-2] - luma[1:-1, 2:]
        return float(np.sqrt(np.mean(lap * lap)))

    hf_full = hf_rms(avg_full)
    hf_sub = hf_rms(avg_sub)
    mean_diff = float(np.mean(diff_f))
    p95_diff = float(np.percentile(diff_f, 95))
    max_diff = float(np.max(diff_f))

    print(f"Done: {count_full} frames ({fps:.1f} fps) vs {count_sub} frames ({sub_fps:.1f} fps)")
    print(f"  sRGB diff (0..255): mean={mean_diff:.2f}, p95={p95_diff:.2f}, max={max_diff:.1f}")
    print(f"  Linear HF energy (Laplacian RMS): full={hf_full:.6f}, sub={hf_sub:.6f}, ratio(sub/full)={hf_sub / max(hf_full, 1e-12):.3f}x")
    print(f"  Outputs written to: {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
