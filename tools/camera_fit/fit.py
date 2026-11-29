#!/usr/bin/env python3
# RawBoy Camera bring-up: fits the viewfinder's 512 px linear copy against the shot's raw copy (debug builds' DebugProbe
# dumps, files/debug/<id>-vf.f16 and <id>-raw.f16, half-float RGB with a .txt beside each). Prints the alignment, the
# viewfinder/raw ratio per 1 EV band of the raw, per channel, the log-log slope (1.0 = same tone) and the log-chroma
# spread (saturation). See docs/camera-platforms.md, "Adding a phone". Needs numpy.
#
# Pull a shot's files (P = the debug package, e.g. app.rawboy.camera.dev):
#   id=$(adb shell run-as $P ls -t files/debug | head -1 | cut -d- -f1)
#   for f in $id-vf.f16 $id-vf.txt $id-raw.f16 $id-raw.txt; do adb exec-out run-as $P cat files/debug/$f > <dir>/$f; done
#   python3 tools/camera_fit/fit.py <dir> $id
#   adb shell run-as $P rm -r files/debug        # afterwards
# The id is the shot's number since the process started: a restart begins at 1 again and overwrites older files.
# Usage: fit.py <dir or tuning zip> [id]: the viewfinder's 512 px copy vs the shot's (both linear Rec.2020, upright, half floats).
# Without an id, every shot in the folder or zip. A tuning zip comes from Settings › Collect tuning data (release builds
# too, report/TuningData.kt): its copies are numbered 1, 2, ... and log.txt and device-report.txt sit beside them
# (an iPhone's zip, ios/Camera/report/TuningData.swift, has them inside one folder: found either way).
#
# fit.py --noise <dir or iPhone tuning zip>: the iPhone's Bayer noise scale per lens (ios/Camera/capture/
# NoiseSelfTuning.swift's estimate, the same maths: each shot's measured colour noise as the ISO table's ISO, over the
# shot's ISO), with each 256 px full-resolution crop's own high-pass noise as a check (a plain wall or a finger over
# the lens reads clean; texture reads as noise), and the shots' timings. Per lens: the geometric mean of the estimates
# that aren't at the 1..32 clamp, the number to put in NoiseSelfTuning.fitted.
import sys, re, os, glob, math, tempfile, zipfile, numpy as np

