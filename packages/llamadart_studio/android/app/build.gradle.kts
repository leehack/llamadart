import java.security.MessageDigest
import java.util.Properties
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

abstract class StageGoogleTensorDispatch : DefaultTask() {
    @get:InputFiles
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val archive: ConfigurableFileCollection

    @get:OutputDirectory
    abstract val libraries: DirectoryProperty

    @get:OutputDirectory
    abstract val assets: DirectoryProperty

    @TaskAction
    fun stage() {
        val aar = archive.singleFile
        check(aar.length() == 689_114L && sha256(aar.readBytes()) ==
            "944aadafc6b362aa7fbb5467528d3d579c641e35cb056b5bbace854e816370a7") {
            "Google Tensor LiteRT 2.4.1 AAR failed integrity verification."
        }
        ZipFile(aar).use { zip ->
            fun copyEntry(name: String, destination: File, digest: String) {
                val entry = checkNotNull(zip.getEntry(name)) { "Missing $name in Google Tensor AAR." }
                val content = zip.getInputStream(entry).use { it.readBytes() }
                check(sha256(content) == digest) { "Google Tensor AAR entry $name failed integrity verification." }
                destination.parentFile.mkdirs()
                destination.writeBytes(content)
            }
            copyEntry(
                "jni/arm64-v8a/libLiteRtDispatch_GoogleTensor.so",
                libraries.file("arm64-v8a/libLiteRtDispatch_GoogleTensor.so").get().asFile,
                "c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b",
            )
            val noticeDir = assets.dir("llamadart_notices/google_tensor").get()
            copyEntry("LICENSE", noticeDir.file("LICENSE").asFile,
                "71c6915d04265772a0339bed47276942c678b45cc01534210ebe6984fd1aec65")
            copyEntry("THIRD_PARTY_NOTICE.txt", noticeDir.file("THIRD_PARTY_NOTICE.txt").asFile,
                "e1a57d3c031a43f9df1381bbb7806053f49b9ff7d770e69287160d77d387809e")
        }
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
}

val npuStage = System.getenv("LLAMADART_VALIDATION_NPU_STAGE")
val googleTensorAar by configurations.creating {
    isCanBeConsumed = false
    isTransitive = false
}
val stageGoogleTensorDispatch = tasks.register<StageGoogleTensorDispatch>("stageGoogleTensorDispatch") {
    archive.from(googleTensorAar)
    libraries.set(layout.buildDirectory.dir("generated/googleTensorDispatch/jniLibs"))
    assets.set(layout.buildDirectory.dir("generated/googleTensorDispatch/assets"))
}

val stagedDispatch = stageGoogleTensorDispatch.flatMap {
    it.libraries.file("arm64-v8a/libLiteRtDispatch_GoogleTensor.so")
}
tasks.withType<Test>().configureEach {
    inputs.file(stagedDispatch)
    systemProperty("studio.tensorDispatch", stagedDispatch.get().asFile.absolutePath)
}

androidComponents.onVariants { variant ->
    // Validation kits own the dispatch bytes for their exact reference comparison.
    if (npuStage == null) {
        variant.sources.jniLibs?.addGeneratedSourceDirectory(stageGoogleTensorDispatch, StageGoogleTensorDispatch::libraries)
        variant.sources.assets?.addGeneratedSourceDirectory(stageGoogleTensorDispatch, StageGoogleTensorDispatch::assets)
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
    // LiteRT scans the installed directory for dispatch libraries.
    packaging.jniLibs.useLegacyPackaging = true
    packaging.jniLibs.keepDebugSymbols += "**/libLiteRtDispatch_GoogleTensor.so"
    // Flutter excludes dev plugins from release dependencies and registration.
    // Select both halves explicitly, without changing ordinary release inputs.
    sourceSets.getByName("main").java.srcDir(
        if (releaseAcceptance) "src/releaseAcceptance/java" else "src/ordinary/java",
    )
    if (releaseAcceptance) {
        testBuildType = "release"
        buildTypes.getByName("release").proguardFiles("release-acceptance-proguard-rules.pro")
    }
    val qualificationStage = System.getenv("LLAMADART_ANDROID_QUALIFICATION_STAGE")
    if (qualificationStage != null) {
        sourceSets.getByName("main") {
            assets.srcDir("$qualificationStage/assets")
            jniLibs.srcDir("$qualificationStage/jniLibs")
        }
        // The owned PIE must be executable in nativeLibraryDir, and all paths
        // must retain the exact admitted archive bytes for native/public pairing.
        packaging.jniLibs.keepDebugSymbols += "**/*.so"
    }
    val consumerProfileStage = System.getenv("LLAMADART_ANDROID_CONSUMER_PROFILE_STAGE")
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
    googleTensorAar("com.google.ai.edge.litert:litert-npu-runtime-google-tensor:2.4.1@aar")
    if (releaseAcceptance) {
        "releaseImplementation"(project(":integration_test"))
    }
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test:runner:1.3.0")
    androidTestImplementation("androidx.test:rules:1.2.0")
}
