import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing key (v0.13.5). Create android/key.properties (never commit it; it is git-ignored) with
//   storeFile=/absolute/path/to/moneyman-release.jks
//   storePassword=...
//   keyAlias=...
//   keyPassword=...
// and release builds are signed with that key. Without the file they fall back to the debug key, as before, so a plain
// checkout still builds. A phone that has the app installed under one signing key can't update to a build signed with another:
// moving to a release key means uninstalling and reinstalling once (see docs/INSTALLATION.md, "Signing the Android app").
val keyProps = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

android {
    namespace = "com.taisamaa.moneyman"
    // file_picker requires compileSdk >= 36; pin it explicitly rather than
    // relying on Flutter's default (34).
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // AGP 8+ disables resValue generation by default; the "environment"
    // flavors below rely on it for a per-flavor app_name.
    buildFeatures {
        resValues = true
    }

    defaultConfig {
        applicationId = "com.taisamaa.moneyman"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // local_auth biometric (BiometricPrompt) + flutter_secure_storage need 23+.
        minSdk = maxOf(flutter.minSdkVersion, 23)
        // Cap targetSdk at 35 (Android 15). compileSdk stays 36 (file_picker
        // needs it), but targeting 36 (Android 16) makes PackageManager on
        // API-35 devices/emulators fail to register the app's components
        // (launcher activity "does not exist"), so the app won't start there.
        // 35 is fully compatible and installs/launches on both 15 and 16.
        targetSdk = minOf(flutter.targetSdkVersion, 35)
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Two installable variants that coexist on the same device (different
    // applicationId = different app slot), so a sandbox-Plaid test instance
    // never overwrites the production install. Neither flavor changes any
    // Dart code or entry point — both still build from lib/main.dart; only
    // the app identity (id/name) differs. AndroidManifest.xml's
    // android:label references @string/app_name, resolved per-flavor below.
    // Build with: flutter build apk --release --flavor prod
    //             flutter build apk --release --flavor dev
    flavorDimensions += "environment"
    productFlavors {
        create("prod") {
            dimension = "environment"
            // Unchanged — existing installs on this applicationId upgrade in place.
            applicationId = "com.taisamaa.moneyman"
            resValue("string", "app_name", "MoneyMan")
        }
        create("dev") {
            dimension = "environment"
            // Different applicationId = a separate app slot on the device,
            // installs alongside the prod flavor rather than replacing it.
            applicationId = "com.taisamaa.moneyman.dev"
            resValue("string", "app_name", "MoneyMan Dev")
            versionNameSuffix = "-dev"
        }
    }

    signingConfigs {
        if (keyProps.containsKey("storeFile")) {
            create("release") {
                storeFile = file(keyProps.getProperty("storeFile"))
                storePassword = keyProps.getProperty("storePassword")
                keyAlias = keyProps.getProperty("keyAlias")
                keyPassword = keyProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // The release key when android/key.properties exists, else the debug key (so a plain checkout still builds).
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
            // Disable code/resource shrinking. R8 was stripping classes that
            // plugins (WorkManager/Room via file_picker) load reflectively at
            // startup, crashing the release build. Disabling is the safe choice
            // for a personal sideloaded app where APK size isn't critical.
            isMinifyEnabled = false
            isShrinkResources = false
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
