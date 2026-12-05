#!/usr/bin/env sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT="$(CDPATH= cd -- "$DIR/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/test_rbraw"

CXX="${CXX:-c++}"
"$CXX" -std=c++17 -O2 -Wall -Wextra -pthread \
    "$DIR/test_rbraw.cpp" \
    "$ROOT/app-video/src/main/cpp/raw_video_writer.cpp" \
    "$ROOT/app-video/src/main/cpp/raw_video_reader.cpp" \
    -o "$OUT"

"$OUT"
rm -f "$OUT"
