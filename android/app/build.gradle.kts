plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

val ecosysVersion = providers.gradleProperty("ecosysVersion").orElse("0.1.0")
val ecosysVersionCode = providers.gradleProperty("ecosysVersionCode").orElse("1")

android {
    namespace = "com.tomologaming.ecosys"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.tomologaming.ecosys"
        minSdk = 26
        targetSdk = 35
        versionCode = ecosysVersionCode.get().toInt()
        versionName = ecosysVersion.get()
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
    }

    sourceSets.getByName("main") {
        jniLibs.srcDirs("src/main/jniLibs")
    }

    buildTypes {
        release { isMinifyEnabled = false }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions { jvmTarget = "17" }
}

dependencies {
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.core:core-ktx:1.15.0")
    testImplementation("junit:junit:4.13.2")
    // Real org.json implementation: android.jar only ships throwing stubs for JVM tests.
    testImplementation("org.json:json:20240303")
}
