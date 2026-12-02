plugins {
    id("com.android.application") version "9.5.3" apply false
    id("org.jetbrains.kotlin.jvm") version "2.5.0" apply false
    id("org.jetbrains.kotlin.plugin.serialization") version "2.5.0" apply false
}

// Build output stays out of the working copy (which may sit in a synced folder): the cache folder
// build.sh uses, or $HERDR_VOICE_ANDROID_BUILD.
val cache: String = System.getenv("HERDR_VOICE_ANDROID_BUILD")
    ?: "${System.getProperty("user.home")}/Library/Caches/herdr-voice-monorepo-build/android"
extra["cache"] = cache
allprojects {
    layout.buildDirectory.set(file("$cache/build/${project.name}"))
}
