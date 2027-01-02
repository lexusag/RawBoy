#!/bin/sh
# Builds ACE-Step's runner, acestep.cpp (MIT, with ggml, MIT), for RawBoy Desktop's Generate Music: two programs, ace-lm and
# ace-synth, into ios/native/out/acestep/. The app runs them as separate programs (Contents/Helpers) and never links them.
# Apple silicon only; statically linked, with the Metal shaders inside, so that each is one file. Needs Xcode, CMake and git.
set -e
cd "$(dirname "$0")"

COMMIT=dea01b490beb0a58dfd6d4b8d37bfb8392236176
SRC=build/acestep.cpp
OUT=out/acestep

[ -d "$SRC/.git" ] || git clone --quiet --filter=blob:none https://github.com/ServeurpersoCom/acestep.cpp "$SRC"
git -C "$SRC" cat-file -e "$COMMIT^{commit}" 2> /dev/null || git -C "$SRC" fetch --quiet origin "$COMMIT"
git -C "$SRC" checkout --quiet --force "$COMMIT"
git -C "$SRC" submodule update --quiet --init --recursive

# std::from_chars for floats needs macOS 26: use the reader the source already has for older libraries.
sed -i '' 's/^#if defined(_LIBCPP_VERSION) \&\& _LIBCPP_VERSION < 200000$/#if defined(__APPLE__)/' "$SRC/src/pipeline-synth-ops.cpp"
grep -q '^#if defined(__APPLE__)$' "$SRC/src/pipeline-synth-ops.cpp"

# GGML_NATIVE=OFF: the build machine's processor may have instructions that an older Mac lacks.
cmake -S "$SRC" -B build/acestep -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF > /dev/null
cmake --build build/acestep -j "$(sysctl -n hw.ncpu)" --target ace-lm ace-synth

mkdir -p "$OUT"
cp build/acestep/ace-lm build/acestep/ace-synth "$OUT/"
strip -x "$OUT/ace-lm" "$OUT/ace-synth"
codesign --force --sign - "$OUT/ace-lm" "$OUT/ace-synth" 2> /dev/null
