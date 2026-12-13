#!/usr/bin/env bash
# Fetches the three prototype AI denoise ONNX models into web/public/models/denoise/
# (same-origin static assets, gitignored via web/public/models/).
set -euo pipefail

DIR="$(cd "$(dirname "$0")/../public/models/denoise" 2>/dev/null || (mkdir -p "$(dirname "$0")/../public/models/denoise" && cd "$(dirname "$0")/../public/models/denoise" && pwd))"
mkdir -p "$DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() {
  local url="$1" dst="$2"
  if [[ -f "$dst" ]]; then
    echo "already have $(basename "$dst") ($(du -h "$dst" | cut -f1))"
    return 0
  fi
  echo "downloading $(basename "$dst")..."
  curl -fL --progress-bar "$url" -o "$dst.part"
  mv "$dst.part" "$dst"
}

# 1. RawNIND UtNet2 Linear Rec.2020 (3ch linear Rec.2020 in/out; weights dual-licensed GPL-3.0 + CC-BY-4.0)
if [[ ! -f "$DIR/rawnind_linear.onnx" ]]; then
  fetch "https://github.com/darktable-org/darktable-ai/releases/download/release-5.6.0/rawdenoise-nind.dtmodel" "$TMP/rawdenoise-nind.zip"
  python3 - "$TMP/rawdenoise-nind.zip" "$DIR/rawnind_linear.onnx" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    names = [n for n in z.namelist() if n.endswith('model_linear.onnx')]
    if not names:
        raise SystemExit(f"model_linear.onnx not found in archive: {z.namelist()}")
    with z.open(names[0]) as src, open(sys.argv[2], 'wb') as dst:
        dst.write(src.read())
print("extracted", names[0], "->", sys.argv[2])
PY
else
  echo "already have rawnind_linear.onnx ($(du -h "$DIR/rawnind_linear.onnx" | cut -f1))"
fi

# 2. NAFNet-SIDD width-32 (MIT; 3ch sRGB [0,1] in/out)
if [[ ! -f "$DIR/nafnet_sidd.onnx" ]]; then
  fetch "https://github.com/darktable-org/darktable-ai/releases/download/release-5.6.0/denoise-nafnet.dtmodel" "$TMP/denoise-nafnet.zip"
  python3 - "$TMP/denoise-nafnet.zip" "$DIR/nafnet_sidd.onnx" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as z:
    names = [n for n in z.namelist() if n.endswith('.onnx')]
    if not names:
        raise SystemExit(f"no .onnx found in archive: {z.namelist()}")
    with z.open(names[0]) as src, open(sys.argv[2], 'wb') as dst:
        dst.write(src.read())
print("extracted", names[0], "->", sys.argv[2])
PY
else
  echo "already have nafnet_sidd.onnx ($(du -h "$DIR/nafnet_sidd.onnx" | cut -f1))"
fi

# 3. DRUNet Color (DPIR / KAIR; 4ch [R, G, B, sigma/255] sRGB [0,1] -> 3ch sRGB [0,1])
fetch "https://huggingface.co/synthscript/drunet-color-onnx/resolve/main/drunet_color.onnx" "$DIR/drunet_color.onnx"

ls -lh "$DIR"
