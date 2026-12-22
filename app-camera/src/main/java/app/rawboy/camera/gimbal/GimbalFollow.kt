package app.rawboy.camera.gimbal

import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign

/**
 * Where a point of the viewfinder is, as angles from the middle of the picture: [right] and [up] in degrees, as the
 * person looking at the screen has them, however the phone is held. [halfWidth] is half the picture's angle from side
 * to side that way, [halfHeight] from top to bottom.
 */
data class ViewAngles(val right: Float, val up: Float, val halfWidth: Float, val halfHeight: Float) {
    companion object {
        /**
         * [x], [y]: the point as the viewfinder shows it (fractions, phone upright). [tanWidth], [tanHeight]: tangents of
         * half the picture's angle of view along the phone's short and long side. [degrees]: the phone's turn clockwise
         * from upright, in quarter turns. A selfie's mirrored viewfinder needs nothing else: what it shows on the right
         * is on the viewer's right.
         */
        fun of(x: Float, y: Float, tanWidth: Float, tanHeight: Float, degrees: Int): ViewAngles {
            val gx = (2f * x - 1f) * tanWidth
            val gy = (1f - 2f * y) * tanHeight
            val (right, up) = when (degrees) {
                90 -> gy to -gx // the phone's top points right
                180 -> -gx to -gy
                270 -> -gy to gx
                else -> gx to gy
            }
            val sideways = degrees % 180 != 0
            return ViewAngles(
                atanDegrees(right), atanDegrees(up),
                atanDegrees(if (sideways) tanHeight else tanWidth), atanDegrees(if (sideways) tanWidth else tanHeight),
            )
        }

        /**
         * Tangents of half the angle of view along a [width] x [height] picture (px) cut from a frame of [diagonal] px,
         * shot at [focal] mm (35 mm equivalent, by the diagonal) and zoomed in digitally by [zoom].
         */
        fun tangents(width: Int, height: Int, diagonal: Float, focal: Float, zoom: Float): Pair<Float, Float> {
            val perPixel = FULL_FRAME_DIAGONAL / 2f / max(focal, 1f) / max(diagonal, 1f) / max(zoom, 1f)
            return width * perPixel to height * perPixel
        }

        private const val FULL_FRAME_DIAGONAL = 43.27f

        private fun atanDegrees(t: Float) = Math.toDegrees(atan(t.toDouble())).toFloat()
    }
}

/**
 * Works out how fast the gimbal has to turn to keep a subject where it was in the picture when following began (away
 * from the edges, [EDGE]); the gimbal's stick moves that place.
 *
 * A frame shows the picture as it was a moment ago, and the gimbal answers a command a moment later. So each sighting is
 * turned into a direction in the room with the turning already commanded by then, and the speed aims at where the
 * subject should be now: its own speed plus a share of what is left to turn. Without that the gimbal swings to and fro
 * around the subject.
 *
 * The first turns are slow until the picture is seen to answer the right way; an axis that answers the wrong way is
 * reversed ([Directions], remembered).
 *
 * Angles in degrees, speeds in degrees a second, times in ns of one steady clock. One thread.
 */
class GimbalFollow(var directions: Directions = Directions()) {
    /** Whether an axis is [panReversed] / [tiltReversed], and whether that is known from its own movement. */
    data class Directions(
        val panReversed: Boolean = false,
        val tiltReversed: Boolean = false,
        val panKnown: Boolean = false,
        val tiltKnown: Boolean = false,
    )

