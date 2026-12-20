package app.rawboy.share

import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.CRC32

/**
 * Streams a ZIP archive directly to an [OutputStream] with zero temporary files and an exact upfront byte length
 * ([Plan.totalBytes]) for HTTP `Content-Length` and progress reporting.
 *
 * Uses method 8 (DEFLATED) with RFC 1951 uncompressed stored blocks (`BTYPE=00`, 5 bytes overhead per 65,535 bytes):
 * - Zero compression CPU overhead so multi-GB `.rbraw` files stream at full Wi-Fi speed.
 * - Deterministic compressed size ([deflatedStoredSize]) so `Content-Length` is exact upfront.
 * - Universally compatible with Data Descriptors (bit 3, so CRC-32 is streamed in one pass) across `ZipInputStream`,
 *   Windows Explorer, macOS Archive Utility, Linux `unzip`, and 7-Zip.
 * - Classic ZIP32 headers whenever the archive fits under 4 GiB; ZIP64 headers automatically when any file, offset,
 *   or archive size exceeds `0xFFFFFFFF` bytes.
 */
object StreamingZipWriter {
    data class Entry(val name: String, val file: ShareFile)

    data class PlannedEntry(
        val entry: Entry,
        val nameBytes: ByteArray,
        val uncompressedSize: Long,
        val compressedSize: Long,
        val localHeaderOffset: Long,
        val sizeNeedsZip64: Boolean,
        val offsetNeedsZip64: Boolean,
    )

    data class Plan(
        val entries: List<PlannedEntry>,
        val centralDirOffset: Long,
        val centralDirSize: Long,
        val eocdNeedsZip64: Boolean,
        val totalBytes: Long,
    )

    private const val ZIP64_LIMIT = 0xFFFF_FFFFL
    private const val ZIP64_COUNT_LIMIT = 0xFFFF
    private const val METHOD_DEFLATED = 8
    private const val FLAGS_UTF8_DATA_DESCRIPTOR = 0x0808
    private const val DOS_TIME = 0
    private const val DOS_DATE_1980_01_01 = 0x0021
    private const val MAX_STORED_BLOCK = 65_535

    /** Exact byte length of [uncompressedSize] bytes encoded as RFC 1951 uncompressed DEFLATE blocks. */
    fun deflatedStoredSize(uncompressedSize: Long): Long {
        val blocks = if (uncompressedSize == 0L) 1L else (uncompressedSize + MAX_STORED_BLOCK - 1) / MAX_STORED_BLOCK
        return uncompressedSize + blocks * 5L
    }

    /** Builds ZIP entry paths for [takes], placing each take's files in its own `<take>/<file>` subfolder (a blank or dots-only title becomes `take`, so no entry climbs out with `..`). */
    fun entriesFor(takes: List<ShareTake>): List<Entry> = takes.flatMap { take ->
        val safeDir = take.title.replace('/', '_').replace('\\', '_').trim().let { if (it.isEmpty() || it.all { c -> c == '.' }) "take" else it }
        take.files.map { file ->
            val cleanName = file.name.replace('/', '_').replace('\\', '_')
            Entry("$safeDir/$cleanName", file)
        }
    }

    /** Computes exact offsets and total ZIP length upfront (without reading file contents). */
    fun plan(entries: List<Entry>): Plan {
        val planned = ArrayList<PlannedEntry>(entries.size)
        var offset = 0L
        for (entry in entries) {
            val nameBytes = entry.name.toByteArray(Charsets.UTF_8)
            val uncomp = entry.file.length
            val comp = deflatedStoredSize(uncomp)
            val sizeNeedsZip64 = comp >= ZIP64_LIMIT || uncomp >= ZIP64_LIMIT
            val offsetNeedsZip64 = offset >= ZIP64_LIMIT
            planned += PlannedEntry(entry, nameBytes, uncomp, comp, offset, sizeNeedsZip64, offsetNeedsZip64)
            val lfhExtra = if (sizeNeedsZip64) 20L else 0L
            val ddSize = if (sizeNeedsZip64) 24L else 16L
            offset += 30L + nameBytes.size + lfhExtra + comp + ddSize
        }
        val cdOffset = offset
        var cdSize = 0L
        for (p in planned) {
            val cdExtra = cdExtraLength(p.sizeNeedsZip64, p.offsetNeedsZip64)
            cdSize += 46L + p.nameBytes.size + cdExtra
        }
        val eocdNeedsZip64 = planned.size >= ZIP64_COUNT_LIMIT || cdSize >= ZIP64_LIMIT || cdOffset >= ZIP64_LIMIT
        val eocdTotal = (if (eocdNeedsZip64) 56L + 20L else 0L) + 22L
        return Plan(planned, cdOffset, cdSize, eocdNeedsZip64, cdOffset + cdSize + eocdTotal)
    }

