import dev.llamadart.studio.gradle.StageNpuDispatch

plugins { id("com.android.dynamic-feature") }

android {
    namespace = "dev.llamadart.studio.mediatek_runtime_common"
    compileSdk = project(":app").extensions.getByType<com.android.build.api.dsl.ApplicationExtension>().compileSdk
    defaultConfig { minSdk = 29 }
    packaging.jniLibs.keepDebugSymbols += "**/libLiteRtDispatch_*.so"
}

val stageDispatch = StageNpuDispatch.register(project, StageNpuDispatch.Kit.MEDIATEK)
androidComponents.onVariants { variant ->
    variant.sources.jniLibs?.addGeneratedSourceDirectory(stageDispatch, StageNpuDispatch::getLibraries)
    variant.sources.assets?.addGeneratedSourceDirectory(stageDispatch, StageNpuDispatch::getAssets)
}

dependencies { implementation(project(":app")) }
