package dev.llamadart.studio

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class TensorNpuHostTest {
    @get:Rule
    val temp = TemporaryFolder()

    private val loadedLibraries = mutableListOf<String>()

    @Test
    fun supportedHostReturnsVerifiedDirectory() {
        installDispatch()
        assertEquals(mapOf("dispatchDirectory" to temp.root.canonicalPath), probe())
        assertEquals(listOf("edgetpu_util", "edgetpu_litert"), loadedLibraries)
    }

    @Test
    fun olderAndroidIsRejectedBeforeReadingSocModel() {
        assertUnavailable(
            probe(sdkInt = 36, socModel = { error("SOC_MODEL must not be read") }),
            "Android API 37",
        )
    }

    @Test
    fun otherSocIsRejected() {
        assertUnavailable(probe(socModel = { "Tensor G5" }), "Google Tensor G6")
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
            assertUnavailable(result, "cannot load the system Edge TPU libraries")
        }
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
    ): Map<String, String> = TensorNpuHost.probe(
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
