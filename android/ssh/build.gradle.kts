// The SSH connection to a machine, on which the calls of `:core` travel. Plain Kotlin for the JVM, no
// Android in it: the app gives it a key that lives in the device's keystore, the tests give it a key in
// a file. Its tests need the test bed of ios/tools/testbed (an isolated herdr-core and an SSH server on
// this computer only), which they start: `./build.sh :ssh:test`.
plugins {
    id("org.jetbrains.kotlin.jvm")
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
    api(project(":core"))
    // The maintained fork of JSch. Chosen because it signs through an interface (`Identity`), so the
    // private key can stay inside a keystore that never hands it out.
    implementation("com.github.mwiede:jsch:2.28.9")
    testImplementation(kotlin("test"))
}

tasks.test {
    useJUnitPlatform()
    systemProperty("herdrvoice.testbed", rootDir.parentFile.resolve("ios/tools/testbed").path)
    // Where the files the app installs on a machine come from: host/ and programs/.
    systemProperty("herdrvoice.repo", rootDir.parentFile.path)
    // The bed is another program's state: never taken from a cache of an earlier run.
    outputs.upToDateWhen { false }
}
