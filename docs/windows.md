# RawBoy Desktop for Windows

RawBoy's editor, RawBoy Auto, Browse and the Packer in one window, for Windows 11 on x64 and ARM64 PCs. It is
young: tell us what goes wrong. Photos stay where they are, nothing is uploaded, and edits are saved beside each photo in files that
RawBoy Desktop on the Mac and RawBoy on the web read too.

## Install

1. Download `RawBoy-Desktop-<version>-x64-setup.exe` from the [releases](https://github.com/lexusag/RawBoy/releases) (`arm64` for a PC
   with an ARM processor).
2. Open it. It isn't signed yet, so Windows warns: **More info**, then **Run anyway**. It installs for your user only and needs no
   administrator. WebView2, which draws the window, is part of Windows 11; where it is missing the installer downloads it.
3. Start **RawBoy Desktop** from the Start menu.

RawBoy is then under **Open with** for raws, JPEG, PNG and TIFF, but never makes itself the default.

AI denoise and the depth estimate for Portrait blur run on the graphics card (DirectX 12), or more slowly on the processor.

**Updates**: the app looks for a new version when it starts and in Help › Check for Updates…, and installs it only when you say so.

**Removing it**: Settings › Apps › Installed apps. Your photos and their `.xmp` files stay. The uninstaller asks whether to delete the
app's own data, which includes presets: export the ones to keep first.

## The four modes

| | Keys | What it is for |
|---|---|---|
| **Pro** | Ctrl+1 | One photo with every control ([what they do](rawboy.md)), and a filmstrip of its folder |
| **Auto** | Ctrl+2 | A batch developed automatically, with film looks ([RawBoy Auto](auto.md)) |
| **Browse** | Ctrl+3 | RawBoy Viewer: look through folders, rate, sort out, compare, crop, rename, export |
| **Pack** | Ctrl+4 | Raws saved again as smaller DNGs ([RawBoy Packer](packer.md)) |

RawBoy starts in Browse, with the last folder. Photos and folders opened from Explorer open there too, in the window that is already open.
From Browse, **E** edits a photo in Pro, and **Ctrl+Shift+A** or a right-click sends the selected ones to Auto. As is brings them with
only the edits already saved beside them.

Ctrl+O opens photos in Pro and Auto and a folder in Browse, Ctrl+Shift+O always a folder. What you drop on the window goes to the mode
on screen: the editor, Auto's batch, Pack's list or Browse.

In Browse a photo opens inside the window. **Mode › Full-Screen Viewer in Browse** makes it fill the display; Ctrl+Alt+Enter opens a single
photo the other way, F11 switches while one is open. **R** develops a raw with RawBoy instead of showing the camera's preview; pressed
again, the camera's is back. A preview from 2560 px on also stays when you zoom in. A smaller one is a little soft until you zoom in, which
develops the raw. Raws with no preview inside, or a tiny one (under 1024 px), such as a Pixel's own, are always developed by RawBoy. Browse
develops nothing while another mode is on screen, and only the photo you are on and the next one while you look through a folder.

In windows from 1100 pixels that are wider than tall, Pro and Auto have a one-row bar and a panel of sections. An amber dot marks a
section with edits; its Reset takes back that section only. Narrower windows have tabs. Settings (Ctrl+,) has the interface's size, 85 to
150 %; the photo stays sharp at any of them.

## Keys

**F1** shows all of them for the mode you are in, with everything the mouse does. The ones used most:

