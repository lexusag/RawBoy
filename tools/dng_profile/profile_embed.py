"""Writes a copy of a DNG with a profile fitted by profile_fit.py embedded in IFD0 (the Lightroom experiment).

python3 -I profile_embed.py <in.dng> <profile.json> <out.dng>

Adds ProfileName, ProfileToneCurve, ProfileLookTableDims/Data, ProfileLookTableEncoding (sRGB),
DefaultBlackRender (None) and ProfileEmbedPolicy (allow copying) to IFD0 of a little-endian DNG (DngCreator's, as
RawBoy Camera writes). The old IFD0 stays where it is; a new one with every old entry plus these goes at the end of
the file, and the header points to it, so every other offset in the file stays valid. Never run it on the only
copy of a photo.
"""

import json
import struct
import sys

TYPE_SIZE = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4}
ASCII, LONG, FLOAT = 2, 4, 11


def read_ifd0(data):
    if data[:4] != b"II*\x00":
        raise SystemExit("not a little-endian TIFF/DNG")
    off = struct.unpack_from("<I", data, 4)[0]
    n = struct.unpack_from("<H", data, off)[0]
    entries = {}
    for i in range(n):
        tag, typ, count, raw = struct.unpack_from("<HHI4s", data, off + 2 + 12 * i)
        entries[tag] = (typ, count, raw)
    next_ifd = struct.unpack_from("<I", data, off + 2 + 12 * n)[0]
    return entries, next_ifd


def main():
    src, profile_path, dst = sys.argv[1:4]
    data = bytearray(open(src, "rb").read())
    with open(profile_path, encoding="utf-8") as f:
        profile = json.load(f)
    entries, next_ifd = read_ifd0(data)

    def align():
        if len(data) % 2:
            data.append(0)

    def put(tag, typ, values):
        if typ == ASCII:
            blob = values.encode("ascii") + b"\0"
            count = len(blob)
        else:
            fmt = {LONG: "I", FLOAT: "f"}[typ]
            blob = struct.pack("<%d%s" % (len(values), fmt), *values)
            count = len(values)
        if len(blob) <= 4:
            raw = blob.ljust(4, b"\0")
        else:
            align()
            raw = struct.pack("<I", len(data))
            data.extend(blob)
        entries[tag] = (typ, count, raw)

    dims = profile["dims"]
    curve = [v for point in profile["curve"] for v in point]
    table = [v for entry in profile["table"] for v in entry]
    assert len(table) == dims[0] * dims[1] * dims[2] * 3
    put(50936, ASCII, "RawBoy " + profile["name"])  # ProfileName
    put(50940, FLOAT, curve)  # ProfileToneCurve
    put(50941, LONG, [0])  # ProfileEmbedPolicy: allow copying
    put(50981, LONG, dims)  # ProfileLookTableDims: hue, sat, value divisions
    put(50982, FLOAT, table)  # ProfileLookTableData: value-major, hue, sat-minor; hue shift, sat scale, value scale
    put(51108, LONG, [1])  # ProfileLookTableEncoding: sRGB-encoded value axis
    put(51110, LONG, [1])  # DefaultBlackRender: None

    align()
    ifd = len(data)
    tags = sorted(entries)
    data.extend(struct.pack("<H", len(tags)))
    for tag in tags:
        typ, count, raw = entries[tag]
        data.extend(struct.pack("<HHI4s", tag, typ, count, raw))
    data.extend(struct.pack("<I", next_ifd))
    struct.pack_into("<I", data, 4, ifd)
    with open(dst, "wb") as f:
        f.write(data)
    print(f"{dst}: profile '{profile['name']}', {len(tags)} IFD0 entries")


if __name__ == "__main__":
    main()
