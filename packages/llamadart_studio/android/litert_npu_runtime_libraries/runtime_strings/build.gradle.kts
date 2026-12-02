plugins { id("com.android.library") }

android {
    namespace = "dev.llamadart.studio.npu_runtime_strings"
    compileSdk = project(":app").extensions.getByType<com.android.build.api.dsl.ApplicationExtension>().compileSdk
    defaultConfig { minSdk = 29 }
}
