# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""
Generates <repo>/luts/Redscale.png and Movie Green.cube from the LUTs exported from Affinity Photo.

Both looks were graded by hand on a picture in Affinity Photo, so there is no formula behind them: the exports beside
this script are the originals.

- redscale.cube.gz (64 points per axis) becomes Redscale.png, a level 8 HaldCLUT: the same 64 points at 8 bits.
- movie_green.cube (8 points per axis, "the ring LUT") is resampled to 33 points like the other bundled LUTs, with
  a monotone cubic along red, then green, then blue: the 8 original points stay exact and nothing overshoots.

To change a look, export it again from Affinity Photo over the file here and run

    uv run tools/affinity_luts/generate.py
"""

import gzip
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.interpolate import PchipInterpolator

SOURCE_DIR = Path(__file__).resolve().parent
LUT_DIR = SOURCE_DIR.parents[1] / "luts"
CUBE_SIZE = 33


def read_cube(path):
    """A .cube file as [blue, green, red, channel]."""
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt") as file:
        lines = file.read().splitlines()
    size = next(int(line.split()[1]) for line in lines if line.startswith("LUT_3D_SIZE"))
    values = [[float(v) for v in line.split()] for line in lines if line[:1].isdigit()]
    return np.array(values).reshape(size, size, size, 3)


def resample(table, size):
    old = np.linspace(0.0, 1.0, table.shape[0])
    new = np.linspace(0.0, 1.0, size)
    for axis in (2, 1, 0):  # red, green, blue
        table = PchipInterpolator(old, table, axis=axis)(new)
    return table


def redscale():
    table = read_cube(SOURCE_DIR / "redscale.cube.gz")
    pixels = np.round(table * 255.0).astype(np.uint8).reshape(512, 512, 3)  # red changes fastest
    path = LUT_DIR / "Redscale.png"
    # PNG encoders differ: keep the file as it is while the pixels are the same.
    if not path.exists() or not np.array_equal(np.asarray(Image.open(path).convert("RGB")), pixels):
        Image.fromarray(pixels).save(path, optimize=True)
    print(path)


def movie_green():
    table = resample(read_cube(SOURCE_DIR / "movie_green.cube"), CUBE_SIZE).reshape(-1, 3)
    rows = "".join(f"{r:.7f} {g:.7f} {b:.7f}\n" for r, g, b in table)
    path = LUT_DIR / "Movie Green.cube"
    path.write_text(f'TITLE "Movie Green"\nLUT_3D_SIZE {CUBE_SIZE}\n{rows}', newline="\n")
    print(path)


if __name__ == "__main__":
    redscale()
    movie_green()
