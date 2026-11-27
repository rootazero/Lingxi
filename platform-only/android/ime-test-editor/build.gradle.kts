plugins {
    id("com.android.application")
}

android {
    namespace = "dev.lingxi.testeditor"
    compileSdk = 36
    defaultConfig {
        applicationId = "dev.lingxi.testeditor"
        minSdk = 26
        targetSdk = 36
    }
}

androidComponents.beforeVariants(androidComponents.selector().withBuildType("release")) {
    it.enable = false
}
