import com.android.build.api.artifact.SingleArtifact
import dev.llamadart.studio.gradle.StageHexagonAssets
import dev.llamadart.studio.gradle.StageNpuDispatch
import dev.llamadart.studio.gradle.VerifyTensorNotices
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val playFeatureDelivery = providers.gradleProperty("studioPlayFeatureDelivery")
    .map { it.toBooleanStrict() }.getOrElse(false)
val npuStage = System.getenv("LLAMADART_VALIDATION_NPU_STAGE")
val qualificationStage = System.getenv("LLAMADART_ANDROID_QUALIFICATION_STAGE")
val consumerProfileStage = System.getenv("LLAMADART_ANDROID_CONSUMER_PROFILE_STAGE")
val stageHexagon = npuStage == null && qualificationStage == null && consumerProfileStage == null &&
    providers.gradleProperty("target-platform").map { "android-arm64" in it.split(",") }.getOrElse(true)
val repoRoot = rootProject.layout.projectDirectory.dir("../../..")
val nativeReleasePins = repoRoot.file("lib/src/hook/native_release_pins.dart")
val hexagonAssetsOverride = providers.gradleProperty("studioHexagonAssetsDir")
    .orElse(providers.environmentVariable("STUDIO_HEXAGON_ASSETS_DIR"))
val hexagonAssetsSource = layout.dir(hexagonAssetsOverride.map { file(it) }.orElse(
    providers.fileContents(nativeReleasePins).asText.map {
        val tag = StageHexagonAssets.releaseTag(it)
        repoRoot.dir(".dart_tool/llamadart/native_bundles_v2/$tag/android-arm64-hexagon/extracted").asFile
    },
))
check(!playFeatureDelivery || (npuStage == null && qualificationStage == null && consumerProfileStage == null)) {
    "Studio Play Feature Delivery cannot be combined with native qualification staging."
}

val tensorKit = StageNpuDispatch.Kit.GOOGLE_TENSOR
val mediaTekKit = StageNpuDispatch.Kit.MEDIATEK
val stageTensor = StageNpuDispatch.register(project, tensorKit)
val stageMediaTek = StageNpuDispatch.register(project, mediaTekKit)
tasks.withType<Test>().configureEach {
    val tensor = stageTensor.flatMap { it.libraries.file(tensorKit.relativeLibraryPath) }
    val mediaTek = stageMediaTek.flatMap { it.libraries.file(mediaTekKit.relativeLibraryPath) }
    inputs.files(tensor, mediaTek)
    systemProperty("studio.tensorDispatch", tensor.get().asFile.absolutePath)
    systemProperty("studio.mediaTekDispatch", mediaTek.get().asFile.absolutePath)
}

androidComponents.onVariants { variant ->
    // Validation kits own their reference bytes. Play stages each kit in its feature.
    if (npuStage == null && !playFeatureDelivery) {
        variant.sources.jniLibs?.addGeneratedSourceDirectory(stageTensor, StageNpuDispatch::getLibraries)
        variant.sources.assets?.addGeneratedSourceDirectory(stageTensor, StageNpuDispatch::getAssets)
    }
    val variantCap = variant.name.replaceFirstChar { it.uppercaseChar() }
    val hexagon = tasks.register<StageHexagonAssets>("stageHexagonAssets$variantCap") {
        releasePins.set(nativeReleasePins)
        if (stageHexagon) {
            // The Flutter native-assets hook populates the sidecar cache.
            dependsOn(tasks.matching { it.name == "compileFlutterBuild$variantCap" })
            sidecar.set(hexagonAssetsSource)
        }
    }
    variant.sources.assets?.addGeneratedSourceDirectory(hexagon, StageHexagonAssets::getAssets)
}

