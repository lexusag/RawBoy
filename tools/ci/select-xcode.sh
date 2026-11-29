#!/bin/bash
# Selects the Xcode every macOS/iOS workflow builds with (one place to change).
#
#   XCODE_VERSION unset/empty  newest stable Xcode installed (beta and rc folders are skipped)
#   XCODE_VERSION=27           newest /Applications/Xcode_27*.app, a beta included: asking for it by name opts in
#   XCODE_VERSION=26.6         that exact release
#
# The workflows pass `vars.XCODE_VERSION` (repo Settings > Secrets and variables > Actions > Variables), so moving the
# release to a new Xcode needs no commit. Apple requires the iOS 27 SDK (Xcode 27) for App Store Connect uploads from
# April 2027 (ITMS-90725).
set -euo pipefail

want="${XCODE_VERSION:-}"
if [ -n "$want" ]; then
    # Matches `Xcode_27.app`, `Xcode_27_beta_2.app`, `Xcode_26.6.app`, not `Xcode_260.app`.
    xcode=$(ls -d /Applications/Xcode_"$want".app /Applications/Xcode_"$want"[._]*.app 2>/dev/null | sort -V | tail -1 || true)
    if [ -z "$xcode" ]; then
        echo "::error::XCODE_VERSION=$want is not installed on this runner. Installed:" >&2
        ls -d /Applications/Xcode_*.app >&2
        exit 1
    fi
else
    xcode=$(ls -d /Applications/Xcode_*.app | grep -iv -e beta -e rc | sort -V | tail -1)
fi

sudo xcode-select -s "$xcode/Contents/Developer"
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version | sed 's/^/iOS SDK /'
