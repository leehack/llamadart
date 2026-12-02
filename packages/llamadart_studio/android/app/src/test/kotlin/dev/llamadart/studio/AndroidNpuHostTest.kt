package dev.llamadart.studio

import java.io.File
import java.io.FileNotFoundException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidNpuHostTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val loadedLibraries = mutableListOf<String>()

    private val hexagonAssets = mutableMapOf(
        "hexagon-assets.json" to """{"revision":1}""",
        "libggml-htp-v75.so" to "DSP skeleton",
        "HEXAGON-NOTICES.txt" to "Hexagon notices",
    )

    @Test
    fun extractsHexagonAssetsToStablePrivateDirectory() {
        val report = prepareHexagon()
        val directory = File(temp.root, "llamadart_hexagon")
        assertEquals(directory.canonicalPath, report["assetsDir"])
        assertEquals("true", report["hasNotices"])
        assertEquals(hexagonAssets.keys, directory.list()!!.toSet())
        for ((name, body) in hexagonAssets) {
            assertEquals(body, File(directory, name).readText())
        }
    }

    @Test
    fun manifestChangeRemovesStaleSkeletons() {
        val directory = File(checkNotNull(prepareHexagon()["assetsDir"]))
        hexagonAssets["hexagon-assets.json"] = """{"revision":2}"""
        hexagonAssets.remove("libggml-htp-v75.so")
        hexagonAssets["libggml-htp-v79.so"] = "New skeleton"

        assertEquals(directory.canonicalPath, prepareHexagon()["assetsDir"])
        assertEquals(hexagonAssets.keys, directory.list()!!.toSet())
    }

    @Test
    fun matchingManifestAndSizesReuseExistingFiles() {
        val directory = File(checkNotNull(prepareHexagon()["assetsDir"]))
        val skeleton = File(directory, "libggml-htp-v75.so")
        assertTrue(skeleton.setLastModified(1_700_000_000_000L))
        val originalTime = skeleton.lastModified()

        assertEquals(directory.canonicalPath, prepareHexagon()["assetsDir"])
        assertEquals(originalTime, skeleton.lastModified())

        skeleton.writeText("truncated")
        assertEquals(directory.canonicalPath, prepareHexagon()["assetsDir"])
        assertEquals(hexagonAssets[skeleton.name], skeleton.readText())
    }

    @Test
    fun missingHexagonAssetsAreUnavailable() {
        hexagonAssets.clear()
        assertEquals(
            mapOf("reason" to "Hexagon DSP assets are not packaged in this build."),
            prepareHexagon(),
        )
        assertTrue(temp.root.list()!!.isEmpty())
    }

    @Test
    fun readsPackagedHexagonNotices() {
        assertEquals(listOf("Hexagon notices"), AndroidNpuHost.readHexagonNotices(::openHexagonAsset))
        hexagonAssets.remove("HEXAGON-NOTICES.txt")
        assertEquals(null, AndroidNpuHost.readHexagonNotices(::openHexagonAsset))
    }

    private fun prepareHexagon() = AndroidNpuHost.prepareHexagonAssets(
        temp.root, hexagonAssets.keys.toList(), ::openHexagonAsset,
    )

    private fun openHexagonAsset(path: String) =
        hexagonAssets[path.removePrefix("hexagon/")]?.byteInputStream()
            ?: throw FileNotFoundException(path)

    @Test
    fun supportedHostReturnsVerifiedDirectory() {
        installDispatch()
        val result = probe()
        assertEquals(temp.root.canonicalPath, result["dispatchDirectory"])
        assertEquals("googleTensor", result["vendor"])
        assertEquals("Tensor G6", result["soc"])
        assertEquals(listOf("edgetpu_util", "edgetpu_litert"), loadedLibraries)
    }

    @Test
    fun olderAndroidIsRejectedBeforeReadingSocModel() {
        assertUnavailable(
            probe(sdkInt = 30, socModel = { error("SOC_MODEL must not be read") }),
            "Android API 31",
        )
    }

    @Test
    fun otherSocIsRejected() {
        assertUnavailable(probe(socModel = { "Tensor G5" }), "Google Tensor G6")
        assertUnavailable(probe(sdkInt = 36), "Android API 37")
    }

    @Test
    fun nonArm64ProcessIsRejected() {
        assertUnavailable(probe(architecture = "x86_64"), "Studio arm64")
        assertUnavailable(probe(is64Bit = false), "Studio arm64")
    }

    @Test
    fun missingDispatchIsRejected() {
        assertUnavailable(probe(), "extracted Google Tensor dispatch")
    }

    @Test
    fun sameSizeDispatchWithWrongHashIsRejected() {
        val dispatch = installDispatch()
        dispatch.writeBytes(dispatch.readBytes().also { bytes ->
            bytes[0] = (bytes[0].toInt() xor 1).toByte()
        })
        assertUnavailable(probe(), "failed verification")
    }

    @Test
    fun bothVendorLibrariesMustBeLoadable() {
        installDispatch()
        for (missing in listOf("edgetpu_util", "edgetpu_litert")) {
            val result = probe(loadLibrary = { name ->
                if (name == missing) throw UnsatisfiedLinkError(name)
            })
            assertUnavailable(result, "lib$missing.so")
        }
    }

    @Test
    fun mediaTekRequiresExtractedDispatchBeforeLoadingFirmware() {
        assertUnavailable(probe(sdkInt = 36, socModel = { "MT6989" }), "extracted MediaTek dispatch")
        assertUnavailable(probe(sdkInt = 36, socModel = { "MT6991" }), "MT6989")
    }

    @Test
    fun mediaTekUsesItsOwnDispatcherAndFirmware() {
        val dispatch = File(checkNotNull(System.getProperty("studio.mediaTekDispatch")))
            .copyTo(File(temp.root, "libLiteRtDispatch_MediaTek.so"))
        val result = probe(sdkInt = 36, socModel = { "MT6989" })
        assertEquals(temp.root.canonicalPath, result["dispatchDirectory"])
        assertEquals("mediaTek", result["vendor"])
        assertEquals("MT6989", result["soc"])
        assertEquals("llamadart_notices/mediatek", result["noticeDirectory"])
        assertEquals(listOf("neuron_sys_util.mtk", "neuronusdk_adapter.mtk"), loadedLibraries)
        loadedLibraries.clear()

        val missing = "neuronusdk_adapter.mtk"
        assertUnavailable(
            probe(sdkInt = 36, socModel = { "MT6989" }, loadLibrary = { name ->
                if (name == missing) throw UnsatisfiedLinkError(name)
            }),
            "lib$missing.so",
        )
        dispatch.writeBytes(dispatch.readBytes().also { it[0] = 0 })
        assertUnavailable(probe(sdkInt = 36, socModel = { "MT6989" }), "failed verification")
    }

    private fun installDispatch(): File =
        File(checkNotNull(System.getProperty("studio.tensorDispatch")))
            .copyTo(File(temp.root, "libLiteRtDispatch_GoogleTensor.so"))

    private fun probe(
        sdkInt: Int = 37,
        socModel: () -> String = { "Tensor G6" },
        is64Bit: Boolean = true,
        architecture: String = "aarch64",
        loadLibrary: (String) -> Unit = { loadedLibraries.add(it) },
    ): Map<String, String> = AndroidNpuHost.probe(
        sdkInt = sdkInt,
        socModel = socModel,
        is64Bit = is64Bit,
        architecture = architecture,
        nativeLibraryDir = { temp.root.path },
        loadLibrary = loadLibrary,
    )

    private fun assertUnavailable(result: Map<String, String>, reason: String) {
        assertEquals(setOf("reason"), result.keys)
        val actual = result.getValue("reason")
        assertTrue(actual, actual.contains(reason))
        assertTrue(loadedLibraries.isEmpty())
    }
}
