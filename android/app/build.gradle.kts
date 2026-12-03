import java.util.Properties

plugins {
    id("com.android.application")
}

val cache = rootProject.extra["cache"] as String

// Your own application id goes in local.properties (git ignores it): herdrvoice.applicationId=…
val local = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "com.example.herdrvoice"
    compileSdk = 36

    defaultConfig {
        applicationId = local.getProperty("herdrvoice.applicationId", "com.example.herdrvoice")
        minSdk = 31
        targetSdk = 36
        versionCode = 1
        versionName = "0.0.1"
        ndk { abiFilters += "arm64-v8a" }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// The files the app installs on a machine (`say`, `hear`, `instruction`, the program descriptions) are packed
// into the app from their one copy in the repository, as the phone app does.
abstract class HostFiles : DefaultTask() {
    @get:InputFiles abstract val commands: ConfigurableFileCollection
    @get:InputFiles abstract val programs: ConfigurableFileCollection
    @get:OutputDirectory abstract val out: DirectoryProperty

    @TaskAction
    fun copy() {
        val host = out.get().asFile.resolve("host")
        host.deleteRecursively()
        host.resolve("programs").mkdirs()
        commands.forEach { it.copyTo(host.resolve(it.name)) }
        programs.forEach { it.copyTo(host.resolve("programs/${it.name}")) }
    }
}
val repo = rootDir.parentFile
val hostFiles = tasks.register<HostFiles>("hostFiles") {
    commands.from(repo.resolve("host/say"), repo.resolve("host/hear"), repo.resolve("host/instruction"))
    programs.from(fileTree(repo.resolve("programs")) { exclude("README.md", ".*") })
}
androidComponents {
    onVariants { variant -> variant.sources.assets?.addGeneratedSourceDirectory(hostFiles) { it.out } }
}

dependencies {
    implementation(project(":core"))
    implementation(project(":client"))
    // So the screen can follow the model on Android's main thread.
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    implementation(project(":ssh"))
    // On Android the SSH library has no Ed25519 host keys, no Curve25519 key exchange and no ChaCha20 of its
    // own (it takes them from Java 11 and 15, which Android is not): it looks for them in Bouncy Castle.
    // Without this a machine whose only host key is Ed25519 cannot be reached at all.
    runtimeOnly("org.bouncycastle:bcprov-jdk18on:1.87")
    // The speech library (sherpa-onnx), fetched into the cache by tools/fetch.sh.
    implementation(files("$cache/dl/aar/sherpa-onnx-2.0.3.aar"))
}
