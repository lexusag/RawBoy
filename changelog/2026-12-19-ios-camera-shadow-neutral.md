**iOS Camera: colour taken out of the deepest shadows of high-ISO shots (iOS, 2026-12-19)**

- Noise near black is scaled by each channel's white-balance multiplier (blue's is the largest), which read as a blue cast in dark and Night shots. Before the develop, pixels darker than key/8 now fade towards neutral (fully below key/64), by an amount that grows with the noise-scaled ISO and is zero at base ISO. iOS-only post-decode step (`rb_shadow_neutralize`); the shared decoders, shader and Android/web are unchanged. Not yet measured on the phone.
