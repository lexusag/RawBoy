package app.rawboy.video.capture

import java.util.Locale

/**
 * Pure rules for recording to an external USB-C drive (no Android types, JVM-tested in `SsdRulesTest`).
 *
 * The phone's port is usually the limit, not the drive: the Pixel 9 Pro's USB-C is USB 3.2 Gen 1 (5 Gbit/s) and was
 * measured at ~180 MB/s to a portable SSD. A mode is allowed on a drive while its estimated rate stays under the
 * drive's measured speed (or [ASSUMED_DRIVE_MBPS] before it was measured) divided by [HEADROOM].
 */
object SsdRules {
    /** Rate taken for a drive that has not been measured yet (MiB/s): a USB 3 portable SSD on a 5 Gbit/s port. */
    const val ASSUMED_DRIVE_MBPS = 170.0

    /** Kept free between the rate a mode needs and what the drive sustains: lossless frames vary with the scene. */
    const val HEADROOM = 1.2

    /** Size of the drive speed test (MiB): past most portable SSDs' small write caches, ~6 s at 180 MB/s. */
    const val BENCHMARK_MB = 1024

    /** FAT12/16/32 (`vfat`): every file stops at 4 GiB, about 30 s of 4K lossless. */
    const val MSDOS_SUPER_MAGIC = 0x4d44L
    const val EXFAT_SUPER_MAGIC = 0x2011BAB0L
    const val NTFS_SB_MAGIC = 0x5346544eL
    const val NTFS3_SUPER_MAGIC = 0x7366746eL
    const val FUSE_SUPER_MAGIC = 0x65735546L
    const val SDCARDFS_SUPER_MAGIC = 0x5DCA2DF5L
    const val EXT4_SUPER_MAGIC = 0xEF53L
    const val F2FS_SUPER_MAGIC = 0xF2F52010L

    /** Largest file FAT32 can hold. */
    const val FAT32_MAX_FILE_BYTES = 4L * 1024L * 1024L * 1024L - 1L

    /** Name of the file system behind a `statfs` magic number, as shown to the user. */
    fun fileSystemName(type: Long): String = when (type) {
        MSDOS_SUPER_MAGIC -> "FAT32"
        EXFAT_SUPER_MAGIC -> "exFAT"
        NTFS_SB_MAGIC, NTFS3_SUPER_MAGIC -> "NTFS"
        FUSE_SUPER_MAGIC -> "FUSE"
        SDCARDFS_SUPER_MAGIC -> "sdcardfs"
        EXT4_SUPER_MAGIC -> "ext4"
        F2FS_SUPER_MAGIC -> "F2FS"
        0L -> "unknown"
        else -> String.format(Locale.ROOT, "0x%x", type)
    }

    /** True when the drive is FAT32, which can't hold a take longer than ~30 s at 4K. */
    fun isFat32(type: Long): Boolean = type == MSDOS_SUPER_MAGIC

    /** Fastest rate (MiB/s) a mode may need on a drive measured at [driveMBps] (null = not measured). */
    fun allowedMBps(driveMBps: Double?): Double = (driveMBps?.takeIf { it > 0.0 } ?: ASSUMED_DRIVE_MBPS) / HEADROOM

    /** Whether a mode writing [needMBps] keeps up on the drive. */
    fun keepsUp(needMBps: Double, driveMBps: Double?): Boolean = needMBps <= allowedMBps(driveMBps)

    /**
     * Shown before a take that would outrun the drive: [needMBps] for the chosen mode against the drive. Null when it
     * keeps up.
     */
    fun tooFastWarning(needMBps: Double, driveMBps: Double?): String? {
        if (keepsUp(needMBps, driveMBps)) return null
        val drive = driveMBps?.takeIf { it > 0.0 }
        val measured = if (drive != null) {
            String.format(Locale.US, "the drive was measured at %.0f MB/s", drive)
        } else {
            String.format(Locale.US, "USB-C drives manage about %.0f MB/s (run the drive test in Diagnostics)", ASSUMED_DRIVE_MBPS)
        }
        return String.format(
            Locale.US,
            "This mode writes ~%.0f MB/s but %s: frames will drop. Use L10, 4K or Scope, or record to the phone.",
            needMBps,
            measured,
        )
    }

    /** One line for Diagnostics after a drive speed test. */
    fun verdict(driveMBps: Double): String = when {
        driveMBps >= 249.0 * HEADROOM -> "4K L10 and P10 keep up"
        driveMBps >= 135.0 * HEADROOM -> "4K and Scope L10 keep up; P10 and Open Gate don't"
        driveMBps >= 40.0 * HEADROOM -> "Only 2K L10 keeps up (check the cable is USB 3)"
        else -> "Too slow for RAW video (USB 2 cable or port?)"
    }

    /** Name of a take folder on the drive, the same as on the phone: `VID_yyyyMMdd_HHmmss[_n]`. */
    fun uniqueName(base: String, taken: Set<String>): String {
        if (base !in taken) return base
        var n = 1
        while ("${base}_$n" in taken) n++
        return "${base}_$n"
    }

    /**
     * A drive folder's name from its Storage Access Framework document id ("6B17-2046:" = the drive's root,
     * "6B17-2046:RawBoy" = a folder on it). The id is all there is while the drive is unplugged, so show it without
     * the separator colon.
     */
    fun labelFromDocId(docId: String): String {
        val volume = docId.substringBefore(':')
        val folder = docId.substringAfter(':', "")
        return if (folder.isEmpty()) volume else "$volume/$folder"
    }

    /** Where the next take goes. */
    enum class Target { PHONE, SSD, PHONE_INSTEAD_OF_SSD, NOT_RECORDING }

    /**
     * [recordToSsd] is the user's choice; [ssdUsable] says whether the drive could take a take right now; with
     * [fallbackToPhone] a missing drive sends the take to the phone, otherwise recording waits for the drive.
     */
    fun target(recordToSsd: Boolean, ssdUsable: Boolean, fallbackToPhone: Boolean): Target = when {
        !recordToSsd -> Target.PHONE
        ssdUsable -> Target.SSD
        fallbackToPhone -> Target.PHONE_INSTEAD_OF_SSD
        else -> Target.NOT_RECORDING
    }
}

/**
 * Live write speed for the drive test: bytes written against time, MiB/s over the last [windowNs] (so a slow patch
 * shows at once instead of being averaged away) and over the whole run.
 */
class SpeedMeter(private val windowNs: Long = 1_000_000_000L) {
    private val times = ArrayList<Long>()
    private val bytes = ArrayList<Long>()

    /** Notes that [totalBytes] have been written by [nowNs]. */
    fun add(nowNs: Long, totalBytes: Long) {
        times += nowNs
        bytes += totalBytes
    }

    /** MiB/s over the recent window, or null before two samples. */
    fun recentMBps(): Double? {
        if (times.size < 2) return null
        val last = times.size - 1
        var first = last - 1
        while (first > 0 && times[last] - times[first - 1] <= windowNs) first--
        return rate(first, last)
    }

    /** MiB/s since the first sample, or null before two samples. */
    fun averageMBps(): Double? = if (times.size < 2) null else rate(0, times.size - 1)

    private fun rate(from: Int, to: Int): Double? {
        val dt = (times[to] - times[from]) / 1e9
        if (dt <= 0.0) return null
        return (bytes[to] - bytes[from]) / (1024.0 * 1024.0) / dt
    }
}
