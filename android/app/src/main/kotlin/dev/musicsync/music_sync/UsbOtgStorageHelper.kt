package dev.musicsync.music_sync

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import me.jahnen.libaums.core.UsbMassStorageDevice
import me.jahnen.libaums.core.fs.UsbFile
import me.jahnen.libaums.core.fs.UsbFileInputStream
import me.jahnen.libaums.core.fs.UsbFileOutputStream
import java.io.FileInputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

class UsbOtgStorageHelper(private val context: Context) {
    companion object {
        private const val ACTION_USB_PERMISSION = "dev.musicsync.music_sync.USB_PERMISSION"
    }

    private val activeDevices = ConcurrentHashMap<String, UsbMassStorageDevice>()
    private val usbLock = Any()
    private val writeCancelled = AtomicBoolean(false)

    fun cancelCurrentWrite() {
        writeCancelled.set(true)
    }

    private fun deviceKey(vid: Int, pid: Int): String = "$vid:$pid"

    fun listDevices(): List<Map<String, Any?>> {
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val devices = UsbMassStorageDevice.getMassStorageDevices(context)
        return devices.map { dev ->
            val raw = dev.usbDevice
            mapOf(
                "vendorId" to raw.vendorId,
                "productId" to raw.productId,
                "productName" to (raw.productName ?: "USB 存储设备"),
                "manufacturerName" to (raw.manufacturerName ?: ""),
                "hasPermission" to usbManager.hasPermission(raw)
            )
        }
    }

