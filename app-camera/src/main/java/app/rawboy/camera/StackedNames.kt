package app.rawboy.camera

import app.rawboy.export.OutputNaming

/**
 * Names for *Stack RAW + JPEG* ([CameraSettings.stackRawJpeg]): the JPEG and the DNG go into the same folder
 * as `<stem>.RAW-01.COVER.jpg` and `<stem>.RAW-02.ORIGINAL.dng`, the pattern Pixel Camera uses for its RAW + JPEG
 * pairs, so galleries that read it (Google Photos) can show the developed JPEG as the cover and the DNG behind it.
 * Pure, so the JVM tests cover it.
 */
object StackedNames {
    const val COVER_TAG = ".RAW-01.COVER"
    const val ORIGINAL_TAG = ".RAW-02.ORIGINAL"

    /** The DNG's naming: Pictures/<folder>/<stem>[-001].RAW-02.ORIGINAL.dng. */
    val ORIGINAL_NAMING = OutputNaming(folder = Edition.FOLDER, suffix = "", tag = ORIGINAL_TAG)

    /** The JPEG/HEIC's naming: Pictures/<folder>/<stem>[-001].RAW-01.COVER.jpg. */
    val COVER_NAMING = OutputNaming(folder = Edition.FOLDER, suffix = "", tag = COVER_TAG)

    /**
     * The shared stem of a stacked file name with its counter ("IMG_1-001.RAW-02.ORIGINAL.dng" → "IMG_1-001"),
     * or null for any other name. The cover takes it as its base name, so the pair keeps one stem even when the
     * DNG needed a counter.
     */
    fun stemOf(displayName: String): String? {
        val file = displayName.substringAfterLast('/')
        val withoutExt = file.substringBeforeLast('.', missingDelimiterValue = file)
        for (tag in arrayOf(COVER_TAG, ORIGINAL_TAG)) {
            if (withoutExt.length > tag.length && withoutExt.endsWith(tag, ignoreCase = true)) {
                return withoutExt.dropLast(tag.length)
            }
        }
        return null
    }
}
