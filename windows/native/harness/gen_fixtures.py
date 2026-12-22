#!/usr/bin/env python3
"""Generates deterministic small test fixtures (Bayer DNG, RGB JPEG, RGB TIFF) for WN.1 hash verification."""

import base64
import random
import struct
import sys
from pathlib import Path


def gradient(width: int, height: int) -> bytearray:
    # Synthetic smooth RGGB Bayer mosaic (values in [512, 14000], black=512, white=16383).
    pixels = bytearray(width * height * 2)
    for y in range(height):
        for x in range(width):
            phase = ((y & 1) << 1) | (x & 1)
            base = 2000 + x * 120 + y * 90
            if phase == 0:  # R
                val = base + 1200
            elif phase == 3:  # B
                val = base + 400
            else:  # G
                val = base + 800
            struct.pack_into("<H", pixels, (y * width + x) * 2, min(16000, val))
    return pixels


def noise(width: int, height: int) -> bytes:
    """A mid-grey wall with noise for a photo of real size: 256 rows, repeated."""
    values = random.Random(1).choices(range(4000, 4512), k=width * 256)
    return (struct.pack(f"<{len(values)}H", *values) * (height // 256 + 1))[: width * height * 2]


def write_bayer_dng(path: Path, width: int = 64, height: int = 48, pixels_of=gradient) -> None:
    """Writes a minimal valid 16-bit uncompressed RGGB Bayer DNG (DNG 1.4) that LibRaw decodes."""
    pixels = pixels_of(width, height)

    # Build a single-IFD little-endian TIFF/DNG.
    # Tags must be sorted in ascending tag-ID order.
    entries: list[tuple[int, int, int, bytes]] = []
    extra = bytearray()

    def add_inline(tag: int, typ: int, count: int, raw4: bytes) -> None:
        assert len(raw4) == 4
        entries.append((tag, typ, count, raw4))

    def add_offset(tag: int, typ: int, count: int, payload: bytes) -> int:
        pos = len(extra)
        extra.extend(payload)
        if len(extra) & 1:
            extra.append(0)
        entries.append((tag, typ, count, struct.pack("<I", pos)))  # patched later
        return len(entries) - 1

    # Helper for rational / srational arrays
    def pack_rationals(pairs: list[tuple[int, int]], signed: bool = False) -> bytes:
        fmt = "<ii" if signed else "<II"
        return b"".join(struct.pack(fmt, n, d) for n, d in pairs)

    offset_indices: list[int] = []
    add_inline(254, 4, 1, struct.pack("<I", 0))  # NewSubfileType = full-res image
    add_inline(256, 4, 1, struct.pack("<I", width))  # ImageWidth
    add_inline(257, 4, 1, struct.pack("<I", height))  # ImageLength
    add_inline(258, 3, 1, struct.pack("<HH", 16, 0))  # BitsPerSample = 16
    add_inline(259, 3, 1, struct.pack("<HH", 1, 0))  # Compression = uncompressed
    add_inline(262, 3, 1, struct.pack("<HH", 32803, 0))  # Photometric = CFA
    offset_indices.append(add_offset(271, 2, 7, b"RawBoy\x00"))  # Make
    offset_indices.append(add_offset(272, 2, 8, b"Fixture\x00"))  # Model
    strip_entry_idx = len(entries)
    add_inline(273, 4, 1, struct.pack("<I", 0))  # StripOffsets (patched)
    add_inline(274, 3, 1, struct.pack("<HH", 1, 0))  # Orientation = 1
    add_inline(277, 3, 1, struct.pack("<HH", 1, 0))  # SamplesPerPixel = 1
    add_inline(278, 4, 1, struct.pack("<I", height))  # RowsPerStrip
    add_inline(279, 4, 1, struct.pack("<I", len(pixels)))  # StripByteCounts
    add_inline(284, 3, 1, struct.pack("<HH", 1, 0))  # PlanarConfiguration = chunky
    add_inline(33421, 3, 2, struct.pack("<HH", 2, 2))  # CFARepeatPatternDim = 2x2
    add_inline(33422, 1, 4, bytes([0, 1, 1, 2]))  # CFAPattern = RGGB
    add_inline(50706, 1, 4, bytes([1, 4, 0, 0]))  # DNGVersion = 1.4.0.0
    add_inline(50707, 1, 4, bytes([1, 1, 0, 0]))  # DNGBackwardVersion = 1.1.0.0
    offset_indices.append(add_offset(50708, 2, 15, b"RawBoy Fixture\x00"))  # UniqueCameraModel
    add_inline(50714, 3, 1, struct.pack("<HH", 512, 0))  # BlackLevel = 512
    add_inline(50717, 4, 1, struct.pack("<I", 16383))  # WhiteLevel = 16383
    # D65 ColorMatrix1 (sRGB-ish XYZ -> camera)
    cm1 = pack_rationals(
        [(10000, 10000), (0, 10000), (0, 10000), (0, 10000), (10000, 10000), (0, 10000), (0, 10000), (0, 10000), (10000, 10000)],
        signed=True,
    )
    offset_indices.append(add_offset(50721, 10, 9, cm1))  # ColorMatrix1
    offset_indices.append(add_offset(50728, 5, 3, pack_rationals([(1000, 1000), (1000, 1000), (1000, 1000)])))  # AsShotNeutral
    add_inline(50778, 3, 1, struct.pack("<HH", 21, 0))  # CalibrationIlluminant1 = D65

    ifd_offset = 8
    ifd_size = 2 + len(entries) * 12 + 4
    extra_base = ifd_offset + ifd_size
    strip_offset = extra_base + len(extra)

    # Patch offsets
    for idx in offset_indices:
        tag, typ, count, raw4 = entries[idx]
        rel = struct.unpack("<I", raw4)[0]
        entries[idx] = (tag, typ, count, struct.pack("<I", extra_base + rel))
    tag, typ, count, _ = entries[strip_entry_idx]
    entries[strip_entry_idx] = (tag, typ, count, struct.pack("<I", strip_offset))

    out = bytearray()
    out.extend(b"II")
    out.extend(struct.pack("<HI", 42, ifd_offset))
    out.extend(struct.pack("<H", len(entries)))
    for tag, typ, count, val4 in entries:
        out.extend(struct.pack("<HHI", tag, typ, count))
        out.extend(val4)
    out.extend(struct.pack("<I", 0))  # next IFD = 0
    out.extend(extra)
    out.extend(pixels)
    path.write_bytes(out)


def write_rgb_tiff(path: Path, width: int = 64, height: int = 48) -> None:
    """Writes a minimal valid 8-bit uncompressed RGB TIFF (exercises decodeTiff fallback)."""
    pixels = bytearray(width * height * 3)
    for y in range(height):
        for x in range(width):
            i = (y * width + x) * 3
            pixels[i] = (x * 4) & 0xFF
            pixels[i + 1] = (y * 5) & 0xFF
            pixels[i + 2] = ((x + y) * 2) & 0xFF

    bps = struct.pack("<HHH", 8, 8, 8)
    entries = [
        (256, 4, 1, struct.pack("<I", width)),
        (257, 4, 1, struct.pack("<I", height)),
        (258, 3, 3, struct.pack("<I", 0)),  # BitsPerSample offset (patched)
        (259, 3, 1, struct.pack("<HH", 1, 0)),  # Uncompressed
        (262, 3, 1, struct.pack("<HH", 2, 0)),  # RGB
        (273, 4, 1, struct.pack("<I", 0)),  # StripOffsets (patched)
        (274, 3, 1, struct.pack("<HH", 1, 0)),  # Orientation = 1
        (277, 3, 1, struct.pack("<HH", 3, 0)),  # SamplesPerPixel = 3
        (278, 4, 1, struct.pack("<I", height)),
        (279, 4, 1, struct.pack("<I", len(pixels))),
        (284, 3, 1, struct.pack("<HH", 1, 0)),
    ]
    ifd_offset = 8
    ifd_size = 2 + len(entries) * 12 + 4
    bps_offset = ifd_offset + ifd_size
    strip_offset = bps_offset + len(bps)
    entries[2] = (258, 3, 3, struct.pack("<I", bps_offset))
    entries[5] = (273, 4, 1, struct.pack("<I", strip_offset))

    out = bytearray()
    out.extend(b"II")
    out.extend(struct.pack("<HI", 42, ifd_offset))
    out.extend(struct.pack("<H", len(entries)))
    for tag, typ, count, val4 in entries:
        out.extend(struct.pack("<HHI", tag, typ, count))
        out.extend(val4)
    out.extend(struct.pack("<I", 0))
    out.extend(bps)
    out.extend(pixels)
    path.write_bytes(out)


# Deterministic 32x24 RGB gradient JPEG (4:4:4, quality 92) so input bytes are identical on every OS without Pillow.
_RGB_JPEG_B64 = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8MCgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/"
    "2wBDAQMDAwQDBAgEBAgQCwkLEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBD/wAARCAAYACADAREAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/"
    "8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/"
    "8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/"
    "9oADAMBAAIRAxEAPwD8/wDRfAv3f3P6VjTxBz5Tnm2p3ui+Bfu/uf0rup4g/T8pzvbU73RfAv3f3P6V208Qfp2U53tqd7ovgX7v7n9K76eIP07Kc721OP0XwL939z+lfnNPEH+WmU53tqd7ovgX7v7n9K7qeIP07Kc721O90XwL939z+ld1PEH6flOd7ane6L4F+7+5/Su2niD9OynO9tTj9F8C/d/c/pX51TxB/lplOd7ane6L4F+7+5/Su6niD9OynO9tTvdF8C/d/c/pXbTxB+nZTne2p3ui+Bfu/uf0rvp4g/T8pzzbU//Z"
)


def write_rgb_jpeg(path: Path) -> None:
    """Writes a deterministic 32x24 RGB JPEG (exercises decoder_display + rawboy_jpeg.dll)."""
    path.write_bytes(base64.b64decode(_RGB_JPEG_B64))


def main() -> int:
    large = "--large" in sys.argv[2:]
    if len(sys.argv) != 2 + large:
        print(f"Usage: {sys.argv[0]} <output-dir> [--large: also a 24 MP DNG, for timing]", file=sys.stderr)
        return 2
    out_dir = Path(sys.argv[1])
    out_dir.mkdir(parents=True, exist_ok=True)
    write_bayer_dng(out_dir / "01_bayer.dng")
    write_rgb_jpeg(out_dir / "02_display.jpg")
    write_rgb_tiff(out_dir / "03_rgb.tiff")
    if large:
        write_bayer_dng(out_dir / "04_large.dng", 6000, 4000, noise)
    print(f"Generated fixtures in {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
