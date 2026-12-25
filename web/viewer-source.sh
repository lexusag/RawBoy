#!/bin/sh
# Where @rawboy/viewer (RawBoy Viewer's TypeScript package: the file and window hosts) comes from:
#
#   web/viewer-source.sh local [path]   a sibling checkout (default ../../RawBoyImageViewer): development. Builds it; after a
#                                       change there run its `npm run build` again.
#   web/viewer-source.sh git            the package attached to the Viewer release pinned below: CI and releases
#
# It changes package.json and package-lock.json: commit them only for `git`. ios/viewer-source.sh is the Mac's twin: raise
# both pins and windows/src-tauri/Cargo.toml's tags together.
set -e
VIEWER_FROM="${VIEWER_FROM:-0.7.10}"
case "$1" in
local) path=$(cd "${2:-$(dirname "$0")/../../RawBoyImageViewer}" && pwd)/web ;;
git) ;;
*) echo "usage: $0 local [path] | git" >&2; exit 2 ;;
esac
cd "$(dirname "$0")"
if [ "$1" = local ]; then
    (cd "$path" && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm ci && npm run build)
    npm install "$path/packages/viewer"
else
    npm install --save-exact "https://github.com/lexusag/RawBoyImageViewer/releases/download/v$VIEWER_FROM/rawboy-viewer-$VIEWER_FROM.tgz"
fi
echo "@rawboy/viewer now comes from: $1"
