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
import java.nio.ByteBuffer
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.LinkedHashMap
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

class UsbOtgStorageHelper(private val context: Context) {
    companion object {
        private const val ACTION_USB_PERMISSION = "dev.musicsync.music_sync.USB_PERMISSION"
    }

    private val activeDevices = ConcurrentHashMap<String, UsbMassStorageDevice>()
    private val usbLock = ReentrantLock(true)
    private val writerLock = ReentrantLock()
    private val writeCancelled = AtomicBoolean(false)
    // libaums stores the file's complete FAT cluster chain on each UsbFile
    // instance. Reuse file handles across range requests or every audio chunk
    // would walk that chain again from the FAT.
    private val cachedFiles = object : LinkedHashMap<String, UsbFile>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, UsbFile>?): Boolean =
            size > 32
    }
    private val cachedDirectories = object : LinkedHashMap<String, UsbFile>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, UsbFile>?): Boolean =
            size > 16
    }
    private val cachedDirectoryEntries =
        object : LinkedHashMap<String, List<UsbFile>>(24, 0.75f, true) {
            override fun removeEldestEntry(
                eldest: MutableMap.MutableEntry<String, List<UsbFile>>?
            ): Boolean = size > 24
        }

    private val detachedInstances = ConcurrentHashMap.newKeySet<Int>()
    private val writingInstance = java.util.concurrent.atomic.AtomicInteger(-1)
    private class ActiveTransfer(val key: String, val device: UsbMassStorageDevice) {
        val closed = CountDownLatch(1)
    }

    private val activeTransfer = AtomicReference<ActiveTransfer?>(null)
    private val detachReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action != UsbManager.ACTION_USB_DEVICE_DETACHED) return
            @Suppress("DEPRECATION")
            val detached = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE) ?: return
            detachedInstances.add(detached.deviceId)
            if (writingInstance.get() == detached.deviceId) cancelCurrentWrite()
            Thread {
                usbLock.withLock {
                    for ((key, device) in activeDevices.entries) {
                        if (device.usbDevice.deviceName == detached.deviceName && activeDevices.remove(key, device)) {
                            clearCachedFiles(key)
                            runCatching { device.close() }
                        }
                    }
                }
            }.start()
        }
    }

    init {
        val filter = IntentFilter(UsbManager.ACTION_USB_DEVICE_DETACHED)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(detachReceiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(detachReceiver, filter)
        }
    }

    fun dispose() {
        runCatching { context.unregisterReceiver(detachReceiver) }
        cancelCurrentWrite()
        Thread { closeAll() }.start()
    }

    fun cancelCurrentWrite() {
        writeCancelled.set(true)
        val transfer = activeTransfer.get() ?: return
        Thread {
            // Let normal-sized chunks finish without tearing down the connection.
            Thread.sleep(350)
            if (!activeTransfer.compareAndSet(transfer, null)) return@Thread
            try {
                runCatching { transfer.device.close() }
                activeDevices.remove(transfer.key, transfer.device)
            } finally {
                transfer.closed.countDown()
            }
        }.start()
    }

    // Called under usbLock. Cancel closes only an active data transfer. FAT
    // allocation, directory changes and flushes finish before handling Stop.
    private fun <T> transfer(parsed: ParsedUsbUri, writing: Boolean = false, block: () -> T): T {
        val key = deviceKey(parsed.vendorId, parsed.productId, parsed.instance)
        val device = getOrInitDevice(parsed.vendorId, parsed.productId, parsed.instance)
        val transfer = ActiveTransfer(key, device)
        activeTransfer.set(transfer)
        try {
            if (writing) checkNotCancelled()
            return block()
        } finally {
            if (!activeTransfer.compareAndSet(transfer, null)) {
                transfer.closed.await()
                clearCachedFiles(key)
            }
        }
    }

    private fun checkNotCancelled() {
        if (writeCancelled.get()) throw InterruptedException("USB 同步已取消")
    }

    private fun deviceKey(vid: Int, pid: Int, instance: Int?): String = "$vid:$pid:${instance ?: -1}"

    fun listDevices(): List<Map<String, Any?>> {
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val devices = UsbMassStorageDevice.getMassStorageDevices(context)
        return devices.map { dev ->
            val raw = dev.usbDevice
            mapOf(
                "instance" to raw.deviceId,
                "vendorId" to raw.vendorId,
                "productId" to raw.productId,
                "productName" to (raw.productName ?: "USB 存储设备"),
                "manufacturerName" to (raw.manufacturerName ?: ""),
                "hasPermission" to usbManager.hasPermission(raw)
            )
        }
    }

    fun requestPermission(vendorId: Int, productId: Int, instance: Int?, onResult: (Boolean) -> Unit) {
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val target = UsbMassStorageDevice.getMassStorageDevices(context)
            .firstOrNull { it.usbDevice.vendorId == vendorId && it.usbDevice.productId == productId &&
                (instance == null || it.usbDevice.deviceId == instance) }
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
                @Suppress("DEPRECATION")
                val responseDevice = intent.getParcelableExtra<UsbDevice>(UsbManager.EXTRA_DEVICE)
                if (responseDevice == null || responseDevice.deviceId != raw.deviceId) return
                finish(granted && usbManager.hasPermission(raw))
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
        val pi = PendingIntent.getBroadcast(context, raw.deviceId, permIntent, flags)
        try {
            usbManager.requestPermission(raw, pi)
        } catch (_: Exception) {
            finish(false)
        }
    }

    private fun getOrInitDevice(vendorId: Int, productId: Int, instance: Int?): UsbMassStorageDevice {
        check(instance == null || !detachedInstances.contains(instance)) { "USB 设备已断开，请重新打开随身听" }
        val key = deviceKey(vendorId, productId, instance)
        val usbManager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        val cached = activeDevices[key]
        if (cached != null) return cached
        val dev = UsbMassStorageDevice.getMassStorageDevices(context)
            .firstOrNull { it.usbDevice.vendorId == vendorId && it.usbDevice.productId == productId &&
                (instance == null || it.usbDevice.deviceId == instance) }
            ?: throw IllegalStateException("未找到 USB 设备 ($vendorId:$productId)，请检查连接")

        if (!usbManager.hasPermission(dev.usbDevice)) {
            throw IllegalStateException("缺少 USB 设备访问权限")
        }
        clearCachedFiles(key)
        dev.init()
        activeDevices[key] = dev
        return dev
    }

    private fun invalidateDevice(vendorId: Int, productId: Int, instance: Int?) {
        val key = deviceKey(vendorId, productId, instance)
        clearCachedFiles(key)
        val cached = activeDevices.remove(key)
        try {
            cached?.close()
        } catch (_: Exception) {
        }
    }

    private fun isNonRetryableUsbError(e: Exception): Boolean {
        if (e is InterruptedException || e is SecurityException || writeCancelled.get()) return true
        val msg = e.message ?: ""
        return msg.contains("缺少 USB 设备访问权限") || msg.contains("未找到 USB 设备") || msg.contains("设备已断开")
    }

    private fun <T> withUsbRetry(vendorId: Int, productId: Int, instance: Int?, block: () -> T): T {
        usbLock.withLock {
            var lastError: Exception? = null
            for (attempt in 0 until 3) {
                try {
                    return block()
                } catch (e: Exception) {
                    lastError = e
                    if (isNonRetryableUsbError(e) || writerLock.isLocked) {
                        throw e
                    }
                    invalidateDevice(vendorId, productId, instance)
                    if (attempt == 2) throw e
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

    fun openPartitions(vendorId: Int, productId: Int, instance: Int?): List<Map<String, Any?>> {
        val parsedKey = deviceKey(vendorId, productId, instance)
        return withUsbRetry(vendorId, productId, instance) {
            if (instance != null) detachedInstances.remove(instance)
            val dev = getOrInitDevice(vendorId, productId, instance)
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
        val instance: Int?,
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
        require(parts.size in 3..4) { "无效的 USB URI 权限段: $authority" }
        val vid = parts[0].toInt()
        val pid = parts[1].toInt()
        val instance = if (parts.size == 4) parts[2].toInt().takeIf { it >= 0 } else null
        val partIdx = parts.last().toInt()
        val segments = pathPart.split('/').filter { it.isNotEmpty() }
        require(segments.none { it == "." || it == ".." || it.contains('\\') })
        return ParsedUsbUri(vid, pid, instance, partIdx, segments)
    }

    private fun resolveDirectory(parsed: ParsedUsbUri, createMissing: Boolean = false): UsbFile {
        val cacheKey = directoryCacheKey(parsed)
        if (!createMissing) {
            cachedDirectories[cacheKey]?.let { return it }
        }
        val dev = getOrInitDevice(parsed.vendorId, parsed.productId, parsed.instance)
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
        if (!createMissing) cachedDirectories[cacheKey] = current
        return current
    }

    private fun directoryCacheKey(parsed: ParsedUsbUri): String =
        "${deviceKey(parsed.vendorId, parsed.productId, parsed.instance)}:${parsed.partitionIndex}/${parsed.segments.joinToString("/")}"

    private fun cachedFileKey(parsed: ParsedUsbUri, name: String): String =
        "${deviceKey(parsed.vendorId, parsed.productId, parsed.instance)}:${parsed.partitionIndex}/${parsed.segments.joinToString("/")}/$name"

    private fun clearCachedFiles(deviceKey: String) {
        val prefix = "$deviceKey:"
        val iterator = cachedFiles.keys.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().startsWith(prefix)) iterator.remove()
        }
        val directoryIterator = cachedDirectories.keys.iterator()
        while (directoryIterator.hasNext()) {
            if (directoryIterator.next().startsWith(prefix)) directoryIterator.remove()
        }
        val listingIterator = cachedDirectoryEntries.keys.iterator()
        while (listingIterator.hasNext()) {
            if (listingIterator.next().startsWith(prefix)) listingIterator.remove()
        }
    }

    private fun clearCachedFile(parsed: ParsedUsbUri, name: String) {
        cachedFiles.remove(cachedFileKey(parsed, name))
        cachedDirectoryEntries.remove(directoryCacheKey(parsed))
    }

    private fun invalidateDirectoryListing(parsed: ParsedUsbUri) {
        cachedDirectoryEntries.remove(directoryCacheKey(parsed))
    }

    private fun directoryEntries(parsed: ParsedUsbUri, refresh: Boolean = false): List<UsbFile> {
        val key = directoryCacheKey(parsed)
        if (refresh) cachedDirectoryEntries.remove(key)
        cachedDirectoryEntries[key]?.let { return it }
        val entries = resolveDirectory(parsed).listFiles().toList()
        cachedDirectoryEntries[key] = entries
        return entries
    }

    private fun findFile(parsed: ParsedUsbUri, name: String): UsbFile? {
        cachedFiles[cachedFileKey(parsed, name)]?.let { return it }
        val file = directoryEntries(parsed).firstOrNull { !it.isDirectory && it.name == name }
            ?: return null
        cachedFiles[cachedFileKey(parsed, name)] = file
        return file
    }

    fun listEntries(uri: String): List<Map<String, Any>> {
        val parsed = parseUri(uri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            transfer(parsed) {
                directoryEntries(parsed).map {
                    mapOf("name" to it.name, "directory" to it.isDirectory,
                        "size" to if (it.isDirectory) 0L else it.length)
                }
            }
        }
    }

    fun readRange(uri: String, name: String, offset: Long, count: Int): ByteArray? {
        val parsed = parseUri(uri)
        require(offset >= 0 && count in 0..1048576) { "无效的 USB 文件读取范围" }
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            transfer(parsed) {
                val file = findFile(parsed, name) ?: return@transfer null
                val length = minOf(count.toLong(), (file.length - offset).coerceAtLeast(0)).toInt()
                val buffer = ByteBuffer.allocate(length)
                if (length != 0) file.read(offset, buffer)
                buffer.array()
            }
        }
    }

    fun renameFile(uri: String, name: String, destination: String): Boolean {
        val parsed = parseUri(uri)
        return usbLock.withLock {
            val files = directoryEntries(parsed)
            if (files.any { it.name.equals(destination, ignoreCase = true) }) return@withLock false
            val file = files.firstOrNull { !it.isDirectory && it.name == name } ?: return@withLock false
            cachedFiles.remove(cachedFileKey(parsed, name))
            cachedFiles.remove(cachedFileKey(parsed, destination))
            file.name = destination
            invalidateDirectoryListing(parsed)
            cachedFiles[cachedFileKey(parsed, destination)] = file
            true
        }
    }

    fun freeSpace(uri: String): Long {
        val parsed = parseUri(uri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            getOrInitDevice(parsed.vendorId, parsed.productId, parsed.instance)
                .partitions[parsed.partitionIndex].fileSystem.freeSpace
        }
    }

    fun inspectDirectory(usbUri: String): Map<String, Any> {
        val parsed = parseUri(usbUri)
        val audioExts = setOf("mp3", "flac", "m4a", "aac", "ogg", "opus", "wav")
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val dirs = ArrayList<String>()
            var audioCount = 0
            var hasManifest = false
            for (f in directoryEntries(parsed)) {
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
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            directoryEntries(parsed)
                .filter { it.isDirectory && !it.name.startsWith(".") }
                .map { it.name }
                .sortedBy { it.lowercase() }
        }
    }

    fun createDirectory(usbUri: String, name: String): String {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val dir = resolveDirectory(parsed)
            val existing = directoryEntries(parsed).firstOrNull { it.isDirectory && it.name == name }
            if (existing == null) {
                dir.createDirectory(name)
            }
            invalidateDirectoryListing(parsed)
            val base = usbUri.trimEnd('/')
            "$base/$name"
        }
    }

    fun listFiles(usbUri: String): Map<String, Long> {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val map = HashMap<String, Long>()
            for (f in directoryEntries(parsed)) {
                if (!f.isDirectory && !f.name.startsWith(".")) {
                    map[f.name] = f.length
                }
            }
            map
        }
    }

    fun statFile(usbUri: String, fileName: String): Map<String, Any> {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val target = findFile(parsed, fileName)
            if (target != null) {
                mapOf("exists" to true, "size" to target.length)
            } else {
                mapOf("exists" to false, "size" to 0L)
            }
        }
    }

    fun readText(usbUri: String, fileName: String): String? {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val target = findFile(parsed, fileName)
            if (target == null) {
                null
            } else {
                UsbFileInputStream(target).use { input ->
                    input.bufferedReader(Charsets.UTF_8).readText()
                }
            }
        }
    }

    fun writeFile(
        usbUri: String, fileName: String, localPath: String, replace: Boolean,
        onBytesWritten: ((Long) -> Unit)? = null,
        expectedSize: Long? = null,
        expectedSha256: String? = null
    ): Boolean =
        writerLock.withLock {
            val parsed = parseUri(usbUri)
            val key = deviceKey(parsed.vendorId, parsed.productId, parsed.instance)
            var file: UsbFile? = null
            var device: UsbMassStorageDevice? = null
            val expectedHash = expectedSha256?.trim()?.lowercase()?.takeUnless { it.isEmpty() }
            val digest = expectedHash?.let { MessageDigest.getInstance("SHA-256") }
            writingInstance.set(parsed.instance ?: -1)
            try {
                RandomAccessFile(localPath, "r").use { input ->
                    val length = input.length()
                    val chunkSize = usbLock.withLock {
                        checkNotCancelled()
                        val dev = getOrInitDevice(parsed.vendorId, parsed.productId, parsed.instance)
                        device = dev
                        val directory = resolveDirectory(parsed)
                        val existing = directoryEntries(parsed)
                            .firstOrNull { it.name.equals(fileName, ignoreCase = true) }
                        if (existing != null) {
                            check(replace && !existing.isDirectory) { "目标文件已存在：$fileName" }
                            cachedFiles.remove(cachedFileKey(parsed, existing.name))
                            existing.delete()
                        }
                        file = directory.createFile(fileName)
                        // Growing a FAT file for each chunk repeatedly updates the FAT.
                        file!!.length = length
                        val cluster = dev.partitions[parsed.partitionIndex].fileSystem.chunkSize.coerceAtLeast(1)
                        cluster * maxOf(1, 256 * 1024 / cluster)
                    }
                    val bytes = ByteArray(chunkSize)
                    val buffer = ByteBuffer.wrap(bytes)
                    var offset = 0L
                    while (offset < length) {
                        checkNotCancelled()
                        val count = minOf(bytes.size.toLong(), length - offset).toInt()
                        input.readFully(bytes, 0, count)
                        digest?.update(bytes, 0, count)
                        buffer.clear()
                        buffer.limit(count)
                        usbLock.withLock {
                            check(activeDevices[key] === device) { "USB 连接已变化，请重试" }
                            transfer(parsed, writing = true) { file!!.write(offset, buffer) }
                        }
                        offset += count
                        onBytesWritten?.invoke(offset)
                    }
                    usbLock.withLock {
                        checkNotCancelled()
                        check(activeDevices[key] === device) { "USB 连接已变化，请重试" }
                        file!!.close()
                        val actualHash = digest?.digest()?.joinToString("") { "%02x".format(it) }
                        if ((expectedSize != null && offset != expectedSize) ||
                            (expectedHash != null && !actualHash.equals(expectedHash, ignoreCase = true))) {
                            cachedFiles.remove(cachedFileKey(parsed, fileName))
                            runCatching { file!!.delete() }
                            invalidateDirectoryListing(parsed)
                            throw IllegalStateException("写入校验失败：$fileName")
                        }
                        cachedFiles[cachedFileKey(parsed, fileName)] = file!!
                        invalidateDirectoryListing(parsed)
                    }
                }
                true
            } catch (error: Exception) {
                usbLock.withLock {
                    if (device != null && activeDevices[key] === device) {
                        cachedFiles.remove(cachedFileKey(parsed, fileName))
                        runCatching { file?.delete() }
                        invalidateDirectoryListing(parsed)
                    }
                }
                throw error
            } finally {
                writingInstance.set(-1)
            }
        }

    fun beginWrites() {
        writeCancelled.set(false)
    }

    fun isAttached(uri: String): Boolean {
        val parsed = parseUri(uri)
        val manager = context.getSystemService(Context.USB_SERVICE) as UsbManager
        return manager.deviceList.values.any {
            it.vendorId == parsed.vendorId && it.productId == parsed.productId &&
                (parsed.instance == null ||
                    (it.deviceId == parsed.instance && !detachedInstances.contains(it.deviceId)))
        }
    }

    fun deleteFile(usbUri: String, fileName: String): Boolean {
        val parsed = parseUri(usbUri)
        return withUsbRetry(parsed.vendorId, parsed.productId, parsed.instance) {
            val target = findFile(parsed, fileName)
            if (target == null) {
                false
            } else {
                cachedFiles.remove(cachedFileKey(parsed, fileName))
                target.delete()
                invalidateDirectoryListing(parsed)
                true
            }
        }
    }

    fun closeVolume(uri: String, keepUri: String?) {
        val current = parseUri(uri)
        val currentKey = deviceKey(current.vendorId, current.productId, current.instance)
        if (keepUri?.startsWith("usb://") == true) {
            val keep = parseUri(keepUri)
            if (currentKey == deviceKey(keep.vendorId, keep.productId, keep.instance)) return
        }
        usbLock.withLock { invalidateDevice(current.vendorId, current.productId, current.instance) }
    }

    fun closeAll() {
        usbLock.withLock {
            cachedFiles.clear()
            cachedDirectories.clear()
            cachedDirectoryEntries.clear()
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
