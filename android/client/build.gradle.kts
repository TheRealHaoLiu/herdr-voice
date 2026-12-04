// The app's client mode: the calls to a herdr-voice server (`server/` in this repository), made the way its web
// page and the handheld client make them. Plain Kotlin for the JVM, no Android in it. Its tests need the test
// bed of ios/tools/testbed and a server of their own beside it, which they start: `./build.sh :client:test`.
plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}

kotlin {
    jvmToolchain(21)
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

dependencies {
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    testImplementation(kotlin("test"))
}

tasks.test {
    useJUnitPlatform()
    systemProperty("herdrvoice.testbed", rootDir.parentFile.resolve("ios/tools/testbed").path)
    systemProperty("herdrvoice.bedserver", rootDir.resolve("tools/testbed-server.sh").path)
    // The bed and its server are other programs' state: never taken from a cache of an earlier run.
    outputs.upToDateWhen { false }
}
