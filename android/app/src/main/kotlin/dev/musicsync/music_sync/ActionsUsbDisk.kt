package dev.musicsync.music_sync

import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import android.util.Log
import androidx.annotation.Keep
import java.io.Closeable
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** USB bulk-only transport for the 8070i interface on the Actions player. */
internal class ActionsUsbDisk private constructor(
    private val connection: UsbDeviceConnection,
    private val intf: UsbInterface,
) : Closeable {
    companion object {
        private const val TAG = "MusicSyncActions"
        private const val TIMEOUT_MS = 1800
        private const val RECOVERY_TIMEOUT_MS = 500
        private const val FULL_SPEED_TRANSFER_BYTES = 16 * 1024
        private const val HIGH_SPEED_TRANSFER_BYTES = 64 * 1024
        private const val MIN_TRANSFER_BYTES = 4 * 1024
        private const val MASS_STORAGE_BULK_ONLY = 0x50
        private const val SFF_8070 = 0x05

        fun storageInterface(device: UsbDevice): UsbInterface? {
            if (device.vendorId != 0x10d6 || device.productId != 0x1101) return null
            return (0 until device.interfaceCount).map(device::getInterface).firstOrNull {
                it.interfaceClass == UsbConstants.USB_CLASS_MASS_STORAGE &&
                    it.interfaceSubclass == SFF_8070 &&
                    it.interfaceProtocol == MASS_STORAGE_BULK_ONLY
            }
        }

        fun open(manager: UsbManager, device: UsbDevice, intf: UsbInterface): ActionsUsbDisk {
            val connection = manager.openDevice(device) ?: throw IOException("无法打开炬力随身听")
            try {
                // The caller has already verified that Android has not mounted
                // this device. Detaching usb-storage here is therefore safe;
                // force-claiming a mounted exFAT volume lets the kernel and
                // userspace write the same allocation bitmap concurrently.
                if (!connection.claimInterface(intf, false) &&
                    !connection.claimInterface(intf, true)) {
                    throw UsbVolumeUnavailable("系统正在使用随身听，请使用系统文件选择器访问")
                }
                return ActionsUsbDisk(connection, intf).also { it.probe() }
            } catch (error: Throwable) {
                connection.close()
                throw error
            }
        }
    }

    private val endpoints = (0 until intf.endpointCount).map(intf::getEndpoint)
        .filter { it.type == UsbConstants.USB_ENDPOINT_XFER_BULK }
    private val input = endpoints.single { it.direction == UsbConstants.USB_DIR_IN }
    private val output = endpoints.single { it.direction == UsbConstants.USB_DIR_OUT }
    private val cbw = ByteBuffer.allocate(31).order(ByteOrder.LITTLE_ENDIAN)
    private val csw = ByteBuffer.allocate(13).order(ByteOrder.LITTLE_ENDIAN)
    // Full-speed bulk endpoints have packets of at most 64 bytes. Use
    // smaller commands there, where a large data phase has already stalled.
    private val chunk = ByteArray(
        if (Build.VERSION.SDK_INT >= 28 && minOf(input.maxPacketSize, output.maxPacketSize) > 64) {
            HIGH_SPEED_TRANSFER_BYTES
        } else {
            FULL_SPEED_TRANSFER_BYTES
        }
    )
    private var nextTag = 1
    private var transferLimit = chunk.size
    private var needsCacheFlush = true
    private var checkedWriteMode = false
    private var transportFailed = false
    var sectorSize = 0
        private set
    var sectorCount = 0L
        private set

    private class CommandFailed : IOException("炬力随身听拒绝了存储命令")

    private fun probe() {
        val maxLun = ByteArray(1)
        val lunResponse = connection.controlTransfer(
            0xa1, 0xfe, 0, intf.id, maxLun, 1, TIMEOUT_MS,
        )
        val capacity = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN)
        try {
            command(0x25, capacity, false)
        } catch (_: CommandFailed) {
            // Clear unit attention after attach. Only LUN 0 contains the player volume.
            sense()
            capacity.clear()
            command(0x25, capacity, false)
        }
        capacity.flip()
        sectorCount = Integer.toUnsignedLong(capacity.int) + 1L
        sectorSize = capacity.int
        if (sectorSize !in setOf(512, 1024, 2048, 4096) || sectorCount !in 1..0xfffffffeL) {
            throw UsbVolumeUnavailable("随身听返回了不支持的磁盘容量或扇区大小")
        }
        Log.i(TAG, "Opened LUN 0; max LUN=${if (lunResponse == 1) maxLun[0] else "unknown"}, " +
            "sectors=$sectorCount, sector size=$sectorSize, " +
            "bulk packets=${input.maxPacketSize}/${output.maxPacketSize}, request limit=$transferLimit")
    }

    @Keep
    fun readSectors(sector: Long, destination: ByteBuffer): Boolean =
        transfer(sector, destination, false)

    @Keep
    fun writeSectors(sector: Long, source: ByteBuffer): Boolean =
        transfer(sector, source, true)

    private fun transfer(sector: Long, data: ByteBuffer, write: Boolean): Boolean {
        if (transportFailed) throw IOException("USB 传输已中断，请重新打开随身听")
        require(data.remaining() % sectorSize == 0)
        var blockAddress = sector
        var canRecover = !write
        while (data.hasRemaining()) {
            val length = minOf(data.remaining(), transferLimit)
            val sectors = length / sectorSize
            require(blockAddress >= 0 && blockAddress + sectors <= sectorCount)
            val block = data.slice().apply { limit(length) }
            try {
                command(if (write) 0x2a else 0x28, block, write, blockAddress, sectors)
            } catch (error: IOException) {
                if (canRecover && resetTransport()) {
                    canRecover = false
                    transferLimit = maxOf(MIN_TRANSFER_BYTES, length / 2 / sectorSize * sectorSize)
                    Log.w(TAG, "Retrying read after BOT reset with $transferLimit byte requests", error)
                    continue
                }
                // A failed write might already have changed sectors. Never
                // replay it or issue new I/O on this connection.
                transportFailed = true
                Log.w(TAG, "Transfer failed: LBA=$blockAddress, sectors=$sectors, write=$write", error)
                throw UsbTransportInterrupted(error)
            }
            data.position(data.position() + length)
            blockAddress += sectors
        }
        return true
    }

    fun prepareWrites() {
        if (checkedWriteMode) return
        val mode = ByteBuffer.allocate(32)
        val bytes = try {
            command(0x1a, mode, minimumReply = 4)
        } catch (_: CommandFailed) {
            sense()
            0
        }
        val reply = mode.array()
        if (bytes >= 4 && (reply[2].toInt() and 0x80) != 0) {
            throw UsbVolumeUnavailable("随身听报告写入保护")
        }
        // This firmware returns the caching page after the error recovery
        // page when asked for all mode pages; asking for page 08 alone does
        // not return a valid caching page.
        var page = 4 + (reply[3].toInt() and 0xff)
        while (page + 2 <= bytes) {
            val header = reply[page].toInt() and 0xff
            val subpage = header and 0x40 != 0
            val headerSize = if (subpage) 4 else 2
            if (page + headerSize > bytes) break
            val length = if (subpage) {
                ((reply[page + 2].toInt() and 0xff) shl 8) or (reply[page + 3].toInt() and 0xff)
            } else {
                reply[page + 1].toInt() and 0xff
            }
            if (page + headerSize + length > bytes) break
            if (!subpage && header and 0x3f == 0x08 && length >= 1) {
                needsCacheFlush = (reply[page + 2].toInt() and 0x04) != 0
                break
            }
            page += headerSize + length
        }
        // If the device caches writes (or does not report whether it does),
        // check the flush command before altering the volume.
        sync()
        checkedWriteMode = true
        Log.i(TAG, "Write mode confirmed; SCSI cache flush required=$needsCacheFlush")
    }

    @Keep
    fun sync(): Boolean {
        if (transportFailed) throw IOException("USB 传输已中断，请重新打开随身听")
        if (!needsCacheFlush) return true
        try {
            command(0x35)
        } catch (error: CommandFailed) {
            val response = sense()
            val (key, asc, ascq) = if (response[0].toInt() and 0x7f in 0x72..0x73) {
                Triple(response[1], response[2], response[3])
            } else {
                Triple(response[2], response[12], response[13])
            }
            Log.w(TAG, "Cache flush denied; sense=${key.toInt() and 0x0f}/${asc.toInt() and 0xff}/${ascq.toInt() and 0xff}")
            throw UsbVolumeUnavailable("无法确认随身听写缓存已落盘，本次写入已停止")
        } catch (error: IOException) {
            transportFailed = true
            throw error
        }
        return true
    }

    private fun sense(): ByteArray {
        val data = ByteBuffer.allocate(18)
        command(0x03, data, minimumReply = 4)
        return data.array()
    }

    private fun command(
        opcode: Int,
        data: ByteBuffer = ByteBuffer.allocate(0),
        write: Boolean = false,
        sector: Long = 0,
        sectors: Int = 0,
        minimumReply: Int = data.remaining(),
    ): Int {
        val length = data.remaining()
        val tag = nextTag++
        cbw.array().fill(0)
        cbw.clear()
        cbw.putInt(0x43425355).putInt(tag).putInt(length)
        cbw.put(if (write) 0 else 0x80.toByte()).put(0).put(12).put(opcode.toByte())
        when (opcode) {
            0x03 -> cbw.put(19, length.toByte())
            0x1a -> cbw.put(17, 0x3f).put(19, length.toByte())
            0x28, 0x2a -> {
                cbw.order(ByteOrder.BIG_ENDIAN).putInt(17, sector.toInt())
                cbw.putShort(22, sectors.toShort()).order(ByteOrder.LITTLE_ENDIAN)
            }
        }
        if (connection.bulkTransfer(output, cbw.array(), cbw.capacity(), TIMEOUT_MS) != cbw.capacity()) {
            throw IOException("随身听未接收 USB 命令")
        }
        var transferred = 0
        if (length > 0) {
            if (write) data.get(chunk, 0, length)
            val endpoint = if (write) output else input
            val actual = connection.bulkTransfer(endpoint, chunk, length, TIMEOUT_MS)
            if (actual < 0) {
                // BOT permits a stalled data stage before the command status.
                clearHalt(endpoint.address)
            } else {
                transferred = actual
                if (!write) data.put(chunk, 0, actual)
            }
        }
        csw.clear()
        var statusBytes = connection.bulkTransfer(input, csw.array(), csw.capacity(), TIMEOUT_MS)
        if (statusBytes < 0) {
            clearHalt(input.address)
            statusBytes = connection.bulkTransfer(input, csw.array(), csw.capacity(), TIMEOUT_MS)
        }
        if (statusBytes != csw.capacity() || csw.int != 0x53425355 || csw.int != tag) {
            Log.w(TAG, "Invalid BOT status: opcode=$opcode, transfer=$transferred/$length, statusBytes=$statusBytes")
            throw IOException("随身听返回了无效的 USB 命令状态")
        }
        val residue = csw.int
        when (csw.get().toInt()) {
            0 -> if (transferred < minimumReply || residue != length - transferred) {
                throw IOException("随身听传输了不完整的数据")
            }
            1 -> throw CommandFailed()
            else -> throw IOException("随身听 USB 命令阶段异常")
        }
        return transferred
    }

    private fun clearHalt(endpoint: Int, timeout: Int = TIMEOUT_MS): Int =
        connection.controlTransfer(0x02, 1, 0, endpoint, null, 0, timeout)

    private fun resetTransport(): Boolean =
        connection.controlTransfer(0x21, 0xff, 0, intf.id, null, 0, RECOVERY_TIMEOUT_MS) == 0 &&
            clearHalt(input.address, RECOVERY_TIMEOUT_MS) == 0 &&
            clearHalt(output.address, RECOVERY_TIMEOUT_MS) == 0

    override fun close() {
        connection.releaseInterface(intf)
        connection.close()
    }
}

internal class UsbVolumeUnavailable(message: String) : IOException(message)

internal class UsbTransportInterrupted(cause: IOException) :
    IOException("随身听 USB 传输中断，请重新打开设备", cause)
