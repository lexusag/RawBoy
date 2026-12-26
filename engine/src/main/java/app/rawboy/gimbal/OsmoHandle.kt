package app.rawboy.gimbal

/** What a control on the gimbal's handle asks of the camera. */
sealed interface GimbalEvent {
    /** The red button: a photo, or a recording's start or stop. */
    data object Shutter : GimbalEvent

    /** The trigger, pressed once: follow a subject, or stop following. */
    data object Track : GimbalEvent

    /** The switch button, once: the other camera. (Twice is the gimbal's own: upright or sideways.) */
    data object SwitchCamera : GimbalEvent

    /** The switch button, three times: photo or video. */
    data object SwitchMode : GimbalEvent

    /** A quick push of the zoom slider, towards T (1) or W (-1). */
    data class SliderPush(val direction: Int) : GimbalEvent

    /** The zoom slider is held towards T (1) or W (-1), or let go (0). */
    data class SliderHold(val direction: Int) : GimbalEvent
}

/**
 * The Osmo Mobile 7's handle, read from its reports ([Duml.ID_HANDLE]). Bytes 0-3 are the stick; the buttons are bits:
 * byte 6 0x08 the red button while it is down; byte 4 0x10 the trigger pressed once, 0x60 its other gestures (twice:
 * recentre, hold: lock), which the gimbal carries out itself, and 0x02 M. The switch button's presses are counted by the
 * gimbal, which then says for about 50 ms how many there were: byte 5 0x20 once, 0x40 twice, 0x60 three times. The zoom slider has
 * no "held" bit, only codes for a report or two: in 0x03 in byte 5 = hold began, with byte 4's 0x80 = ended, 0x80 alone
 * = a quick push; out 0x18 = began, 0x1C = ended, 0x04 alone = a quick push.
 *
 * Not thread-safe. Times are ms of any steady clock.
 */
class OsmoHandle {
    /** The stick, -1..1, right and up positive. */
    var stickX = 0f
        private set
    var stickY = 0f
        private set

    private var shutterDown = false
    private var triggerDown = false
    /** When a single press of the trigger counts, unless another gesture follows; 0 = none waiting. */
    private var triggerAt = 0L
    private var triggerBlockedUntil = 0L
    /** What the switch button's bits say, and since when. */
    private var switchCode = 0
    private var switchSince = 0L
    private var sliderCode = 0
    private var holding = 0
    private var holdSince = 0L
    private var lastReport = 0L

    fun reset() {
        stickX = 0f
        stickY = 0f
        shutterDown = false
        triggerDown = false
        triggerAt = 0L
        triggerBlockedUntil = 0L
        switchCode = 0
        sliderCode = 0
        holding = 0
    }

    /** The gimbal is gone: starts afresh, and ends a hold of the slider. */
    fun letGo(): List<GimbalEvent> {
        val out = ArrayList<GimbalEvent>(1)
        release(out)
        reset()
        return out
    }

    /** One report; answers what was asked for by it or before it. */
    fun report(p: ByteArray, now: Long): List<GimbalEvent> {
        if (p.size < 7) return tick(now)
        lastReport = now
        val out = ArrayList<GimbalEvent>(1)
        stickX = (int16(p, 0) / STICK_MAX).coerceIn(-1f, 1f)
        stickY = (int16(p, 2) / STICK_MAX).coerceIn(-1f, 1f)
        val b4 = p[4].toInt() and 0xFF
        val b5 = p[5].toInt() and 0xFF
        val b6 = p[6].toInt() and 0xFF

        // The shutter answers at once: a photo doesn't wait to see whether a second press follows.
        val shutter = b6 and 0x08 != 0
        if (shutter && !shutterDown) out += GimbalEvent.Shutter
        shutterDown = shutter

        if (b4 and 0x60 != 0) {
            triggerAt = 0L
            triggerBlockedUntil = now + GESTURE_MS
        }
        val trigger = b4 and 0x10 != 0
        if (trigger && !triggerDown && now >= triggerBlockedUntil) triggerAt = now + GAP_MS
        triggerDown = trigger

        val switch = b5 and SWITCH_BITS
        if (switch != switchCode) {
            // A long hold is the gimbal's own (its gallery button).
            if (now - switchSince <= HOLD_MS) {
                when (switchCode) {
                    SWITCH_ONCE -> out += GimbalEvent.SwitchCamera
                    SWITCH_THREE_TIMES -> out += GimbalEvent.SwitchMode
                }
            }
            switchCode = switch
            switchSince = now
        }

        slider(b4, b5, now, out)
        return out + tick(now)
    }

    private fun slider(b4: Int, b5: Int, now: Long, out: MutableList<GimbalEvent>) {
        val code = (b4 and 0x80) or (b5 and 0x1F)
        if (code == sliderCode) return // the same code sent twice
        sliderCode = code
        val inHeld = b5 and 0x03 != 0
        val inMark = b4 and 0x80 != 0
        val outHeld = b5 and 0x18 != 0
        val outMark = b5 and 0x04 != 0
        when {
            inHeld && inMark || outHeld && outMark -> release(out)
            inHeld -> hold(1, now, out)
            outHeld -> hold(-1, now, out)
            inMark -> out += GimbalEvent.SliderPush(1)
            outMark -> out += GimbalEvent.SliderPush(-1)
        }
    }

    private fun hold(direction: Int, now: Long, out: MutableList<GimbalEvent>) {
        holding = direction
        holdSince = now
        out += GimbalEvent.SliderHold(direction)
    }

    private fun release(out: MutableList<GimbalEvent>) {
        if (holding == 0) return
        holding = 0
        out += GimbalEvent.SliderHold(0)
    }

    /** What time alone decides: a trigger's press that turned out to be a single one, and a hold whose "let go" got lost. */
    fun tick(now: Long): List<GimbalEvent> {
        val out = ArrayList<GimbalEvent>(1)
        if (triggerAt != 0L && now >= triggerAt) {
            triggerAt = 0L
            out += GimbalEvent.Track
        }
        val silent = now - lastReport > SILENT_MS
        if (silent) {
            stickX = 0f
            stickY = 0f
        }
        if (silent || now - holdSince > MAX_SLIDER_MS) release(out)
        return out
    }

    private fun int16(p: ByteArray, at: Int) = (p[at].toInt() and 0xFF) or (p[at + 1].toInt() shl 8)

    companion object {
        /** What the Osmo Mobile 7 calls itself ([Duml.ID_TYPE]). */
        const val OSMO_MOBILE_7 = 0x6A

        private const val STICK_MAX = 660f
        private const val SWITCH_BITS = 0x60
        private const val SWITCH_ONCE = 0x20
        private const val SWITCH_THREE_TIMES = 0x60
        /** The trigger's single press waits this long for another gesture. */
        private const val GAP_MS = 400L
        private const val HOLD_MS = 700L
        /** After a double press or a hold of the trigger its single press code is left alone this long. */
        private const val GESTURE_MS = 1000L
        private const val SILENT_MS = 500L
        private const val MAX_SLIDER_MS = 10_000L
    }
}
