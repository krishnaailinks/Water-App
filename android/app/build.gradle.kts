import java.util.Properties

// Release signing details, kept outside version control. A build on a machine
// without key.properties still works: it falls back to the debug key below,
// which is what keeps `flutter run --release` usable during development while
// making a genuinely signed build a matter of dropping one file in place.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) {
        file.inputStream().use { load(it) }
    }
}
val hasReleaseKeystore = keystoreProperties.getProperty("storeFile")?.let { path ->
    val f = file(path)
    f.exists() || rootProject.file(path).exists()
} ?: false

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

flutter {
    source = "../.."
}

android {
    namespace = "com.krishnaailinks.marutiwater"
    // Pinned rather than taken from flutter.compileSdkVersion so that a
    // Flutter upgrade cannot move it on its own. targetSdk cannot exceed
    // compileSdk, and targetSdk is pinned to 36 below for the Play
    // requirement.
    compileSdk = 36
    // ndkVersion is deliberately not pinned. AGP resolves its own default NDK
    // (28.2.13676358 for AGP 9.3.1) and fails configuration if that exact
    // version is missing, so pinning a different one only adds a second NDK to
    // install:
    //
    //   Android sdkmanager did not install NDK 27.0.12077973
    //
    // Nothing here compiles native code; the NDK is reached only to strip
    // symbols from the prebuilt .so files the engine and plugins ship.

    lint {
        // lintVital runs on every release build and analyses the plugin
        // modules as well as this one. On a machine this size it is the
        // largest single consumer in the build and falls over before it
        // reports anything:
        //
        //   java.io.FileNotFoundException: ...\CompressError.kt
        //   (Insufficient system resources exist to complete the requested
        //   service)
        //
        // Nothing it checks gates shipping a Flutter app, and `flutter
        // analyze` already covers the Dart side. Run `gradlew :app:lint` by
        // hand when the Android layer changes.
        checkReleaseBuilds = false
    }

    buildFeatures {
        // AGP 9 turns resValues off by default. Both flavours declare
        // app_name through resValue and the manifest reads it as
        // @string/app_name, so without this the build fails at configuration
        // with "Product Flavor dev contains custom resource values, but the
        // feature is disabled."
        resValues = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.krishnaailinks.marutiwater"
        minSdk = flutter.minSdkVersion
        // Pinned rather than taken from flutter.targetSdkVersion. Google Play
        // requires API 36 for every new app and every update, so a build left
        // on whatever the toolchain happens to default to would be rejected at
        // upload with no local signal at all.
        targetSdk = 36
        versionCode = flutter.versionCode
        // The build number, not just the semantic version. Flutter drops the
        // "+n" from versionName, so Android's app info showed 0.1.0 for every
        // build ever made while the app's own More screen showed 0.1.0+2 --
        // two answers to "which build is this?", and the one a person reaches
        // for first was the useless one. They agree now.
        versionName = "${flutter.versionName}+${flutter.versionCode}"
    }

    // Two environments, two application ids, so the client's live app and a
    // test build can sit on one phone at the same time. The Supabase project
    // each one talks to is NOT decided here -- it comes from
    // --dart-define-from-file, and Env.isFlavorConsistent refuses to start a
    // build whose two halves disagree.
    flavorDimensions += "env"

    productFlavors {
        create("dev") {
            dimension = "env"
            val cameraTest = project.findProperty("target")?.toString()
                ?.endsWith("main_camera_test.dart") == true
            applicationIdSuffix = if (cameraTest) ".dev.camera3" else ".dev"
            versionNameSuffix = "-dev"
            resValue("string", "app_name", if (cameraTest) "Maruti Water Test 3" else "Maruti Water Test")
        }
        create("prod") {
            dimension = "env"
            resValue("string", "app_name", "Maruti Water")
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                // No keystore on this machine. Debug keys keep the build
                // running, but the output is NOT distributable.
                logger.warn(
                    "android/key.properties not found: signing the release " +
                        "build with debug keys. This APK cannot be published."
                )
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

// Replaces the android.kotlinOptions block, which Kotlin 2.4 deprecated to
// error level: the build does not compile at all while it is present.
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // mobile_scanner 5.2.3 bundles a 4 KB-aligned arm64 decoder in 17.2.
    // Keep scanning offline and support devices with 16 KB memory pages.
    implementation("com.google.mlkit:barcode-scanning:17.3.0")
    implementation("com.google.zxing:core:3.5.3")
    testImplementation("junit:junit:4.13.2")
    // The CameraX 1.3.3 image processor is also limited to 4 KB.
    implementation("androidx.camera:camera-camera2:1.4.2")
    implementation("androidx.camera:camera-lifecycle:1.4.2")
    implementation("androidx.camera:camera-view:1.4.2")
    implementation("androidx.camera:camera-mlkit-vision:1.4.2")
}

// Only configure the flavour actually being built.
//
// WHY THIS IS HERE
//
// The Flutter Gradle plugin creates one compileFlutterBuild<Variant> task per
// variant, and every one of them regenerates lib/l10n/generated/, because
// pubspec.yaml sets `generate: true`. With a single flavour nobody noticed.
// With dev and prod, two tasks declare the same three files as their output,
// and `flutter build appbundle` fails at configuration time:
//
//   Task ':app:compileFlutterBuildProdRelease' uses this output of task
//   ':app:compileFlutterBuildDevRelease' without declaring an explicit or
//   implicit dependency.
//
// Two obvious fixes do not work. mustRunAfter does not settle it, because the
// complaint is about two tasks owning the same files rather than about their
// order; and the generated directory cannot move out of the way, because
// `flutter gen-l10n` refuses to run at all unless `generate: true` is set, which
// is the very flag that creates the overlap.
//
// What does settle it is not configuring the other flavour. A build of the dev
// bundle has no business creating prod tasks, the two variants share nothing
// but that generated directory, and with only one of them present there is
// nothing left to collide. The flavour is read from the requested task name —
// `bundleDevRelease`, `assembleProdRelease` — which is what the Flutter tool
// invokes.
//
// Deliberately conservative: if the task names name no flavour, or name both,
// every variant stays enabled and Android Studio's sync sees the whole project.
androidComponents {
    val requested = gradle.startParameter.taskNames
        .joinToString(" ")
        .lowercase()
    val named = listOf("dev", "prod").filter { requested.contains(it) }

    if (named.size == 1) {
        val keep = named.single()
        beforeVariants { variant ->
            if (!variant.flavorName.equals(keep, ignoreCase = true)) {
                variant.enable = false
            }
        }
    }
}
