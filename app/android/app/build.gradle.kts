import java.util.Base64

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing. The release workflow sets these from repository secrets; without them
// (local builds, pull request CI) release builds fall back to the debug key, which phones treat
// as a different app, so such APKs can never update a published Way2Go. The release workflow
// refuses to publish an APK signed with the debug key.
val releaseKeystore: File? =
    System.getenv("ANDROID_KEYSTORE_BASE64")?.takeIf { it.isNotBlank() }?.let { encoded ->
        // A keystore without its passwords or alias would fail later with a confusing error.
        for (name in listOf("ANDROID_KEYSTORE_PASSWORD", "ANDROID_KEY_ALIAS", "ANDROID_KEY_PASSWORD")) {
            require(!System.getenv(name).isNullOrBlank()) { "$name is not set" }
        }
        layout.buildDirectory.file("way2go-release.jks").get().asFile.apply {
            parentFile.mkdirs()
            writeBytes(Base64.getMimeDecoder().decode(encoded))
        }
    }

android {
    namespace = "fyi.way2go.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "fyi.way2go.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        // Pinned rather than following Flutter's default: apps that target Android 17 (API 37)
        // need the new ACCESS_LOCAL_NETWORK runtime permission for every LAN connection, which
        // Way2Go does not ask for yet. Raise this only together with that change.
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = releaseKeystore
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
                // APK Signature Scheme v2 and v3 (v3 allows rotating the key later). Android 7+
                // (the minimum, API 24) checks these, so the old JAR-based v1 scheme is off.
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    // Leave out the dependency list AGP otherwise adds to the APK signing block, encrypted for
    // Google Play only: Way2Go is not on Play, and nobody else can read the blob.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    buildTypes {
        // Flutter's Gradle plugin already turns on R8 code shrinking and resource shrinking for
        // release builds. That is safe here: the Rust library is called from Dart through FFI
        // (no JNI or reflection), and Android keeps the classes the manifest names.
        release {
            signingConfig =
                if (releaseKeystore != null) {
                    signingConfigs.getByName("release")
                } else {
                    signingConfigs.getByName("debug")
                }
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
