#!/usr/bin/env python3
"""
Inspect and unpack RawBoy Video (.rbraw + take.wav) takes into CinemaDNG 1.4 + synced WAV.
Zero third-party dependencies (Python 3 stdlib only).

Usage:
  python3 tools/rbraw/unpack_cdng.py inspect path/to/take.rbraw
  python3 tools/rbraw/unpack_cdng.py unpack path/to/take_dir output_dir [--cfr]
"""

import argparse
import math
import os
import struct
import sys
import wave
from pathlib import Path

FILE_MAGIC = b"RBRAW001"
FRAME_MAGIC = b"RBFM"
INDEX_MAGIC = b"RBIX"
FILE_HEADER_SIZE = 4096
FRAME_HEADER_SIZE = 128
FRAME_ALIGN = 4096
PIXEL_PACKED10 = 1
PIXEL_RAW16 = 2
PIXEL_LOSSLESS10 = 3
PIXEL_LOSSLESS10_2D = 4
PIXEL_COMPAND8 = 5
PIXEL_WAVELET10 = 6
ROW_FLAG_RAW_PACKED10 = 0x80000000
STRIP_HEIGHT = 16

HEADER_FMT = "<8s16I63f3f64s16s4IqQ2I"
FRAME_FMT = "<4sI3q2If4f3f2f2H3I8I"
INDEX_ENTRY_FMT = "<Qq2I"


def align_up(offset: int, align: int = FRAME_ALIGN) -> int:
    return (offset + align - 1) & ~(align - 1)


def parse_header(data: bytes) -> dict:
    if len(data) < FILE_HEADER_SIZE:
        raise ValueError("File too small for .rbraw header")
    vals = struct.unpack_from(HEADER_FMT, data, 0)
    if vals[0] != FILE_MAGIC:
        raise ValueError(f"Invalid magic: {vals[0]!r}")
    if vals[1] != 1:
        raise ValueError(f"Unsupported .rbraw version: {vals[1]}")
    idx = 1
    keys_u32 = [
        "version", "headerSize", "sensorWidth", "sensorHeight",
        "cropX", "cropY", "cropWidth", "cropHeight",
        "cfaPattern", "pixelFormat", "whiteLevel", "sensorOrientation",
        "targetFpsNum", "targetFpsDen", "illuminant1", "illuminant2",
    ]
    h = {}
    for k in keys_u32:
        h[k] = vals[idx]
        idx += 1
    mat_names = [
        "colorMatrix1", "colorMatrix2", "calibration1", "calibration2",
        "forwardMatrix1", "forwardMatrix2", "cameraToSrgb",
    ]
    for name in mat_names:
        h[name] = list(vals[idx:idx + 9])
        idx += 9
    h["focalLengthMm"] = vals[idx]; idx += 1
    h["apertureF"] = vals[idx]; idx += 1
    h["extraBlack"] = vals[idx]; idx += 1
    h["cameraModel"] = vals[idx].split(b"\x00", 1)[0].decode("utf-8", "replace"); idx += 1
    h["lensLabel"] = vals[idx].split(b"\x00", 1)[0].decode("utf-8", "replace"); idx += 1
    h["timestampSource"] = vals[idx]; idx += 1
    h["audioSampleRate"] = vals[idx]; idx += 1
    h["audioChannels"] = vals[idx]; idx += 1
    h["audioBitsPerSample"] = vals[idx]; idx += 1
    h["audioOffsetUs"] = vals[idx]; idx += 1
    h["indexOffset"] = vals[idx]; idx += 1
    h["frameCount"] = vals[idx]; idx += 1
    h["droppedFrames"] = vals[idx]; idx += 1
    return h


