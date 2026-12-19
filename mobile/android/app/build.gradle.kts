import java.util.Properties

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}
android {
    namespace = "cn.lotuslink.lianxin"
    compileSdk = 36
    buildFeatures { buildConfig = true }
    signingConfigs {
        getByName("debug") {
            enableV2Signing = true
            enableV3Signing = true
        }
        create("release") {
            val sf = keystoreProperties.getProperty("storeFile")
            if (sf != null) {
                storeFile = file(sf)
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
            enableV2Signing = true
            enableV3Signing = true
        }
    }
    ndkVersion = "28.2.13676358"
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    defaultConfig {
        applicationId = "app.spansend.bridge"
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        val abiProp = (project.findProperty("abi")?.toString() ?: System.getenv("ORG_GRADLE_PROJECT_abi") ?: "").trim()
        val targetPlat = project.findProperty("target-platform")?.toString()?.trim()
        val resolvedAbis = when {
            abiProp.isNotEmpty() -> abiProp.split(",").map { it.trim() }.filter { it.isNotEmpty() }
            !targetPlat.isNullOrEmpty() -> targetPlat.split(",").mapNotNull {
                when (it.trim()) {
                    "android-arm64" -> "arm64-v8a"
                    "android-arm" -> "armeabi-v7a"
                    "android-x64" -> "x86_64"
                    else -> null
                }
            }
            else -> emptyList()
        }
        if (resolvedAbis.isNotEmpty()) {
            ndk {
                abiFilters.clear()
                abiFilters.addAll(resolvedAbis)
            }
        }
    }
    packaging {
        val abiProp = (project.findProperty("abi")?.toString() ?: System.getenv("ORG_GRADLE_PROJECT_abi") ?: "").trim()
        val targetPlat = project.findProperty("target-platform")?.toString()?.trim()
        val keepAbis = when {
            abiProp.isNotEmpty() -> abiProp.split(",").map { it.trim() }.filter { it.isNotEmpty() }.toSet()
            !targetPlat.isNullOrEmpty() -> targetPlat.split(",").mapNotNull {
                when (it.trim()) {
                    "android-arm64" -> "arm64-v8a"
                    "android-arm" -> "armeabi-v7a"
                    "android-x64" -> "x86_64"
                    else -> null
                }
            }.toSet()
            else -> emptySet()
        }
        if (keepAbis.isNotEmpty()) {
            val allAbis = listOf("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
            jniLibs {
                excludes.addAll(allAbis.filter { it !in keepAbis }.map { "lib/$it/**" })
            }
        }
    }
    buildTypes {
        release {
            isDebuggable = false
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            signingConfig = if (keystoreProperties.getProperty("storeFile") != null) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}
dependencies {
    implementation(files("libs/zxing-core-3.5.3.jar"))
    implementation("io.github.webrtc-sdk:android:144.7559.12")
}
flutter {source = "../.."}
