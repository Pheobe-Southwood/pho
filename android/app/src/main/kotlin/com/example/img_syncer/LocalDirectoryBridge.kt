package com.fregie.pho

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.CancellationException
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * 系统原生目录选择与目录写入桥接。
 *
 * 只处理用户通过系统选择器授权的目录，不申请全文件访问权限。
 * 这里不使用任何第三方存储服务的名称；目录由系统选择器提供。
 */
class LocalDirectoryBridge(
    private val activity: Activity,
    private val channel: MethodChannel,
) {
    companion object {
        private const val REQUEST_PICK_DIRECTORY = 0x5048
        private const val BUFFER_SIZE = 1024 * 1024
        private const val MAX_FILE_NAME = 180
        private const val EXTERNAL_STORAGE_AUTHORITY =
            "com.android.externalstorage.documents"
    }

    private val resolver: ContentResolver = activity.contentResolver
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val cancelRequested = AtomicBoolean(false)
    private val directoryCache = mutableMapOf<String, Uri>()
    private var pendingPick: MethodChannel.Result? = null
    private var lastProgressAt = 0L
    private var disposed = false

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "pickDirectory" -> pickDirectory(result)
            "validateDirectory" -> validateDirectory(call, result)
            "canManageMedia" -> result.success(canManageMedia())
            "supportsManageMedia" ->
                result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
            "requestManageMedia" -> requestManageMedia(result)
            "moveFile" -> moveFile(call, result)
            "deleteFile" -> deleteFile(call, result)
            "cancelMove" -> {
                cancelRequested.set(true)
                result.success(null)
            }
            "releaseDirectory" -> releaseDirectory(call, result)
            else -> return false
        }
        return true
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_DIRECTORY) {
            return false
        }
        val result = pendingPick
        pendingPick = null
        if (result == null) {
            return true
        }
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            result.error("cancelled", "目录选择已取消", null)
            return true
        }
        val uri = data.data!!
        try {
            resolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
            if (!hasWritePermission(uri)) {
                result.error("permission_denied", "没有获得该目录的写入权限", null)
                return true
            }
            val name = queryDisplayName(rootDocumentUri(uri)) ?: "本地目录"
            result.success(
                mapOf(
                    "uri" to uri.toString(),
                    "name" to name,
                    "isLocalStorage" to isLocalStorage(uri),
                ),
            )
        } catch (e: Exception) {
            result.error("permission_denied", e.message ?: "无法保存目录授权", null)
        }
        return true
    }

    fun dispose() {
        disposed = true
        cancelRequested.set(true)
        executor.shutdownNow()
        pendingPick?.error("cancelled", "界面已关闭", null)
        pendingPick = null
    }

    private fun pickDirectory(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("busy", "目录选择器已打开", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                intent.putExtra(
                    DocumentsContract.EXTRA_INITIAL_URI,
                    DocumentsContract.buildRootUri(EXTERNAL_STORAGE_AUTHORITY, "primary"),
                )
            } catch (_: Exception) {
                // 某些设备没有该系统存储根，交给系统选择器使用默认位置。
            }
        }
        try {
            activity.startActivityForResult(intent, REQUEST_PICK_DIRECTORY)
        } catch (e: Exception) {
            pendingPick = null
            result.error("unavailable", e.message ?: "无法打开目录选择器", null)
        }
    }

    /**
     * Android 12+ 的“媒体管理”特殊权限。授予后删除本机照片不再逐个弹系统确认，
     * 这是后台移动能自动删除原图的前提；未授予时只能由用户在系统弹窗中确认。
     */
    private fun canManageMedia(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return false
        }
        return try {
            MediaStore.canManageMedia(activity)
        } catch (_: Throwable) {
            false
        }
    }

    private fun requestManageMedia(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            result.success(false)
            return
        }
        try {
            val intent = Intent(Settings.ACTION_REQUEST_MANAGE_MEDIA).apply {
                data = Uri.parse("package:${activity.packageName}")
            }
            activity.startActivity(intent)
            result.success(true)
        } catch (e: Exception) {
            result.success(false)
        }
    }

    private fun validateDirectory(call: MethodCall, result: MethodChannel.Result) {
        val treeUri = call.argument<String>("uri")
        if (treeUri.isNullOrBlank()) {
            result.error("invalid_argument", "目录为空", null)
            return
        }
        val uri = Uri.parse(treeUri)
        executor.execute {
            try {
                if (!hasWritePermission(uri)) {
                    fail(result, "permission_denied", "目录写入权限已失效，请重新选择")
                    return@execute
                }
                val root = rootDocumentUri(uri)
                val rootName = queryDisplayName(root) ?: "本地目录"
                val testName = "pho_write_test_${System.currentTimeMillis()}"
                val testUri = DocumentsContract.createDocument(
                    resolver,
                    root,
                    "application/octet-stream",
                    testName,
                ) ?: throw IllegalStateException("无法在该目录创建测试文件")
                try {
                    resolver.openOutputStream(testUri, "w")?.use { out ->
                        out.write("pho".toByteArray())
                        out.flush()
                    } ?: throw IllegalStateException("无法写入该目录")
                } finally {
                    safeDelete(testUri)
                }
                ok(
                    result,
                    mapOf(
                        "success" to true,
                        "name" to rootName,
                        "isLocalStorage" to isLocalStorage(uri),
                    ),
                )
            } catch (e: Exception) {
                fail(result, "validate_failed", e.message ?: "目录不可写")
            }
        }
    }

    /// 将源文件写入已授权目录。是否删除源文件由 Dart 层按移动/复制模式决定，
    /// 这里只负责复制数据、校验字节数和返回目标文件名。
    private fun moveFile(call: MethodCall, result: MethodChannel.Result) {
        val treeUriText = call.argument<String>("uri")
        val sourcePath = call.argument<String>("sourcePath")
        val relativePath = call.argument<String>("relativePath")
        val mimeType = call.argument<String>("mimeType") ?: "application/octet-stream"
        val assetId = call.argument<String>("assetId") ?: ""
        val progressOffset = call.argument<Number>("progressOffset")?.toLong() ?: 0L
        val progressTotal = call.argument<Number>("progressTotal")?.toLong() ?: 0L

        if (treeUriText.isNullOrBlank() || sourcePath.isNullOrBlank() || relativePath.isNullOrBlank()) {
            result.error("invalid_argument", "写入参数不完整", null)
            return
        }
        val treeUri = Uri.parse(treeUriText)
        val source = File(sourcePath)
        val segments = normalizeSegments(relativePath)
        if (segments == null || segments.isEmpty()) {
            result.error("invalid_path", "非法的目标路径", null)
            return
        }
        if (!source.isFile || !source.canRead()) {
            result.error("source_unreadable", "源文件不可读", null)
            return
        }

        cancelRequested.set(false)
        lastProgressAt = 0L
        executor.execute {
            try {
                if (!hasWritePermission(treeUri)) {
                    fail(result, "permission_denied", "目录写入权限已失效，请重新选择")
                    return@execute
                }
                val fileName = sanitizeFileName(segments.last())
                val dirSegments = segments.dropLast(1)
                val parent = ensureDirectory(treeUri, dirSegments)
                val moved = createCopyAndRename(
                    treeUri = treeUri,
                    parent = parent,
                    fileName = fileName,
                    source = source,
                    mimeType = mimeType,
                    assetId = assetId,
                    progressOffset = progressOffset,
                    progressTotal = progressTotal,
                )
                ok(
                    result,
                    mapOf(
                        "success" to true,
                        "name" to moved.first,
                        "bytes" to source.length(),
                    ),
                )
            } catch (e: CancellationException) {
                fail(result, "cancelled", "写入已取消")
            } catch (e: Exception) {
                fail(result, "write_failed", e.message ?: "写入目录失败")
            }
        }
    }

    private fun deleteFile(call: MethodCall, result: MethodChannel.Result) {
        val treeUriText = call.argument<String>("uri")
        val relativePath = call.argument<String>("relativePath")
        if (treeUriText.isNullOrBlank() || relativePath.isNullOrBlank()) {
            result.error("invalid_argument", "删除参数不完整", null)
            return
        }
        val treeUri = Uri.parse(treeUriText)
        val segments = normalizeSegments(relativePath)
        if (segments == null || segments.isEmpty()) {
            result.error("invalid_path", "非法的目标路径", null)
            return
        }
        executor.execute {
            try {
                val parent = ensureDirectory(treeUri, segments.dropLast(1), create = false)
                val target = findChild(treeUri, parent, segments.last(), null)
                if (target != null) {
                    safeDelete(target)
                }
                result.success(null)
            } catch (e: Exception) {
                result.error("delete_failed", e.message ?: "清理目标文件失败", null)
            }
        }
    }

    private fun releaseDirectory(call: MethodCall, result: MethodChannel.Result) {
        val text = call.argument<String>("uri")
        if (text.isNullOrBlank()) {
            result.success(null)
            return
        }
        try {
            resolver.releasePersistableUriPermission(
                Uri.parse(text),
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: Exception) {
            // 授权可能已经失效，忽略即可。
        }
        result.success(null)
    }

    private fun createCopyAndRename(
        treeUri: Uri,
        parent: Uri,
        fileName: String,
        source: File,
        mimeType: String,
        assetId: String,
        progressOffset: Long,
        progressTotal: Long,
    ): Pair<String, Uri> {
        val tempName = "pho-part-${UUID.randomUUID()}-$fileName"
        val tempUri = DocumentsContract.createDocument(
            resolver,
            parent,
            mimeType,
            tempName,
        ) ?: throw IllegalStateException("无法创建目标文件")
        try {
            copyToUri(source, tempUri, assetId, progressOffset, progressTotal)
            val renamed = try {
                DocumentsContract.renameDocument(resolver, tempUri, fileName)
            } catch (_: Exception) {
                null
            }
            if (renamed != null) {
                val actualName = queryDisplayName(renamed) ?: fileName
                return Pair(actualName, renamed)
            }
            // provider 不支持 rename 时，删除临时文件并直接写最终文件。
            safeDelete(tempUri)
            val finalUri = DocumentsContract.createDocument(
                resolver,
                parent,
                mimeType,
                fileName,
            ) ?: throw IllegalStateException("无法创建最终文件")
            try {
                copyToUri(source, finalUri, assetId, 0L, progressTotal)
                val actualName = queryDisplayName(finalUri) ?: fileName
                return Pair(actualName, finalUri)
            } catch (e: Exception) {
                safeDelete(finalUri)
                throw e
            }
        } catch (e: Exception) {
            safeDelete(tempUri)
            throw e
        }
    }

    private fun copyToUri(
        source: File,
        target: Uri,
        assetId: String,
        progressOffset: Long,
        progressTotal: Long,
    ) {
        val sourceLength = source.length()
        var copied = 0L
        FileInputStream(source).use { input ->
            val stream: OutputStream = resolver.openOutputStream(target, "w")
                ?: throw IllegalStateException("无法打开目标文件")
            stream.use { output ->
                val buffer = ByteArray(BUFFER_SIZE)
                while (true) {
                    if (cancelRequested.get() || disposed) {
                        throw CancellationException("写入已取消")
                    }
                    val read = input.read(buffer)
                    if (read < 0) break
                    output.write(buffer, 0, read)
                    copied += read
                    reportProgress(
                        assetId,
                        progressOffset + copied,
                        progressTotal.coerceAtLeast(progressOffset + sourceLength),
                    )
                }
                output.flush()
            }
        }
        if (copied != sourceLength) {
            throw IllegalStateException("写入字节数不完整：$copied/$sourceLength")
        }
        val actualSize = querySize(target)
        // 部分目录提供方不返回 COLUMN_SIZE；字节数已经完整校验，0 视为未知。
        if (actualSize > 0 && actualSize != sourceLength) {
            throw IllegalStateException("目标文件大小校验失败：$actualSize/$sourceLength")
        }
    }

    private fun reportProgress(assetId: String, transmitted: Long, total: Long) {
        if (assetId.isEmpty()) return
        val now = System.currentTimeMillis()
        if (transmitted < total && now - lastProgressAt < 100L) return
        lastProgressAt = now
        mainHandler.post {
            if (disposed) return@post
            channel.invokeMethod(
                "moveProgress",
                mapOf(
                    "assetId" to assetId,
                    "transmitted" to transmitted,
                    "total" to total,
                ),
            )
        }
    }

    private fun ensureDirectory(
        treeUri: Uri,
        segments: List<String>,
        create: Boolean = true,
    ): Uri {
        if (segments.isEmpty()) {
            return rootDocumentUri(treeUri)
        }
        val joined = segments.joinToString("/")
        directoryCache["$treeUri|$joined"]?.let { return it }
        var parent = rootDocumentUri(treeUri)
        var current = ""
        for (segment in segments) {
            current = if (current.isEmpty()) segment else "$current/$segment"
            val key = "$treeUri|$current"
            val cached = directoryCache[key]
            if (cached != null) {
                parent = cached
                continue
            }
            val existing = findChild(
                treeUri,
                parent,
                segment,
                Document.MIME_TYPE_DIR,
            )
            if (existing != null) {
                directoryCache[key] = existing
                parent = existing
                continue
            }
            if (!create) {
                throw IllegalStateException("目标目录不存在：$current")
            }
            val created = DocumentsContract.createDocument(
                resolver,
                parent,
                Document.MIME_TYPE_DIR,
                segment,
            ) ?: throw IllegalStateException("无法创建目录：$current")
            directoryCache[key] = created
            parent = created
        }
        return parent
    }

    private fun findChild(
        treeUri: Uri,
        parent: Uri,
        name: String,
        mimeType: String?,
    ): Uri? {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            treeUri,
            DocumentsContract.getDocumentId(parent),
        )
        val projection = arrayOf(
            Document.COLUMN_DOCUMENT_ID,
            Document.COLUMN_DISPLAY_NAME,
            Document.COLUMN_MIME_TYPE,
        )
        resolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
            while (cursor.moveToNext()) {
                val displayName = cursor.getString(1)
                val childMime = cursor.getString(2)
                if (displayName == name && (mimeType == null || childMime == mimeType)) {
                    val docId = cursor.getString(0)
                    return DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                }
            }
        }
        return null
    }

    private fun rootDocumentUri(treeUri: Uri): Uri {
        val docId = DocumentsContract.getTreeDocumentId(treeUri)
        return DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
    }

    private fun hasWritePermission(uri: Uri): Boolean {
        val target = uri.toString().trimEnd('/')
        return resolver.persistedUriPermissions.any {
            it.isWritePermission && it.uri.toString().trimEnd('/') == target
        }
    }

    private fun isLocalStorage(uri: Uri): Boolean {
        return uri.authority == EXTERNAL_STORAGE_AUTHORITY
    }

    private fun queryDisplayName(uri: Uri): String? {
        val projection = arrayOf(Document.COLUMN_DISPLAY_NAME)
        resolver.query(uri, projection, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val index = cursor.getColumnIndex(Document.COLUMN_DISPLAY_NAME)
                if (index >= 0) return cursor.getString(index)
            }
        }
        return null
    }

    private fun querySize(uri: Uri): Long {
        val projection = arrayOf(Document.COLUMN_SIZE)
        resolver.query(uri, projection, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val index = cursor.getColumnIndex(Document.COLUMN_SIZE)
                if (index >= 0 && !cursor.isNull(index)) {
                    return cursor.getLong(index)
                }
            }
        }
        return -1L
    }

    private fun normalizeSegments(path: String): List<String>? {
        val normalized = path.replace('\\', '/')
        if (normalized.startsWith("/")) return null
        val segments = normalized.split('/')
        if (segments.isEmpty()) return null
        for (segment in segments) {
            if (segment.isEmpty() || segment == "." || segment == "..") {
                return null
            }
            if (segment.length > 255) {
                return null
            }
        }
        return segments
    }

    private fun sanitizeFileName(raw: String): String {
        var name = raw.replace('/', '_').replace('\\', '_').trim()
        if (name.isEmpty() || name == "." || name == "..") {
            name = "pho_${System.currentTimeMillis()}"
        }
        if (name.length > MAX_FILE_NAME) {
            val dot = name.lastIndexOf('.')
            if (dot > 0 && name.length - dot <= 16) {
                name = name.substring(0, MAX_FILE_NAME - (name.length - dot)) +
                    name.substring(dot)
            } else {
                name = name.substring(0, MAX_FILE_NAME)
            }
        }
        return name
    }

    private fun safeDelete(uri: Uri) {
        try {
            DocumentsContract.deleteDocument(resolver, uri)
        } catch (_: Exception) {
            // 清理失败不覆盖原始错误。
        }
    }

    private fun ok(result: MethodChannel.Result, value: Any?) {
        mainHandler.post {
            if (!disposed) result.success(value)
        }
    }

    private fun fail(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post {
            if (!disposed) result.error(code, message, null)
        }
    }
}
