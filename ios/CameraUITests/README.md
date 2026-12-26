# RawBoy Camera UI tests

Smoke tests of the viewfinder's gestures on a real iPhone: the manual panel in all three orientations, taps and swipes
beside it, the exposure and film swipes, a pinch that starts on the focus ring. They never press the shutter, record or
the volume keys. They do leave Exposure at 0 and the zoom at 1x.

Run them on the `.dev` copy of the app (`RB_ID_SUFFIX=.dev`), so the real app and its data stay as they are. Without
it, xcodebuild installs its Debug build over the real app before any test runs (the tests then skip). The phone
must be unlocked, the camera allowed to that copy, and Settings > Keep screen on turned on. Zoom mode must be on for the
pinch test (else it is skipped).

From the repository root, after `ios/native/build.sh` and `cd ios && xcodegen`. Take the device id from
`xcrun devicectl list devices` and your own team id from Xcode; don't commit either.

```sh
xcodebuild build-for-testing -project ios/RawBoy.xcodeproj -scheme CameraUITests \
  -destination 'id=<device id>' -derivedDataPath ios/build/dd-hunt \
  RB_ID_SUFFIX=.dev DEVELOPMENT_TEAM=<team id> -allowProvisioningUpdates

xcodebuild test-without-building -project ios/RawBoy.xcodeproj -scheme CameraUITests \
  -destination 'id=<device id>' -derivedDataPath ios/build/dd-hunt \
  RB_ID_SUFFIX=.dev DEVELOPMENT_TEAM=<team id> -collect-test-diagnostics never
```

The idle test is skipped by default: it takes over 3 minutes and the phone has to lie still. Run it by putting
`TEST_RUNNER_RB_SLOW_UI_TESTS=1` before the second command and adding
`-only-testing:CameraUITests/CameraSmokeTests/testIdleSlow`.

`PhotoEditorTests` edits a photo of the gallery (a RAW if there is one among the first 16, else set
`TEST_RUNNER_RB_ANY_PHOTO=1`), checks it comes back after the app is ended, and reverts it. It never shoots, shares or deletes. The
editor's times, frames and memory are the `editor` lines of the copy's Documents/debug/shots.txt.

`RetouchTests` opens the photo in `TEST_RUNNER_RB_FACES` (several faces) and a picture without any in `TEST_RUNNER_RB_NO_FACES`; without them it is skipped. Run it on an erased simulator:
it opens the newest photo of the gallery.

`EditorTourTests` opens every screen of the photo editor, upright and on its side, and keeps a picture of each, to compare with
`design/ios-camera/screens/40-editor-simpler.png`. The shared steps of the editor's tests are in `EditorSteps.swift`.

Screenshots and result bundles stay out of git: the viewfinder may show people.
