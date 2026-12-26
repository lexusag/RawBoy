package app.rawboy.video

/**
 * Keeps results that are worked out side by side in the order they were asked for: one that finishes after a newer one is
 * dropped. Every request takes a [ticket] first and only then reads what it works from, so the newest ticket always has
 * the newest state.
 */
class NewestWins {
    private var issued = 0L
    private var published = 0L

    @Synchronized
    fun ticket(): Long = ++issued

    /** Runs [publish] unless the result of a newer ticket is already out. False: it was dropped. */
    @Synchronized
    fun publish(ticket: Long, publish: () -> Unit): Boolean {
        if (ticket <= published) return false
        published = ticket
        publish()
        return true
    }
}
