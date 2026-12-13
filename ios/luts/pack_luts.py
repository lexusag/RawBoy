#!/usr/bin/env python3
"""Copies a LUT folder, packing each .cube (text) into the binary LutLoader.unpack reads, under the same name.

Layout inside the .xz stream: "RBL1", u32 header length, the .cube's own non-data lines (TITLE, licence comments,
LUT_3D_SIZE), u32 size, 3+3 f32 (value of 0 and of 65535 per file, repeated per channel), then u16 nodes, red fastest,
each the difference from the previous node along red, as all low bytes followed by all high bytes. Little endian.

Usage: pack_luts.py <source folder> <destination folder>
"""
import array, lzma, os, shutil, struct, sys


def pack(text):
    header, values, size = [], [], 0
    for line in text.splitlines():
        s = line.strip()
        if s and (s[0].isdigit() or s[0] in "-."):
            values.extend(float(v) for v in s.split()[:3])
            continue
        header.append(line)
        if s.startswith("LUT_3D_SIZE"):
            size = int(s.split()[1])
    if not size or len(values) != size ** 3 * 3:
        raise ValueError("not a complete 3D .cube")
    lo, hi = min(values), max(values)
    scale = 65535.0 / (hi - lo) if hi > lo else 0.0
    q = [int((v - lo) * scale + 0.5) for v in values]
    d = array.array("H", q)
    row = size * 3
    for start in range(0, len(q), row):
        for i in range(start + 3, start + row):
            d[i] = (q[i] - q[i - 3]) & 0xFFFF
    if sys.byteorder == "big":
        d.byteswap()
    raw = d.tobytes()
    head = "\n".join(header).encode("utf-8")
    payload = (b"RBL1" + struct.pack("<I", len(head)) + head + struct.pack("<I6f", size, lo, lo, lo, hi, hi, hi)
               + raw[0::2] + raw[1::2])
    # CRC32 and preset 6: what Apple's Compression framework (NSData.decompressed(using: .lzma)) reads.
    return lzma.compress(payload, format=lzma.FORMAT_XZ, check=lzma.CHECK_CRC32, preset=6)


def main(src, dst):
    # Drop what an earlier build packed from files that are gone since.
    for folder, _, names in os.walk(dst):
        for name in names:
            if not os.path.exists(os.path.join(src, os.path.relpath(folder, dst), name)):
                os.remove(os.path.join(folder, name))
    for folder, _, names in os.walk(src):
        out = os.path.join(dst, os.path.relpath(folder, src))
        os.makedirs(out, exist_ok=True)
        for name in names:
            if name.startswith("."):
                continue
            a, b = os.path.join(folder, name), os.path.join(out, name)
            if os.path.exists(b) and os.path.getmtime(b) >= max(os.path.getmtime(a), os.path.getmtime(__file__)):
                continue
            if name.lower().endswith(".cube"):
                with open(a, encoding="utf-8", errors="replace") as f:
                    data = pack(f.read())
                with open(b, "wb") as f:
                    f.write(data)
            else:
                shutil.copyfile(a, b)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
