package dev.musicsync.music_sync

import androidx.annotation.Keep
import me.jahnen.libaums.core.fs.FileSystem
import me.jahnen.libaums.core.fs.UsbFile
import java.io.Closeable
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

@Keep
internal class ExFatFileSystemException(message: String) : IOException(message)

@Keep
internal class ExFatEntry(val name: ByteArray, val directory: Boolean, val length: Long)

@Keep
internal class ExFatVolume(private val disk: ActionsUsbDisk) : FileSystem, Closeable {
    companion object {
        init {
            System.loadLibrary("music_sync_exfat")
        }
    }

    private val boot = ByteBuffer.allocate(disk.sectorSize).also { disk.readSectors(0, it) }
        .order(ByteOrder.LITTLE_ENDIAN)
    val writeBlockReason: String?

    init {
        if (String(boot.array(), 3, 8, Charsets.US_ASCII) != "EXFAT   " ||
            boot.get(108).toInt() !in 9..12 ||
            (1 shl boot.get(108).toInt()) != disk.sectorSize ||
            boot.getLong(72) !in 1..disk.sectorCount
        ) {
            throw UsbVolumeUnavailable("此炬力设备未提供可识别的整盘 exFAT 卷")
        }
        writeBlockReason = when {
            boot.getShort(106).toInt() and 0x06 != 0 ->
                "文件系统上次没有安全断开，请先修复再写入"
            else -> null
        }
    }

    private var slot = nativeMount(disk, disk.sectorSize, disk.sectorCount, writeBlockReason != null)
    override val rootDirectory: UsbFile = Item(null, "/", true, 0)
    override val volumeLabel = "exFAT"
    override val capacity get() = disk.sectorCount * disk.sectorSize
    override val chunkSize: Int
        get() = nativeClusterSize(slot).coerceIn(disk.sectorSize, 256 * 1024)
    override val freeSpace: Long get() = nativeFree(slot)
    override val occupiedSpace: Long get() = capacity - freeSpace
    override val type = 0x07

    private external fun nativeMount(disk: ActionsUsbDisk, size: Int, count: Long, readOnly: Boolean): Int
    private external fun nativeUnmount(slot: Int)
    private external fun nativeClusterSize(slot: Int): Int
    private external fun nativeFree(slot: Int): Long
    private external fun nativeList(slot: Int, path: ByteArray): List<ExFatEntry>
    private external fun nativeRead(slot: Int, path: ByteArray, offset: Long, bytes: ByteArray): Int
    private external fun nativeBeginWrite(slot: Int, path: ByteArray)
    private external fun nativeWrite(slot: Int, offset: Long, bytes: ByteArray, start: Int, size: Int)
    private external fun nativeEndWrite(slot: Int, close: Boolean)
    private external fun nativeChange(slot: Int, operation: Int, path: ByteArray, destination: ByteArray? = null)

    override fun close() {
        if (slot < 0) return
        val mounted = slot
        slot = -1
        nativeUnmount(mounted)
    }

    private fun validateName(name: String) {
        require(name.isNotBlank() && name != "." && name != ".." &&
            name.none { it.code < 0x20 || it in "/\\:*?\"<>|" }
        ) { "无效的随身听文件名" }
    }

    private fun ensureWritable() {
        writeBlockReason?.let { throw UsbVolumeUnavailable(it) }
        disk.prepareWrites()
    }

    private inner class Item(
        override var parent: Item?,
        private var entryName: String,
        override val isDirectory: Boolean,
        private var size: Long,
    ) : UsbFile {
        private var writing = false
        private val path get() = absolutePath.encodeToByteArray()
        override val isRoot get() = parent == null
        override val absolutePath: String get() = parent?.childPath(entryName) ?: "/"
        override var name: String
            get() = entryName
            set(value) {
                val directory = parent ?: throw IOException("不能重命名卷根目录")
                relocate(directory, value)
            }
        override var length: Long
            get() = size
            set(value) {
                throw UnsupportedOperationException("exFAT files grow as they are written (requested $value)")
            }

        private fun childPath(name: String): String = "${absolutePath.trimEnd('/')}/$name"

        override fun listFiles(): Array<UsbFile> {
            check(isDirectory)
            return nativeList(slot, path).map {
                Item(this, it.name.decodeToString(), it.directory, it.length)
            }.toTypedArray()
        }

        override fun list() = listFiles().map { it.name }.toTypedArray()

        override fun search(path: String): UsbFile? {
            var current: UsbFile = if (path.startsWith('/')) rootDirectory else this
            for (part in path.split('/').filter { it.isNotEmpty() }) {
                validateName(part)
                if (!current.isDirectory) return null
                current = current.listFiles().firstOrNull { it.name.equals(part, true) } ?: return null
            }
            return current
        }

        override fun read(offset: Long, destination: ByteBuffer) {
            require(!isDirectory && offset >= 0)
            val count = minOf(destination.remaining().toLong(), (size - offset).coerceAtLeast(0)).toInt()
            if (count == 0) return
            val bytes = ByteArray(count)
            val actual = nativeRead(slot, path, offset, bytes)
            if (actual != count) throw IOException("随身听文件读取不完整")
            destination.put(bytes)
        }

        override fun write(offset: Long, source: ByteBuffer) {
            require(!isDirectory && offset in 0..size)
            ensureWritable()
            if (!writing) {
                nativeBeginWrite(slot, path)
                writing = true
            }
            val length = source.remaining()
            val array = if (source.hasArray()) source.array() else ByteArray(length).also { source.duplicate().get(it) }
            val start = if (source.hasArray()) source.arrayOffset() + source.position() else 0
            nativeWrite(slot, offset, array, start, length)
            source.position(source.limit())
            size = maxOf(size, offset + length)
        }

        override fun flush() {
            if (writing) nativeEndWrite(slot, false)
        }

        override fun close() {
            if (!writing) return
            nativeEndWrite(slot, true)
            writing = false
        }

        override fun createDirectory(name: String) = create(name, true)
        override fun createFile(name: String) = create(name, false)

        private fun create(name: String, directory: Boolean): UsbFile {
            check(isDirectory)
            validateName(name)
            ensureWritable()
            nativeChange(slot, if (directory) 1 else 0, childPath(name).encodeToByteArray())
            return Item(this, name, directory, 0)
        }

        private fun relocate(directory: Item, name: String) {
            validateName(name)
            ensureWritable()
            close()
            nativeChange(slot, 3, path, directory.childPath(name).encodeToByteArray())
            parent = directory
            entryName = name
        }

        override fun moveTo(destination: UsbFile) {
            require(destination is Item && destination.owner() === this@ExFatVolume && destination.isDirectory && !isRoot)
            relocate(destination, name)
        }

        private fun owner() = this@ExFatVolume

        override fun delete() {
            check(!isRoot)
            ensureWritable()
            close()
            nativeChange(slot, 2, path)
        }

        override fun createdAt() = 0L
        override fun lastModified() = 0L
        override fun lastAccessed() = 0L
    }
}
