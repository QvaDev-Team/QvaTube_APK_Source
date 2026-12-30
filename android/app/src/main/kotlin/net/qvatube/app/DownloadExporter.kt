package net.qvatube.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.Locale

internal class DownloadExporter(
    private val activity: Activity,
    private val progress: (Map<String, Any>) -> Unit
) {
    private data class Request(
        val paths: List<String>,
        val verify: Boolean,
        val result: MethodChannel.Result
    )

    private var pending: Request? = null

    @Suppress("DEPRECATION")
    fun chooseFolder(paths: List<String>, verify: Boolean, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("in_progress", "Ya hay una exportación en curso.", null)
            return
        }
        if (paths.isEmpty()) {
            result.error("bad_args", "Selecciona al menos un archivo.", null)
            return
        }
        pending = Request(paths, verify, result)
        try {
            activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQUEST_CODE)
        } catch (_: Exception) {
            pending = null
            result.error("picker", "No se pudo abrir el selector de carpetas.", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val request = pending ?: return true
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            pending = null
            request.result.success(null)
            return true
        }
        Thread({
            val copied = runCatching {
                val destination = DocumentsContract.buildDocumentUriUsingTree(
                    tree, DocumentsContract.getTreeDocumentId(tree)
                )
                val roots = (listOf(activity.filesDir) + activity.getExternalFilesDirs(null))
                    .filterNotNull().flatMap { root ->
                        listOf(File(root, "tdlib/archivos"), File(root, "qvashare"))
                    }.map { it.canonicalFile }
                val sources = request.paths.map { path ->
                    runCatching {
                        val file = File(path).canonicalFile
                        check(file.isFile && roots.any { file.path.startsWith(it.path + File.separator) })
                        file
                    }.getOrNull()
                }
                // Al mover se lee de nuevo cada copia para verificarla antes
                // de permitir que Flutter retire el original.
                val total = sources.sumOf { it?.length() ?: 0L } * (if (request.verify) 2 else 1)
                var processed = 0L
                var lastTick = -100L
                sources.mapIndexed { index, source ->
                    var lastPhase = ""
                    runCatching {
                        copy(checkNotNull(source), destination, request.verify) { bytes, verifying ->
                            processed += bytes
                            val phase = if (verifying) "verify" else "copy"
                            val now = android.os.SystemClock.elapsedRealtime()
                            if (phase != lastPhase || now - lastTick >= 100 || processed == total) {
                                lastPhase = phase
                                lastTick = now
                                val event = mapOf(
                                    "done" to processed, "total" to total, "phase" to phase,
                                    "index" to index + 1, "count" to sources.size
                                )
                                activity.runOnUiThread { progress(event) }
                            }
                        }
                    }.isSuccess
                }
            }
            activity.runOnUiThread {
                pending = null
                copied.fold(request.result::success) {
                    request.result.error("export", "No se pudo abrir la carpeta elegida.", null)
                }
            }
        }, "qvatube-export").start()
        return true
    }

    private fun copy(source: File, folder: Uri, verify: Boolean, advance: (Int, Boolean) -> Unit) {
        val resolver = activity.contentResolver
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
            source.extension.lowercase(Locale.ROOT)
        ) ?: "application/octet-stream"
        val target = checkNotNull(DocumentsContract.createDocument(resolver, folder, mime, source.name))
        try {
            val digest = MessageDigest.getInstance("SHA-256")
            val length = source.length()
            check(length > 0)
            val buffer = ByteArray(BUFFER_SIZE)
            var written = 0L
            source.inputStream().use { input ->
                checkNotNull(resolver.openOutputStream(target, "w")).use { output ->
                    val content = if (verify) DigestInputStream(input, digest) else input
                    advance(0, false)
                    while (true) {
                        val size = content.read(buffer)
                        if (size == -1) break
                        output.write(buffer, 0, size)
                        written += size
                        advance(size, false)
                    }
                }
            }
            check(written == length && source.length() == length)
            if (verify) {
                val expected = digest.digest()
                checkNotNull(resolver.openInputStream(target)).use { input ->
                    advance(0, true)
                    while (true) {
                        val size = input.read(buffer)
                        if (size == -1) break
                        digest.update(buffer, 0, size)
                        advance(size, true)
                    }
                }
                check(expected.contentEquals(digest.digest()))
            }
        } catch (failure: Exception) {
            runCatching { DocumentsContract.deleteDocument(resolver, target) }
            throw failure
        }
    }

    private companion object {
        const val REQUEST_CODE = 4330
        const val BUFFER_SIZE = 256 * 1024
    }
}
