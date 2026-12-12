**Fixes from the code review (iOS, 2026-12-12)**

- Camera: with **Keep RAW** off, a shot interrupted during its save no longer comes back as a RAW on the next start.
- Camera: quick shutter taps can't pass the queue's limit; a video that doesn't play is dropped, and one file Photos rejects no longer stops **Retry** for the rest.
- Camera: a recording started on a very hot phone gets the full 20 s instead of stopping at once; the heat banner no longer stays after the phone cooled in the background.
- Camera: with ISO and shutter by hand or AE LOCK, shadows, highlights and contrast stay put too.
- Camera: WB and AE locks match the camera again after an interruption or a camera restart; **LOCK** under WB now releases on a second tap.
- Camera: the manual scale's long numbers fit in landscape; larger QR bar buttons; **Keep screen on** is in Help.
- Camera gallery: shared files are cleaned up and no longer overwrite each other; changing the filter drops the hidden items from the selection.
- Camera: "no back camera" is shown once, not stacked on every retry.
- Auto: an export with failed or rescued photos stays on screen until dismissed; the message names iPad where it is one.
- Pro: the Heal brush ring goes when the finger lifts.
- Camera: the **Without look** hint of the eye button shows with the other messages, no longer under the lock pills, for as long as the button is held.