def load_index(f, header: dict) -> list[tuple[int, int, int, int]]:
    file_size = os.fstat(f.fileno()).st_size
    off = header["indexOffset"]
    if off >= FILE_HEADER_SIZE and off + 8 <= file_size:
        f.seek(off)
        magic, count = struct.unpack("<4sI", f.read(8))
        if magic == INDEX_MAGIC and off + 8 + count * 24 <= file_size:
            raw = f.read(count * 24)
            return [struct.unpack_from(INDEX_ENTRY_FMT, raw, i * 24) for i in range(count)]

    # Crash recovery scan
    entries = []
    pos = FILE_HEADER_SIZE
    while pos + FRAME_HEADER_SIZE <= file_size:
        f.seek(pos)
        buf = f.read(FRAME_HEADER_SIZE)
        if len(buf) < FRAME_HEADER_SIZE:
            break
        fh = parse_frame_header(buf)
        if fh["magic"] != FRAME_MAGIC:
            break
        end = pos + FRAME_HEADER_SIZE + fh["shadingBytes"] + fh["payloadSize"]
        if end > file_size:
            break
        entries.append((pos, fh["timestampNs"], fh["payloadSize"], fh["flags"]))
        pos = align_up(end)
    return entries


def parse_frame_header(buf: bytes) -> dict:
    v = struct.unpack_from(FRAME_FMT, buf, 0)
    return {
        "magic": v[0],
        "frameIndex": v[1],
        "timestampNs": v[2],
        "exposureTimeNs": v[3],
        "frameDurationNs": v[4],
        "iso": v[5],
        "postRawBoost": v[6],
        "focusDistance": v[7],
        "blackLevel": list(v[8:12]),
        "asShotNeutral": list(v[12:15]),
        "noiseProfile": list(v[15:17]),
        "shadingCols": v[17],
        "shadingRows": v[18],
        "payloadSize": v[19],
        "shadingBytes": v[20],
        "flags": v[21],
    }


