package app.rawboy.camera.gallery

/**
 * Whether the series [id] may be shown: always without a set (the phone is unlocked), else only when it was begun since the camera
 * was opened over the lock screen.
 */
internal fun Set<String>?.allows(id: String): Boolean = this == null || id in this