    /** One axis: its commanded turning and what is known of the subject along it. */
    private inner class Axis {
        /** Turned since the start by the commands so far, and that at past times. */
        var heading = 0f
        val times = LongArray(HISTORY)
        val headings = FloatArray(HISTORY)
        var next = 0
        var count = 0
        var speed = 0f
        /** The subject's direction in the room at the last sighting, and its own speed. */
        var place = 0f
        var own = 0f
        /** Whether [place] is known; not before the first sighting, nor after the axis turned out reversed. */
        var placed = false
        /** Where in the picture it should be, and how far the stick may move that. */
        var aim = 0f
        var aimLimit = 0f
        val seenAt = ArrayDeque<Long>()
        val seen = ArrayDeque<FloatArray>()
        /** Sightings in a row that say the axis turns the right (above 0) or the wrong way (below). */
        var votes = 0

        fun forget() {
            seenAt.clear()
            seen.clear()
            votes = 0
        }

        /** What was thought about where the camera points is wrong: starts afresh, for the same [aim]. */
        fun clear() {
            heading = 0f
            next = 0
            count = 0
            speed = 0f
            own = 0f
            placed = false
            forget()
        }

        fun turn(now: Long, dt: Float) {
            heading += speed * dt
            times[next] = now
            headings[next] = heading
            next = (next + 1) % HISTORY
            if (count < HISTORY) count++
        }

        /** The commanded turn up to [at]. */
        fun headingAt(at: Long): Float {
            var later = -1
            for (k in 1..count) {
                val i = (next - k + HISTORY) % HISTORY
                if (times[i] <= at) {
                    if (later < 0) return headings[i]
                    val f = (at - times[i]).toFloat() / max(1L, times[later] - times[i])
                    return headings[i] + f * (headings[later] - headings[i])
                }
                later = i
            }
            return if (later >= 0) headings[later] else heading
        }

        /** The subject is at [angle] in the picture of [at]; [dt] since the sighting before, or null for the first. */
        fun see(angle: Float, at: Long, dt: Float?) {
            val turned = headingAt(at - ANSWER_NS)
            val now = angle + turned
            if (placed && dt != null) {
                // A jump is the tracker settling on another part of the subject, not the subject's speed.
                val v = (now - place) / dt
                own += ((if (abs(now - place) < JUMP) v else own).coerceIn(-MAX, MAX) - own) * (dt / (dt + OWN_SMOOTH))
            }
            place = now
            placed = true
        }

        /**
         * Judges the axis by the picture: 1 it answers the right way, -1 the wrong way, 0 not clear yet. Turning the
         * wrong way carries the subject along by as much as was turned; the right way holds it or brings it back. An
         * axis already [known] is doubted only after a long turn: a subject can outrun a short one.
         */
        fun judge(angle: Float, at: Long, known: Boolean): Int {
            val turned = headingAt(at - ANSWER_NS)
            seenAt.addLast(at)
            seen.addLast(floatArrayOf(angle, turned))
            while (at - seenAt.first() > JUDGE_NS) {
                seenAt.removeFirst()
                seen.removeFirst()
            }
            val turn = turned - seen.first()[1]
            if (abs(turn) < (if (known) DOUBT_TURN else JUDGE_TURN)) {
                votes = 0
                return 0
            }
            val along = (angle - seen.first()[0]) / turn
            votes = when {
                along < 0.4f -> max(votes, 0) + 1
                along > 0.8f -> min(votes, 0) - 1
                else -> 0
            }
            return if (abs(votes) >= JUDGE_FRAMES) sign(votes.toFloat()).toInt() else 0
        }

        fun drive(target: Float, dt: Float) {
            speed += (target - speed).coerceIn(-ACCELERATION * dt, ACCELERATION * dt)
        }

        /** The speed wanted [age] seconds after the last sighting; [slack] is left alone, so breathing doesn't turn it. */
        fun wanted(age: Float, slack: Float, cap: Float): Float {
            if (!placed) return 0f
            val error = place + own * age - heading - aim
            val beyond = if (abs(error) <= slack) 0f else error - sign(error) * slack
            val along = if (abs(own) <= OWN_SLACK) 0f else own - sign(own) * OWN_SLACK
            return (KEEP_UP * along + PULL * beyond).coerceIn(-cap, cap)
        }
    }

    private val pan = Axis()
    private val tilt = Axis()
    private var started = false
    private var lastSeen = 0L
    private var lastTick = 0L
    private var degrees = 0
    private var front = false
    private var scale = 1f

