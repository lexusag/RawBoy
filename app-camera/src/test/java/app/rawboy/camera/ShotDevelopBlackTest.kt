package app.rawboy.camera

import app.rawboy.camera.platform.ChipVendor
import app.rawboy.camera.platform.PhoneDescription
import app.rawboy.camera.platform.PlatformRegistry
import app.rawboy.raw.BlackFix
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertSame
import org.junit.Test

/** How a shot's raw is decoded: LibRaw's own black unless the platform says otherwise. */
class ShotDevelopBlackTest {
    private val onePlus11 = PlatformRegistry.resolve(
        PhoneDescription(ChipVendor.QUALCOMM, "QTI", "SM8550", "qcom", "kalama", "OnePlus", "OnePlus", "CPH2447", "OP594DL1", 36),
    )

    @Test
    fun libRawsBlackWhereNothingIsSet() {
        for (chip in listOf(ChipVendor.TENSOR, ChipVendor.QUALCOMM, ChipVendor.UNKNOWN)) {
            for (maker in listOf("Google", "samsung", "Xiaomi")) {
                val p = PlatformRegistry.resolve(PhoneDescription(chip, manufacturer = maker))
                assertSame("$chip $maker", BlackFix.LIBRAW, ShotDevelop.blackFix(p.still, "0", 6400f))
                // No layer turns the clip plateau on yet: merged shots decode as before too.
                assertSame("$chip $maker merged", BlackFix.LIBRAW, ShotDevelop.blackFix(p.still, "0", 6400f, merged = true))
            }
        }
    }

    @Test
    fun onePlus11UltrawideAtHighIso() {
        val fix = ShotDevelop.blackFix(onePlus11.still, "3", 6400f)
        assertEquals(true, fix.exact)
        assertEquals(32f, fix.pedestal)
        assertArrayEquals(floatArrayOf(0.27f, 0.14f, 0.04f), fix.offset, 1e-6f)
    }

    @Test
    fun onePlus11SelfieGetsTheExactBlackWithoutOffsets() {
        assertEquals(BlackFix(exact = true, pedestal = 32f), ShotDevelop.blackFix(onePlus11.still, "1", 1600f))
        assertEquals(BlackFix(exact = true, pedestal = 32f), ShotDevelop.blackFix(onePlus11.still, null, 1600f))
    }

    @Test
    fun clipPlateauOnlyForMergedShotsOfALayerThatAsksForIt() {
        val still = onePlus11.still.copy(clipPlateau = true)
        assertEquals(false, ShotDevelop.blackFix(still, "1", 1600f).clipPlateau)
        assertEquals(BlackFix(exact = true, pedestal = 32f, clipPlateau = true), ShotDevelop.blackFix(still, "1", 1600f, merged = true))
        val neutral = PlatformRegistry.resolve(PhoneDescription(ChipVendor.UNKNOWN)).still.copy(clipPlateau = true)
        assertEquals(BlackFix(clipPlateau = true), ShotDevelop.blackFix(neutral, "0", 100f, merged = true))
    }

    @Test
    fun autoPedestalIsAllowedOtherNegativesAreNot() {
        assertEquals(BlackFix.AUTO_PEDESTAL, BlackFix(pedestal = BlackFix.AUTO_PEDESTAL).pedestal)
        assertEquals(true, runCatching { BlackFix(pedestal = -2f) }.isFailure)
    }
}
