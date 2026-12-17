package com.olyasomar.pixora

import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.subject.SubjectSegmentation
import com.google.mlkit.vision.segmentation.subject.SubjectSegmenterOptions
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/**
 * Hands `.pixora` files opened from other apps ("Open with", share) to
 * Dart over the `pixora/open_file` channel:
 *  - `getInitialFiles` (Dart → native): files that arrived before Dart
 *    was ready, e.g. the one the app was launched with.
 *  - `openFile` (native → Dart): files that arrive while running.
 *
 * Also encodes exports with the system codecs over `pixora/codec`
 * (`encode`: premultiplied RGBA → WebP / JPEG), far faster and lighter
 * than encoding in Dart.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private val pending = mutableListOf<Map<String, Any>>()
    private var dartReady = false
    private var fontFolderResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        preferHighRefreshRate()
    }

    /**
     * Back from another screen (a file picker…), re-send the window
     * insets: if the keyboard closed while that screen was in front,
     * Flutter was never told and the app stayed squeezed above where the
     * keyboard had been.
     */
    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            window.decorView.post {
                window.decorView.requestApplyInsets()
            }
        }
    }

    /**
     * The panel's fastest refresh rate (90 / 120 Hz) at its current
     * resolution: some phones keep apps that don't ask at 60 Hz, which is
     * the jerky "not native" feel people notice in Flutter apps.
     */
    private fun preferHighRefreshRate() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            @Suppress("DEPRECATION")
            val display = (if (Build.VERSION.SDK_INT >= 30) display else windowManager.defaultDisplay)
                ?: return
            val current = display.mode
            val best = display.supportedModes
                .filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }
                .maxByOrNull { it.refreshRate } ?: return
            if (best.modeId != current.modeId) {
                val attrs = window.attributes
                attrs.preferredDisplayModeId = best.modeId
                window.attributes = attrs
            }
        } catch (_: Throwable) {
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pixora/open_file").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialFiles" -> {
                        dartReady = true
                        val out = ArrayList(pending)
                        pending.clear()
                        result.success(out)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pixora/codec")
            .setMethodCallHandler { call, result ->
                if (call.method != "encode") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val rgba = call.argument<ByteArray>("rgba")
                val width = call.argument<Int>("width") ?: 0
                val height = call.argument<Int>("height") ?: 0
                val format = call.argument<String>("format") ?: "webp"
                val quality = call.argument<Int>("quality") ?: 92
                val lossless = call.argument<Boolean>("lossless") ?: false
                if (rgba == null || width <= 0 || height <= 0) {
                    result.error("encode", "bad arguments", null)
                    return@setMethodCallHandler
                }
                Thread {
                    try {
                        val bytes = encode(rgba, width, height, format, quality, lossless)
                        runOnUiThread { result.success(bytes) }
                    } catch (e: Throwable) {
                        runOnUiThread { result.error("encode", e.toString(), null) }
                    }
                }.start()
            }
        // Premium: the phone's Android ID (stable for this app across
        // reinstalls), from which the device code is made.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pixora/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "id" -> result.success(
                        android.provider.Settings.Secure.getString(
                            contentResolver,
                            android.provider.Settings.Secure.ANDROID_ID,
                        ),
                    )
                    "model" -> result.success("${Build.MANUFACTURER} ${Build.MODEL}")
                    // Crash report: why the system ended the last run
                    // (out of memory, a native crash, a freeze…).
                    "lastExit" -> result.success(lastExit())
                    "memory" -> result.success(memoryInfo())
                    else -> result.notImplemented()
                }
            }
        // Select Subject: Google's on-device subject segmentation (ML Kit,
        // from Play services) → a confidence mask, one byte per pixel.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pixora/subject")
            .setMethodCallHandler { call, result ->
                if (call.method != "segment") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val rgba = call.argument<ByteArray>("rgba")
                val width = call.argument<Int>("width") ?: 0
                val height = call.argument<Int>("height") ?: 0
                if (rgba == null || width <= 0 || height <= 0 || rgba.size < width * height * 4) {
                    result.error("segment", "bad arguments", null)
                    return@setMethodCallHandler
                }
                segmentSubject(rgba, width, height, result)
            }
        // Fonts: the system folder picker (Storage Access Framework), so a
        // folder keeps its real name and every font inside is imported.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pixora/fonts")
            .setMethodCallHandler { call, result ->
                if (call.method != "pickFolder") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                fontFolderResult?.error("busy", "replaced", null)
                fontFolderResult = result
                try {
                    startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE), REQ_FONT_FOLDER)
                } catch (e: Throwable) {
                    fontFolderResult = null
                    result.error("unavailable", e.toString(), null)
                }
            }
        handleIntent(intent)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_FONT_FOLDER) return
        val result = fontFolderResult ?: return
        fontFolderResult = null
        val tree = data?.data
        if (resultCode != RESULT_OK || tree == null) {
            result.success(null)
            return
        }
        Thread {
            val out = try {
                readFontTree(tree)
            } catch (e: Throwable) {
                null
            }
            runOnUiThread { result.success(out) }
        }.start()
    }

    /** The folder's name and its .ttf / .otf files (sub-folders too, a
     * few levels deep), with the sub-folder each came from. */
    private fun readFontTree(tree: Uri): Map<String, Any> {
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        var name = rootId.substringAfterLast(':').substringAfterLast('/')
        contentResolver.query(
            DocumentsContract.buildDocumentUriUsingTree(tree, rootId),
            arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null,
        )?.use { c -> if (c.moveToFirst()) c.getString(0)?.let { name = it } }
        val files = ArrayList<Map<String, Any>>()
        var total = 0L
        fun walk(docId: String, sub: String, depth: Int) {
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, docId)
            contentResolver.query(
                children,
                arrayOf(
                    DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                    DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                    DocumentsContract.Document.COLUMN_MIME_TYPE,
                ),
                null, null, null,
            )?.use { c ->
                while (c.moveToNext()) {
                    if (files.size >= 400 || total > 150L * 1024 * 1024) return
                    val id = c.getString(0) ?: continue
                    val n = c.getString(1) ?: continue
                    val mime = c.getString(2) ?: ""
                    if (mime == DocumentsContract.Document.MIME_TYPE_DIR) {
                        if (depth < 3) walk(id, if (sub.isEmpty()) n else "$sub/$n", depth + 1)
                        continue
                    }
                    val ext = n.substringAfterLast('.', "").lowercase()
                    if (ext != "ttf" && ext != "otf") continue
                    val bytes = contentResolver.openInputStream(
                        DocumentsContract.buildDocumentUriUsingTree(tree, id),
                    )?.use { it.readBytes() } ?: continue
                    total += bytes.size
                    files.add(mapOf("name" to n, "bytes" to bytes, "sub" to sub))
                }
            }
        }
        walk(rootId, "", 0)
        return mapOf("folder" to name, "files" to files)
    }

    private fun lastExit(): Map<String, Any?>? {
        if (Build.VERSION.SDK_INT < 30) return null
        return try {
            val am = getSystemService(android.app.ActivityManager::class.java)
            val e = am.getHistoricalProcessExitReasons(packageName, 0, 1).firstOrNull()
                ?: return null
            var trace: String? = null
            // Freezes come with a readable thread dump (native crashes with
            // a binary tombstone, left out).
            if (e.reason == android.app.ApplicationExitInfo.REASON_ANR) {
                try {
                    e.traceInputStream?.use { s ->
                        val buf = ByteArray(24 * 1024)
                        val n = s.read(buf)
                        if (n > 0) trace = String(buf, 0, n)
                    }
                } catch (_: Throwable) {}
            }
            mapOf(
                "reason" to e.reason,
                "status" to e.status,
                "description" to e.description,
                "timestamp" to e.timestamp,
                "pss" to e.pss,
                "rss" to e.rss,
                "importance" to e.importance,
                "trace" to trace,
            )
        } catch (_: Throwable) {
            null
        }
    }

    private fun memoryInfo(): Map<String, Any?> {
        val am = getSystemService(android.app.ActivityManager::class.java)
        val mi = android.app.ActivityManager.MemoryInfo()
        am.getMemoryInfo(mi)
        val rt = Runtime.getRuntime()
        return mapOf(
            "avail" to mi.availMem,
            "total" to mi.totalMem,
            "low" to mi.lowMemory,
            "threshold" to mi.threshold,
            "nativeHeap" to android.os.Debug.getNativeHeapAllocatedSize(),
            "javaHeap" to (rt.totalMemory() - rt.freeMemory()),
            "memoryClass" to am.memoryClass,
            "largeMemoryClass" to am.largeMemoryClass,
            "sdk" to Build.VERSION.SDK_INT,
        )
    }

    private fun segmentSubject(rgba: ByteArray, width: Int, height: Int, result: MethodChannel.Result) {
        val bitmap = try {
            Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also {
                it.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
            }
        } catch (e: Throwable) {
            result.error("segment", e.toString(), null)
            return
        }
        val segmenter = SubjectSegmentation.getClient(
            SubjectSegmenterOptions.Builder().enableForegroundConfidenceMask().build(),
        )
        segmenter.process(InputImage.fromBitmap(bitmap, 0))
            .addOnSuccessListener { r ->
                val mask = r.foregroundConfidenceMask
                if (mask == null) {
                    result.error("segment", "no mask", null)
                } else {
                    mask.rewind()
                    val n = width * height
                    val out = ByteArray(n)
                    for (i in 0 until minOf(n, mask.remaining())) {
                        val v = (mask.get() * 255f + 0.5f).toInt()
                        out[i] = v.coerceIn(0, 255).toByte()
                    }
                    result.success(out)
                }
                bitmap.recycle()
                segmenter.close()
            }
            .addOnFailureListener { e ->
                // Usually the model isn't on the phone yet: ask Play
                // services for it, so the next try works.
                try {
                    ModuleInstall.getClient(this).installModules(
                        ModuleInstallRequest.newBuilder().addApi(segmenter).build(),
                    )
                } catch (_: Throwable) {
                }
                result.error("unavailable", e.toString(), null)
                bitmap.recycle()
            }
    }

    @Suppress("DEPRECATION")
    private fun encode(
        rgba: ByteArray,
        width: Int,
        height: Int,
        format: String,
        quality: Int,
        lossless: Boolean,
    ): ByteArray {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            // ARGB_8888 keeps premultiplied R, G, B, A bytes in memory order.
            bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
            val (compress, q) = when {
                format == "jpg" -> Bitmap.CompressFormat.JPEG to quality
                Build.VERSION.SDK_INT >= 30 ->
                    if (lossless) Bitmap.CompressFormat.WEBP_LOSSLESS to 100
                    else Bitmap.CompressFormat.WEBP_LOSSY to quality
                // Before Android 11, quality 100 means lossless.
                else -> Bitmap.CompressFormat.WEBP to
                    (if (lossless) 100 else quality.coerceAtMost(99))
            }
            val out = ByteArrayOutputStream(width * height / 2)
            if (!bitmap.compress(compress, q, out)) throw IllegalStateException("compress failed")
            return out.toByteArray()
        } finally {
            bitmap.recycle()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    private fun handleIntent(incoming: Intent?) {
        val intent = incoming ?: return
        val uri: Uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            }
            else -> null
        } ?: return
        // Consume the intent so a configuration change doesn't reopen it.
        intent.action = null

        Thread {
            val file = read(uri) ?: return@Thread
            runOnUiThread {
                val ch = channel
                if (dartReady && ch != null) ch.invokeMethod("openFile", file) else pending.add(file)
            }
        }.start()
    }

    private fun read(uri: Uri): Map<String, Any>? = try {
        var name = uri.lastPathSegment ?: "project.pixora"
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val i = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (i >= 0) c.getString(i)?.let { name = it }
            }
        }
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
        if (bytes == null) null else mapOf("name" to name, "bytes" to bytes)
    } catch (e: Exception) {
        null
    }

    companion object {
        private const val REQ_FONT_FOLDER = 4107
    }
}
