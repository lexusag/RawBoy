**Xcode selection for iOS and macOS builds (CI, 2026-11-29)**

- All workflows pick Xcode through `tools/ci/select-xcode.sh`. Set the `XCODE_VERSION` repository variable (for example `27`) to build with that Xcode, a beta included; unset keeps the newest stable one. Apple requires the iOS 27 SDK for App Store Connect uploads from April 2027.
