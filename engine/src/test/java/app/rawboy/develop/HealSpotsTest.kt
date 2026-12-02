package app.rawboy.develop

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HealSpotsTest {
    @Test
    fun packsUnifiedPolylineStrokesWithModeOpacityAndSource() {
        val spots = listOf(
            HealSpot(
                id = "a", x = 0.25f, y = 0.5f, radius = 0.01f,
                source = listOf(0.4f, 0.5f), feather = 60f, opacity = 80f, mode = HealMode.CLONE,
                path = listOf(0.3f, 0.5f, 0.35f, 0.55f),
            ),
            HealSpot(
                id = "b", x = 0.75f, y = 0.25f, radius = 0.005f,
                source = null, feather = 75f, opacity = 100f, mode = HealMode.SPOT,
            ),
        )
        val packed = HealSpots.packStrokes(spots, width = 4000, height = 3000)
        // Stroke 0: 3 points -> 8 header floats + 6 coords = 14 floats
        assertEquals(3f, packed[0], 1e-4f)
        assertEquals(40f, packed[1], 1e-3f)
        assertEquals(1f, packed[2], 1e-4f)
        assertEquals(1600f, packed[3], 1e-2f)
        assertEquals(1500f, packed[4], 1e-2f)
        assertEquals(0.6f, packed[5], 1e-4f)
        assertEquals(0.8f, packed[6], 1e-4f)
        assertEquals(1f, packed[7], 1e-4f) // CLONE
        assertEquals(1000f, packed[8], 1e-2f)
        assertEquals(1500f, packed[9], 1e-2f)
        assertEquals(1200f, packed[10], 1e-2f)
        assertEquals(1500f, packed[11], 1e-2f)
        assertEquals(1400f, packed[12], 1e-2f)
        assertEquals(1650f, packed[13], 1e-2f)
        // Stroke 1: 1 point -> 10 floats
        assertEquals(1f, packed[14], 1e-4f)
        assertEquals(20f, packed[15], 1e-3f)
        assertEquals(0f, packed[16], 1e-4f)
        assertEquals(2f, packed[21], 1e-4f) // SPOT
        assertEquals(3000f, packed[22], 1e-2f)
        assertEquals(750f, packed[23], 1e-2f)
        assertEquals(24, packed.size)
    }

    @Test
    fun roundTripsEditsJsonWithHealSpotsAndModularRetouch() {
        val defaults = DevelopParams(temperature = 5200f, tint = 0f)
        val edited = defaults.copy(
            retouchBlemishes = 45f,
            retouchSkinEven = 30f,
            retouchRedness = 50f,
            retouchUnderEye = 25f,
            retouchLines = 20f,
            retouchShine = 60f,
            masks = listOf(Masks.newRadial().copy(adjust = LayerAdjust(retouch = 40f))),
            healSpots = listOf(
                HealSpot(
                    id = "s1", x = 0.2f, y = 0.3f, radius = 0.012f,
                    source = listOf(0.25f, 0.35f), feather = 50f, opacity = 85f, mode = HealMode.CLONE,
                    path = listOf(0.22f, 0.32f),
                ),
                HealSpot(id = "s2", x = 0.6f, y = 0.7f, radius = 0.008f, mode = HealMode.SPOT),
            ),
        )
        val json = Edits.encode(edited, defaults)!!
        val back = Edits.decode(json, defaults)!!
        assertEquals(45f, back.retouchBlemishes, 0f)
        assertEquals(30f, back.retouchSkinEven, 0f)
        assertEquals(50f, back.retouchRedness, 0f)
        assertEquals(25f, back.retouchUnderEye, 0f)
        assertEquals(20f, back.retouchLines, 0f)
        assertEquals(60f, back.retouchShine, 0f)
        assertEquals(40f, back.masks[0].adjust.retouch, 0f)
        assertEquals(2, back.healSpots.size)
        assertEquals(HealMode.CLONE, back.healSpots[0].mode)
        assertEquals(85f, back.healSpots[0].opacity, 0f)
        assertEquals(listOf(0.25f, 0.35f), back.healSpots[0].source)
        assertEquals(listOf(0.22f, 0.32f), back.healSpots[0].path)
        assertEquals(HealMode.SPOT, back.healSpots[1].mode)
        assertNull(back.healSpots[1].source)
    }

    @Test
    fun keyTracksModeOpacityAndGeometryButIgnoresId() {
        val a = HealSpot(id = "id1", x = 0.5f, y = 0.5f, radius = 0.01f, mode = HealMode.HEAL, opacity = 100f)
        val same = a.copy(id = "id2")
        val diffMode = a.copy(mode = HealMode.CLONE)
        val diffOpacity = a.copy(opacity = 50f)
        assertEquals(HealSpots.key(listOf(a)), HealSpots.key(listOf(same)))
        assertNotEquals(HealSpots.key(listOf(a)), HealSpots.key(listOf(diffMode)))
        assertNotEquals(HealSpots.key(listOf(a)), HealSpots.key(listOf(diffOpacity)))
    }
}
