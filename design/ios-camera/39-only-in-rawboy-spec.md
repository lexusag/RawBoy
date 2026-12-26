# Only in RawBoy: coding spec

Source of truth: page **39 Лише в RawBoy** in `RawBoy PhotoCam.figcraft` (export: `screens/39-only-in-rawboy.png`).
Scope: iOS RawBoy Camera, `ios/Camera`. To be built after the editor of page 38. Code references are to the local branch `claude/ios-photo-editor-1`.

Alex's decisions, 2026-12-25: one choice covers photos **and** video; deleting asks to confirm, RawBoy has no bin of its own.

## What it does

Settings › Saving starts with a new section **Save to**: `Photos` (default, as today) or `Only in RawBoy`.
With the second one, new shots and videos stay in the app and appear only in RawBoy's own gallery.
Blackmagic Camera has the same choice (`Save Clips to: In-App Only`, in its tech specs).

It is not a vault: no password, and the files show in the Files app. The interface never says "private" and shows no lock.

## Rules

1. The choice applies to new shots only. Nothing already saved moves.
2. The destination is fixed at the shutter press (a video: when recording starts) and kept **with the file**, through the queue, Retry and crash recovery. A shot taken as "only in RawBoy" must never reach Photos by itself.
3. RAW + JPEG is one item and always moves as a pair. A merged series or Night gives one finished shot, as today.
4. The box mark (`archivebox.fill`) means "there is no copy in Photos".
5. **To Photos** saves the shot as a normal save would: the JPEG with its edits, and the RAW with it, as one asset in the usual albums. The original and its edits stay in RawBoy.
6. After that the gallery still shows **one** tile, without the mark. If the copy is later deleted in Photos, the mark comes back.
7. Works with no Photos access at all. Access is asked for only at **To Photos**.
8. Timelapses already live in the app; nothing changes for them.

## Screens

| Frame | What |
| --- | --- |
| 1, 3 | The section: two check rows and a footer. `In RawBoy now` with the size shows while anything is kept there, whichever choice is on |
| 2 | Confirmation the first time `Only in RawBoy` is chosen, not asked again: not in Photos or iCloud Photos, gone if RawBoy is deleted |
| 4 | Viewfinder: the mark, 20 pt, in the lower left corner of the last-photo thumbnail while the choice is on. The saving spinner and the unsaved count stay where they are |
| 5 | `In RawBoy now`: count and size of photos, videos, timelapses; `Show in the gallery` (opens with the filter); `Save photos and videos to Photos` |
| 6 | Gallery: all shots together by date. The mark sits inside the format badge (a plain JPEG, which has no badge today, gets one). New filter chip `Only in RawBoy`, shown while there are such items |
| 7 | Viewer: `3 / 8 · Only in RawBoy`. The `Save copy` slot becomes `To Photos`; `Save copy` moves to `⋯` |
| 8 | After it: the info notice `Saved to Photos › RawBoy Camera`, the slot is `Save copy` again |
| 9 | Several selected: the slot is `To Photos` when any of them has no copy there, and acts on those |
| 10 | Delete: `Delete 4 photos?` / `They are only in RawBoy. They can't be restored.` |
| 11 | No Photos access while saving to Photos: the notice gets `Keep here`, which keeps the waiting shots in RawBoy and switches the choice |
| 12 | Info: a new row `Stored in`: `Only in RawBoy`, `RawBoy and Photos` or `Photos` |

Dialogs are drawn as on page 38; a system `.alert` is fine.

Delete in detail: our confirmation covers items without a copy in Photos. If the item has a copy, the text says that the copy stays. If the selection also holds ordinary Photos items, the system's own prompt follows; cancelling that one leaves those items alone.

## Where the files go

- `Documents/` of the app, so that Files can show them. **In the backup** (unlike `Unsaved` and `Timelapses`): they are the only copy, and Apple asks for user data there.
- Names as today. The pair is found by its stem (`GalleryPairing.stem`).
- Moving from `UnsavedStore.ready` is a rename on the same volume, so it needs no extra space.
- A small index beside them (not in `Documents/`): item id, date, the id of the copy in Photos if there is one. The folder wins over the index: files can be deleted or renamed in Files, so rescan when the gallery opens.
- `ios/project.yml`, Camera target: `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`, both true. **Check on a phone** that the folder appears in Files; this rests on Apple's developer forum, not on its documentation. Debug builds write `Documents/debug`, which will show there too.

## Code to touch

| Place | Change |
| --- | --- |
| `CameraSettings` | the new setting; `CapturedShot.settings` already travels with a shot in memory, but not on disk |
| `UnsavedStore` | the destination has to survive a restart (`queued`, `ready`, `recording`), e.g. a separate `ready` folder or a marker file. `recoverQueued` and Retry must respect it |
| `PhotoSaver.save`, `savePair`, `savePhotos`, `saveVideo`, `retryUnsaved` | the one way into Photos for shots: branch here |
| `CameraScreen` | the LONG result sheet calls `PhotoLibraryOutput.save` directly: it must follow the setting |
| `GalleryStore` | items come from `PHAsset` only (`assetsById`): thumbnails, full image, video, Info, share, delete and `canEdit` need a file-backed path. Without library access it lists this session's shots only: files are always listed. Leave out the Photos copies the index knows |
| `GalleryStore.originalFile` | the editor's way to the original: hand over the local file |
| `EditKey` | a case for a shot kept in the app |
| `PhotoEditing` prune | **drops edits of ids that Photos doesn't have, after 30 days.** Edits of kept shots must be excluded, or they are lost |
| `PhotoEditStore.bindRecipe` | bind the capture recipe to the new key |
| `PhotoExporter` | `Save copy` of a kept shot still goes to Photos: the user asks for it |
| Texts | `Keep raw (DNG)` hint, the video and Retry notices and the help say "Photos": each needs the other wording. Add the Ukrainian strings |

## Test

- Unit: the destination survives a kill in each folder; Retry and `recoverQueued` never send a kept shot to Photos; pairs stay together; prune keeps the edits of kept shots; one tile after To Photos, the mark back after the copy is gone.
- On the phone: shoot photo, RAW + JPEG, a series, video; switch the choice while a series saves; Photos access denied; delete a mixed selection; the folder in Files, and a file deleted there.

## Not in this version

A bin, a password, moving old photos out of Photos, saving to an external drive.
