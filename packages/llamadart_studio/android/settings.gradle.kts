pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("com.android.dynamic-feature") version "9.3.1" apply false
    id("com.android.library") version "9.3.1" apply false
}

include(":app")
if (providers.gradleProperty("studioPlayFeatureDelivery").map { it.toBooleanStrict() }.getOrElse(false)) {
    include(
        ":litert_npu_runtime_libraries:runtime_strings",
        ":litert_npu_runtime_libraries:google_tensor_runtime",
        ":litert_npu_runtime_libraries:mediatek_runtime_common",
    )
}
