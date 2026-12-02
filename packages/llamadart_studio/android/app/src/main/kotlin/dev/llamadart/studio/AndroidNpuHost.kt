package dev.llamadart.studio

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Process
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.UncheckedIOException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.StandardOpenOption.CREATE
import java.nio.file.StandardOpenOption.TRUNCATE_EXISTING
import java.nio.file.StandardOpenOption.WRITE
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.stream.Collectors

internal class AndroidNpuHost(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "llamadart_studio/tensor_npu")
    private val hexagonExecutor = Executors.newSingleThreadExecutor()

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "probe" -> result.success(probe())
                "prepareHexagonAssets" -> hexagonExecutor.execute {
                    try {
                        result.success(prepareHexagonAssets(
                            context.noBackupFilesDir,
                            context.assets.list("hexagon").orEmpty().toList(),
                            context.assets::open,
                        ))
                    } catch (_: IOException) {
                        result.error("hexagon_assets_unavailable", "Studio could not extract Hexagon DSP assets.", null)
                    } catch (_: UncheckedIOException) {
                        result.error("hexagon_assets_unavailable", "Studio could not extract Hexagon DSP assets.", null)
                    }
                }
                "readNotices" -> {
                    val notices = if (call.arguments == "hexagon") {
                        readHexagonNotices(context.assets::open)
                    } else {
                        Kit.entries.singleOrNull { it.vendor == call.arguments }?.let(::readNotices)
                    }
                    if (notices == null) {
                        result.error("npu_notices_unavailable", "NPU dispatch notices are unavailable.", null)
                    } else {
                        result.success(notices)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun close() {
        channel.setMethodCallHandler(null)
        hexagonExecutor.shutdown()
    }

    private fun readNotices(kit: Kit): List<String>? {
        val split = try {
            context.createContextForSplit(kit.split)
        } catch (_: PackageManager.NameNotFoundException) {
            null
        }
        return listOfNotNull(split, context).firstNotNullOfOrNull { source ->
            try {
                listOf("LICENSE", "THIRD_PARTY_NOTICE.txt").map { name ->
                    source.assets.open("${kit.noticeDirectory}/$name")
                        .bufferedReader().use { it.readText() }
                }
            } catch (_: IOException) {
                null
            }
        }
    }

    private fun probe(): Map<String, String> {
        val report = probe(
            sdkInt = Build.VERSION.SDK_INT,
            socModel = { Build.SOC_MODEL },
            is64Bit = Process.is64Bit(),
            architecture = System.getProperty("os.arch"),
            nativeLibraryDir = { context.applicationInfo.nativeLibraryDir },
            loadLibrary = System::loadLibrary,
        )
        val directory = File(context.applicationInfo.nativeLibraryDir)
        val installed = Kit.entries.singleOrNull { File(directory, it.dispatch).isFile }
        return if (installed == null) report else report + ("noticeVendor" to installed.vendor)
    }

    private enum class Kit(
        val vendor: String,
        val soc: String,
        val minApi: Int,
        val label: String,
        val split: String,
        val assetKey: String,
        val dispatch: String,
        val size: Long,
        val sha256: String,
        val firmwareLibraries: List<String>,
    ) {
        GOOGLE_TENSOR(
            "googleTensor", "Tensor G6", 37, "Google Tensor", "google_tensor_runtime", "google_tensor",
            "libLiteRtDispatch_GoogleTensor.so", 594_728L,
            "c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b",
            listOf("edgetpu_util", "edgetpu_litert"),
        ),
        MEDIATEK(
            "mediaTek", "MT6989", 31, "MediaTek", "mediatek_runtime_common", "mediatek",
            "libLiteRtDispatch_MediaTek.so", 183_200L,
            "646334f5fba55f5bb61f3da5176cf2d48f1d69f316b228b4e63399c9d52a99d2",
            listOf("neuron_sys_util.mtk", "neuronusdk_adapter.mtk"),
        );

        val noticeDirectory: String get() = "llamadart_notices/$assetKey"
    }

    companion object {
        private const val hexagonManifest = "hexagon-assets.json"
        private const val hexagonNotices = "HEXAGON-NOTICES.txt"
        private val hexagonSkeleton = Regex("""libggml-htp-v\d+\.so""")

        internal fun readHexagonNotices(openAsset: (String) -> InputStream): List<String>? = try {
            listOf(openAsset("hexagon/$hexagonNotices").bufferedReader().use { it.readText() })
        } catch (_: IOException) {
            null
        }

        @Synchronized
        internal fun prepareHexagonAssets(
            noBackupFilesDir: File,
            names: List<String>,
            openAsset: (String) -> InputStream,
        ): Map<String, String> {
            val skeletons = names.filter(hexagonSkeleton::matches)
            if (hexagonManifest !in names || skeletons.isEmpty()) {
                return mapOf("reason" to "Hexagon DSP assets are not packaged in this build.")
            }
            val hasNotices = hexagonNotices in names
            val assetNames = skeletons + listOfNotNull(hexagonNotices.takeIf { hasNotices }) + hexagonManifest
            val assets = assetNames.associateWith { name ->
                openAsset("hexagon/$name").use { it.readBytes() }
            }
            val directory = noBackupFilesDir.canonicalFile.toPath().resolve("llamadart_hexagon")
            val reusable = Files.isDirectory(directory, NOFOLLOW_LINKS) &&
                Files.list(directory).use { entries ->
                    entries.map { it.fileName.toString() }.collect(Collectors.toSet()) == assets.keys
                } && assets.all { (name, bytes) ->
                    val file = directory.resolve(name)
                    Files.isRegularFile(file, NOFOLLOW_LINKS) && Files.size(file) == bytes.size.toLong() &&
                        (name != hexagonManifest || Files.readAllBytes(file).contentEquals(bytes))
                }
            if (!reusable) {
                if (Files.exists(directory, NOFOLLOW_LINKS)) {
                    Files.walk(directory).use { entries ->
                        entries.sorted(Comparator.reverseOrder()).forEach(Files::delete)
                    }
                }
                Files.createDirectories(directory)
                for ((name, bytes) in assets) {
                    Files.write(directory.resolve(name), bytes, CREATE, TRUNCATE_EXISTING, WRITE, NOFOLLOW_LINKS)
                }
            }
            return mapOf("assetsDir" to directory.toFile().canonicalPath, "hasNotices" to hasNotices.toString())
        }

        internal fun probe(
            sdkInt: Int,
            socModel: () -> String,
            is64Bit: Boolean,
            architecture: String?,
            nativeLibraryDir: () -> String,
            loadLibrary: (String) -> Unit,
        ): Map<String, String> {
            fun unavailable(reason: String) = mapOf("reason" to reason)

            if (sdkInt < 31) return unavailable("NPU requires Android API 31 or newer.")
            val soc = socModel().trim()
            val kit = Kit.entries.firstOrNull { soc.equals(it.soc, ignoreCase = true) }
                ?: return unavailable("NPU requires Google Tensor G6 or MediaTek MT6989.")
            if (sdkInt < kit.minApi) {
                return unavailable("NPU on ${kit.soc} requires Android API ${kit.minApi} or newer.")
            }
            if (!is64Bit || architecture !in setOf("aarch64", "arm64")) {
                return unavailable("NPU requires the Studio arm64 build.")
            }

            val directory = try {
                File(nativeLibraryDir()).canonicalFile
            } catch (_: IOException) {
                return unavailable("Studio could not resolve its installed native library directory.")
            }
            val dispatch = File(directory, kit.dispatch)
            if (!directory.isDirectory || !directory.canRead() || !dispatch.isFile || !dispatch.canRead()) {
                return unavailable(
                    "Install Studio with the extracted ${kit.label} dispatch library and its runtime feature.",
                )
            }
            val verified = try {
                dispatch.canonicalFile == dispatch && dispatch.length() == kit.size &&
                    MessageDigest.getInstance("SHA-256").digest(dispatch.readBytes())
                        .joinToString("") { "%02x".format(it) } == kit.sha256
            } catch (_: IOException) {
                false
            }
            if (!verified) {
                return unavailable("${kit.label} dispatch 2.4.1 failed verification. Reinstall Studio.")
            }

            for (library in kit.firmwareLibraries) {
                try {
                    loadLibrary(library)
                } catch (_: UnsatisfiedLinkError) {
                    return unavailable("Studio cannot load the system library lib$library.so. Check Android firmware support.")
                }
            }
            return mapOf(
                "dispatchDirectory" to directory.path,
                "vendor" to kit.vendor,
                "soc" to kit.soc,
                "noticeDirectory" to kit.noticeDirectory,
            )
        }
    }
}
