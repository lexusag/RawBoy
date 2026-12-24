# Releasing RawBoy Desktop for Windows

The installers (NSIS, for the current user, no administrator) are made by `.github/workflows/windows-installer.yml`, x64 and
ARM64. Only a release builds them; it installs, opens and removes the x64 one on the runner (`windows/tools/check-installer.ps1`).
Pull requests build none. To try a branch before it is merged: Actions → **Windows test installer** → Run workflow on it; the installers are
in that run.

## A release

Every release attaches `RawBoy-Desktop-<tag>-x64-setup.exe` and `…-arm64-setup.exe`, and tells installed apps. When nothing the
installers are made from changed since the tag they were last built for, it attaches those instead, under their old names, and
installed apps aren't told anything: it is the app they have. "Build RawBoy Desktop even if unchanged" builds them anyway, for example after
a new update key. By hand: Actions →
**Release RawBoy** → Run workflow, with the release's tag and `windows` set to

- **attach to the release** (the default; unchanged ones are reused);
- **build only**: the installers with the tag's version, as artifacts of the run (a dry run; tick "Skip building the APKs" and "Skip
  building RawBoy Desktop's DMG" with it);
- **skip**: leave Windows out.

## Updates

The app asks for `latest.json` on the release `windows-updates` when it starts, and from Help › Check for Updates…. It downloads and
installs only when told to, and not while an export runs or edits aren't saved. That release is made by the first "attach"; it is
apart from the others because not every RawBoy release has a Windows build.

Updates must be signed with our own key (this is not code signing). Without the key the installers are fine, but look for no
updates. Set it up once, **before the first public installer**: an app can only be updated with the key it was built with.

```bash
npx @tauri-apps/cli@2.13.1 signer generate -w ~/rawboy-windows-update.key   # asks for a password
gh secret set WINDOWS_UPDATE_KEY -R lexusag/RawBoy < ~/rawboy-windows-update.key
gh secret set WINDOWS_UPDATE_KEY_PASSWORD -R lexusag/RawBoy
gh variable set WINDOWS_UPDATE_PUBLIC_KEY -R lexusag/RawBoy < ~/rawboy-windows-update.key.pub
```

Keep the key file and its password somewhere safe: without them, everybody has to install the next version by hand.

## Licences

`windows/tools/rust-notices.mjs` writes the licences of all Rust crates in the app into the installer's page, where the Licences window shows
them after `licenses/THIRD_PARTY_NOTICES.txt`. It fails when a new crate comes without a licence text. Anything else that is added to the app goes into
the shared file by hand.

## What the installer registers

In `windows/src-tauri/installer/hooks.nsh`, for the current user: "Open with" for the photo types (never as the default), the entry in
Settings › Default apps, and `rawboy-desktop://auto?as=looks|film|plain&path=…` links (RawBoy Viewer's "Send to RawBoy Auto"; only
paths on a drive letter are taken, since any website can open a link). WebView2 is part of Windows 11; where it is missing the
installer fetches it.

## Not signed yet

Until there is a certificate (W6.1 in `windows-port.md`), SmartScreen warns about the downloaded installer: More info → Run anyway.
