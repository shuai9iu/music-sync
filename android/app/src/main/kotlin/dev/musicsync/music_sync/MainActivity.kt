package dev.musicsync.music_sync

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.Settings
import android.window.BackEvent
import androidx.annotation.RequiresApi
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.nio.charset.Charset
import java.security.MessageDigest
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "dev.musicsync.music_sync/storage"
        private const val REQ_MANAGE_STORAGE = 4101
        private const val REQ_LEGACY_PERM = 4102
        private const val REQ_SAF_TREE = 4103
        private const val SAF_LISTING_TTL_MS = 1500L
    }

    // Keep only counts for the most recent interaction. No coordinates or
    // identifying data leave the activity.
    private var backResult = "none"
    private var progressCount = 0
    private var peakProgress = 0f
    private var forwardedStart = false
    private var delayedStart = false

    private fun resetBack(result: String) {
        backResult = result
        progressCount = 0
        peakProgress = 0f
        forwardedStart = false
        delayedStart = false
    }

    @RequiresApi(34)
    override fun startBackGesture(backEvent: BackEvent) {
        resetBack("started")
        // Flutter treats a zero origin at progress 0 as a hardware button
        // and drops all later progress. Wait for a usable system sample.
        delayedStart = backEvent.progress == 0f &&
            (backEvent.touchX.isNaN() || backEvent.touchY.isNaN() ||
                (backEvent.touchX == 0f && backEvent.touchY == 0f))
        if (!delayedStart) {
            super.startBackGesture(backEvent)
            forwardedStart = true
        }
    }

    @RequiresApi(34)
    override fun updateBackGestureProgress(backEvent: BackEvent) {
        if (backResult != "started") resetBack("started")
        progressCount++
        peakProgress = maxOf(peakProgress, backEvent.progress)
        if (!forwardedStart) {
            if (backEvent.progress <= 0f) return
            delayedStart = true
            super.startBackGesture(backEvent)
            forwardedStart = true
        }
        super.updateBackGestureProgress(backEvent)
    }

    @RequiresApi(34)
    override fun commitBackGesture() {
        if (backResult != "started") resetBack("commit")
        backResult = "commit"
        // With no start, Flutter falls back to normal route pop.
        super.commitBackGesture()
    }

    @RequiresApi(34)
    override fun cancelBackGesture() {
        backResult = "cancel"
        super.cancelBackGesture()
    }

    @Suppress("OVERRIDE_DEPRECATION", "DEPRECATION")
    override fun onBackPressed() {
        resetBack("button")
        super.onBackPressed()
    }

    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingSafResult: MethodChannel.Result? = null

    // Repeated stat/read calls used to re-query the whole SAF directory, which
    // is O(N) per file. Keep a short-lived per-directory listing so a sync
    // operation does not become O(N^2), and refresh it on every mutation.
    private class SafListing(val timestamp: Long, val children: Map<String, Triple<Uri, Long, Long>>)
    private val safListings = java.util.concurrent.ConcurrentHashMap<String, SafListing>()
    private val usbOtgHelper by lazy { UsbOtgStorageHelper(this) }
    private val safWriteCancelled = AtomicBoolean(false)
    private val audits = java.util.concurrent.ConcurrentHashMap<Long, AtomicBoolean>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val storageChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        storageChannel.setMethodCallHandler { call, result ->
                val writeId = if (call.method == "usbWriteFile" || call.method == "safWriteFile")
                    call.argument<Number>("writeId")?.toLong() else null
                val reportBytes: ((Long) -> Unit)? = writeId?.let { id ->
                    var lastReport = 0L
                    val report: (Long) -> Unit = { bytes ->
                        val now = android.os.SystemClock.elapsedRealtime()
                        if (now - lastReport >= 200) {
                            lastReport = now
                            runOnUiThread { storageChannel.invokeMethod("deviceWriteProgress", listOf(id, bytes)) }
                        }
                    }
                    report
                }
                when (call.method) {
                    "backGestureStatus" -> result.success(mapOf(
                        "sdk" to Build.VERSION.SDK_INT,
                        "result" to backResult,
                        "updates" to progressCount,
                        "peak" to (peakProgress * 100).toInt(),
                        "delayed" to delayedStart,
                    ))
                    "auditAudio" -> {
                        val id = call.argument<Number>("id")!!.toLong()
                        val path = call.argument<String>("path").orEmpty()
                        val cancel = AtomicBoolean(false)
                        audits[id] = cancel
                        Thread {
                            val outcome = try {
                                AudioAudit.check(File(path), cancel)
                            } catch (_: Exception) {
                                null // An unsupported codec is not proof of corruption.
                            } finally {
                                audits.remove(id)
                            }
                            runOnUiThread { result.success(outcome) }
                        }.start()
                    }
                    "cancelAudioAudit" -> {
                        val id = call.argument<Number>("id")!!.toLong()
                        audits[id]?.set(true)
                        result.success(true)
                    }
                    "openSafLocation" -> {
                        val treeUri = Uri.parse(call.argument<String>("treeUri").orEmpty())
                        try {
                            val documentUri = DocumentsContract.buildDocumentUriUsingTree(
                                treeUri,
                                folderDocumentId(treeUri)
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(documentUri, DocumentsContract.Document.MIME_TYPE_DIR)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "hasStoragePermission" -> {
                        result.success(hasStoragePermission())
                    }
                    "getDefaultDownloadDirectory" -> {
                        @Suppress("DEPRECATION")
                        val downloads = Environment.getExternalStoragePublicDirectory(
                            Environment.DIRECTORY_DOWNLOADS
                        )
                        val target = File(downloads, "music-sync")
                        try {
                            target.mkdirs()
                        } catch (_: Exception) {
                            // Returning the canonical path still lets the user grant
                            // storage permission and create it on the next download.
                        }
                        result.success(target.absolutePath)
                    }
                    "listUsbOtgDevices" -> {
                        try {
                            result.success(usbOtgHelper.listDevices())
                        } catch (_: Exception) {
                            result.success(emptyList<Map<String, Any?>>())
                        }
                    }
                    "requestUsbOtgPermission" -> {
                        val vid = call.argument<Int>("vendorId") ?: 0
                        val pid = call.argument<Int>("productId") ?: 0
                        usbOtgHelper.requestPermission(vid, pid, call.argument<Int>("instance")) { granted ->
                            runOnUiThread { result.success(granted) }
                        }
                    }
                    "openUsbOtgPartitions" -> {
                        usbOtgHelper.beginWrites()
                        val vid = call.argument<Int>("vendorId") ?: 0
                        val pid = call.argument<Int>("productId") ?: 0
                        Thread {
                            try {
                                val parts = usbOtgHelper.openPartitions(vid, pid, call.argument<Int>("instance"))
                                runOnUiThread { result.success(parts) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_open_err", e.message, null) }
                            }
                        }.start()
                    }
                    "decodeLegacyManifest" -> {
                        val bytes = call.argument<ByteArray>("bytes") ?: byteArrayOf()
                        try {
                            result.success(Charset.forName("GB18030").newDecoder()
                                .decode(java.nio.ByteBuffer.wrap(bytes)).toString())
                        } catch (_: Exception) {
                            result.success(null)
                        }
                    }
                    "deviceList", "deviceReadRange", "deviceRename", "deviceFreeSpace", "deviceStat", "deviceConnected", "deviceBeginWrites", "deviceCreateFolder", "deviceCacheSafFile", "deviceHashSafFile", "closeUsbDevices", "closeUsbVolume" -> {
                        val folder = call.argument<String>("folder").orEmpty()
                        val name = call.argument<String>("name").orEmpty()
                        val destination = call.argument<String>("destination").orEmpty()
                        val isUsb = folder.startsWith("usb://")
                        Thread {
                            try {
                                val value: Any? = when (call.method) {
                                    "closeUsbDevices" -> usbOtgHelper.closeAll().let { true }
                                    "closeUsbVolume" -> usbOtgHelper.closeVolume(folder, call.argument<String>("keep")).let { true }
                                    "deviceBeginWrites" -> {
                                        if (isUsb) usbOtgHelper.beginWrites() else safWriteCancelled.set(false)
                                        true
                                    }
                                    "deviceConnected" -> if (isUsb) usbOtgHelper.isAttached(folder) else {
                                        val tree = Uri.parse(folder)
                                        val uri = DocumentsContract.buildDocumentUriUsingTree(tree, folderDocumentId(tree))
                                        contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                                            null, null, null)?.use { it.moveToFirst() } ?: false
                                    }
                                    "deviceStat" -> {
                                        require(validFileName(name))
                                        val details = call.argument<Boolean>("details") == true
                                        if (isUsb) {
                                            val stat = usbOtgHelper.statFile(folder, name)
                                            if (stat["exists"] != true) null else if (details) stat else stat["size"]
                                        } else findChildDocument(Uri.parse(folder), name)?.let {
                                            if (details) mapOf("size" to it.second, "modifiedMs" to it.third) else it.second
                                        }
                                    }
                                    "deviceList" -> if (isUsb) usbOtgHelper.listEntries(folder) else listSafEntries(Uri.parse(folder))
                                    "deviceFreeSpace" -> if (isUsb) usbOtgHelper.freeSpace(folder) else safFreeSpace(Uri.parse(folder))
                                    "deviceCreateFolder" -> {
                                        require(validFileName(name))
                                        if (isUsb) usbOtgHelper.createDirectory(folder, name) else {
                                            val tree = Uri.parse(folder)
                                            val parent = DocumentsContract.buildDocumentUriUsingTree(tree, folderDocumentId(tree))
                                            DocumentsContract.createDocument(contentResolver, parent,
                                                DocumentsContract.Document.MIME_TYPE_DIR, name)?.toString()
                                        }
                                    }
                                    "deviceHashSafFile" -> {
                                        require(validFileName(name) && !isUsb)
                                        val file = findChildDocument(Uri.parse(folder), name)
                                        val cancellable = call.argument<Boolean>("cancellable") == true
                                        file?.let { (uri, _) ->
                                            val hash = MessageDigest.getInstance("SHA-256")
                                            contentResolver.openInputStream(uri)?.use { input ->
                                                val bytes = ByteArray(256 * 1024)
                                                while (true) {
                                                    if (cancellable && safWriteCancelled.get()) {
                                                        throw InterruptedException("读取已停止")
                                                    }
                                                    val count = input.read(bytes)
                                                    if (count < 0) break
                                                    hash.update(bytes, 0, count)
                                                }
                                                hash.digest().joinToString("") { "%02x".format(it) }
                                            }
                                        }
                                    }
                                    "deviceCacheSafFile" -> {
                                        require(validFileName(name) && !isUsb)
                                        val document = findChildDocument(Uri.parse(folder), name)
                                            ?: throw IllegalStateException("设备文件已移除")
                                        val cache = File.createTempFile("device-playback-", ".audio", cacheDir)
                                        try {
                                            val cancellable = call.argument<Boolean>("cancellable") == true
                                            contentResolver.openInputStream(document.first)?.use { input ->
                                                cache.outputStream().use { output ->
                                                    val bytes = ByteArray(256 * 1024)
                                                    while (true) {
                                                        if (cancellable && safWriteCancelled.get()) {
                                                            throw InterruptedException("读取已停止")
                                                        }
                                                        val count = input.read(bytes)
                                                        if (count < 0) break
                                                        output.write(bytes, 0, count)
                                                    }
                                                }
                                            } ?: throw IllegalStateException("无法读取设备文件")
                                            cache.absolutePath
                                        } catch (e: Exception) {
                                            cache.delete()
                                            throw e
                                        }
                                    }
                                    "deviceRename" -> {
                                        require(validFileName(name) && validFileName(destination))
                                        if (isUsb) usbOtgHelper.renameFile(folder, name, destination)
                                        else {
                                            val tree = Uri.parse(folder)
                                            val source = findChildDocument(tree, name)
                                            val renamed = source != null &&
                                                findChildDocument(tree, destination) == null &&
                                                DocumentsContract.renameDocument(contentResolver, source.first, destination) != null
                                            invalidateSafListing(tree)
                                            renamed
                                        }
                                    }
                                    else -> {
                                        require(validFileName(name))
                                        val offset = call.argument<Number>("offset")?.toLong() ?: 0L
                                        val count = call.argument<Int>("count") ?: 0
                                        require(offset >= 0 && count in 0..1048576)
                                        if (isUsb) usbOtgHelper.readRange(folder, name, offset, count)
                                        else readSafRange(Uri.parse(folder), name, offset, count)
                                    }
                                }
                                runOnUiThread { result.success(value) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("device_io", e.message, null) }
                            }
                        }.start()
                    }
                    "usbInspectDirectory" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        Thread {
                            try {
                                val info = usbOtgHelper.inspectDirectory(uri)
                                runOnUiThread { result.success(info) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_ls_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbListDirectories" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        Thread {
                            try {
                                val dirs = usbOtgHelper.listDirectories(uri)
                                runOnUiThread { result.success(dirs) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_ls_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbCreateDirectory" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        val name = call.argument<String>("name") ?: ""
                        Thread {
                            try {
                                val created = usbOtgHelper.createDirectory(uri, name)
                                runOnUiThread { result.success(created) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_mkdir_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbListFiles" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        Thread {
                            try {
                                val files = usbOtgHelper.listFiles(uri)
                                runOnUiThread { result.success(files) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_files_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbStat" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                val stat = usbOtgHelper.statFile(uri, name)
                                runOnUiThread { result.success(stat) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_stat_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbReadText" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                val txt = usbOtgHelper.readText(uri, name)
                                runOnUiThread { result.success(txt) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_read_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbWriteFile" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        val localPath = call.argument<String>("localPath") ?: ""
                        Thread {
                            try {
                                require(validFileName(name))
                                val ok = usbOtgHelper.writeFile(
                                    uri,
                                    name,
                                    localPath,
                                    call.argument<Boolean>("replace") ?: true,
                                    reportBytes,
                                    call.argument<Number>("expectedSize")?.toLong(),
                                    call.argument<String>("expectedSha256")
                                )
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_write_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbCancelWrite" -> {
                        usbOtgHelper.cancelCurrentWrite()
                        safWriteCancelled.set(true)
                        result.success(true)
                    }
                    "usbDelete" -> {
                        val uri = call.argument<String>("usbUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                val ok = usbOtgHelper.deleteFile(uri, name)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_del_err", e.message, null) }
                            }
                        }.start()
                    }
                    "openUrl" -> {
                        val url = call.argument<String>("url") ?: ""
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "getDeviceAbi" -> {
                        result.success(currentAbi())
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            val file = File(path).canonicalFile
                            val allowedRoots = listOf(filesDir.canonicalFile, cacheDir.canonicalFile)
                            if (!file.exists() ||
                                !file.name.lowercase().endsWith(".apk") ||
                                !allowedRoots.any { file.startsWith(it) }) {
                                result.success(false)
                                return@setMethodCallHandler
                            }
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "openFile" -> {
                        val path = call.argument<String>("path") ?: ""
                        val mime = call.argument<String>("mimeType") ?: "audio/*"
                        try {
                            val file = File(path)
                            val uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            val chooser = Intent.createChooser(intent, "选择打开方式").apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(chooser)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "requestStoragePermission" -> {
                        requestStoragePermission(result)
                    }
                    "listExternalVolumes" -> {
                        val list = ArrayList<Map<String, Any?>>()
                        try {
                            val sm = getSystemService(Context.STORAGE_SERVICE) as StorageManager
                            for (vol in sm.storageVolumes) {
                                if (vol.isPrimary) continue
                                val state = vol.state
                                if (state != Environment.MEDIA_MOUNTED && state != Environment.MEDIA_MOUNTED_READ_ONLY) {
                                    continue
                                }
                                val uuid = vol.uuid ?: continue
                                val dirPath = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                                    vol.directory?.absolutePath
                                } else {
                                    "/storage/$uuid"
                                }
                                val canWrite = dirPath != null && hasStoragePermission() && File(dirPath).canWrite()
                                list.add(
                                    mapOf(
                                        "uuid" to uuid,
                                        "description" to vol.getDescription(this),
                                        "path" to dirPath,
                                        "isRemovable" to vol.isRemovable,
                                        "canWriteDirectly" to canWrite
                                    )
                                )
                            }
                        } catch (_: Exception) {
                        }
                        result.success(list)
                    }
                    "pickSafDirectory" -> {
                        val volumeUuid = call.argument<String>("volumeUuid")
                        val preferDocsUi = call.argument<Boolean>("preferDocumentsUi") ?: true
                        pendingSafResult?.error("cancelled", "Replaced by new request", null)
                        pendingSafResult = result

                        var intent: Intent? = null
                        if (!volumeUuid.isNullOrEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                            try {
                                val sm = getSystemService(Context.STORAGE_SERVICE) as StorageManager
                                val targetVol = sm.storageVolumes.firstOrNull { it.uuid == volumeUuid }
                                if (targetVol != null) {
                                    intent = targetVol.createOpenDocumentTreeIntent()
                                }
                            } catch (_: Exception) {
                            }
                        }
                        if (intent == null) {
                            intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        }
                        intent.apply {
                            addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION
                            )
                            putExtra("android.content.extra.SHOW_ADVANCED", true)
                            putExtra("android.provider.extra.SHOW_ADVANCED", true)
                            if (preferDocsUi) {
                                val docsPkg = findDocumentsUiPackage(this)
                                if (docsPkg != null) {
                                    setPackage(docsPkg)
                                }
                            }
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_SAF_TREE)
                        } catch (_: Exception) {
                            // Fallback without explicit package if OEM blocked DocumentsUI
                            intent.setPackage(null)
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, REQ_SAF_TREE)
                        }
                    }
                    "safStat" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                val info = findChildDocument(Uri.parse(tree), name)
                                if (info == null) invalidateSafListing(Uri.parse(tree))
                                runOnUiThread {
                                    if (info != null) {
                                        result.success(mapOf("exists" to true, "size" to info.second))
                                    } else {
                                        result.success(mapOf("exists" to false, "size" to 0L))
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("saf_stat_err", e.message, null) }
                            }
                        }.start()
                    }
                    "safListFiles" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        Thread {
                            try {
                                val treeUri = Uri.parse(tree)
                                val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
                                    treeUri,
                                    folderDocumentId(treeUri)
                                )
                                val map = HashMap<String, Long>()
                                contentResolver.query(
                                    childrenUri,
                                    arrayOf(
                                        DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                                        DocumentsContract.Document.COLUMN_SIZE
                                    ),
                                    null,
                                    null,
                                    null
                                )?.use { cursor ->
                                    val nameIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                                    val sizeIdx = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                                    while (cursor.moveToNext()) {
                                        if (nameIdx >= 0) {
                                            val displayName = cursor.getString(nameIdx)
                                            val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) cursor.getLong(sizeIdx) else 0L
                                            if (displayName != null) {
                                                map[displayName] = size
                                            }
                                        }
                                    }
                                }
                                runOnUiThread { result.success(map) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("saf_list_err", e.message, null) }
                            }
                        }.start()
                    }
                    "safReadText" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                val info = findChildDocument(Uri.parse(tree), name)
                                if (info == null) {
                                    invalidateSafListing(Uri.parse(tree))
                                    runOnUiThread { result.success(null) }
                                    return@Thread
                                }
                                val text = contentResolver.openInputStream(info.first)?.use {
                                    it.bufferedReader(Charsets.UTF_8).readText()
                                }
                                runOnUiThread { result.success(text) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("saf_read_err", e.message, null) }
                            }
                        }.start()
                    }
                    "safWriteFile" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        val localPath = call.argument<String>("localPath") ?: ""
                        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
                        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
                        val expectedSha256 = call.argument<String>("expectedSha256")
                            ?.trim()
                            ?.lowercase()
                            ?.takeUnless { it.isEmpty() }
                        Thread {
                            try {
                                val treeUri = Uri.parse(tree)
                                val parentId = folderDocumentId(treeUri)
                                val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentId)
                                require(validFileName(name))
                                // A write must never trust a cached listing.
                                invalidateSafListing(treeUri)
                                val existing = findChildDocument(treeUri, name)
                                check(existing == null || call.argument<Boolean>("replace") != false) { "目标文件已存在：$name" }
                                if (safWriteCancelled.get()) throw InterruptedException("写入已取消")
                                val targetUri = existing?.first
                                    ?: DocumentsContract.createDocument(contentResolver, parentUri, mimeType, name)
                                    ?: throw IllegalStateException("无法创建文件：$name")
                                try {
                                    val digest = expectedSha256?.let {
                                        MessageDigest.getInstance("SHA-256")
                                    }
                                    var written = 0L
                                    contentResolver.openOutputStream(targetUri, "wt")?.use { out ->
                                        FileInputStream(File(localPath)).use { input ->
                                            val buffer = ByteArray(256 * 1024)
                                            while (true) {
                                                if (safWriteCancelled.get()) throw InterruptedException("写入已取消")
                                                val size = input.read(buffer)
                                                if (size < 0) break
                                                out.write(buffer, 0, size)
                                                digest?.update(buffer, 0, size)
                                                written += size
                                                reportBytes?.invoke(written)
                                            }
                                        }
                                        out.flush()
                                    } ?: throw IllegalStateException("无法打开文件：$name")
                                    if (expectedSize != null && written != expectedSize) {
                                        throw IllegalStateException("写入大小校验失败：$name")
                                    }
                                    if (digest != null) {
                                        val actual = digest.digest().joinToString("") { "%02x".format(it) }
                                        if (!actual.equals(expectedSha256, ignoreCase = true)) {
                                            throw IllegalStateException("写入内容校验失败：$name")
                                        }
                                    }
                                } catch (error: Exception) {
                                    if (existing == null) runCatching { DocumentsContract.deleteDocument(contentResolver, targetUri) }
                                    invalidateSafListing(treeUri)
                                    throw error
                                }
                                invalidateSafListing(treeUri)
                                runOnUiThread { result.success(true) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("saf_write_err", e.message, null) }
                            }
                        }.start()
                    }
                    "safDelete" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        val name = call.argument<String>("fileName") ?: ""
                        Thread {
                            try {
                                invalidateSafListing(Uri.parse(tree))
                                val existing = findChildDocument(Uri.parse(tree), name)
                                val ok = if (existing != null) {
                                    DocumentsContract.deleteDocument(contentResolver, existing.first)
                                } else {
                                    false
                                }
                                invalidateSafListing(Uri.parse(tree))
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("saf_del_err", e.message, null) }
                            }
                        }.start()
                    }
                    "safDisplayName" -> {
                        val tree = call.argument<String>("treeUri") ?: ""
                        Thread {
                            try {
                                val treeUri = Uri.parse(tree)
                                val docUri = DocumentsContract.buildDocumentUriUsingTree(
                                    treeUri,
                                    folderDocumentId(treeUri)
                                )
                                var name: String? = null
                                contentResolver.query(
                                    docUri,
                                    arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME),
                                    null,
                                    null,
                                    null
                                )?.use { c ->
                                    if (c.moveToFirst()) name = c.getString(0)
                                }
                                runOnUiThread { result.success(name) }
                            } catch (_: Exception) {
                                runOnUiThread { result.success(null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasStoragePermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    private fun requestStoragePermission(result: MethodChannel.Result) {
        if (hasStoragePermission()) {
            result.success(true)
            return
        }
        pendingPermResult?.success(false)
        pendingPermResult = result
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                    data = Uri.parse("package:$packageName")
                }
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQ_MANAGE_STORAGE)
            } catch (_: Exception) {
                val intent = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                @Suppress("DEPRECATION")
                startActivityForResult(intent, REQ_MANAGE_STORAGE)
            }
        } else {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(
                    Manifest.permission.READ_EXTERNAL_STORAGE,
                    Manifest.permission.WRITE_EXTERNAL_STORAGE
                ),
                REQ_LEGACY_PERM
            )
        }
    }

    private fun findDocumentsUiPackage(intent: Intent): String? {
        val candidates = listOf(
            "com.google.android.documentsui",
            "com.android.documentsui"
        )
        val resolved = packageManager.queryIntentActivities(intent, 0)
            .mapNotNull { it.activityInfo?.packageName }
        for (c in candidates) {
            if (resolved.contains(c)) return c
        }
        return null
    }

    private fun currentAbi(): String {
        val nativeDir = applicationInfo.nativeLibraryDir?.lowercase().orEmpty()
        return when {
            nativeDir.contains("arm64") -> "arm64-v8a"
            nativeDir.contains("x86_64") -> "x86_64"
            nativeDir.contains("/arm") -> "armeabi-v7a"
            nativeDir.contains("/x86") -> "x86"
            else -> Build.SUPPORTED_ABIS?.firstOrNull() ?: ""
        }
    }

    private fun validFileName(name: String): Boolean =
        name.isNotEmpty() && name != "." && name != ".." && !name.contains('/') && !name.contains('\\')

    private fun folderDocumentId(uri: Uri): String = try {
        DocumentsContract.getDocumentId(uri)
    } catch (_: IllegalArgumentException) {
        DocumentsContract.getTreeDocumentId(uri)
    }

    private fun safFreeSpace(folder: Uri): Long? {
        val authority = folder.authority ?: return null
        val volume = folderDocumentId(folder).substringBefore(':')
        return runCatching {
            contentResolver.query(DocumentsContract.buildRootsUri(authority),
                arrayOf(DocumentsContract.Root.COLUMN_ROOT_ID, DocumentsContract.Root.COLUMN_AVAILABLE_BYTES),
                null, null, null)?.use { cursor ->
                while (cursor.moveToNext()) {
                    if (cursor.getString(0) == volume && !cursor.isNull(1)) return@use cursor.getLong(1)
                }
                null
            }
        }.getOrNull()
    }

    private fun safListingKey(treeUri: Uri): String = treeUri.toString() + "|" + folderDocumentId(treeUri)

    private fun invalidateSafListing(treeUri: Uri) {
        safListings.remove(safListingKey(treeUri))
    }

    private fun querySafChildren(treeUri: Uri): Map<String, Triple<Uri, Long, Long>> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, folderDocumentId(treeUri))
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED
        )
        return contentResolver.query(children, projection, null, null, null)?.use { cursor ->
            val map = LinkedHashMap<String, Triple<Uri, Long, Long>>()
            while (cursor.moveToNext()) {
                val id = cursor.getString(0)
                val name = cursor.getString(1) ?: continue
                val size = if (cursor.isNull(2)) 0L else cursor.getLong(2)
                map[name] = Triple(DocumentsContract.buildDocumentUriUsingTree(treeUri, id), size, if (cursor.isNull(3)) 0L else cursor.getLong(3))
            }
            map
        } ?: throw IllegalStateException("无法读取授权目录")
    }

    private fun listSafEntries(folder: Uri): List<Map<String, Any>> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(folder, folderDocumentId(folder))
        val columns = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
            DocumentsContract.Document.COLUMN_LAST_MODIFIED
        )
        return contentResolver.query(children, columns, null, null, null)?.use { cursor ->
            buildList {
                while (cursor.moveToNext()) {
                    val id = cursor.getString(0)
                    val name = cursor.getString(1)
                    val directory = cursor.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR
                    if (validFileName(name)) add(mapOf(
                        "name" to name, "directory" to directory,
                        "size" to if (cursor.isNull(3)) 0L else cursor.getLong(3),
                        "modifiedMs" to if (cursor.isNull(4)) 0L else cursor.getLong(4),
                        "location" to DocumentsContract.buildDocumentUriUsingTree(folder, id).toString()
                    ))
                }
            }
        } ?: throw IllegalStateException("无法读取授权目录")
    }

    private fun readSafRange(folder: Uri, name: String, offset: Long, count: Int): ByteArray? {
        val doc = findChildDocument(folder, name) ?: return null
        val descriptor = contentResolver.openFileDescriptor(doc.first, "r") ?: return null
        return android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { input ->
            if (offset != 0L) {
                input.channel.position(offset)
            }
            val buffer = ByteArray(count)
            var read = 0
            while (read < count) {
                val length = input.read(buffer, read, count - read)
                if (length <= 0) break
                read += length
            }
            buffer.copyOf(read)
        }
    }

    private fun findChildDocument(treeUri: Uri, displayName: String): Triple<Uri, Long, Long>? {
        val key = safListingKey(treeUri)
        val now = android.os.SystemClock.elapsedRealtime()
        val cached = safListings[key]
        if (cached != null && now - cached.timestamp <= SAF_LISTING_TTL_MS) {
            return cached.children[displayName]
        }
        val children = querySafChildren(treeUri)
        safListings[key] = SafListing(now, children)
        return children[displayName]
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_LEGACY_PERM) {
            pendingPermResult?.success(hasStoragePermission())
            pendingPermResult = null
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQ_MANAGE_STORAGE) {
            pendingPermResult?.success(hasStoragePermission())
            pendingPermResult = null
        } else if (requestCode == REQ_SAF_TREE) {
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri != null) {
                try {
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(uri, flags)
                } catch (_: Exception) {
                }
                pendingSafResult?.success(uri.toString())
            } else {
                pendingSafResult?.success(null)
            }
            pendingSafResult = null
        }
    }

    override fun onDestroy() {
        usbOtgHelper.dispose()
        super.onDestroy()
    }
}