    /**
     * Streams the planned ZIP to [out], invoking [onBytes] after each chunk written (headers and file data).
     */
    fun write(plan: Plan, out: OutputStream, bufferSize: Int = 256 * 1024, onBytes: (Int) -> Unit = {}) {
        val buf = ByteArray(maxOf(bufferSize, MAX_STORED_BLOCK))
        val blockHeader = ByteArray(5)
        val crcs = LongArray(plan.entries.size)

        for ((index, p) in plan.entries.withIndex()) {
            val lfh = buildLocalFileHeader(p)
            out.write(lfh)
            onBytes(lfh.size)

            val crc = CRC32()
            var remaining = p.uncompressedSize
            if (remaining == 0L) {
                writeStoredBlockHeader(blockHeader, len = 0, isFinal = true)
                out.write(blockHeader)
                onBytes(5)
            } else {
                p.entry.file.open(0L).use { src ->
                    while (remaining > 0L) {
                        val blockLen = minOf(remaining, MAX_STORED_BLOCK.toLong()).toInt()
                        val isFinal = remaining == blockLen.toLong()
                        writeStoredBlockHeader(blockHeader, blockLen, isFinal)
                        out.write(blockHeader)
                        onBytes(5)

                        var blockLeft = blockLen
                        while (blockLeft > 0) {
                            if (Thread.currentThread().isInterrupted) throw java.io.InterruptedIOException("Transfer stopped")
                            val n = src.read(buf, 0, minOf(buf.size, blockLeft))
                            if (n <= 0) throw java.io.EOFException("Short read on ${p.entry.name}")
                            crc.update(buf, 0, n)
                            out.write(buf, 0, n)
                            onBytes(n)
                            blockLeft -= n
                        }
                        remaining -= blockLen
                    }
                }
            }
            val crcValue = crc.value
            crcs[index] = crcValue

            val dd = buildDataDescriptor(crcValue, p.compressedSize, p.uncompressedSize, p.sizeNeedsZip64)
            out.write(dd)
            onBytes(dd.size)
        }

        for ((index, p) in plan.entries.withIndex()) {
            val cdh = buildCentralDirHeader(p, crcs[index])
            out.write(cdh)
            onBytes(cdh.size)
        }

        val eocd = buildEndOfCentralDir(plan)
        out.write(eocd)
        onBytes(eocd.size)
        out.flush()
    }

    private fun writeStoredBlockHeader(dst: ByteArray, len: Int, isFinal: Boolean) {
        val nlen = len xor 0xFFFF
        dst[0] = if (isFinal) 1 else 0
        dst[1] = (len and 0xFF).toByte()
        dst[2] = ((len ushr 8) and 0xFF).toByte()
        dst[3] = (nlen and 0xFF).toByte()
        dst[4] = ((nlen ushr 8) and 0xFF).toByte()
    }

    private fun cdExtraLength(sizeNeedsZip64: Boolean, offsetNeedsZip64: Boolean): Int {
        if (!sizeNeedsZip64 && !offsetNeedsZip64) return 0
        return 4 + (if (sizeNeedsZip64) 16 else 0) + (if (offsetNeedsZip64) 8 else 0)
    }

    private fun buildLocalFileHeader(p: PlannedEntry): ByteArray {
        val extraLen = if (p.sizeNeedsZip64) 20 else 0
        val bb = ByteBuffer.allocate(30 + p.nameBytes.size + extraLen).order(ByteOrder.LITTLE_ENDIAN)
        bb.putInt(0x04034b50)
        bb.putShort((if (p.sizeNeedsZip64) 45 else 20).toShort())
        bb.putShort(FLAGS_UTF8_DATA_DESCRIPTOR.toShort())
        bb.putShort(METHOD_DEFLATED.toShort())
        bb.putShort(DOS_TIME.toShort())
        bb.putShort(DOS_DATE_1980_01_01.toShort())
        bb.putInt(0) // CRC in data descriptor
        bb.putInt(0) // compressed size in data descriptor
        bb.putInt(0) // uncompressed size in data descriptor
        bb.putShort(p.nameBytes.size.toShort())
        bb.putShort(extraLen.toShort())
        bb.put(p.nameBytes)
        if (p.sizeNeedsZip64) {
            bb.putShort(0x0001)
            bb.putShort(16)
            bb.putLong(0L)
            bb.putLong(0L)
        }
        return bb.array()
    }

