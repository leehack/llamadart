package dev.llamadart.studio

import android.content.Context
import android.os.Build
import android.os.Process
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest

internal class TensorNpuHost(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "llamadart_studio/tensor_npu")

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "probe" -> result.success(probe())
                "readNotices" -> try {
                    result.success(listOf("LICENSE", "THIRD_PARTY_NOTICE.txt").map { name ->
                        context.assets.open("llamadart_notices/google_tensor/$name")
                            .bufferedReader().use { it.readText() }
                    })
                } catch (_: IOException) {
                    result.error("tensor_notices_unavailable", "Tensor dispatch notices are unavailable.", null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun close() = channel.setMethodCallHandler(null)

    private fun probe(): Map<String, String> = probe(
        sdkInt = Build.VERSION.SDK_INT,
        socModel = { Build.SOC_MODEL },
        is64Bit = Process.is64Bit(),
        architecture = System.getProperty("os.arch"),
        nativeLibraryDir = { context.applicationInfo.nativeLibraryDir },
        loadLibrary = System::loadLibrary,
    )

    companion object {
        private const val DISPATCH_SHA256 = "c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b"

        internal fun probe(
            sdkInt: Int,
            socModel: () -> String,
            is64Bit: Boolean,
            architecture: String?,
            nativeLibraryDir: () -> String,
            loadLibrary: (String) -> Unit,
        ): Map<String, String> {
            fun unavailable(reason: String) = mapOf("reason" to reason)

            if (sdkInt < 37 || !socModel().trim().equals("Tensor G6", ignoreCase = true)) {
                return unavailable("NPU requires Google Tensor G6 on Android API 37 or newer.")
            }
            if (!is64Bit || architecture !in setOf("aarch64", "arm64")) {
                return unavailable("NPU requires the Studio arm64 build.")
            }

            val directory = try {
                File(nativeLibraryDir()).canonicalFile
            } catch (_: IOException) {
                return unavailable("Studio could not resolve its installed native library directory.")
            }
            val dispatch = File(directory, "libLiteRtDispatch_GoogleTensor.so")
            if (!directory.isDirectory || !directory.canRead() || !dispatch.isFile || !dispatch.canRead()) {
                return unavailable("Install a Studio APK with the extracted Google Tensor dispatch library.")
            }
            val verified = try {
                dispatch.canonicalFile == dispatch && dispatch.length() == 594_728L &&
                    MessageDigest.getInstance("SHA-256").digest(dispatch.readBytes())
                        .joinToString("") { "%02x".format(it) } == DISPATCH_SHA256
            } catch (_: IOException) {
                false
            }
            if (!verified) return unavailable("Google Tensor dispatch 2.4.1 failed verification. Reinstall Studio.")

            try {
                loadLibrary("edgetpu_util")
                loadLibrary("edgetpu_litert")
            } catch (_: UnsatisfiedLinkError) {
                return unavailable("Studio cannot load the system Edge TPU libraries. Check Android firmware support.")
            }
            return mapOf("dispatchDirectory" to directory.path)
        }
    }
}