    fun requestPermission(vendorId: Int, productId: Int, onResult: (Boolean) -> Unit) {
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val target = UsbMassStorageDevice.getMassStorageDevices(context)
            .firstOrNull { it.usbDevice.vendorId == vendorId && it.usbDevice.productId == productId }
        if (target == null) {
            onResult(false)
            return
        }
        val raw = target.usbDevice
        if (usbManager.hasPermission(raw)) {
            onResult(true)
            return
        }

        val finished = AtomicBoolean(false)
        val mainHandler = Handler(Looper.getMainLooper())
        lateinit var receiver: BroadcastReceiver

        fun finish(granted: Boolean) {
            if (!finished.compareAndSet(false, true)) return
            mainHandler.removeCallbacksAndMessages(null)
            try {
                context.unregisterReceiver(receiver)
            } catch (_: Exception) {
            }
            onResult(granted)
        }

        receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (intent?.action != ACTION_USB_PERMISSION) return
                val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                finish(granted)
            }
        }

        val filter = IntentFilter(ACTION_USB_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }

        // Timeout guard so UI never hangs if ColorOS swallows the permission broadcast
        mainHandler.postDelayed({
            finish(usbManager.hasPermission(raw))
        }, 15_000L)

        val permIntent = Intent(ACTION_USB_PERMISSION).apply {
            setPackage(context.packageName)
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val pi = PendingIntent.getBroadcast(context, 0, permIntent, flags)
        try {
            usbManager.requestPermission(raw, pi)
        } catch (_: Exception) {
            finish(false)
        }
    }

    private fun getOrInitDevice(vendorId: Int, productId: Int): UsbMassStorageDevice {
        val key = deviceKey(vendorId, productId)
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val cached = activeDevices[key]
        val stillAttached = cached != null &&
            usbManager.deviceList.values.any { it.deviceName == cached.usbDevice.deviceName }
        if (stillAttached && usbManager.hasPermission(cached!!.usbDevice) && cached.partitions.isNotEmpty()) {
            return cached
        }
        val dev = UsbMassStorageDevice.getMassStorageDevices(context)
            .firstOrNull { it.usbDevice.vendorId == vendorId && it.usbDevice.productId == productId }
            ?: throw IllegalStateException("未找到 USB 设备 ($vendorId:$productId)，请检查连接")

        if (!usbManager.hasPermission(dev.usbDevice)) {
            throw IllegalStateException("缺少 USB 设备访问权限")
        }
        try {
            cached?.close()
        } catch (_: Exception) {
        }
        dev.init()
        activeDevices[key] = dev
        return dev
    }

    private fun invalidateDevice(vendorId: Int, productId: Int) {
        val key = deviceKey(vendorId, productId)
        val cached = activeDevices.remove(key)
        try {
            cached?.close()
        } catch (_: Exception) {
        }
    }

    private fun isNonRetryableUsbError(e: Exception): Boolean {
        if (e is InterruptedException || writeCancelled.get()) return true
        val msg = e.message ?: ""
        return msg.contains("缺少 USB 设备访问权限") || msg.contains("未找到 USB 设备")
    }

    private fun <T> withUsbRetry(vendorId: Int, productId: Int, block: () -> T): T {
        synchronized(usbLock) {
            var lastError: Exception? = null
            for (attempt in 0 until 3) {
                try {
                    return block()
                } catch (e: Exception) {
                    lastError = e
                    if (isNonRetryableUsbError(e) || attempt == 2) {
                        throw e
                    }
                    invalidateDevice(vendorId, productId)
                    try {
                        Thread.sleep(300L * (attempt + 1))
                    } catch (ie: InterruptedException) {
                        throw ie
                    }
                }
            }
            throw lastError ?: IllegalStateException("USB 操作失败")
        }
    }

    fun openPartitions(vendorId: Int, productId: Int): List<Map<String, Any?>> {
        val parsedKey = deviceKey(vendorId, productId)
        return withUsbRetry(vendorId, productId) {
            val dev = getOrInitDevice(vendorId, productId)
            val result = ArrayList<Map<String, Any?>>()
            dev.partitions.forEachIndexed { idx, part ->
                val fs = part.fileSystem
                val label = fs.volumeLabel.ifBlank { "分区 ${idx + 1}" }
                result.add(
                    mapOf(
                        "index" to idx,
                        "label" to label,
                        "capacity" to fs.capacity,
                        "freeSpace" to fs.freeSpace,
                        "uri" to "usb://$parsedKey:$idx/"
                    )
                )
            }
            result
        }
    }

    private data class ParsedUsbUri(
        val vendorId: Int,
        val productId: Int,
        val partitionIndex: Int,
        val segments: List<String>
    )

    private fun parseUri(usbUri: String): ParsedUsbUri {
        val trimmed = usbUri.trim()
        require(trimmed.startsWith("usb://")) { "无效的 USB URI: $usbUri" }
        val rest = trimmed.removePrefix("usb://")
        val slashIdx = rest.indexOf('/')
        val authority = if (slashIdx >= 0) rest.substring(0, slashIdx) else rest
        val pathPart = if (slashIdx >= 0) rest.substring(slashIdx + 1) else ""
        val parts = authority.split(':')
        require(parts.size == 3) { "无效的 USB URI 权限段: $authority" }
        val vid = parts[0].toInt()
        val pid = parts[1].toInt()
        val partIdx = parts[2].toInt()
        val segments = pathPart.split('/').filter { it.isNotEmpty() }
        return ParsedUsbUri(vid, pid, partIdx, segments)
    }

    private fun resolveDirectory(parsed: ParsedUsbUri, createMissing: Boolean = false): UsbFile {
        val dev = getOrInitDevice(parsed.vendorId, parsed.productId)
        val part = dev.partitions.getOrNull(parsed.partitionIndex)
            ?: throw IllegalStateException("USB 分区不存在: ${parsed.partitionIndex}")
        var current = part.fileSystem.rootDirectory
        for (seg in parsed.segments) {
            val existing = current.listFiles().firstOrNull { it.isDirectory && it.name == seg }
            current = existing ?: if (createMissing) {
                current.createDirectory(seg)
            } else {
                throw IllegalStateException("USB 目录不存在: $seg")
            }
        }
        return current
    }

    fun inspectDirectory(usbUri: String): Map<String, Any> {
        val parsed = parseUri(usbUri)
        val audioExts = setOf("mp3", "flac", "m4a", "aac", "ogg", "opus", "wav")
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val dirs = ArrayList<String>()
            var audioCount = 0
            var hasManifest = false
            for (f in dir.listFiles()) {
                val name = f.name
                if (f.isDirectory) {
                    if (!name.startsWith(".")) dirs.add(name)
                } else {
                    if (name == ".music-sync.json") {
                        hasManifest = true
                    } else {
                        val ext = name.substringAfterLast('.', "").lowercase()
                        if (ext in audioExts) audioCount++
                    }
                }
            }
            dirs.sortBy { it.lowercase() }
            mapOf(
                "dirs" to dirs,
                "audioCount" to audioCount,
                "hasManifest" to hasManifest
            )
        }
    }

    fun listDirectories(usbUri: String): List<String> {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            dir.listFiles()
                .filter { it.isDirectory && !it.name.startsWith(".") }
                .map { it.name }
                .sortedBy { it.lowercase() }
        }
    }

    fun createDirectory(usbUri: String, name: String): String {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val existing = dir.listFiles().firstOrNull { it.isDirectory && it.name == name }
            if (existing == null) {
                dir.createDirectory(name)
            }
            val base = usbUri.trimEnd('/')
            "$base/$name"
        }
    }

    fun listFiles(usbUri: String): Map<String, Long> {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val map = HashMap<String, Long>()
            for (f in dir.listFiles()) {
                if (!f.isDirectory && !f.name.startsWith(".")) {
                    map[f.name] = f.length
                }
            }
            map
        }
    }

    fun statFile(usbUri: String, fileName: String): Map<String, Any> {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val target = dir.listFiles().firstOrNull { !it.isDirectory && it.name == fileName }
            if (target != null) {
                mapOf("exists" to true, "size" to target.length)
            } else {
                mapOf("exists" to false, "size" to 0L)
            }
        }
    }

    fun readText(usbUri: String, fileName: String): String? {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val target = dir.listFiles().firstOrNull { !it.isDirectory && it.name == fileName }
            if (target == null) {
                null
            } else {
                UsbFileInputStream(target).use { input ->
                    input.bufferedReader(Charsets.UTF_8).readText()
                }
            }
        }
    }

    fun writeFile(usbUri: String, fileName: String, localPath: String): Boolean {
        writeCancelled.set(false)
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            if (writeCancelled.get()) {
                throw InterruptedException("USB 写入已取消")
            }
            val dir = resolveDirectory(parsed, createMissing = true)
            val existing = dir.listFiles().firstOrNull { !it.isDirectory && it.name == fileName }
            existing?.delete()
            val outFile = dir.createFile(fileName)
            val chunkSize = try {
                val dev = getOrInitDevice(parsed.vendorId, parsed.productId)
                val fsChunk = dev.partitions.getOrNull(parsed.partitionIndex)?.fileSystem?.chunkSize ?: 32768
                fsChunk.coerceIn(4096, 32768)
            } catch (_: Exception) {
                16384
            }
            try {
                FileInputStream(localPath).use { input ->
                    UsbFileOutputStream(outFile).use { out ->
                        val buf = ByteArray(chunkSize)
                        while (true) {
                            if (writeCancelled.get()) {
                                throw InterruptedException("USB 写入已取消")
                            }
                            val n = input.read(buf)
                            if (n <= 0) break
                            out.write(buf, 0, n)
                        }
                        out.flush()
                    }
                }
            } catch (e: Exception) {
                try {
                    outFile.delete()
                } catch (_: Exception) {
                }
                throw e
            }
            true
        }
    }

    fun deleteFile(usbUri: String, fileName: String): Boolean {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId) {
            val dir = resolveDirectory(parsed)
            val target = dir.listFiles().firstOrNull { !it.isDirectory && it.name == fileName }
            if (target == null) {
                false
            } else {
                target.delete()
                true
            }
        }
    }

    fun closeAll() {
        synchronized(usbLock) {
            for (dev in activeDevices.values) {
                try {
                    dev.close()
                } catch (_: Exception) {
                }
            }
            activeDevices.clear()
        }
    }
}
