**Photos sent to Auto always join the batch (Android Auto, 2026-12-04)**

- Auto now runs as a single instance (`singleTask`). Before, photos sent from RawBoy Viewer or a Share sheet could open a second Auto screen with an empty batch when the first sat under another screen, which looked like the batch being replaced. They now always arrive in the open batch, skipping photos already in it.
