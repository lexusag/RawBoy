package app.rawboy.gimbal

import java.util.Locale
import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sign

/**
 * Where a point of the viewfinder is, as angles from the middle of the picture: [right] and [up] in degrees, as the
 * person looking at the screen has them, however the phone is held. [halfWidth] is half the picture's angle from side
 * to side that way, [halfHeight] from top to bottom. [rightSure], [upSure]: whether the picture tells its place that way.
 */
data class ViewAngles(
    val right: Float, val up: Float, val halfWidth: Float, val halfHeight: Float, val rightSure: Boolean = true, val upSure: Boolean = true,
) {
    companion object {
        /**
         * [x], [y]: the point as the viewfinder shows it (fractions, phone upright). [tanWidth], [tanHeight]: tangents of
         * half the picture's angle of view along the phone's short and long side. [degrees]: the phone's turn clockwise
         * from upright, in quarter turns. A selfie's mirrored viewfinder needs nothing else: what it shows on the right
         * is on the viewer's right. [sureX], [sureY]: whether [x] and [y] can be trusted.
         */
        fun of(
            x: Float, y: Float, tanWidth: Float, tanHeight: Float, degrees: Int, sureX: Boolean = true, sureY: Boolean = true,
        ): ViewAngles {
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
                if (sideways) sureY else sureX, if (sideways) sureX else sureY,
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
 * Another subject (or another part of it) isn't swung to: the place followed glides from the old one to the new, slow at
 * both ends, and the new subject comes to where the old one was in the picture. So does one that was out of sight. A
 * change halfway (the head found a little beside the tap) bends the glide and never stops it.
 *
 * An axis whose place the picture doesn't tell stays still ([ViewAngles.rightSure]): the patch slides along an edge, the
 * gimbal would turn after it and carry it on. And whatever makes the gimbal swing to and fro, it is slowed down
 * ([Axis.calmed]).
 *
 * The phone's gyroscope says whether an axis turns at all ([felt]). At the end of its reach it doesn't, and the picture
 * stands still: that looks just like a subject keeping pace with the gimbal, which would then push on for ever.
 *
 * Which way an axis turns is found out once ([Directions], remembered) by a small wiggle to and fro: only a movement of
 * its own tells the camera's turning from the subject's. Judged from ordinary following, a subject that walks faster than
 * the gimbal turns looks just like an axis turning the wrong way.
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
        /** When the picture last told [place]. */
        var told = 0L
        /** Where in the picture it should be, and how far the stick may move that. */
        var aim = 0f
        var aimLimit = 0f
        val seenAt = ArrayDeque<Long>()
        val seen = ArrayDeque<FloatArray>()
        /** Sightings in a row that say the axis turns the right (above 0) or the wrong way (below). */
        var votes = 0
        /** When the wiggle under way began (0 = none), and how many said nothing. */
        var wiggleFrom = 0L
        var tries = 0

        fun forget() {
            seenAt.clear()
            seen.clear()
            votes = 0
            wiggleFrom = 0L
        }

        /** The wiggle's speed [now]: there, back past the start, and to the start again. */
        fun wiggle(now: Long): Float {
            if (wiggleFrom == 0L) {
                forget()
                wiggleFrom = now
            }
            val part = (now - wiggleFrom).toFloat() / WIGGLE_NS
            return when {
                part < 0.25f -> WIGGLE_SPEED
                part < 0.75f -> -WIGGLE_SPEED
                part < 1f -> WIGGLE_SPEED
                else -> 0f
            }
        }

        /**
         * The subject at [angle] during the wiggle. At its end: 1 the axis turns the right way, -1 the wrong way, 0 not
         * clear (or not over yet). The subject's own steady movement is taken out first.
         */
        fun answer(angle: Float, at: Long): Int {
            val then = at - ANSWER_NS
            if (wiggleFrom == 0L || then < wiggleFrom) return 0
            seenAt.addLast(then)
            seen.addLast(floatArrayOf(angle, headingAt(then)))
            if (then - wiggleFrom < WIGGLE_NS) return 0
            val slope = if (seen.size < WIGGLE_FRAMES) 0f else slope()
            forget()
            if (abs(slope) < CLEAR_SLOPE) {
                tries++
                return 0
            }
            return if (slope < 0f) 1 else -1
        }

        /**
         * How far the subject moved in the picture for each degree turned, both without their steady part; 0 when the
         * turning explains too little of it. -1: the picture went the other way, as it should.
         */
        private fun slope(): Float {
            val n = seen.size
            val t = FloatArray(n) { (seenAt[it] - seenAt[0]) / 1e9f }
            val angle = steadied(t, FloatArray(n) { seen[it][0] })
            val turn = steadied(t, FloatArray(n) { seen[it][1] })
            var both = 0f
            var turns = 0f
            var angles = 0f
            for (i in 0 until n) {
                both += angle[i] * turn[i]
                turns += turn[i] * turn[i]
                angles += angle[i] * angle[i]
            }
            if (turns < 1e-3f || angles < 1e-3f || both * both < CLEAR_SHARE * turns * angles) return 0f
            return both / turns
        }

        /** [v] less its straight line over [t]. */
        private fun steadied(t: FloatArray, v: FloatArray): FloatArray {
            val mt = t.average().toFloat()
            val mv = v.average().toFloat()
            var tv = 0f
            var tt = 0f
            for (i in t.indices) {
                tv += (t[i] - mt) * (v[i] - mv)
                tt += (t[i] - mt) * (t[i] - mt)
            }
            val k = if (tt > 0f) tv / tt else 0f
            return FloatArray(v.size) { v[it] - mv - k * (t[it] - mt) }
        }

        /** How far the followed place is from the subject: the glide under way. */
        val glide = Glide()

        /** Whether [place] says anything about [at]; otherwise the gimbal has come to rest, with the subject due at [aim]. */
        private fun knows(at: Long) = placed && at - told <= LOST_NS

        /** Where in the picture the followed place should be by [at], as [place] and the turning have it. */
        fun expected(at: Long): Float =
            if (knows(at)) place + own * ((at - told) / 1e9f) + glide.left(at) - headingAt(at - ANSWER_NS) else aim

        /** The glide's speed and gain of speed at [at], for the next one to go on with. */
        fun gliding(at: Long): Pair<Float, Float> = if (knows(at)) glide.speed(at) to glide.gain(at) else 0f to 0f

        /** Fast turns that went the other way than the fast one before, and that one's way. */
        private val swings = ArrayDeque<Long>()
        private var way = 0f
        private var calmUntil = 0L

        /**
         * [speed], or a slow one for a while when the axis swings to and fro (no subject is followed that way), and while
         * it isn't known whether the end of its reach still is in the way.
         */
        private fun calmed(speed: Float, now: Long): Float {
            if (speed * blocked > 0f) return 0f
            val v = if (speed * tried > 0f) speed.coerceIn(-TRY_SPEED, TRY_SPEED) else speed
            if (abs(v) >= SWING_SPEED && sign(v) != way) {
                if (way != 0f) swings.addLast(now)
                way = sign(v)
            }
            while (swings.isNotEmpty() && now - swings.first() > SWING_NS) swings.removeFirst()
            if (swings.size >= SWINGS) {
                calmUntil = now + CALM_NS
                swings.clear()
                way = 0f
            }
            return if (now < calmUntil) v.coerceIn(-CALM_SPEED, CALM_SPEED) else v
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

        /** How long it was told to turn and didn't, s; the way that is blocked then (its sign), and until when. */
        private var stuckFor = 0f
        var blocked = 0f
            private set
        private var blockedUntil = 0L
        /** The way that was blocked and hasn't been seen to turn since, how often in a row it didn't, and for how long it does now. */
        private var tried = 0f
        private var fails = 0
        private var turnsFor = 0f

        /** The axis really turns at [rate], null when nobody knows. */
        private fun check(now: Long, dt: Float, rate: Float?) {
            val stuck = rate != null && abs(speed) > STUCK_SPEED && rate < STUCK_SHARE * abs(speed)
            stuckFor = if (stuck) stuckFor + dt else 0f
            if (now >= blockedUntil) blocked = 0f
            val turns = rate != null && abs(speed) > STUCK_SPEED && !stuck
            turnsFor = if (turns) turnsFor + dt else 0f
            if (turnsFor >= TURNS_SECONDS) {
                tried = 0f
                fails = 0
            }
            if (stuckFor < STUCK_SECONDS) return
            val way = sign(speed)
            // It never turned as far as thought.
            clear()
            stuckFor = 0f
            fails = if (way == tried) min(fails + 1, MOST_FAILS) else 0
            tried = way
            blocked = way
            blockedUntil = now + (BLOCKED_NS shl fails)
        }

        fun turn(now: Long, dt: Float, rate: Float?) {
            check(now, dt, rate)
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

        /** The subject is at [angle] in the picture of [at]; [jumped]: there is no telling its speed from where it was before. */
        fun see(angle: Float, at: Long, jumped: Boolean) {
            val dt = (at - told) / 1e9f
            val turned = headingAt(at - ANSWER_NS)
            val now = angle + turned
            if (at - told > LOST_NS) own = 0f
            if (placed && !jumped && at - told in 1..LOST_NS) {
                // A jump is the tracker settling on another part of the subject, not the subject's speed; a small one (from
                // one line of a text to the next) looks just like a fast start, but nobody gets going within one frame.
                val v = (now - place) / dt
                val faster = ((if (abs(now - place) < JUMP) v else own).coerceIn(-MAX, MAX) - own) * (dt / (dt + OWN_SMOOTH))
                own += faster.coerceIn(-GAIN * dt, GAIN * dt)
            }
            place = now
            placed = true
            told = at
        }

        /**
         * Whether a known axis seems to turn the wrong way after all (another clamp, a gimbal set differently): a long turn
         * carried the subject along by as much as was turned. Only a reason to wiggle again: it may have outrun the turn.
         */
        fun doubtful(angle: Float, at: Long): Boolean {
            val turned = headingAt(at - ANSWER_NS)
            seenAt.addLast(at)
            seen.addLast(floatArrayOf(angle, turned))
            while (at - seenAt.first() > JUDGE_NS) {
                seenAt.removeFirst()
                seen.removeFirst()
            }
            val turn = turned - seen.first()[1]
            val along = if (abs(turn) < DOUBT_TURN) 0f else (angle - seen.first()[0]) / turn
            votes = if (along > 0.8f) votes + 1 else 0
            return votes >= JUDGE_FRAMES
        }

        fun drive(target: Float, dt: Float) {
            speed += (target - speed).coerceIn(-ACCELERATION * dt, ACCELERATION * dt)
        }

        /** The speed wanted [now]; [slack] is left alone, so breathing doesn't turn it. */
        fun wanted(now: Long, slack: Float, cap: Float): Float {
            if (!placed || now - told > LOST_NS) return 0f
            val age = (now - told) / 1e9f
            val error = place + own * age + glide.left(now) - heading - aim
            val beyond = if (abs(error) <= slack) 0f else error - sign(error) * slack
            val along = if (abs(own) <= OWN_SLACK) 0f else own - sign(own) * OWN_SLACK
            return calmed((KEEP_UP * along + glide.speed(now) + PULL * beyond).coerceIn(-cap, cap), now)
        }
    }

    /**
     * One axis of a glide: degrees still to go ([left]), down to 0 with speed and acceleration even at both ends. It begins
     * at the speed and gain of speed of the glide before, so that a new one bends that instead of stopping it.
     */
    private class Glide {
        private var from = 0L
        /** Seconds; 0 = none. */
        private var length = 0f
        private val c = FloatArray(6)

        fun start(off: Float, speed: Float, gain: Float, at: Long, seconds: Float) {
            from = at
            length = seconds
            if (seconds == 0f) return
            // The polynomial with these three at 0 and none of them left at 1.
            c[0] = off
            c[1] = speed * seconds
            c[2] = gain * seconds * seconds / 2f
            c[3] = -10f * c[0] - 6f * c[1] - 3f * c[2]
            c[4] = 15f * c[0] + 8f * c[1] + 3f * c[2]
            c[5] = -6f * c[0] - 3f * c[1] - c[2]
        }

        /** The share of the way at [at], null when it isn't gliding. */
        private fun part(at: Long): Float? =
            if (length == 0f) null else (((at - from) / 1e9f).coerceAtLeast(0f) / length).takeIf { it < 1f }

        fun left(at: Long): Float {
            val t = part(at) ?: return 0f
            return c[0] + t * (c[1] + t * (c[2] + t * (c[3] + t * (c[4] + t * c[5]))))
        }

        fun speed(at: Long): Float {
            val t = part(at) ?: return 0f
            return (c[1] + t * (2f * c[2] + t * (3f * c[3] + t * (4f * c[4] + t * 5f * c[5])))) / length
        }

        fun gain(at: Long): Float = part(at)?.let(::gainAt) ?: 0f

        private fun gainAt(t: Float) = (2f * c[2] + t * (6f * c[3] + t * (12f * c[4] + t * 20f * c[5]))) / (length * length)

        /** The most speed it gains or loses in a second on its way. */
        fun hardest(): Float = if (length == 0f) 0f else (1..9).maxOf { abs(gainAt(it / 10f)) }
    }

    private val pan = Axis()
    private val tilt = Axis()
    private var started = false
    private var lastSeen = 0L
    private var lastTick = 0L
    private var degrees = 0
    private var front = false
    private var scale = 1f
    /** How fast the phone turned at last by its gyroscope, along pan and tilt, and when. */
    private var feltPan = 0f
    private var feltTilt = 0f
    private var feltAt = 0L
    /** When following was last ended by [stop]. */
    private var stoppedAt = 0L

    /**
     * From where the followed place is now ([fromPan], [fromTilt]) to a subject at [angles]; [on]: with the speed of the
     * glide under way, if any, else from rest.
     */
    private fun glide(fromPan: Float, fromTilt: Float, angles: ViewAngles, at: Long, on: Boolean) {
        val still = 0f to 0f
        val (panSpeed, panGain) = if (on) pan.gliding(at) else still
        val (tiltSpeed, tiltGain) = if (on) tilt.gliding(at) else still
        val panOff = fromPan - angles.right
        val tiltOff = fromTilt - angles.up
        val way = hypot(panOff, tiltOff)
        val near = way < GLIDE_MIN && hypot(panSpeed, tiltSpeed) < GLIDE_MIN
        var seconds = if (near) 0f else max(GLIDE_SHORTEST, GLIDE_PEAK * way / GLIDE_SPEED).coerceAtMost(GLIDE_LONGEST)
        while (true) {
            pan.glide.start(panOff, panSpeed, panGain, at, seconds)
            tilt.glide.start(tiltOff, tiltSpeed, tiltGain, at, seconds)
            // At speed it needs the time to slow down or turn round, however near the new place is.
            if (seconds == 0f || seconds >= GLIDE_LONGEST || max(pan.glide.hardest(), tilt.glide.hardest()) <= GLIDE_GAIN) break
            seconds += 0.1f
        }
        // Judged by a subject that jumped, the directions would come out wrong.
        pan.forget()
        tilt.forget()
    }

    /**
     * The subject is at [angles] in a frame taken at [at]. [front]: the selfie camera, which the gimbal turns the other
     * way; [degrees]: how the phone is held (a turned phone keeps the subject where it is then). [changed]: it is another
     * subject than at the last sighting, or another part of it. A double tap on somebody else ends following with its first
     * tap: that is still a change.
     */
    fun see(angles: ViewAngles, at: Long, front: Boolean, degrees: Int, changed: Boolean = false) {
        if (started && at <= lastSeen) return
        val held = front == this.front && degrees == this.degrees
        val resumed = !started && changed && held && stoppedAt != 0L && at - stoppedAt < RESUME_NS
        val fresh = !started || at - lastSeen > LOST_NS
        var jumped = fresh
        if (!held || !started && !resumed) {
            this.front = front
            this.degrees = degrees
            pan.aimLimit = angles.halfWidth * EDGE
            tilt.aimLimit = angles.halfHeight * EDGE
            pan.aim = angles.right.coerceIn(-pan.aimLimit, pan.aimLimit)
            tilt.aim = angles.up.coerceIn(-tilt.aimLimit, tilt.aimLimit)
            pan.forget()
            tilt.forget()
            glide(pan.aim, tilt.aim, angles, at, on = false)
        } else if (fresh) {
            // The gimbal has come to rest meanwhile, with the subject due at its place.
            glide(pan.aim, tilt.aim, angles, at, on = false)
        } else if (changed || angles.rightSure && at - pan.told > LOST_NS || angles.upSure && at - tilt.told > LOST_NS) {
            // Another subject, or one whose place is told again.
            glide(pan.expected(at), tilt.expected(at), angles, at, on = true)
            jumped = true
        }
        // Zoomed in, the same angle is more of the picture.
        scale = (max(angles.halfWidth, angles.halfHeight) / WIDE_HALF).coerceIn(0.1f, 1f)
        if (fresh) {
            pan.own = 0f
            tilt.own = 0f
            pan.forget()
            tilt.forget()
            pan.tries = 0
            tilt.tries = 0
        }
        if (angles.rightSure) pan.see(angles.right, at, jumped)
        if (angles.upSure) tilt.see(angles.up, at, jumped)
        started = true
        lastSeen = at
        val d = directions
        if (!angles.rightSure) pan.forget() else if (d.panKnown) {
            if (pan.doubtful(angles.right, at)) {
                directions = directions.copy(panKnown = false)
                pan.forget()
            }
        } else when (pan.answer(angles.right, at)) {
            1 -> directions = directions.copy(panKnown = true)
            -1 -> {
                directions = directions.copy(panReversed = !d.panReversed, panKnown = true)
                pan.clear()
            }
        }
        if (!angles.upSure) tilt.forget() else if (d.tiltKnown) {
            if (tilt.doubtful(angles.up, at)) {
                directions = directions.copy(tiltKnown = false)
                tilt.forget()
            }
        } else when (tilt.answer(angles.up, at)) {
            1 -> directions = directions.copy(tiltKnown = true)
            -1 -> {
                directions = directions.copy(tiltReversed = !d.tiltReversed, tiltKnown = true)
                tilt.clear()
            }
        }
    }

    /**
     * The phone turns at [x], [y], [z] (degrees a second about its own axes, as Android has them) at [now]. Held as in the
     * last sighting, tilting is a turn about the axis that is level then, panning one about the others.
     */
    fun felt(x: Float, y: Float, z: Float, now: Long) {
        val sideways = degrees % 180 != 0
        feltTilt = abs(if (sideways) y else x)
        feltPan = hypot(if (sideways) x else y, z)
        feltAt = now
    }

    /** Where the subject is in the picture and where it should be, for the log. */
    fun state(): String = "subject at %.1f, %.1f deg, to be at %.1f, %.1f; really turning at %.0f, %.0f%s; %s".format(
        Locale.ROOT, pan.place - pan.heading, tilt.place - tilt.heading, pan.aim, tilt.aim, feltPan, feltTilt,
        if (pan.blocked != 0f || tilt.blocked != 0f) ", at the end of its reach" else "", directions,
    )

    /** Following ends; the gimbal eases to a stop over the next [speed]s. */
    fun stop() {
        if (started) stoppedAt = lastTick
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
        val felt = now - feltAt < FELT_NS
        pan.turn(now, dt, feltPan.takeIf { felt })
        tilt.turn(now, dt, feltTilt.takeIf { felt })
        val view = if (front) -1f else 1f
        if (started && now - lastSeen <= LOST_NS) {
            nudge(pan, view * stickX, dt)
            nudge(tilt, view * stickY, dt)
            pan.drive(command(pan, directions.panKnown, now), dt)
            tilt.drive(command(tilt, directions.tiltKnown, now), dt)
        } else {
            pan.drive(0f, dt)
            tilt.drive(0f, dt)
        }
        return pan.speed * view * (if (directions.panReversed) -1f else 1f) to
            tilt.speed * view * (if (directions.tiltReversed) -1f else 1f)
    }

    /** Following at full speed once the axis is [known]; before that the wiggle, or slowly if wiggling told nothing. */
    private fun command(axis: Axis, known: Boolean, now: Long): Float = when {
        now - axis.told > LOST_NS -> 0f
        known -> axis.wanted(now, SLACK * scale, MAX)
        axis.tries < WIGGLES -> axis.wiggle(now)
        else -> axis.wanted(now, SLACK * scale, UNSURE_MAX)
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
        /** While an axis isn't known to turn the right way. */
        private const val UNSURE_MAX = 15f
        private const val ACCELERATION = 240f
        /** Share of the remaining error turned in a second, and of the subject's own speed taken over. */
        private const val PULL = 2.4f
        private const val KEEP_UP = 0.85f
        private const val SLACK = 1.5f
        private const val OWN_SLACK = 1.5f
        private const val OWN_SMOOTH = 0.15f
        private const val JUMP = 6f
        /** How fast a subject can gain speed, degrees a second each second. */
        private const val GAIN = 90f
        /** A glide to another subject: its highest speed, that against the average one, and its length in seconds. */
        private const val GLIDE_SPEED = 28f
        private const val GLIDE_PEAK = 1.875f
        private const val GLIDE_SHORTEST = 0.5f
        private const val GLIDE_LONGEST = 3f
        /** A glide takes longer rather than gain or lose more speed than this in a second. */
        private const val GLIDE_GAIN = 80f
        /** Closer than this the new subject is as good as the old one, degrees; and slower than this a second it stands still. */
        private const val GLIDE_MIN = 0.5f
        private const val RESUME_NS = 1_500_000_000L
        /** This many fast turns the other way within [SWING_NS] are a swing; then it stays slow for [CALM_NS]. */
        private const val SWINGS = 3
        private const val SWING_SPEED = 15f
        private const val SWING_NS = 4_000_000_000L
        private const val CALM_NS = 5_000_000_000L
        private const val CALM_SPEED = 8f
        /** Told to turn faster than this and turning at less than this share of it for so long: it can't go on that way. */
        private const val STUCK_SPEED = 8f
        private const val STUCK_SHARE = 0.25f
        private const val STUCK_SECONDS = 0.5f
        /** Then it is tried again, slowly at first; each time in vain it waits twice as long, up to [MOST_FAILS] times. */
        private const val BLOCKED_NS = 4_000_000_000L
        private const val MOST_FAILS = 3
        private const val TRY_SPEED = 12f
        /** Turning for so long, it is free again. */
        private const val TURNS_SECONDS = 0.2f
        private const val FELT_NS = 200_000_000L
        private const val WIDE_HALF = 34f
        private const val STICK_SPEED = 15f
        private const val STICK_DEAD = 0.15f
        private const val JUDGE_NS = 2_500_000_000L
        /** The wiggle: about 4 degrees to either side. [CLEAR_SHARE]: how much of the movement it must explain. */
        private const val WIGGLE_NS = 1_200_000_000L
        private const val WIGGLE_SPEED = 15f
        private const val WIGGLE_FRAMES = 12
        private const val WIGGLES = 3
        private const val CLEAR_SLOPE = 0.5f
        private const val CLEAR_SHARE = 0.5f
        private const val DOUBT_TURN = 25f
        private const val JUDGE_FRAMES = 4
    }
}
