import java.net.URI
import java.security.MessageDigest
import java.util.zip.ZipFile

plugins {
    id("com.android.application")
}

val dictionaryChannel = providers.gradleProperty("lingxiDictionaryChannel").orElse("").get()
if (dictionaryChannel.isNotEmpty()) {
    val uri = URI(dictionaryChannel)
    require(uri.scheme == "https" && uri.host != null && uri.userInfo == null) {
        "lingxiDictionaryChannel must be an HTTPS URL without credentials"
    }
}

android {
    namespace = "dev.lingxi.android"
    buildFeatures.buildConfig = true
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    defaultConfig {
        applicationId = "dev.lingxi.android"
        minSdk = 26
        targetSdk = 36
        versionCode = 261229
        versionName = "26.12.29"
        buildConfigField("String", "DICTIONARY_CHANNEL", "\"$dictionaryChannel\"")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }
}

val mobileSource = rootProject.layout.projectDirectory.dir("../../nsh/mobile")
val sharedUiSource = rootProject.layout.projectDirectory.dir("../../nsh/shared")
val bundleDir = layout.buildDirectory.dir("generated/nsh-assets/nsh")
val bundleNsh by tasks.registering(Exec::class) {
    inputs.files(mobileSource.file("App.tsx"), mobileSource.file("nsh.json"), mobileSource.file("tsconfig.json"),
        sharedUiSource.asFileTree)
    outputs.dir(bundleDir)
    workingDir(mobileSource)
    val nsh = if (System.getProperty("os.name").startsWith("Windows")) "nsh.exe" else "nsh"
    commandLine(nsh, "build", "App.tsx", "--release", "--out", bundleDir.get().asFile.absolutePath)
}

val archivePath = providers.environmentVariable("LINGXI_NSH_ANDROID_ARCHIVE")
val aar = layout.buildDirectory.file("nsh-runtime/nsh-0.12.0.aar")
val prepareNshRuntime by tasks.registering {
    val expected = "ee26cd193524c8117a3e01326942d1c3b61872ddf0dd88f1b31b57998711cf1c"
    inputs.property("archiveSha256", expected)
    // The archive is optional; without it the task downloads the pinned release.
    inputs.files(archivePath.map { listOf(file(it)) }.orElse(emptyList()))
    outputs.file(aar)
    doLast {
        val output = aar.get().asFile
        output.parentFile.mkdirs()
        val archive = archivePath.orNull?.let { file(it) } ?: temporaryDir.resolve("nsh-embed-android.zip").apply {
            val connection = URI("https://github.com/longbridge/nsh/releases/download/v0.12.0/nsh-embed-android.zip")
                .toURL().openConnection()
            connection.connectTimeout = 15_000
            connection.readTimeout = 30_000
            connection.getInputStream().use { input -> outputStream().use { input.copyTo(it) } }
        }
        val digest = MessageDigest.getInstance("SHA-256")
        archive.inputStream().buffered().use { input ->
            val buffer = ByteArray(128 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        check(digest.digest().joinToString("") { "%02x".format(it) } == expected) {
            "NSH Android runtime archive SHA-256 mismatch"
        }
        ZipFile(archive).use { zip ->
            val entry = requireNotNull(zip.getEntry("nsh-embed-android/nsh.aar"))
            zip.getInputStream(entry).use { input -> output.outputStream().use { input.copyTo(it) } }
        }
    }
}

android.sourceSets.named("main") { assets.srcDir(bundleDir.get().asFile.parentFile) }
tasks.named("preBuild") { dependsOn(bundleNsh) }

val repository = rootProject.layout.projectDirectory.dir("../..")
// Device tests read the cross-platform resource-scope cases.
android.sourceSets.named("androidTest") { assets.srcDir(repository.dir("distribution/fixtures").asFile) }
val rustOutput = layout.buildDirectory.dir("rust")
val jniOutput = layout.buildDirectory.dir("generated/jni")
val nativeSource = layout.projectDirectory.file("src/main/cpp/lingxi_jni.c")
val ffiInclude = repository.dir("core/crates/ffi/include")
val ndk = androidComponents.sdkComponents.ndkDirectory
val hostOs = System.getProperty("os.name")
val windows = hostOs.startsWith("Windows")
val hostTag = when {
    windows -> "windows-x86_64"
    hostOs.startsWith("Mac") -> "darwin-x86_64"
    else -> "linux-x86_64"
}
val clang = ndk.map {
    it.file("toolchains/llvm/prebuilt/$hostTag/bin/clang${if (windows) ".exe" else ""}").asFile
}
val rustInputs = repository.dir("core").asFileTree.matching {
    include("crates/**/*.rs", "crates/**/Cargo.toml", "crates/**/data/**")
}
for ((abi, target) in mapOf("arm64-v8a" to "aarch64-linux-android", "x86_64" to "x86_64-linux-android")) {
    val targetName = target.replace('-', '_')
    val archive = rustOutput.map { it.file("$target/release/libffi.a") }
    val buildRust = tasks.register<Exec>("buildRust_$targetName") {
        inputs.files(rustInputs, repository.file("Cargo.toml"), repository.file("Cargo.lock"),
            repository.file("rust-toolchain.toml"))
        outputs.file(archive)
        workingDir(repository)
        commandLine("cargo", "build", "--locked", "--release", "-p", "ffi", "--target", target,
            "--target-dir", rustOutput.get().asFile.absolutePath)
        doFirst {
            val compiler = clang.get()
            environment("CC_$targetName", compiler.absolutePath)
            environment("CFLAGS_$targetName", "--target=${target}26")
            environment("AR_$targetName", compiler.resolveSibling(if (windows) "llvm-ar.exe" else "llvm-ar"))
        }
    }
    val output = jniOutput.map { it.file("$abi/liblingxi_android.so") }
    val buildJni = tasks.register<Exec>("buildJni_$targetName") {
        dependsOn(buildRust)
        inputs.files(archive, nativeSource, ffiInclude.asFileTree)
        outputs.file(output)
        doFirst {
            val library = output.get().asFile
            library.parentFile.mkdirs()
            commandLine(clang.get(), "--target=${target}26", "-std=c17", "-O2", "-fPIC", "-fvisibility=hidden",
                "-shared", "-Wl,--no-undefined", "-I", ffiInclude.asFile, nativeSource.asFile,
                archive.get().asFile, "-ldl", "-llog", "-lm", "-o", library)
        }
    }
    tasks.named("preBuild") { dependsOn(buildJni) }
}
android.sourceSets.named("main") { jniLibs.srcDir(jniOutput.get().asFile) }

dependencies {
    implementation(files(aar).builtBy(prepareNshRuntime))
    implementation("androidx.autofill:autofill:1.3.0")
    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
