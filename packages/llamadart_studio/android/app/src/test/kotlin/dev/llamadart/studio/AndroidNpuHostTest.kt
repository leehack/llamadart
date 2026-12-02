package dev.llamadart.studio

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class AndroidNpuHostTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val loadedLibraries = mutableListOf<String>()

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