    private fun buildDataDescriptor(crc: Long, compressed: Long, uncompressed: Long, zip64: Boolean): ByteArray {
        val bb = ByteBuffer.allocate(if (zip64) 24 else 16).order(ByteOrder.LITTLE_ENDIAN)
        bb.putInt(0x08074b50)
        bb.putInt(crc.toInt())
        if (zip64) {
            bb.putLong(compressed)
            bb.putLong(uncompressed)
        } else {
            bb.putInt(compressed.toInt())
            bb.putInt(uncompressed.toInt())
        }
        return bb.array()
    }

    private fun buildCentralDirHeader(p: PlannedEntry, crc: Long): ByteArray {
        val extraLen = cdExtraLength(p.sizeNeedsZip64, p.offsetNeedsZip64)
        val version = if (p.sizeNeedsZip64 || p.offsetNeedsZip64) 45 else 20
        val bb = ByteBuffer.allocate(46 + p.nameBytes.size + extraLen).order(ByteOrder.LITTLE_ENDIAN)
        bb.putInt(0x02014b50)
        bb.putShort(version.toShort()) // version made by
        bb.putShort(version.toShort()) // version needed
        bb.putShort(FLAGS_UTF8_DATA_DESCRIPTOR.toShort())
        bb.putShort(METHOD_DEFLATED.toShort())
        bb.putShort(DOS_TIME.toShort())
        bb.putShort(DOS_DATE_1980_01_01.toShort())
        bb.putInt(crc.toInt())
        bb.putInt((if (p.sizeNeedsZip64) ZIP64_LIMIT else p.compressedSize).toInt())
        bb.putInt((if (p.sizeNeedsZip64) ZIP64_LIMIT else p.uncompressedSize).toInt())
        bb.putShort(p.nameBytes.size.toShort())
        bb.putShort(extraLen.toShort())
        bb.putShort(0) // comment length
        bb.putShort(0) // disk number start
        bb.putShort(0) // internal file attrs
        bb.putInt(0) // external file attrs
        bb.putInt((if (p.offsetNeedsZip64) ZIP64_LIMIT else p.localHeaderOffset).toInt())
        bb.put(p.nameBytes)
        if (extraLen > 0) {
            bb.putShort(0x0001)
            bb.putShort((extraLen - 4).toShort())
            if (p.sizeNeedsZip64) {
                bb.putLong(p.uncompressedSize) // uncompressed
                bb.putLong(p.compressedSize) // compressed
            }
            if (p.offsetNeedsZip64) {
                bb.putLong(p.localHeaderOffset)
            }
        }
        return bb.array()
    }

    private fun buildEndOfCentralDir(plan: Plan): ByteArray {
        val totalLen = (if (plan.eocdNeedsZip64) 56 + 20 else 0) + 22
        val bb = ByteBuffer.allocate(totalLen).order(ByteOrder.LITTLE_ENDIAN)
        val count = plan.entries.size
        if (plan.eocdNeedsZip64) {
            val zip64EocdOffset = plan.centralDirOffset + plan.centralDirSize
            // ZIP64 End of Central Directory Record (56 bytes)
            bb.putInt(0x06064b50)
            bb.putLong(44L)
            bb.putShort(45)
            bb.putShort(45)
            bb.putInt(0)
            bb.putInt(0)
            bb.putLong(count.toLong())
            bb.putLong(count.toLong())
            bb.putLong(plan.centralDirSize)
            bb.putLong(plan.centralDirOffset)
            // ZIP64 End of Central Directory Locator (20 bytes)
            bb.putInt(0x07064b50)
            bb.putInt(0)
            bb.putLong(zip64EocdOffset)
            bb.putInt(1)
        }
        // Standard End of Central Directory Record (22 bytes)
        bb.putInt(0x06054b50)
        bb.putShort(0)
        bb.putShort(0)
        bb.putShort(minOf(count, ZIP64_COUNT_LIMIT).toShort())
        bb.putShort(minOf(count, ZIP64_COUNT_LIMIT).toShort())
        bb.putInt(minOf(plan.centralDirSize, ZIP64_LIMIT).toInt())
        bb.putInt(minOf(plan.centralDirOffset, ZIP64_LIMIT).toInt())
        bb.putShort(0)
        return bb.array()
    }
}