| Key | Pro | Auto |
|---|---|---|
| ← → | The photo before or after in the folder | From photo to photo (in the grid ↑ ↓ too, Enter opens one) |
| Z, wheel | 100 %, zoom | the same |
| `\`, Y | As shot, before/after slider | |
| F or Tab | Photo only | |
| C, V, B | Crop, Masks, Healing brush | C: Crop, B: Healing brush |
| `=` `-` `0` | Exposure up, down, back (Shift: larger steps) | Brightness, for the selected photos too |
| Shift+C | Edits of the photo before | the same |
| Ctrl+C, Ctrl+V | Copy and paste edits, also between Pro and Auto | the same |
| E | Send to Auto | Edit in Pro (in the grid Ctrl+Enter) |
| Ctrl+E | Export | Export all, or the selected ones |
| Ctrl+Z, Ctrl+Shift+Z | Undo, redo | the same, for the open photo |

The wheel over a slider moves it (Shift: larger steps, Ctrl: finer), and a double-click resets it. Letters work on any keyboard layout.

These are Pro's keys from the start. **Help › Keyboard Shortcuts…** (also in Settings) gives any command of Pro, and those that work everywhere, other keys or more of them: **Add**, then press the keys. The menus and tooltips show yours. Auto, Browse and Pack keep their own keys.

In Browse:

| Key | |
|---|---|
| Enter or double-click, Esc | Open a photo, back to the folder |
| 1 to 5, 0 | Stars, none |
| P, X, U | Pick, reject, neither |
| Ctrl+Enter or E | Edit in Pro |
| Ctrl+Shift+E | Export |
| Delete | Move to the Recycle Bin, after asking |

## Where things are

| What | Where |
|---|---|
| A photo's edits, Auto settings, stars and picks | `NAME.xmp` beside the photo; what other apps keep in it stays |
| Exports from Pro | `NAME-rawboy.jpg` or `.tif`, beside the photo or in a folder you choose |
| Exports from Auto | `NAME-auto.jpg` or `.tif`, or your own file name template, beside each photo or in a folder |
| Packed DNGs | `NAME-packed.dng` beside each raw, or in a folder you choose, with the folders the raws came in |
| Photos deleted in Browse | the Recycle Bin, or with the bin the folder `_bin` inside theirs |
| Your LUTs | the folder you chose in the LUT section; RawBoy only reads it |
| Presets, settings, Auto's analysis cache (up to 1 GB) | `%LOCALAPPDATA%\app.rawboy.desktop` |

Exports and packed files never replace an existing one. If Pack is to move raws to the Recycle Bin, each goes only once its own DNG is whole on
the disk, and none after Stop; **Pack Again** needs the raw to be there. Pack lists raws that are only in the cloud, but doesn't read them. Elsewhere, photos that are only in the cloud (OneDrive and the like) are left out of folders,
as opening them would download them; click one in the filmstrip, or pick it with Open, to get it.

While RawBoy exports a batch or packs, the computer doesn't go to sleep by itself, and signing out or shutting down first shows what it would
interrupt. When memory runs low, RawBoy keeps fewer pictures ready and Auto works on one photo at a time.

## If something goes wrong

If RawBoy stops by itself it starts again and says so. Edits are saved beside the photos as you work, so at most the last second is lost; a
batch in Auto has to be added again and comes back with its settings.

**Help › Crash Report…** shows what is known: the last errors and steps, what Windows noted down, and this computer's version of Windows and
memory. It has names of photos in it, but no pictures, and folders are written without your user name. Nothing is sent by itself: **Copy Text**, or
**Show File in Explorer** to attach the file to an [issue](https://github.com/lexusag/RawBoy/issues). The reports are in
`%LOCALAPPDATA%\app.rawboy.desktop\crash`.

## What is missing

- **HEIC** photos don't open: Windows' web view can't decode them.
- **Browse** doesn't show videos.
- Compared with the Mac: no video mode, no HEIC export, and only one window at a time.

[Feature matrix](features.md) has the whole comparison. Something wrong? Open an
[issue](https://github.com/lexusag/RawBoy/issues) with the version from the Help menu.

## For developers

Building and testing: [windows/README.md](../windows/README.md). Releasing: [windows-release.md](windows-release.md). The plan and how
each step was built: [windows-port.md](windows-port.md).
