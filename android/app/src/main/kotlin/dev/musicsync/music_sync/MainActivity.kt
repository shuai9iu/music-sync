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
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "dev.musicsync.music_sync/storage"
        private const val REQ_MANAGE_STORAGE = 4101
        private const val REQ_LEGACY_PERM = 4102
        private const val REQ_SAF_TREE = 4103
    }

    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingSafResult: MethodChannel.Result? = null
    private val usbOtgHelper by lazy { UsbOtgStorageHelper(this) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasStoragePermission" -> {
                        result.success(hasStoragePermission())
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
                        usbOtgHelper.requestPermission(vid, pid) { granted ->
                            runOnUiThread { result.success(granted) }
                        }
                    }
                    "openUsbOtgPartitions" -> {
                        val vid = call.argument<Int>("vendorId") ?: 0
                        val pid = call.argument<Int>("productId") ?: 0
                        Thread {
                            try {
                                val parts = usbOtgHelper.openPartitions(vid, pid)
                                runOnUiThread { result.success(parts) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_open_err", e.message, null) }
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
                                val ok = usbOtgHelper.writeFile(uri, name, localPath)
                                runOnUiThread { result.success(ok) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("usb_write_err", e.message, null) }
                            }
                        }.start()
                    }
                    "usbCancelWrite" -> {
                        usbOtgHelper.cancelCurrentWrite()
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
                                    DocumentsContract.getTreeDocumentId(treeUri)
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
                        Thread {
                            try {
                                val treeUri = Uri.parse(tree)
                                val parentId = DocumentsContract.getTreeDocumentId(treeUri)
                                val parentUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, parentId)
                                val existing = findChildDocument(treeUri, name)
                                val targetUri = if (existing != null) {
                                    existing.first
                                } else {
                                    DocumentsContract.createDocument(contentResolver, parentUri, mimeType, name)
                                        ?: throw IllegalStateException("Failed to create SAF document: $name")
                                }
                                contentResolver.openOutputStream(targetUri, "wt")?.use { out ->
                                    FileInputStream(File(localPath)).use { input ->
                                        input.copyTo(out)
                                    }
                                    out.flush()
                                } ?: throw IllegalStateException("Failed to open SAF output stream")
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
                                val existing = findChildDocument(Uri.parse(tree), name)
                                val ok = if (existing != null) {
                                    DocumentsContract.deleteDocument(contentResolver, existing.first)
                                } else {
                                    false
                                }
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
                                    DocumentsContract.getTreeDocumentId(treeUri)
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

    private fun findChildDocument(treeUri: Uri, displayName: String): Pair<Uri, Long>? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            DocumentsContract.getTreeDocumentId(treeUri)
        )
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE
        )
        contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val docId = cursor.getString(0)
                val name = cursor.getString(1)
                val size = if (cursor.isNull(2)) 0L else cursor.getLong(2)
                if (name == displayName) {
                    val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                    return Pair(docUri, size)
                }
            }
        }
        return null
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
        usbOtgHelper.closeAll()
        super.onDestroy()
    }
}
