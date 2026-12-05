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
ROW_FLAG_RAW_PACKED10 = 0x80000000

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
    fmt_name = {PIXEL_PACKED10: "PACKED10", PIXEL_RAW16: "RAW16", PIXEL_LOSSLESS10: "LOSSLESS10"}.get(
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