if (npuStage == null) {
    androidComponents.onVariants(androidComponents.selector().withBuildType("release")) { variant ->
        val verifyNotices = tasks.register<VerifyTensorNotices>("verifyReleaseTensorNotices") {
            group = "verification"
            description = "Checks the pinned Tensor license and notice in the release archive."
            if (playFeatureDelivery) {
                archives.from(variant.artifacts.get(SingleArtifact.BUNDLE))
            } else {
                archives.from(variant.artifacts.get(SingleArtifact.APK).map { dir ->
                    dir.asFileTree.matching { include("*.apk") }
                })
            }
        }
        val releaseTask = if (playFeatureDelivery) "bundleRelease" else "assembleRelease"
        tasks.matching { it.name == releaseTask }.configureEach { dependsOn(verifyNotices) }
    }
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

fun resolveSigningValue(propKey: String, envKey: String): String? {
    val fromProps = keystoreProperties.getProperty(propKey)?.trim()
    if (!fromProps.isNullOrEmpty()) return fromProps
    val fromEnv = System.getenv(envKey)?.trim()
    return if (!fromEnv.isNullOrEmpty()) fromEnv else null
}

val releaseStoreFilePath = resolveSigningValue("storeFile", "STUDIO_KEYSTORE_PATH")
val releaseStorePassword = resolveSigningValue("storePassword", "STUDIO_KEYSTORE_PASSWORD")
val releaseKeyAlias = resolveSigningValue("keyAlias", "STUDIO_KEY_ALIAS")
val releaseKeyPassword = resolveSigningValue("keyPassword", "STUDIO_KEY_PASSWORD")
val hasReleaseKeystore = releaseStoreFilePath != null &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null &&
    rootProject.file(releaseStoreFilePath).exists()
val allowDebugSigningForQualification = providers.gradleProperty(
    "studioAllowDebugSigningForQualification",
).map { it == "true" }.getOrElse(false)
val releaseAcceptance = providers.gradleProperty("studioReleaseAcceptance")
    .map { it == "true" }.getOrElse(false)

val validateStudioReleaseSigning = tasks.register("validateStudioReleaseSigning") {
    group = "verification"
    description = "Requires production signing credentials or an explicit qualification-only debug key."
    doLast {
        if (!hasReleaseKeystore && !allowDebugSigningForQualification) {
            throw GradleException(
                "Studio release signing is not configured. Provide storeFile, storePassword, " +
                    "keyAlias and keyPassword in android/key.properties, or set STUDIO_KEYSTORE_PATH, " +
                    "STUDIO_KEYSTORE_PASSWORD, STUDIO_KEY_ALIAS and STUDIO_KEY_PASSWORD. " +
                    "For local qualification only, explicitly set " +
                    "ORG_GRADLE_PROJECT_studioAllowDebugSigningForQualification=true " +
                    "to use the debug key. Do not distribute that build.",
            )
        }
    }
}

// An output-free prerequisite also runs when AGP's signing validation is cached.
tasks.matching {
    it.name.startsWith("validateSigning") && it.name.endsWith("Release")
}.configureEach {
    dependsOn(validateStudioReleaseSigning)
}

android {
    namespace = "dev.llamadart.studio"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"
    if (playFeatureDelivery) {
        // Bundletool requires the base and both native features to share the arm64 ABI.
        packaging.jniLibs.excludes += setOf("lib/armeabi-v7a/**", "lib/x86/**", "lib/x86_64/**")
        dynamicFeatures += setOf(
            ":litert_npu_runtime_libraries:google_tensor_runtime",
            ":litert_npu_runtime_libraries:mediatek_runtime_common",
        )
        bundle {
            deviceTargetingConfig = file("device_targeting_configuration.xml")
            deviceGroup {
                enableSplit = true
                defaultGroup = "other"
            }
        }
    }
    // LiteRT scans the installed directory for dispatch libraries.
    packaging.jniLibs.useLegacyPackaging = true
    packaging.jniLibs.keepDebugSymbols += setOf(
        "**/libLiteRtDispatch_GoogleTensor.so",
        "**/libllamadart.so",
        "**/libggml-hexagon.so",
    )
    // Flutter excludes dev plugins from release dependencies and registration.
    // Select both halves explicitly, without changing ordinary release inputs.
    sourceSets.getByName("main").java.srcDir(
        if (releaseAcceptance) "src/releaseAcceptance/java" else "src/ordinary/java",
    )
    if (releaseAcceptance) {
        testBuildType = "release"
        buildTypes.getByName("release").proguardFiles("release-acceptance-proguard-rules.pro")
    }
    if (qualificationStage != null) {
        sourceSets.getByName("main") {
            assets.srcDir("$qualificationStage/assets")
            jniLibs.srcDir("$qualificationStage/jniLibs")
        }
        // The owned PIE must be executable in nativeLibraryDir, and all paths
        // must retain the exact admitted archive bytes for native/public pairing.
        packaging.jniLibs.keepDebugSymbols += "**/*.so"
    }
    if (consumerProfileStage != null) {
        sourceSets.getByName("main").assets.srcDir("$consumerProfileStage/assets")
        packaging.jniLibs.keepDebugSymbols += "**/*.so"
        testBuildType = "release"
        buildTypes.getByName("release").proguardFiles("consumer-profile-proguard-rules.pro")
    }
    // The maintained bundle builder provides an isolated, verified staging tree.
    if (npuStage != null) {
        sourceSets.getByName("main") {
            assets.srcDir("$npuStage/assets")
            jniLibs.srcDir("$npuStage/jniLibs")
            manifest.srcFile("$npuStage/AndroidManifest.xml")
        }
        packaging.jniLibs.keepDebugSymbols += setOf(
            "**/libLiteRtDispatch_*.so", "**/libLlamadartVendor_*.so", "**/libQnn*.so",
        )
        androidResources.noCompress += "litertlm"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.llamadart.studio"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        minSdk = 29
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Match the integration_test plugin bundled with the pinned Flutter SDK.
dependencies {
    if (playFeatureDelivery) {
        implementation(project(":litert_npu_runtime_libraries:runtime_strings"))
    }
    if (releaseAcceptance) {
        "releaseImplementation"(project(":integration_test"))
    }
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.3.0")
    androidTestImplementation("androidx.test:rules:1.2.0")
}
