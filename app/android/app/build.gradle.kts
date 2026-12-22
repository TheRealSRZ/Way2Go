plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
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
            // Always the debug key here, which phones treat as a different app, so such an APK can
            // never update a published Way2Go. The release workflow signs the finished APKs with
            // the real key in a job of its own, so that no build code ever sees that key.
            signingConfig = signingConfigs.getByName("debug")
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

// The QR scanner (QrScanner.kt): CameraX for the camera and ZXing to read the codes, both
// Apache-2.0. Keep it free of Google Play services and ML Kit, which are not open source and
// report usage to Google.
dependencies {
    val cameraX = "1.6.2"
    implementation("androidx.camera:camera-camera2:$cameraX")
    implementation("androidx.camera:camera-lifecycle:$cameraX")
    implementation("androidx.camera:camera-view:$cameraX")
    implementation("com.google.zxing:core:3.5.4")
}
