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

    private fun probe(): Map<String, String> {
        fun unavailable(reason: String) = mapOf("reason" to reason)

        if (Build.VERSION.SDK_INT < 37 || !Build.SOC_MODEL.trim().equals("Tensor G6", ignoreCase = true)) {
            return unavailable("NPU requires Google Tensor G6 on Android API 37 or newer.")
        }
        if (!Process.is64Bit() || System.getProperty("os.arch") !in setOf("aarch64", "arm64")) {
            return unavailable("NPU requires the Studio arm64 build.")
        }

        val directory = try {
            File(context.applicationInfo.nativeLibraryDir).canonicalFile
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
            System.loadLibrary("edgetpu_util")
            System.loadLibrary("edgetpu_litert")
        } catch (_: UnsatisfiedLinkError) {
            return unavailable("Studio cannot load the system Edge TPU libraries. Check Android firmware support.")
        }
        return mapOf("dispatchDirectory" to directory.path)
    }

    companion object {
        private const val DISPATCH_SHA256 = "c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b"
    }
}
