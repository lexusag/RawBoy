**iOS Camera: burst merge follows hand shake (iOS, 2026-12-19)**

- Bayer burst merge reads the gyroscope: with shaky hands the frames get shorter and more numerous at the same total light, the steadiest of the first frames is the reference (also without a tracked subject), and a late frame smeared far more than the reference is left out.
- Debug builds write every burst frame, its exposure and its estimated smear to Documents/debug/burst-* so the choices can be replayed and tuned on the Mac.
