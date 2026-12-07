# Building RawBoy

## Building

Needs Android Studio (Ladybug or newer) with **NDK 27.2** and **CMake 3.22.1** from the SDK Manager.
Open the folder and let Gradle sync. The first native build downloads LibRaw and needs network access.
Command line: `./gradlew :app-pro:assembleDebug` (RawBoy), `./gradlew :app-auto:assembleDebug` (RawBoy Auto), `./gradlew :app-camera:assembleDebug` (RawBoy Camera) or `./gradlew :app-video:assembleDebug` (RawBoy Video). The Gradle daemon is pinned to JDK 21 (`gradle/gradle-daemon-jvm.properties`), because Gradle 8.11 can't run on the Java 25 that Android Studio bundles.

RawBoy Camera's debug build can install next to the Play version: `-Prawboy.debugIdSuffix=.dev` (or the same line in
`~/.gradle/gradle.properties`) appends that suffix to the package name (`app.rawboy.camera.dev`, its own data and
calibration) and `-debug` to the version name. Off by default. Local builds for one phone can add
`-Prawboy.abis=arm64-v8a` (ABIs come from `rawboy.abis` in `gradle.properties`).

minSdk 29 (Android 10). No storage permissions needed: input comes through the system picker or "Open with",
and output goes through MediaStore.

The iOS apps are built with Xcode on a Mac: see [Installing on your iPhone](ios-install.md).

## Release build

1. Create a signing key once (keep the file and passwords safe; you need the same key for every update):
   ```
   keytool -genkeypair -v -keystore ~/keys/rawboy-release.jks -alias rawboy -keyalg RSA -keysize 4096 -validity 10000
   ```
2. Create `keystore.properties` in the repo root (git-ignored):
   ```
   storeFile=/Users/<you>/keys/rawboy-release.jks
   storePassword=...
   keyAlias=rawboy
   keyPassword=...
   ```
3. Put the Adobe DNG SDK in `third_party/dng_sdk` ([third_party/README.md](../third_party/README.md)): release builds
   fail without it, and so do the Android debug builds (`checkDngSdk`).
4. Build:
   - APK to install directly: `./gradlew :app-pro:assembleRelease` → `app-pro/build/outputs/apk/release/app-pro-release.apk`
     (RawBoy Auto: `:app-auto:assembleRelease` → `app-auto/build/outputs/apk/release/app-auto-release.apk`)
   - Bundle for Google Play: `./gradlew :app-pro:bundleRelease` → `app-pro/build/outputs/bundle/release/app-pro-release.aab`
     (likewise `:app-auto:bundleRelease`)
   - Build all: `./gradlew :app-pro:assembleRelease :app-auto:assembleRelease :app-camera:assembleRelease :app-video:assembleRelease`
     (camera APK: `app-camera/build/outputs/apk/release/app-camera-release.apk`)

   Both apps are signed with the same `keystore.properties`.

   Release builds are minified with R8 and resource-shrunk. Without `keystore.properties`, you get `app-release-unsigned.apk`, which Android won't install.

   On GitHub, publishing a release runs `.github/workflows/release.yml`, which builds the four apps (Pro, Auto, Camera, Video; an app untouched since the last release reuses that release's APK) signed with the
   `KEYSTORE_FILE` (base64 .jks) and `KEYSTORE_PASS` secrets and attaches the APKs to the release. The version
   comes from the tag: `vX.Y.Z` → versionName `X.Y.Z`, versionCode `X*10000 + Y*100 + Z` (Y and Z below 100; each
   release's tag must be higher than the last). Local builds use `rawboy.versionName`/`rawboy.versionCode` from
   `gradle.properties`. Google Play bundles are built and uploaded by a separate, manually started workflow: see
   [Publishing to Google Play](google-play.md).

## RawBoy Desktop (macOS)
Needs Xcode, `brew install xcodegen glslang spirv-cross` and the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain`). `ios/native/build.sh` builds the native libraries (all slices; `build.sh macos` only the Mac one), then `cd ios && xcodegen` and build the `RawBoyDesktop` scheme (arm64). The release workflow's `desktop` job does the same and attaches a signed, notarized DMG to the release (falling back to ad-hoc signing when the signing secrets aren't set); see [Signing and notarizing RawBoy Desktop](macos-release.md) and [RawBoy Desktop](desktop.md).