def fit(d, i):
    Y = np.array([0.2627, 0.6780, 0.0593])
    def load(n):
        t = open(f'{d}/{i}-{n}.txt').read(); w, h = map(int, t.split()[:2])
        return np.frombuffer(open(f'{d}/{i}-{n}.f16', 'rb').read(), np.float16).astype(float).reshape(h, w, 3), t
    vf, note = load('vf'); raw, _ = load('raw')
    scale = float(re.search(r'scale ([\d.]+)', note).group(1))
    m = re.search(r'colour ([-\d.E ]+?) ccm', note)
    C = np.array(list(map(float, m.group(1).split()))).reshape(3, 3).T if m and 'null' not in m.group(1) else None  # GL column-major -> rows
    def zoom(a, z, dx, dy):  # centre crop 1/z of a, shifted, bilinear back to full size
        h, w = a.shape[:2]; cw, ch = w / z, h / z; x0, y0 = (w - cw) / 2 + dx, (h - ch) / 2 + dy
        yy, xx = np.mgrid[0:h, 0:w]
        sx = np.clip(x0 + (xx + .5) * cw / w - .5, 0, w - 1.001); sy = np.clip(y0 + (yy + .5) * ch / h - .5, 0, h - 1.001)
        xi, yi = sx.astype(int), sy.astype(int); fx, fy = (sx - xi)[..., None], (sy - yi)[..., None]
        return a[yi, xi] * (1 - fx) * (1 - fy) + a[yi, xi + 1] * fx * (1 - fy) + a[yi + 1, xi] * (1 - fx) * fy + a[yi + 1, xi + 1] * fx * fy
    grey = lambda a: np.log2(np.maximum(a @ Y, 1e-5))[40:-40, 40:-40]
    def corr(a, b): a, b = a - a.mean(), b - b.mean(); return (a * b).sum() / np.sqrt((a * a).sum() * (b * b).sum())
    best = max((corr(grey(vf), grey(zoom(raw, z, dx, dy))), z, dx, dy)
               for z in np.arange(1, 1.31, .02) for dx in range(-8, 9, 2) for dy in range(-8, 9, 2))
    print('alignment: corr %.3f zoom %.2f dx %d dy %d' % best)
    box = lambda a: a[:a.shape[0] // 8 * 8, :a.shape[1] // 8 * 8].reshape(a.shape[0] // 8, 8, a.shape[1] // 8, 8, 3).mean((1, 3)).reshape(-1, 3)
    V, R = box(vf), box(zoom(raw, *best[1:]))
    ok = (R.min(1) > 1e-4) & (V.min(1) > 1e-4) & (R.max(1) < .9 * R.max()); V, R = V[ok], R[ok]
    yv, yr = V @ Y, R @ Y; k = np.median(yv / yr)
    bins = np.floor(np.log2(yr / np.median(yr)))
    for b in sorted(set(bins)):
        s = bins == b
        if s.sum() >= 10: print(f'raw {b:+.0f} EV: n {s.sum():4d} vf/raw {np.median(yv[s] / yr[s]) / k:.3f}')
    print('vf/raw per channel', np.round(np.median((V / k) / R, 0), 3))
    print('log-log slope vf vs raw %.2f' % np.polyfit(np.log2(yr), np.log2(yv), 1)[0])
    sat = lambda A: np.median(np.std(np.log(A), 1))  # log-chroma spread
    if C is not None:
        P = (np.linalg.inv(C) @ (V / scale).T).T     # the preview before the app's colour matrix
        print(f'log-chroma spread: raw {sat(R):.3f} viewfinder {sat(V):.3f} preview without C {sat(P):.3f}')


def iso_table(iso):  # AutoTone.noiseSettings(iso, splitLuma: false).0
    pts = [[400, 0], [1600, 20], [6400, 45], [25600, 65]]
    if iso <= pts[0][0]: return pts[0][1]
    if iso >= pts[-1][0]: return pts[-1][1]
    i = max(j for j, p in enumerate(pts) if p[0] <= iso); a, b = pts[i], pts[i + 1]
    return math.floor(a[1] + (b[1] - a[1]) * math.log2(iso / a[0]) / math.log2(b[0] / a[0]) + .5)

def table_iso(v):  # NoiseSelfTuning.tableIso
    top = math.log2(25600 / 400)
    if v < 2 or v > iso_table(400 * 2 ** top) - 2: return None
    lo, hi = 0, top
    for _ in range(24):
        m = (lo + hi) / 2
        if iso_table(400 * 2 ** m) < v: lo = m
        else: hi = m
    return 400 * 2 ** ((lo + hi) / 2)

def noise(d):
    per_lens = {}
    ids = sorted({os.path.basename(f)[:-9] for f in glob.glob(f'{d}/*-shot.txt')}, key=lambda s: (len(s), s))
    for i in ids:
        t = open(f'{d}/{i}-shot.txt').read()
        lens = re.search(r'lens (\S+)', t).group(1); iso = float(re.search(r'\niso ([\d.]+)', t).group(1))
        chroma = float(re.search(r'chroma ([\d.eE-]+)', t).group(1))
        colour = min(max(math.floor(2600 * chroma * 2 ** (0.7 / 2) + .5), 0), 100)  # measuredNoiseSettings at exposure 0
        eq = table_iso(colour)
        est = None if eq is None or iso <= 0 else min(max(eq / iso, 1), 32)
        crop = ''
        if os.path.exists(f'{d}/{i}-crop.f16'):
            note = open(f'{d}/{i}-crop.txt').read(); w, h = map(int, note.split()[:2])
            clip = float(re.search(r'clip ([\d.]+)', note).group(1))
            a = np.sqrt(np.maximum(np.frombuffer(open(f'{d}/{i}-crop.f16', 'rb').read(), np.float16).astype(float).reshape(h, w, 3) / clip, 0))
            def hp(x):  # minus a 5x5 box: the fine noise, in the denoise's sqrt domain
                p = np.pad(x, 2, mode='edge'); b = sum(p[dy:dy + h, dx:dx + w] for dy in range(5) for dx in range(5)) / 25
                return (x - b)[4:-4, 4:-4]
            L = a.mean(2)
            crop = f' crop: level {np.mean(a ** 2):.3f} luma hp {hp(L).std():.4f} chroma hp {np.mean([hp(a[..., c] - L).std() for c in range(3)]):.4f}'
        timing = re.search(r'timing (.*)', t)
        print(f'shot {i}: {lens} ISO {iso:g} chroma {chroma:.4f} -> colour {colour} -> '
              + (f'scale {est:.1f}' + (' (clamped)' if est in (1, 32) else '') if est else 'no estimate (flat part of the table)')
              + crop + (f'\n    {timing.group(1)}' if timing else ''))
        if est and 1 < est < 32: per_lens.setdefault(lens, []).append(est)
    for lens, es in sorted(per_lens.items()):
        print(f'lens {lens}: scale {2 ** np.mean(np.log2(es)):.1f} from {len(es)} shots ({", ".join(f"{e:.1f}" for e in es)})')

args = sys.argv[1:]
noise_mode = args[:1] == ['--noise']
if noise_mode: args = args[1:]
src = args[0]
if zipfile.is_zipfile(src):
    tmp = tempfile.mkdtemp(prefix='rawboy-tuning-')
    zipfile.ZipFile(src).extractall(tmp)
    src = tmp
# The iPhone's zip holds one folder (rawboy-camera-tuning-<model>/): look inside it.
inner = [e for e in glob.glob(f'{src}/*') if os.path.isdir(e)]
if not glob.glob(f'{src}/*.txt') and len(inner) == 1: src = inner[0]
if noise_mode:
    noise(src)
    sys.exit()
ids = args[1:] or sorted({os.path.basename(f)[:-8] for f in glob.glob(f'{src}/*-raw.f16')
                              if os.path.exists(f[:-7] + 'vf.f16')}, key=lambda s: (len(s), s))
for i in ids:
    if len(ids) > 1: print(f'--- shot {i}: ' + open(f'{src}/{i}-vf.txt').read().split('\n')[1].split(' scale')[0])
    fit(src, i)
    sys.stdout.flush()
