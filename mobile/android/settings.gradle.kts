pluginManagement {
    val p = java.util.Properties()
    file("local.properties").inputStream().use {p.load(it)}
    includeBuild(p.getProperty("flutter.sdk")+"/packages/flutter_tools/gradle")
    repositories { google();mavenCentral();gradlePluginPortal() }
    resolutionStrategy {
        eachPlugin {
            when (requested.id.id) {
                "com.android.application" -> useModule("com.android.tools.build:gradle:8.11.1")
                "org.jetbrains.kotlin.android", "kotlin-android" -> useModule("org.jetbrains.kotlin:kotlin-gradle-plugin:2.2.20")
            }
        }
    }
}
plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "8.11.1" apply false
    id("org.jetbrains.kotlin.android") version "2.2.20" apply false
}
include(":app")
