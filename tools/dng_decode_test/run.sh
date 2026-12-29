#!/bin/sh
# Builds the DNG SDK decoder tests (need cmake and the DNG SDK in third_party/dng_sdk) and runs one:
#   tools/dng_decode_test/run.sh in.dng
# in.dng is a Bayer DNG or a ProRAW that LibRaw reads (a ProRAW is only tested as RawBoy Camera re-saves it); its Small raw (lossy JPEG XL, decoded by the SDK) is made first.
#   tools/dng_decode_test/run.sh --merged bayer.dng out-dir
# makes RawBoy Camera's merged, long, double and linear DNGs from a Bayer DNG and checks them re-saved as lossy JPEG XL.
# On a Mac both also compare the files as Apple's raw decoder (Photos) renders them (apple_raw.swift). Set
# FETCHCONTENT_SOURCE_DIR_LIBRAW to an unpacked LibRaw 0.21.3 to build offline.
set -e
here=$(cd "$(dirname "$0")" && pwd)
build="${TMPDIR:-/tmp}/dng_decode_test_build"
target=dng_decode_test
if [ "$1" = "--merged" ]; then
    target=dng_merge_test
    shift
fi
cmake -S "$here" -B "$build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    ${FETCHCONTENT_SOURCE_DIR_LIBRAW:+-DFETCHCONTENT_SOURCE_DIR_LIBRAW="$FETCHCONTENT_SOURCE_DIR_LIBRAW"} >/dev/null
cmake --build "$build" -j"$(sysctl -n hw.ncpu 2>/dev/null || nproc)" --target "$target"
apple="$build/apple_raw"
if command -v swiftc >/dev/null; then
    swiftc -O "$here/apple_raw.swift" -o "$apple"
else
    echo "NOT CHECKED in Apple's raw decoder: no swiftc"
    apple=:
fi
if [ "$target" = dng_merge_test ]; then
    result=0
    "$build/$target" "$@" || result=1
    [ "$1" = --rewrite ] || "$apple" "$2" || result=1
    exit $result
else
    rm -f "$build/resaved.dng"
    result=0
    "$build/$target" "$1" "$build/resaved.dng" || result=1
    "$apple" "$1" "$build/resaved.dng" || result=1
    exit $result
fi
