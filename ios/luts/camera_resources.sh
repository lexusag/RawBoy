#!/bin/sh
# RawBoy Camera only (post-build, after the frameworks are embedded): ships the LUTs packed in the app bundle and
# drops the engine framework's copy of the text .cube files and of the Lensfun database (Camera never reads it).
# Pro, Auto and the tests keep the framework as built.
set -eu
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
ENGINE="$APP/Frameworks/RawBoyEngine.framework"
PACKED="$DERIVED_FILE_DIR/packed-luts"
/usr/bin/python3 "$SRCROOT/luts/pack_luts.py" "$SRCROOT/../luts" "$PACKED"
mkdir -p "$APP/luts"
/usr/bin/rsync -a --delete "$PACKED/" "$APP/luts/"
rm -rf "$ENGINE/luts" "$ENGINE/lensfun"
# The framework's seal listed the removed files: sign it again (the app is signed after this).
if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
  /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --preserve-metadata=identifier,entitlements,flags --generate-entitlement-der "$ENGINE"
fi
