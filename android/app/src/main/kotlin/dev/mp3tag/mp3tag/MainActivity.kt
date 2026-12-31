package dev.mp3tag.mp3tag

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.ArrayDeque

/**
 * 平台通道 `mp3tag/storage`：SAF（Storage Access Framework）支持。
 *
 * 标签引擎只处理普通本地文件：选目录后由 Dart 端调用 scanTree 列出音频文件，
 * 编辑前 copyToCache 把文档拷入应用缓存，写回后通过 writeBack 覆盖原文档。
 */
class MainActivity : FlutterActivity() {
    private var pendingFolderResult: MethodChannel.Result? = null
    private var pendingImageResult: MethodChannel.Result? = null
    private var pendingDocsResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "mp3tag/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickFolder" -> pickFolder(result)
                    "pickImage" -> pickImage(result)
                    "pickDocuments" -> pickDocuments(result)
                    "scanTree" -> scanTree(call.arguments as? String, result)
                    "copyToCache" -> copyToCache(
                        call.argument<String>("uri"),
                        call.argument<String>("name"),
                        result
                    )
                    "writeBack" -> writeBack(
                        call.argument<String>("uri"),
                        call.argument<String>("path"),
                        result
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun pickFolder(result: MethodChannel.Result) {
        if (pendingFolderResult != null) {
            result.error("busy", "已有进行中的目录选择", null)
            return
        }
        pendingFolderResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                )
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PICK_FOLDER)
        } catch (e: Exception) {
            pendingFolderResult = null
            result.error("pick_failed", e.message, null)
        }
    }

    private fun pickImage(result: MethodChannel.Result) {
        if (pendingImageResult != null) {
            result.error("busy", "已有进行中的图片选择", null)
            return
        }
        pendingImageResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PICK_IMAGE)
        } catch (e: Exception) {
            pendingImageResult = null
            result.error("pick_failed", e.message, null)
        }
    }

    private fun pickDocuments(result: MethodChannel.Result) {
        if (pendingDocsResult != null) {
            result.error("busy", "已有进行中的文件选择", null)
            return
        }
        pendingDocsResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "audio/*"
                putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                )
            }
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQUEST_PICK_DOCS)
        } catch (e: Exception) {
            pendingDocsResult = null
            result.error("pick_failed", e.message, null)
        }
    }

    private fun onPickDocumentsResult(resultCode: Int, data: Intent?): List<Map<String, String>>? {
        if (resultCode != Activity.RESULT_OK || data == null) return null
        val uris = ArrayList<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { uris.add(it) }
            }
        } else {
            data.data?.let { uris.add(it) }
        }
        if (uris.isEmpty()) return null
        val out = ArrayList<Map<String, String>>()
        for (uri in uris) {
            try {
                val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                contentResolver.takePersistableUriPermission(uri, flags)
            } catch (_: Exception) {
            }
            var name = uri.lastPathSegment ?: "audio"
            var size = 0L
            try {
                contentResolver.query(
                    uri,
                    arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                    null, null, null
                )?.use { c ->
                    if (c.moveToFirst()) {
                        val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (ni >= 0 && !c.isNull(ni)) name = c.getString(ni) ?: name
                        val si = c.getColumnIndex(OpenableColumns.SIZE)
                        if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                    }
                }
            } catch (_: Exception) {
            }
            out.add(
                mapOf(
                    "uri" to uri.toString(),
                    "name" to name,
                    "size" to size.toString(),
                    "relPath" to ""
                )
            )
        }
        return out
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQUEST_PICK_FOLDER -> {
                val result = pendingFolderResult ?: return
                pendingFolderResult = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                try {
                    val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    contentResolver.takePersistableUriPermission(uri, flags)
                } catch (_: Exception) {
                }
                result.success(uri.toString())
            }
            REQUEST_PICK_DOCS -> {
                val result = pendingDocsResult ?: return
                pendingDocsResult = null
                result.success(onPickDocumentsResult(resultCode, data))
            }
            REQUEST_PICK_IMAGE -> {
                val result = pendingImageResult ?: return
                pendingImageResult = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return
                }
                try {
                    val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    if (bytes == null) {
                        result.error("read_failed", "无法读取图片", null)
                    } else {
                        result.success(bytes)
                    }
                } catch (e: Exception) {
                    result.error("read_failed", e.message, null)
                }
            }
        }
    }

    private fun scanTree(treeUriString: String?, result: MethodChannel.Result) {
        if (treeUriString == null) {
            result.error("bad_args", "缺少 uri", null)
            return
        }
        Thread {
            try {
                val treeUri = Uri.parse(treeUriString)
                val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
                val out = ArrayList<Map<String, String>>()
                val queue = ArrayDeque<Pair<String, String>>()
                queue.add(Pair(rootDocId, ""))
                val projection = arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE
                )
                while (queue.isNotEmpty()) {
                    val (docId, relPath) = queue.removeFirst()
                    val childrenUri =
                        DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
                    contentResolver.query(childrenUri, projection, null, null, null)?.use { cursor ->
                        while (cursor.moveToNext()) {
                            val childId = cursor.getString(0)
                            val name = cursor.getString(1) ?: continue
                            val mime = cursor.getString(2) ?: ""
                            if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                                val childRel = if (relPath.isEmpty()) name else "$relPath/$name"
                                queue.add(Pair(childId, childRel))
                            } else if (isAudioName(name)) {
                                val docUri =
                                    DocumentsContract.buildDocumentUriUsingTree(treeUri, childId)
                                out.add(
                                    mapOf(
                                        "uri" to docUri.toString(),
                                        "name" to name,
                                        "relPath" to relPath
                                    )
                                )
                            }
                        }
                    }
                }
                runOnUiThread { result.success(out) }
            } catch (e: Exception) {
                runOnUiThread { result.error("scan_failed", e.message, null) }
            }
        }.start()
    }

    private fun copyToCache(uriString: String?, name: String?, result: MethodChannel.Result) {
        if (uriString == null || name == null) {
            result.error("bad_args", "缺少参数", null)
            return
        }
        Thread {
            try {
                val uri = Uri.parse(uriString)
                val safeName = name.replace('/', '_').replace('\\', '_')
                val dir = File(cacheDir, "tag_edit/${uriString.hashCode()}")
                dir.mkdirs()
                val target = File(dir, safeName)
                contentResolver.openInputStream(uri).use { input ->
                    if (input == null) throw IllegalStateException("无法打开输入流")
                    FileOutputStream(target).use { output -> input.copyTo(output) }
                }
                runOnUiThread { result.success(target.absolutePath) }
            } catch (e: Exception) {
                runOnUiThread { result.error("copy_failed", e.message, null) }
            }
        }.start()
    }

    private fun writeBack(uriString: String?, path: String?, result: MethodChannel.Result) {
        if (uriString == null || path == null) {
            result.error("bad_args", "缺少参数", null)
            return
        }
        Thread {
            try {
                val uri = Uri.parse(uriString)
                val source = File(path)
                if (!source.exists()) throw IllegalStateException("本地缓存文件不存在")
                val stream = try {
                    contentResolver.openOutputStream(uri, "wt")
                } catch (_: Exception) {
                    null
                } ?: contentResolver.openOutputStream(uri, "w")
                if (stream == null) throw IllegalStateException("无法打开输出流")
                stream.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                }
                source.delete()
                runOnUiThread { result.success(null) }
            } catch (e: Exception) {
                runOnUiThread { result.error("write_failed", e.message, null) }
            }
        }.start()
    }

    companion object {
        private const val REQUEST_PICK_FOLDER = 0x7001
        private const val REQUEST_PICK_IMAGE = 0x7002
        private const val REQUEST_PICK_DOCS = 0x7003
        private val AUDIO_EXTS = setOf("mp3", "mp4", "m4a", "flac", "ape", "wav", "aac")

        private fun isAudioName(name: String): Boolean {
            val dot = name.lastIndexOf('.')
            if (dot <= 0) return false
            return AUDIO_EXTS.contains(name.substring(dot + 1).lowercase())
        }
    }
}
