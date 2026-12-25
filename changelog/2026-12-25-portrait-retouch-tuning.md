**Portrait retouch: cleaner spots and fine texture, less flattening (Web, Desktop, iOS, Android, 2026-12-25)**

- **Blemishes** looks for spots at two sizes, finds raised spots as well as dark and red ones, and leaves lines alone (strands of hair, straps, outlines). Each spot is filled as a whole from the skin around it instead of being faded: about half healed at Retouch 40, gone at 80 (Blemishes 100). Moles (very dark, or dark and brown) stay, and spots off the face are healed less.
- **Skin even** works mostly on small unevenness (0.25–2.5% of the face width) and hardly touches the shape of the face. It stays off hard shadow edges, stubble and net patterns.
- **Redness** clears small patches of colour and leaves more of a face's broad colour, such as blush.
- **Under-eyes** and **Lines** soften fine creases too; Under-eyes lifts the wide shadow a little less.
- The one **Retouch** slider (Auto, mask layers) mixes the five anew. Photos that already have retouch look a little different when they are opened or exported again.
- Tests: `portraitretouch.test.ts` and the numbers shared by the web, Android and iOS (`portraitRetouchParity`).
