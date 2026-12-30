import com.android.build.api.variant.FilterConfiguration

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "fyi.way2go.app"
    // Ahead of Flutter's default (36): the ACCESS_LOCAL_NETWORK permission is new in 37.
    compileSdk = 37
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
        // Pinned rather than following Flutter's default, because each step changes what Android
        // allows. From 37 on, Android 17 lets an app reach the local network only with the
        // ACCESS_LOCAL_NETWORK permission (LocalNetworkAccess.kt). Before raising this, go through
        // the new version's list of changes, as docs/release-safety.md does for 37.
        targetSdk = 37
        // The build number from pubspec.yaml. The APKs get their final version codes below.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Leave out the dependency list AGP otherwise adds to the APK signing block, encrypted for
    // Google Play only: Way2Go is not on Play, and nobody else can read the blob.
    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    // Compresses the native libraries inside the APK, which are nearly all of it: the download is
    // less than half the size. Android unpacks them when it installs the app, so starting and
    // running stay as fast. The price is that the installed app takes more space than before.
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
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

// Version codes: 3000 + 10 * build number + 1 (armeabi-v7a), 2 (arm64-v8a), 3 (x86_64) or 4 (one
// APK for all). Android installs an update only if its code is not lower, and a higher build number
// always gives a higher code here, whichever kind of APK someone has or picks next. Flutter's own
// scheme (1000 per ABI) does not: with it, a phone with the arm64 APK of 0.2.1 (code 2003) would
// refuse the universal APK of 0.3.0 (code 4). The 3000 keeps the codes above everything published
// before this scheme. F-Droid's recipe does the same sum (packaging/fdroid), so never change it.
val abiSlots = mapOf("armeabi-v7a" to 1, "arm64-v8a" to 2, "x86_64" to 3)
val universalSlot = 4

androidComponents {
    onVariants(selector().all()) { variant ->
        variant.outputs.forEach { output ->
            val abi = output.filters.find { it.filterType == FilterConfiguration.FilterType.ABI }?.identifier
            val slot = if (abi == null) universalSlot else abiSlots.getValue(abi)
            output.versionCode.set(3000 + 10 * flutter.versionCode + slot)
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
    val cameraX = "1.7.0"
    implementation("androidx.camera:camera-camera2:$cameraX")
    implementation("androidx.camera:camera-lifecycle:$cameraX")
    implementation("androidx.camera:camera-view:$cameraX")
    implementation("com.google.zxing:core:3.6.0")
    constraints {
        // CameraX brings 33.3.1, which has CVE-2026-102554. Way2Go does not use the code in question.
        implementation("com.google.guava:guava:33.8.0-android")
    }
}
