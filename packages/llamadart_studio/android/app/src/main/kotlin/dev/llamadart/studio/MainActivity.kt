package dev.llamadart.studio

import android.Manifest
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val clipboardExecutor = Executors.newSingleThreadExecutor()
    private var clipboardChannel: MethodChannel? = null
    private var downloadsChannel: MethodChannel? = null
    private var visible = false
    private var validationNpuHost: ValidationNpuHost? = null
    private var androidNpuHost: AndroidNpuHost? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        StudioAcceptanceRegistration.registerWith(flutterEngine)
        validationNpuHost = ValidationNpuHost(this, flutterEngine)
        androidNpuHost = AndroidNpuHost(this, flutterEngine.dartExecutor.binaryMessenger)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CLIPBOARD_CHANNEL,
        )
        channel.setMethodCallHandler { call, result ->
            if (call.method != "readMedia") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val allowImage = call.argument<Boolean>("allowImage") ?: false
            val allowAudio = call.argument<Boolean>("allowAudio") ?: false
            clipboardExecutor.execute {
                try {
                    val attachment = readClipboardMedia(allowImage, allowAudio)
                    runOnUiThread { result.success(attachment) }
                } catch (error: ClipboardAttachmentTooLargeException) {
                    runOnUiThread {
                        result.error(
                            "attachment_too_large",
                            "Clipboard attachment is larger than 64 MB.",
                            null,
                        )
                    }
                } catch (error: Exception) {
                    runOnUiThread {
                        result.error(
                            "clipboard_read_failed",
                            "Could not read the clipboard attachment.",
                            error.message,
                        )
                    }
                }
            }
        }
        clipboardChannel = channel
        downloadsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "llamadart_studio/model_downloads",
        ).also { downloads ->
            downloads.setMethodCallHandler { call, result ->
                if (call.method != "setActive") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val keepScreenOn = call.argument<Boolean>("keepScreenOn")
                val count = call.argument<Int>("count")
                val percent = call.argument<Int>("percent")
                val hasDownloadingTransfer = call.argument<Boolean>("hasDownloadingTransfer")
                if (keepScreenOn == null || count == null || count < 0 ||
                    hasDownloadingTransfer == null || (count == 0 && hasDownloadingTransfer) ||
                    (percent != null && percent !in 0..100)
                ) {
                    result.error("invalid_argument", "Invalid download activity.", null)
                    return@setMethodCallHandler
                }
                if (keepScreenOn) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                DownloadKeepAliveService.update(this, count, percent, hasDownloadingTransfer, visible)
                if (hasDownloadingTransfer && visible) maybeRequestDownloadNotifications()
                result.success(null)
            }
            DownloadKeepAliveService.onCancel = { downloads.invokeMethod("cancel", null) }
            DownloadKeepAliveService.onTimedOut = { downloads.invokeMethod("timedOut", null) }
        }
    }

    override fun onStart() {
        super.onStart()
        visible = true
        if (DownloadKeepAliveService.startIfDownloading(this)) maybeRequestDownloadNotifications()
    }

    override fun onStop() {
        visible = false
        super.onStop()
    }

    private fun maybeRequestDownloadNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        ) return
        val preferences = getPreferences(MODE_PRIVATE)
        if (preferences.getBoolean(DOWNLOAD_NOTIFICATIONS_REQUESTED, false)) return
        preferences.edit().putBoolean(DOWNLOAD_NOTIFICATIONS_REQUESTED, true).apply()
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    override fun onDestroy() {
        validationNpuHost?.close()
        validationNpuHost = null
        androidNpuHost?.close()
        androidNpuHost = null
        clipboardChannel?.setMethodCallHandler(null)
        clipboardChannel = null
        downloadsChannel?.setMethodCallHandler(null)
        downloadsChannel = null
        DownloadKeepAliveService.onCancel = null
        DownloadKeepAliveService.onTimedOut = null
        DownloadKeepAliveService.update(this, 0, null, hasDownloadingTransfer = false, canStart = false)
        clipboardExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun readClipboardMedia(
        allowImage: Boolean,
        allowAudio: Boolean,
    ): Map<String, Any>? {
        val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        val clip = clipboard.primaryClip ?: return null
        val resolver = contentResolver
        for (index in 0 until clip.itemCount) {
            val uri = clip.getItemAt(index).uri ?: continue
            val kind = mediaKind(resolver.getType(uri), uri) ?: continue
            if ((kind == "image" && !allowImage) || (kind == "audio" && !allowAudio)) {
                continue
            }
            resolver.openInputStream(uri)?.use { stream ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                var total = 0
                while (true) {
                    val count = stream.read(buffer)
                    if (count < 0) break
                    total += count
                    if (total > MAX_CLIPBOARD_BYTES) {
                        throw ClipboardAttachmentTooLargeException()
                    }
                    output.write(buffer, 0, count)
                }
                return mapOf("kind" to kind, "bytes" to output.toByteArray())
            }
        }
        return null
    }

    private fun mediaKind(mimeType: String?, uri: Uri): String? {
        if (mimeType?.startsWith("image/") == true) return "image"
        if (mimeType?.startsWith("audio/") == true) return "audio"

        val path = uri.lastPathSegment?.lowercase() ?: return null
        if (IMAGE_EXTENSIONS.any(path::endsWith)) return "image"
        if (AUDIO_EXTENSIONS.any(path::endsWith)) return "audio"
        return null
    }

    private class ClipboardAttachmentTooLargeException : Exception()

    companion object {
        private const val DOWNLOAD_NOTIFICATIONS_REQUESTED = "download_notifications_requested"
        private const val CLIPBOARD_CHANNEL = "llamadart_chat/clipboard"
        private const val MAX_CLIPBOARD_BYTES = 64 * 1024 * 1024
        private val IMAGE_EXTENSIONS = setOf(
            ".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp",
            ".heic", ".heif", ".tif", ".tiff",
        )
        private val AUDIO_EXTENSIONS = setOf(
            ".mp3", ".m4a", ".aac", ".wav", ".ogg", ".oga",
            ".opus", ".flac",
        )
    }
}