    /**
     * The subject is at [angles] in a frame taken at [at]. [front]: the selfie camera, which the gimbal turns the other
     * way; [degrees]: how the phone is held (a turned phone keeps the subject where it is then).
     */
    fun see(angles: ViewAngles, at: Long, front: Boolean, degrees: Int) {
        if (started && at <= lastSeen) return
        val fresh = !started || at - lastSeen > LOST_NS
        if (!started || front != this.front || degrees != this.degrees) {
            this.front = front
            this.degrees = degrees
            pan.aimLimit = angles.halfWidth * EDGE
            tilt.aimLimit = angles.halfHeight * EDGE
            pan.aim = angles.right.coerceIn(-pan.aimLimit, pan.aimLimit)
            tilt.aim = angles.up.coerceIn(-tilt.aimLimit, tilt.aimLimit)
            pan.forget()
            tilt.forget()
        }
        // Zoomed in, the same angle is more of the picture.
        scale = (max(angles.halfWidth, angles.halfHeight) / WIDE_HALF).coerceIn(0.1f, 1f)
        if (fresh) {
            pan.own = 0f
            tilt.own = 0f
            pan.forget()
            tilt.forget()
        }
        val dt = if (fresh) null else (at - lastSeen) / 1e9f
        pan.see(angles.right, at, dt)
        tilt.see(angles.up, at, dt)
        started = true
        lastSeen = at
        val d = directions
        when (pan.judge(angles.right, at, d.panKnown)) {
            1 -> if (!d.panKnown) directions = directions.copy(panKnown = true)
            -1 -> {
                directions = directions.copy(panReversed = !d.panReversed, panKnown = false)
                pan.clear()
            }
        }
        when (tilt.judge(angles.up, at, d.tiltKnown)) {
            1 -> if (!d.tiltKnown) directions = directions.copy(tiltKnown = true)
            -1 -> {
                directions = directions.copy(tiltReversed = !d.tiltReversed, tiltKnown = false)
                tilt.clear()
            }
        }
    }

    /** Following ends; the gimbal eases to a stop over the next [speed]s. */
    fun stop() {
        started = false
    }

    /**
     * The speeds to command now, as (yaw, pitch) for [Duml.speed]. [stickX], [stickY] (-1..1, right and up): the
     * gimbal's stick, which moves the subject's place in the picture while following, the way panning would.
     */
    fun speed(now: Long, stickX: Float = 0f, stickY: Float = 0f): Pair<Float, Float> {
        val dt = if (lastTick == 0L) TICK else ((now - lastTick) / 1e9f).coerceIn(0f, 0.2f)
        lastTick = now
        // The turning of the time just past, at the speeds commanded then.
        pan.turn(now, dt)
        tilt.turn(now, dt)
        val view = if (front) -1f else 1f
        val age = (now - lastSeen) / 1e9f
        if (started && now - lastSeen <= LOST_NS) {
            nudge(pan, view * stickX, dt)
            nudge(tilt, view * stickY, dt)
            pan.drive(pan.wanted(age, SLACK * scale, if (directions.panKnown) MAX else UNSURE_MAX), dt)
            tilt.drive(tilt.wanted(age, SLACK * scale, if (directions.tiltKnown) MAX else UNSURE_MAX), dt)
        } else {
            pan.drive(0f, dt)
            tilt.drive(0f, dt)
        }
        return pan.speed * view * (if (directions.panReversed) -1f else 1f) to
            tilt.speed * view * (if (directions.tiltReversed) -1f else 1f)
    }

    private fun nudge(axis: Axis, stick: Float, dt: Float) {
        if (abs(stick) < STICK_DEAD) return
        axis.aim = (axis.aim - stick * STICK_SPEED * scale * dt).coerceIn(-axis.aimLimit, axis.aimLimit)
    }

    companion object {
        /** Seconds between commands. */
        const val TICK = 0.04f
        /** Without a sighting for this long, the gimbal stops. */
        const val LOST_NS = 400_000_000L
        /** From a command to the camera turning. */
        const val ANSWER_NS = 100_000_000L
        /** The subject is never held nearer the edge than this share of the half picture. */
        const val EDGE = 0.6f
        private const val HISTORY = 128
        private const val MAX = 60f
        /** Until an axis is known to turn the right way. */
        private const val UNSURE_MAX = 15f
        private const val ACCELERATION = 240f
        /** Share of the remaining error turned in a second, and of the subject's own speed taken over. */
        private const val PULL = 2.4f
        private const val KEEP_UP = 0.85f
        private const val SLACK = 1.5f
        private const val OWN_SLACK = 1.5f
        private const val OWN_SMOOTH = 0.15f
        private const val JUMP = 6f
        private const val WIDE_HALF = 34f
        private const val STICK_SPEED = 15f
        private const val STICK_DEAD = 0.15f
        private const val JUDGE_NS = 2_500_000_000L
        private const val JUDGE_TURN = 10f
        private const val DOUBT_TURN = 25f
        private const val JUDGE_FRAMES = 4
    }
}
