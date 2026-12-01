package app.rawboy.camera

import app.rawboy.camera.platform.ActivePlatform
import app.rawboy.camera.platform.ChipVendor
import app.rawboy.camera.platform.PhoneDescription
import app.rawboy.develop.DevelopParams
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A lens without RAW (Settings › Cameras without RAW): its shot is the phone's JPEG, already denoised and sharpened,
 * so it gets the look but none of the LUT looks' noise floors or the ISP look that raws get.
 */
class ShotDevelopDisplaySourceTest {
    private val pixel = ActivePlatform.resolve(PhoneDescription(ChipVendor.TENSOR, manufacturer = "Google"), null).profile

    @Test
    fun jpegShotKeepsItsOwnDenoiseAndSharpening() {
        // What AutoTone gives a display source: the as-shot develop (no denoise or sharpening) with the base grain.
        val base = DevelopParams(displaySource = true, grain = 10f)
        val looks = Edition.looks.map { CameraSettings(lookId = it.id, film = false, mono = false) } +
            Edition.filmLooks.map { CameraSettings(filmLookId = it.id, film = true, mono = false) } +
            Edition.monoLooks.map { CameraSettings(monoLookId = it.id, film = false, mono = true) }
        assertTrue(looks.isNotEmpty())
        for (s in looks) {
            val p = ShotDevelop.lookedDisplaySource(s, base, hasFace = false, platform = pixel)
            assertEquals(s.look.id, base.denoise, p.denoise)
            assertEquals(s.look.id, base.colorDenoise, p.colorDenoise)
            assertEquals(s.look.id, base.sharpening, p.sharpening)
            // The look itself still applies (its own parameters, as for a raw).
            val raw = s.develop(base, false, pixel.noise)
            assertEquals(s.look.id, raw.lut, p.lut)
            assertEquals(s.look.id, raw.saturation, p.saturation)
            assertEquals(s.look.id, raw.contrast, p.contrast)
            assertEquals(s.look.id, raw.exposure, p.exposure, 1e-6f)
            assertEquals(s.look.id, raw.grain * ShotDevelop.DISPLAY_SOURCE_GRAIN, p.grain, 1e-6f)
            assertEquals(s.look.id, raw.filmGrain * ShotDevelop.DISPLAY_SOURCE_GRAIN, p.filmGrain, 1e-6f)
        }
    }

    @Test
    fun exposureTheCameraAlreadyGaveIsNotAddedAgain() {
        val base = DevelopParams(displaySource = true)
        val s = CameraSettings(exposureEv = 1f, film = false, mono = false)
        val developed = s.develop(base, false, pixel.noise).exposure
        // Shot at AE: the develop adds the whole Exposure.
        assertEquals(developed, ShotDevelop.lookedDisplaySource(s, base, false, pixel).exposure, 1e-6f)
        // Shot 1 EV brighter by hand: only the look's own exposure is left.
        assertEquals(developed - 1f, ShotDevelop.lookedDisplaySource(s, base, false, pixel, captureEv = 1f).exposure, 1e-6f)
    }
}
