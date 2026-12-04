package app.rawboy.auto

import app.rawboy.gl.BloomSources
import app.rawboy.gl.PreviewImage
import app.rawboy.retouch.FaceShape
import app.rawboy.retouch.SkinMask
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Keeps the whole-image copies of each analysed photo (512 px base, bloom sources, skin mask: 3-4 MB a photo) on disk
 * and a few of the most recently used in memory. A batch of 259 photos held them all (about 1 GB) and the app ran out
 * of memory; now memory holds at most [maxBytes] of them however many photos there are. The batch isn't kept across
 * launches, so the folder starts empty. Thread-safe; reading blocks on the disk (a few ms), so not for the main thread.
 */
class CopiesStore(private val dir: File, private val maxBytes: Long = MAX_BYTES) {
    private class Entry(val file: File, val meta: Meta)

    /** What a file doesn't say: sizes, and the skin mask's small parts, which stay in memory. */
    private class Meta(
        val baseWidth: Int, val baseHeight: Int, val fullWidth: Int, val fullHeight: Int,
        val tailWidth: Int, val tailHeight: Int, val baseBytes: Int, val tailBytes: Int,
        val skin: SkinMeta?,
    )

    private class SkinMeta(
        val width: Int, val height: Int, val sigmaPx: Float, val hasSkin: Boolean, val faceDiameterPx: Float,
        val hasFace: Boolean, val faces: List<FaceShape>, val meshes: List<FloatArray>,
    )

    private class Loaded(val base: PreviewImage, val bloom: BloomSources, val skin: SkinMask?) {
        val bytes: Long = base.pixels.capacity() + bloom.halo.pixels.capacity() + bloom.tail.pixels.capacity() +
            (skin?.let { it.width.toLong() * it.height * 4 * (if (it.face != null) 2 else 1) } ?: 0L)
    }

    private val entries = HashMap<String, Entry>()

    /** Copies in memory, least recently used first. */
    private val resident = LinkedHashMap<String, Loaded>(16, 0.75f, true)
    private var residentBytes = 0L
    private var nextFile = 0

    init {
        dir.deleteRecursively()
        dir.mkdirs()
    }

    /**
     * Writes [copies] to disk for photo [id] and returns copies that read them back from there (the given ones stay in
     * memory as the most recently used). If the disk refuses, they are returned as they are, held for good.
     */
    fun spill(id: String, copies: AnalysisCopies): AnalysisCopies {
        val base = copies.base
        val bloom = copies.bloom
        val skin = copies.skin
        val meta = Meta(
            base.width, base.height, base.fullWidth, base.fullHeight, bloom.tail.width, bloom.tail.height,
            base.pixels.capacity(), bloom.tail.pixels.capacity(),
            skin?.let {
                SkinMeta(it.width, it.height, it.sigmaPx, it.hasSkin, it.faceDiameterPx, it.face != null, it.faces, it.meshes)
            },
        )
        val file = synchronized(this) { File(dir, "${nextFile++}.copies") }
        try {
            RandomAccessFile(file, "rw").use { f ->
                val ch = f.channel
                for (image in listOf(base, bloom.halo, bloom.tail)) writeAll(ch, image.pixels)
                if (skin != null) {
                    writeAll(ch, floatsOf(skin.toFloatArray()))
                    skin.face?.let { writeAll(ch, floatsOf(it)) }
                }
            }
        } catch (e: Exception) {
            file.delete() // disk full or similar: this photo's copies stay in memory
            return copies
        }
        synchronized(this) {
            drop(id)
            entries[id] = Entry(file, meta)
            keep(id, Loaded(base, bloom, skin))
        }
        return Spilled(id, meta.baseWidth, meta.baseHeight)
    }

    /** Forgets everything, files included. */
    fun clear() = synchronized(this) {
        resident.clear()
        residentBytes = 0
        entries.clear()
        dir.deleteRecursively()
    }

    fun remove(id: String) = synchronized(this) { drop(id) }

    /** The copies of [id], from memory or read back from disk. Throws if the file is gone or unreadable. */
    private fun load(id: String): Loaded = synchronized(this) {
        resident[id]?.let { return it }
        val entry = entries[id] ?: throw IllegalStateException("No copies kept for $id")
        val m = entry.meta
        RandomAccessFile(entry.file, "r").use { f ->
            val ch = f.channel
            val base = readImage(ch, m.baseWidth, m.baseHeight, m.baseBytes, m.fullWidth, m.fullHeight)
            val halo = readImage(ch, m.baseWidth, m.baseHeight, m.baseBytes, m.fullWidth, m.fullHeight)
            val tail = readImage(ch, m.tailWidth, m.tailHeight, m.tailBytes, m.fullWidth, m.fullHeight)
            val skin = m.skin?.let { s ->
                val data = readFloats(ch, s.width * s.height)
                val face = if (s.hasFace) FloatArray(s.width * s.height).also { readFloats(ch, it.size).get(it) } else null
                SkinMask(s.width, s.height, data, s.sigmaPx, s.hasSkin, s.faceDiameterPx, face, s.faces, s.meshes)
            }
            return Loaded(base, BloomSources(halo, tail), skin).also { keep(id, it) }
        }
    }

    private fun keep(id: String, loaded: Loaded) {
        resident.put(id, loaded)?.let { residentBytes -= it.bytes }
        residentBytes += loaded.bytes
        // Always keep the newest, even if it alone is over the limit.
        while (residentBytes > maxBytes && resident.size > 1) {
            val eldest = resident.entries.first()
            residentBytes -= eldest.value.bytes
            resident.remove(eldest.key)
        }
    }

    private fun drop(id: String) {
        resident.remove(id)?.let { residentBytes -= it.bytes }
        entries.remove(id)?.file?.delete()
    }

    private inner class Spilled(private val id: String, override val baseWidth: Int, override val baseHeight: Int) : AnalysisCopies {
        override val base: PreviewImage get() = load(id).base
        override val bloom: BloomSources get() = load(id).bloom
        override val skin: SkinMask? get() = load(id).skin
    }

    private fun floatsOf(a: FloatArray): ByteBuffer =
        ByteBuffer.allocate(a.size * 4).order(ByteOrder.nativeOrder()).also { it.asFloatBuffer().put(a) }

    private fun writeAll(ch: java.nio.channels.FileChannel, buffer: ByteBuffer) {
        val b = buffer.duplicate().order(ByteOrder.nativeOrder())
        b.rewind()
        while (b.hasRemaining()) ch.write(b)
    }

    private fun readFully(ch: java.nio.channels.FileChannel, buffer: ByteBuffer) {
        while (buffer.hasRemaining()) if (ch.read(buffer) < 0) throw java.io.EOFException("Truncated copies file")
        buffer.rewind()
    }

    private fun readImage(ch: java.nio.channels.FileChannel, w: Int, h: Int, bytes: Int, fullW: Int, fullH: Int): PreviewImage {
        val pixels = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
        readFully(ch, pixels)
        return PreviewImage(w, h, pixels, fullW, fullH)
    }

    private fun readFloats(ch: java.nio.channels.FileChannel, count: Int): java.nio.FloatBuffer {
        val bytes = ByteBuffer.allocateDirect(count * 4).order(ByteOrder.nativeOrder())
        readFully(ch, bytes)
        return bytes.asFloatBuffer()
    }

    companion object {
        /** About 12 photos: enough for the photo being worked on, its thumbnail re-renders and the next one. */
        const val MAX_BYTES = 48L * 1024 * 1024
    }
}