def unpack10_row(row: bytes, width: int) -> bytes:
    row_packed = ((width + 3) // 4) * 5
    out = bytearray(width * 2)
    out_pos = 0
    for i in range(0, row_packed, 5):
        w = (row[i] | (row[i + 1] << 8) | (row[i + 2] << 16) |
             (row[i + 3] << 24) | (row[i + 4] << 32))
        struct.pack_into(
            "<4H", out, out_pos,
            w & 0x3FF, (w >> 10) & 0x3FF, (w >> 20) & 0x3FF, (w >> 30) & 0x3FF,
        )
        out_pos += 8
    return bytes(out)


def unpack10_frame(packed: bytes, width: int, height: int) -> bytes:
    row_packed = ((width + 3) // 4) * 5
    chunks = [unpack10_row(packed[y * row_packed:(y + 1) * row_packed], width) for y in range(height)]
    return b"".join(chunks)


def _unpack_block_bits(src: bytes, count: int, bits: int) -> list[int]:
    if bits == 0:
        return [0] * count
    val = int.from_bytes(src, "little")
    mask = (1 << bits) - 1
    out = []
    for _ in range(count):
        out.append(val & mask)
        val >>= bits
    return out


def unpack_lossless10_frame(payload: bytes, width: int, height: int) -> bytes:
    table_bytes = height * 4
    descs = struct.unpack_from(f"<{height}I", payload, 0)
    pos = table_bytes
    out = bytearray(width * height * 2)
    for y in range(height):
        desc = descs[y]
        row_len = desc & 0x7FFFFFFF
        row_bytes = payload[pos:pos + row_len]
        pos += row_len
        if desc & ROW_FLAG_RAW_PACKED10:
            raw_row = unpack10_row(row_bytes, width)
            out[y * width * 2:(y + 1) * width * 2] = raw_row
            continue

        seed = row_bytes[0] | (row_bytes[1] << 8) | (row_bytes[2] << 16)
        prev0 = seed & 0x3FF
        prev1 = (seed >> 10) & 0x3FF
        px = [0] * width
        px[0] = prev0
        px[1] = prev1
        in_pos = 3
        x = 2
        while x < width:
            hdr = row_bytes[in_pos]
            in_pos += 1
            b0 = hdr & 0x0F
            b1 = (hdr >> 4) & 0x0F
            pairs = min(16, (width - x) >> 1)
            bytes0 = (pairs * b0 + 7) >> 3
            bytes1 = (pairs * b1 + 7) >> 3
            u0 = _unpack_block_bits(row_bytes[in_pos:in_pos + bytes0], pairs, b0)
            in_pos += bytes0
            u1 = _unpack_block_bits(row_bytes[in_pos:in_pos + bytes1], pairs, b1)
            in_pos += bytes1
            for i in range(pairs):
                z0 = u0[i]
                z1 = u1[i]
                d0 = (z0 >> 1) ^ -(z0 & 1)
                d1 = (z1 >> 1) ^ -(z1 & 1)
                prev0 += d0
                prev1 += d1
                px[x] = prev0
                px[x + 1] = prev1
                x += 2
        struct.pack_into(f"<{width}H", out, y * width * 2, *px)
    return bytes(out)


def _expand8_to_10(c: int) -> int:
    if c < 80:
        return c
    if c < 128:
        return 80 + ((c - 80) << 1)
    if c < 192:
        return 176 + ((c - 128) << 2) + 2
    if c < 246:
        return 432 + ((c - 192) << 3) + 4
    return 864 + ((c - 246) << 4) + 8


def unpack_compand8_frame(payload: bytes, width: int, height: int) -> bytes:
    descs = struct.unpack_from(f"<{height}I", payload, 0)
    pos = height * 4
    out = bytearray(width * height * 2)
    for y in range(height):
        desc = descs[y]
        row_len = desc & 0x7FFFFFFF
        row_bytes = payload[pos:pos + row_len]
        pos += row_len
        if desc & ROW_FLAG_RAW_PACKED10:
            px = [_expand8_to_10(b) for b in row_bytes]
            struct.pack_into(f"<{width}H", out, y * width * 2, *px)
            continue
        prev0 = row_bytes[0]
        prev1 = row_bytes[1]
        px = [0] * width
        px[0] = _expand8_to_10(prev0)
        px[1] = _expand8_to_10(prev1)
        in_pos = 2
        x = 2
        while x < width:
            hdr = row_bytes[in_pos]
            in_pos += 1
            b0 = hdr & 0x0F
            b1 = (hdr >> 4) & 0x0F
            pairs = min(16, (width - x) >> 1)
            bytes0 = (pairs * b0 + 7) >> 3
            bytes1 = (pairs * b1 + 7) >> 3
            u0 = _unpack_block_bits(row_bytes[in_pos:in_pos + bytes0], pairs, b0)
            in_pos += bytes0
            u1 = _unpack_block_bits(row_bytes[in_pos:in_pos + bytes1], pairs, b1)
            in_pos += bytes1
            for i in range(pairs):
                z0, z1 = u0[i], u1[i]
                prev0 += (z0 >> 1) ^ -(z0 & 1)
                prev1 += (z1 >> 1) ^ -(z1 & 1)
                px[x] = _expand8_to_10(max(0, min(255, prev0)))
                px[x + 1] = _expand8_to_10(max(0, min(255, prev1)))
                x += 2
        struct.pack_into(f"<{width}H", out, y * width * 2, *px)
    return bytes(out)


class _BitReader:
    def __init__(self, data: bytes):
        self.val = int.from_bytes(data, "little")
        self.rem = len(data) * 8

    def get_bits(self, bits: int) -> int:
        if bits == 0:
            return 0
        v = self.val & ((1 << bits) - 1)
        self.val >>= bits
        self.rem -= bits
        return v

    def get_rice(self, k: int, esc_bits: int = 11) -> int:
        q = 0
        while q < 16:
            bit = self.val & 1
            self.val >>= 1
            self.rem -= 1
            if bit:
                return (q << k) | self.get_bits(k)
            q += 1
        self.get_bits(1)
        return self.get_bits(esc_bits)


def _rice_k(s: int, c: int, max_k: int = 9) -> int:
    k = 0
    while (c << k) < s and k < max_k:
        k += 1
    return k


def _med(a: int, b: int, c: int) -> int:
    mn, mx = (a, b) if a < b else (b, a)
    if c >= mx:
        return mn
    if c <= mn:
        return mx
    return a + b - c


def unpack_lossless10_2d_frame(payload: bytes, width: int, height: int) -> bytes:
    descs = struct.unpack_from(f"<{height}I", payload, 0)
    pos = height * 4
    rows: list[list[int]] = []
    out = bytearray(width * height * 2)
    for y in range(height):
        desc = descs[y]
        row_len = desc & 0x7FFFFFFF
        row_bytes = payload[pos:pos + row_len]
        pos += row_len
        if desc & ROW_FLAG_RAW_PACKED10:
            raw_row = unpack10_row(row_bytes, width)
            px = list(struct.unpack(f"<{width}H", raw_row))
            rows.append(px)
            out[y * width * 2:(y + 1) * width * 2] = raw_row
            continue
        br = _BitReader(row_bytes)
        s0, c0, s1, c1 = 16, 4, 16, 4
        left0 = br.get_bits(10)
        left1 = br.get_bits(10)
        px = [0] * width
        px[0], px[1] = left0, left1
        prev2 = rows[y - 2] if (y % STRIP_HEIGHT) >= 2 else None
        if prev2 is None:
            for x in range(2, width, 2):
                z0 = br.get_rice(_rice_k(s0, c0))
                s0 += z0; c0 += 1
                if c0 >= 32: s0 >>= 1; c0 >>= 1
                z1 = br.get_rice(_rice_k(s1, c1))
                s1 += z1; c1 += 1
                if c1 >= 32: s1 >>= 1; c1 >>= 1
                left0 += (z0 >> 1) ^ -(z0 & 1)
                left1 += (z1 >> 1) ^ -(z1 & 1)
                px[x], px[x + 1] = left0, left1
        else:
            tl0, tl1 = prev2[0], prev2[1]
            for x in range(2, width, 2):
                z0 = br.get_rice(_rice_k(s0, c0))
                s0 += z0; c0 += 1
                if c0 >= 32: s0 >>= 1; c0 >>= 1
                z1 = br.get_rice(_rice_k(s1, c1))
                s1 += z1; c1 += 1
                if c1 >= 32: s1 >>= 1; c1 >>= 1
                top0, top1 = prev2[x], prev2[x + 1]
                left0 = _med(left0, top0, tl0) + ((z0 >> 1) ^ -(z0 & 1))
                left1 = _med(left1, top1, tl1) + ((z1 >> 1) ^ -(z1 & 1))
                tl0, tl1 = top0, top1
                px[x], px[x + 1] = left0, left1
        rows.append(px)
        struct.pack_into(f"<{width}H", out, y * width * 2, *px)
    return bytes(out)


def _inverse53_1d(arr: list[int], n: int) -> None:
    half = n >> 1
    for i in range(half):
        l = arr[half + (i - 1 if i > 0 else 0)]
        arr[i] -= (l + arr[half + i] + 2) >> 2
    for i in range(half):
        r = arr[i + 1 if i + 1 < half else half - 1]
        arr[half + i] += (arr[i] + r) >> 1
    tmp = [0] * n
    for i in range(half):
        tmp[i * 2] = arr[i]
        tmp[i * 2 + 1] = arr[half + i]
    arr[:n] = tmp


def unpack_wavelet10_frame(payload: bytes, width: int, height: int, cfa: int) -> bytes:
    strips = (height + STRIP_HEIGHT - 1) // STRIP_HEIGHT
    lengths = struct.unpack_from(f"<{strips}I", payload, 0)
    pos = strips * 4
    out = bytearray(width * height * 2)
    diag_green = cfa in (0, 3)

    def dequant(c: int, q: int) -> int:
        if q <= 1 or c == 0:
            return c
        return c * q + (q >> 1) if c > 0 else c * q - (q >> 1)

    for s in range(strips):
        slen = lengths[s]
        sdata = payload[pos:pos + slen]
        pos += slen
        y0 = s * STRIP_HEIGHT
        strip_h = min(STRIP_HEIGHT, height - y0)
        mode = sdata[0]
        if mode == 1:
            rb = ((width + 3) // 4) * 5
            for r in range(strip_h):
                raw_row = unpack10_row(sdata[4 + r * rb:4 + (r + 1) * rb], width)
                out[(y0 + r) * width * 2:(y0 + r + 1) * width * 2] = raw_row
            continue
        q_green = max(1, sdata[1])
        q_chroma = max(1, sdata[2])
        pw, ph = width >> 1, strip_h >> 1
        w1, h1 = pw >> 1, ph >> 1
        w2, h2 = w1 >> 1, h1 >> 1
        br = _BitReader(sdata[4:])
        strip_rows = [[0] * width for _ in range(strip_h)]
        for p in range(4):
            is_green = (p in (1, 2)) if diag_green else (p in (0, 3))
            q1 = q_green if is_green else q_chroma
            q2 = max(1, q1 >> 1)
            plane = [[0] * pw for _ in range(ph)]
            s_acc, c_acc = 16, 4
            for py in range(h2):
                prev = 0
                for px in range(w2):
                    z = br.get_rice(_rice_k(s_acc, c_acc, 10), 13)
                    s_acc += z; c_acc += 1
                    if c_acc >= 32: s_acc >>= 1; c_acc >>= 1
                    prev += (z >> 1) ^ -(z & 1)
                    plane[py][px] = prev

            def decode_band(by0: int, by1: int, bx0: int, bx1: int, q: int) -> None:
                sa, ca = 4, 4
                for py in range(by0, by1):
                    for px in range(bx0, bx1):
                        z = br.get_rice(_rice_k(sa, ca, 9), 12)
                        sa += z; ca += 1
                        if ca >= 32: sa >>= 1; ca >>= 1
                        c = (z >> 1) ^ -(z & 1)
                        plane[py][px] = dequant(c, q)

            decode_band(0, h2, w2, w1, q2)
            decode_band(h2, h1, 0, w1, q2)
            decode_band(0, h1, w1, pw, q1)
            decode_band(h1, ph, 0, pw, q1)

            for px in range(w1):
                col = [plane[py][px] for py in range(h1)]
                _inverse53_1d(col, h1)
                for py in range(h1): plane[py][px] = col[py]
            for py in range(h1):
                _inverse53_1d(plane[py], w1)
            for px in range(pw):
                col = [plane[py][px] for py in range(ph)]
                _inverse53_1d(col, ph)
                for py in range(ph): plane[py][px] = col[py]
            for py in range(ph):
                _inverse53_1d(plane[py], pw)

            dy, dx = p >> 1, p & 1
            for py in range(ph):
                dst_row = strip_rows[py * 2 + dy]
                src_row = plane[py]
                for px in range(pw):
                    v = src_row[px]
                    dst_row[px * 2 + dx] = 0 if v < 0 else (1023 if v > 1023 else v)
        for r in range(strip_h):
            struct.pack_into(f"<{width}H", out, (y0 + r) * width * 2, *strip_rows[r])
    return bytes(out)


def to_srational(val: float, denom: int = 10000) -> bytes:
    return struct.pack("<ii", int(round(val * denom)), denom)


def to_rational(val: float, denom: int = 10000) -> bytes:
    num = max(0, int(round(val * denom)))
    return struct.pack("<II", num, denom)


def orientation_to_exif(deg: int) -> int:
    return {0: 1, 90: 6, 180: 3, 270: 8}.get(deg % 360, 1)


def cfa_pattern_bytes(cfa: int) -> bytes:
    # 0=RGGB, 1=GRBG, 2=GBRG, 3=BGGR
    return {
        0: bytes([0, 1, 1, 2]),
        1: bytes([1, 0, 2, 1]),
        2: bytes([1, 2, 0, 1]),
        3: bytes([2, 1, 1, 0]),
    }.get(cfa, bytes([0, 1, 1, 2]))


def write_dng(path: Path, header: dict, fh: dict, raw16: bytes) -> None:
    w = header["cropWidth"]
    h = header["cropHeight"]
    entries = []

    def add(tag: int, typ: int, count: int, data: bytes):
        entries.append((tag, typ, count, data))

    # Standard TIFF/EP + DNG 1.4 tags for CinemaDNG compatibility
    add(254, 4, 1, struct.pack("<I", 0))               # NewSubfileType = full-res
    add(256, 4, 1, struct.pack("<I", w))               # ImageWidth
    add(257, 4, 1, struct.pack("<I", h))               # ImageLength
    add(258, 3, 1, struct.pack("<H", 16))              # BitsPerSample = 16
    add(259, 3, 1, struct.pack("<H", 1))               # Compression = Uncompressed
    add(262, 3, 1, struct.pack("<H", 32803))           # PhotometricInterpretation = CFA
    model = (header["cameraModel"] or "Pixel 9 Pro").encode("ascii", "replace") + b"\x00"
    add(271, 2, len(b"RawBoy\x00"), b"RawBoy\x00")     # Make
    add(272, 2, len(model), model)                     # Model
    # 273 StripOffsets placeholder filled below
    add(274, 3, 1, struct.pack("<H", orientation_to_exif(header["sensorOrientation"])))
    add(277, 3, 1, struct.pack("<H", 1))               # SamplesPerPixel
    add(278, 4, 1, struct.pack("<I", h))               # RowsPerStrip
    add(279, 4, 1, struct.pack("<I", len(raw16)))      # StripByteCounts
    add(284, 3, 1, struct.pack("<H", 1))               # PlanarConfiguration
    add(305, 2, len(b"RawBoy Video\x00"), b"RawBoy Video\x00")
    add(33421, 3, 2, struct.pack("<2H", 2, 2))         # CFARepeatPatternDim
    add(33422, 1, 4, cfa_pattern_bytes(header["cfaPattern"]))
    add(33434, 5, 1, struct.pack("<II", max(1, fh["exposureTimeNs"]), 1_000_000_000))
    if header["apertureF"] > 0:
        add(33437, 5, 1, to_rational(header["apertureF"], 100))
    add(34855, 3, 1, struct.pack("<H", min(65535, max(1, fh["iso"]))))
    if header["focalLengthMm"] > 0:
        add(37386, 5, 1, to_rational(header["focalLengthMm"], 100))
    add(50706, 1, 4, bytes([1, 4, 0, 0]))              # DNGVersion 1.4.0.0
    add(50707, 1, 4, bytes([1, 1, 0, 0]))              # DNGBackwardVersion
    add(50708, 2, len(model), model)                   # UniqueCameraModel
    add(50714, 3, 2, struct.pack("<2H", 2, 2))         # BlackLevelRepeatDim
    add(50715, 5, 4, b"".join(to_rational(v, 1000) for v in fh["blackLevel"]))
    add(50717, 4, 1, struct.pack("<I", header["whiteLevel"]))
    add(50719, 5, 2, struct.pack("<4I", 0, 1, 0, 1))   # DefaultCropOrigin
    add(50720, 5, 2, struct.pack("<4I", w, 1, h, 1))   # DefaultCropSize
    add(50721, 10, 9, b"".join(to_srational(v) for v in header["colorMatrix1"]))
    if any(abs(v) > 1e-6 for v in header["colorMatrix2"]):
        add(50722, 10, 9, b"".join(to_srational(v) for v in header["colorMatrix2"]))
    if any(abs(v) > 1e-6 for v in header["calibration1"]):
        add(50723, 10, 9, b"".join(to_srational(v) for v in header["calibration1"]))
    if any(abs(v) > 1e-6 for v in header["calibration2"]):
        add(50724, 10, 9, b"".join(to_srational(v) for v in header["calibration2"]))
    add(50728, 5, 3, b"".join(to_rational(max(1e-5, v), 100000) for v in fh["asShotNeutral"]))
    add(50778, 3, 1, struct.pack("<H", header["illuminant1"] or 21))
    if header["illuminant2"]:
        add(50779, 3, 1, struct.pack("<H", header["illuminant2"]))
    # CinemaDNG FrameRate tag (51044)
    add(51044, 10, 1, struct.pack("<ii", header["targetFpsNum"], max(1, header["targetFpsDen"])))

    # Add StripOffsets placeholder (tag 273)
    entries.append((273, 4, 1, b"\x00\x00\x00\x00"))
    entries.sort(key=lambda e: e[0])

    ifd_offset = 8
    ifd_size = 2 + len(entries) * 12 + 4
    extra_offset = ifd_offset + ifd_size
    extra_blobs = bytearray()

    # Compute extra data offsets first
    resolved = []
    for tag, typ, count, data in entries:
        if len(data) <= 4:
            resolved.append((tag, typ, count, data.ljust(4, b"\x00")))
        else:
            off = extra_offset + len(extra_blobs)
            extra_blobs.extend(data)
            if len(extra_blobs) % 2:
                extra_blobs.append(0)
            resolved.append((tag, typ, count, struct.pack("<I", off)))

    strip_offset = extra_offset + len(extra_blobs)
    if strip_offset % 4:
        pad = 4 - (strip_offset % 4)
        extra_blobs.extend(b"\x00" * pad)
        strip_offset += pad

    with open(path, "wb") as out:
        out.write(struct.pack("<2sHI", b"II", 42, ifd_offset))
        out.write(struct.pack("<H", len(resolved)))
        for tag, typ, count, val4 in resolved:
            if tag == 273:
                val4 = struct.pack("<I", strip_offset)
            out.write(struct.pack("<HHI4s", tag, typ, count, val4))
        out.write(struct.pack("<I", 0))  # next IFD = 0
        out.write(extra_blobs)
        out.write(raw16)


def sync_wav(src_wav: Path, dst_wav: Path, audio_offset_us: int) -> None:
    with wave.open(str(src_wav), "rb") as w_in:
        params = w_in.getparams()
        sr = params.framerate
        ch = params.nchannels
        sw = params.sampwidth
        pcm = w_in.readframes(params.nframes)

    frame_bytes = ch * sw
    shift_frames = int(round((audio_offset_us / 1_000_000.0) * sr))
    if shift_frames < 0:
        # Audio started before frame 0: trim leading samples.
        trim_bytes = min(len(pcm), (-shift_frames) * frame_bytes)
        synced = pcm[trim_bytes:]
    elif shift_frames > 0:
        # Audio started after frame 0: prepend silence.
        synced = (b"\x00" * (shift_frames * frame_bytes)) + pcm
    else:
        synced = pcm

    with wave.open(str(dst_wav), "wb") as w_out:
        w_out.setparams(params)
        w_out.writeframes(synced)


def cmd_inspect(rbraw_path: Path) -> None:
    with open(rbraw_path, "rb") as f:
        header = parse_header(f.read(FILE_HEADER_SIZE))
        entries = load_index(f, header)

    print(f"File:        {rbraw_path} ({rbraw_path.stat().st_size / (1024*1024):.1f} MB)")
    print(f"Camera:      {header['cameraModel']} ({header['lensLabel']})")
    print(f"Sensor/Crop: {header['sensorWidth']}x{header['sensorHeight']} -> "
          f"{header['cropWidth']}x{header['cropHeight']} @ ({header['cropX']},{header['cropY']})")
    fmt_name = {
        PIXEL_PACKED10: "PACKED10",
        PIXEL_RAW16: "RAW16",
        PIXEL_LOSSLESS10: "LOSSLESS10",
        PIXEL_LOSSLESS10_2D: "LOSSLESS10_2D",
        PIXEL_COMPAND8: "COMPAND8",
        PIXEL_WAVELET10: "WAVELET10",
    }.get(
        header["pixelFormat"], f"UNKNOWN({header['pixelFormat']})"
    )
    print(f"Format:      {fmt_name}, "
          f"CFA={header['cfaPattern']}, white={header['whiteLevel']}, orient={header['sensorOrientation']} deg")
    print(f"Target FPS:  {header['targetFpsNum']}/{header['targetFpsDen']}")
    print(f"Frames:      {len(entries)} recorded, {header['droppedFrames']} dropped "
          f"(index={'OK' if header['indexOffset'] else 'RECOVERED'})")
    print(f"Audio:       {header['audioSampleRate']} Hz, {header['audioChannels']}ch, "
          f"{header['audioBitsPerSample']}-bit, offset={header['audioOffsetUs']/1000.0:+.2f} ms")

    if len(entries) >= 2:
        dts_ms = [(entries[i][1] - entries[i - 1][1]) / 1e6 for i in range(1, len(entries))]
        dur_s = (entries[-1][1] - entries[0][1]) / 1e9
        avg_fps = (len(entries) - 1) / dur_s if dur_s > 0 else 0.0
        target_ms = 1000.0 * header["targetFpsDen"] / max(1, header["targetFpsNum"])
        gaps = sum(1 for d in dts_ms if d > target_ms * 1.5)
        print(f"Duration:    {dur_s:.3f} s, actual avg FPS: {avg_fps:.3f}")
        print(f"Frame dt:    min={min(dts_ms):.2f} ms, median={sorted(dts_ms)[len(dts_ms)//2]:.2f} ms, "
              f"max={max(dts_ms):.2f} ms, gaps(>1.5x)={gaps}")


def cmd_unpack(src: Path, dst: Path, cfr: bool) -> None:
    rbraw_path = src / "take.rbraw" if src.is_dir() else src
    wav_path = rbraw_path.parent / "take.wav"
    dst.mkdir(parents=True, exist_ok=True)

    with open(rbraw_path, "rb") as f:
        header = parse_header(f.read(FILE_HEADER_SIZE))
        entries = load_index(f, header)
        if not entries:
            print("No frames found.", file=sys.stderr)
            sys.exit(1)

        fps = header["targetFpsNum"] / max(1, header["targetFpsDen"])
        t0 = entries[0][1]
        out_idx = 0
        for i, (off, ts, _psize, _flags) in enumerate(entries):
            f.seek(off)
            fh = parse_frame_header(f.read(FRAME_HEADER_SIZE))
            if fh["shadingBytes"] > 0:
                f.seek(fh["shadingBytes"], os.SEEK_CUR)
            payload = f.read(fh["payloadSize"])
            if header["pixelFormat"] == PIXEL_LOSSLESS10:
                raw16 = unpack_lossless10_frame(payload, header["cropWidth"], header["cropHeight"])
            elif header["pixelFormat"] == PIXEL_LOSSLESS10_2D:
                raw16 = unpack_lossless10_2d_frame(payload, header["cropWidth"], header["cropHeight"])
            elif header["pixelFormat"] == PIXEL_COMPAND8:
                raw16 = unpack_compand8_frame(payload, header["cropWidth"], header["cropHeight"])
            elif header["pixelFormat"] == PIXEL_WAVELET10:
                raw16 = unpack_wavelet10_frame(payload, header["cropWidth"], header["cropHeight"], header["cfaPattern"])
            elif header["pixelFormat"] == PIXEL_PACKED10:
                raw16 = unpack10_frame(payload, header["cropWidth"], header["cropHeight"])
            else:
                raw16 = payload

            repeat = 1
            if cfr and i > 0:
                expected_idx = int(round(((ts - t0) / 1e9) * fps))
                if expected_idx > out_idx:
                    repeat = min(5, expected_idx - out_idx + 1)

            for _ in range(repeat):
                dng_path = dst / f"frame_{out_idx:06d}.dng"
                write_dng(dng_path, header, fh, raw16)
                out_idx += 1

            if (i + 1) % 24 == 0 or i + 1 == len(entries):
                print(f"\rUnpacked {i + 1}/{len(entries)} frames -> {out_idx} DNGs", end="", flush=True)
        print()

    if wav_path.exists():
        sync_wav(wav_path, dst / "audio_synced.wav", header["audioOffsetUs"])
        print(f"Synced audio written to {dst / 'audio_synced.wav'} (offset {header['audioOffsetUs']/1000.0:+.2f} ms)")


def main() -> None:
    p = argparse.ArgumentParser(description="Inspect and unpack RawBoy Video (.rbraw) takes")
    sub = p.add_subparsers(dest="cmd", required=True)
    p_ins = sub.add_parser("inspect", help="Inspect header, timing jitter, and A/V sync offset")
    p_ins.add_argument("path", type=Path)
    p_unp = sub.add_parser("unpack", help="Unpack .rbraw + take.wav to CinemaDNG 1.4 + synced WAV")
    p_unp.add_argument("src", type=Path, help="Take directory or take.rbraw file")
    p_unp.add_argument("dst", type=Path, help="Output CinemaDNG directory")
    p_unp.add_argument("--cfr", action="store_true", help="Duplicate frames on timing gaps for CFR 24 fps")

    args = p.parse_args()
    if args.cmd == "inspect":
        cmd_inspect(args.path / "take.rbraw" if args.path.is_dir() else args.path)
    else:
        cmd_unpack(args.src, args.dst, args.cfr)


if __name__ == "__main__":
    main()
