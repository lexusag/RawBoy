package app.rawboy.camera.gimbal

import org.junit.Assert.assertEquals
import org.junit.Test

class OsmoHandleTest {
    private val handle = OsmoHandle()
    private var now = 1000L
    private val got = ArrayList<GimbalEvent>()

    /** [ms] of reports, one each 50 ms, with these button bytes. */
    private fun hold(ms: Int, b4: Int = 0x01, b5: Int = 0, b6: Int = 0) {
        repeat(ms / 50) {
            got += handle.report(byteArrayOf(0, 0, 0, 0, b4.toByte(), b5.toByte(), b6.toByte(), 0), now)
            now += 50
        }
    }

    @Test
    fun theRedButtonShootsOnceAsItGoesDown() {
        hold(100)
        hold(50, b6 = 0x08)
        assertEquals(listOf(GimbalEvent.Shutter), got)
        hold(300, b6 = 0x08)
        hold(600)
        assertEquals(1, got.size)
    }

    @Test
    fun theTriggerTracksOnlyWhenPressedOnce() {
        hold(50, b4 = 0x11)
        hold(600)
        assertEquals(listOf<GimbalEvent>(GimbalEvent.Track), got)
        got.clear()
        // A double press (recentre) is the gimbal's, whichever code comes first.
        hold(50, b4 = 0x11)
        hold(50, b4 = 0x21)
        hold(50, b4 = 0x11)
        hold(1500)
        assertEquals(emptyList<GimbalEvent>(), got)
    }

    @Test
    fun theSwitchButtonCountsPresses() {
        fun press(times: Int) {
            got.clear()
            repeat(times) {
                hold(100, b5 = 0x20)
                hold(150)
            }
            hold(600)
        }
        press(1)
        assertEquals(listOf<GimbalEvent>(GimbalEvent.SwitchCamera), got)
        press(2)
        assertEquals(emptyList<GimbalEvent>(), got)
        press(3)
        assertEquals(listOf<GimbalEvent>(GimbalEvent.SwitchMode), got)
        got.clear()
        hold(1000, b5 = 0x20)
        hold(600)
        assertEquals(emptyList<GimbalEvent>(), got)
    }

    @Test
    fun theZoomSliderStepsOrHolds() {
        hold(100, b4 = 0x81)
        hold(100)
        hold(50, b5 = 0x04)
        hold(100)
        assertEquals(listOf<GimbalEvent>(GimbalEvent.ZoomStep(1), GimbalEvent.ZoomStep(-1)), got)
        got.clear()
        hold(50, b5 = 0x03)
        hold(400)
        hold(50, b4 = 0x81, b5 = 0x03)
        hold(100)
        hold(50, b5 = 0x18)
        hold(400)
        hold(50, b5 = 0x1C)
        hold(100)
        assertEquals(listOf(1, 0, -1, 0).map { GimbalEvent.ZoomHold(it) }, got)
    }

    @Test
    fun aLostLinkEndsTheZoomAndCentresTheStick() {
        got += handle.report(byteArrayOf(0x4A, 1, 0, 0, 1, 0x03, 0, 0), now)
        assertEquals(0.5f, handle.stickX, 0.01f)
        got += handle.tick(now + 600)
        assertEquals(listOf(1, 0).map { GimbalEvent.ZoomHold(it) }, got)
        assertEquals(0f, handle.stickX, 0f)
    }

    @Test
    fun theStickIsSigned() {
        handle.report(byteArrayOf(0x6C, 0xFD.toByte(), 0x94.toByte(), 0x02, 1, 0, 0), now)
        assertEquals(-1f, handle.stickX, 0.01f)
        assertEquals(1f, handle.stickY, 0.01f)
    }
}
