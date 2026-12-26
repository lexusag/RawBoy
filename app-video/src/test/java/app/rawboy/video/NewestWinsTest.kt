package app.rawboy.video

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NewestWinsTest {
    @Test
    fun `an older result that finishes last is dropped`() {
        val order = NewestWins()
        val beforeTheFrame = order.ticket()
        val withTheFrame = order.ticket()
        var shown = ""
        assertTrue(order.publish(withTheFrame) { shown = "2160x3840" })
        assertFalse(order.publish(beforeTheFrame) { shown = "3840x2160" })
        assertEquals("2160x3840", shown)
    }

    @Test
    fun `results in order are all shown, also while a newer one is being made`() {
        val order = NewestWins()
        val shown = mutableListOf<Int>()
        val first = order.ticket()
        val second = order.ticket()
        assertTrue(order.publish(first) { shown += 1 })
        assertTrue(order.publish(second) { shown += 2 })
        assertEquals(listOf(1, 2), shown)
    }
}
