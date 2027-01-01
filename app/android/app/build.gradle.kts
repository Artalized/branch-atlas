plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The application identity has one source, app/pubspec.yaml.
val pubspec: String = file("../../pubspec.yaml").readText()

fun identity(key: String): String =
    Regex("(?m)^  $key:[ \\t]*(\\S.*?)[ \\t]*$").find(pubspec)?.groupValues?.get(1)
        ?: error("app/pubspec.yaml has no app_identity.$key")

// The release key comes from the environment, never from this repository.
// tool/package_app.py refuses to make a publishable package without it; a plain
// `flutter build apk --release` falls back to the debug key.
val releaseKeystorePath: String? = System.getenv("ARTALIZED_ANDROID_KEYSTORE_PATH")

android {
    namespace = "com.artalized.branch_atlas"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = identity("application_id")
        manifestPlaceholders["displayName"] = identity("display_name")
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKeystorePath != null) {
            create("release") {
                storeFile = file(releaseKeystorePath)
                storePassword = System.getenv("ARTALIZED_ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ARTALIZED_ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ARTALIZED_ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            signingConfig =
                signingConfigs.getByName(if (releaseKeystorePath != null) "release" else "debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
