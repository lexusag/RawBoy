#!/bin/bash
# Puts the Adobe DNG SDK 1.7.1 into third_party/dng_sdk (git-ignored; see third_party/README.md) for CI builds.
#
# The zip comes from, in order: third_party/dng_sdk_1_7_1.zip if it is already there (actions/cache restores it), the
# mirror in DNG_SDK_URL (the repo variable of that name, e.g. a release asset of this repository), then Adobe. Every
# copy must match SHA256 below before it is unpacked: the SDK is compiled into the signed apps, the DMG and the
# website. A download from Adobe failed on 2026-11-22 and took a release down, hence the mirror and the retries.
set -euo pipefail

ZIP=dng_sdk_1_7_1.zip
SHA256="5366d9abd0e623858573bfaf0291b5e352d704f51b322753a22f82af3ae6e0c2"
ADOBE_URL="https://download.adobe.com/pub/adobe/dng/$ZIP"

cd "$(dirname "$0")/../../third_party"

sum() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$ZIP" | cut -d' ' -f1
    else
        sha256sum "$ZIP" | cut -d' ' -f1
    fi
}

matches() {
    [ -f "$ZIP" ] || return 1
    actual=$(sum)
    if [ -z "$SHA256" ]; then
        echo "::error::No SHA-256 pinned in tools/ci/fetch-dng-sdk.sh. This copy's is $actual: check it against a known-good copy, then pin it."
        exit 1
    fi
    [ "$actual" = "$SHA256" ] && return 0
    echo "::warning::$ZIP has SHA-256 $actual, expected $SHA256; discarding it"
    rm -f "$ZIP"
    return 1
}

fetch() {  # fetch <url>
    echo "Downloading $1"
    curl -fsSL --retry 4 --retry-delay 10 --retry-all-errors --connect-timeout 30 --max-time 600 -o "$ZIP" "$1" ||
        { echo "::warning::Download from $1 failed"; rm -f "$ZIP"; return 1; }
}

if ! matches; then
    { [ -n "${DNG_SDK_URL:-}" ] && fetch "$DNG_SDK_URL" && matches; } ||
        { fetch "$ADOBE_URL" && matches; } ||
        { echo "::error::Could not get a verified $ZIP (mirror: ${DNG_SDK_URL:-not set}, then Adobe)"; exit 1; }
fi

rm -rf dng_sdk dng_sdk_1_7_1
if command -v unzip >/dev/null 2>&1; then
    unzip -q "$ZIP"
elif command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -e "$ZIP" .
elif command -v python >/dev/null 2>&1; then
    python -m zipfile -e "$ZIP" .
else
    tar -xf "$ZIP"
fi
mv dng_sdk_1_7_1 dng_sdk
echo "DNG SDK ready (SHA-256 $SHA256)"
