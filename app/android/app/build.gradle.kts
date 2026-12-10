import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: android/key.properties (storeFile, storePassword, keyAlias, keyPassword) when present,
// otherwise the debug key so `flutter build apk --release` works out of the box.
val keyProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) f.inputStream().use { load(it) }
}

// On-device .NET, prepared by scripts/prepare-android-runtime.sh. The native host and OpenSSL go in as native
// libraries, so the installer extracts them where Android allows executing them; each ABI's server archive and
// runtime manifest (the runtime itself is downloaded on first start) go in as assets, only for the ABIs being built
// (flutter build apk --target-platform android-arm64 → arm64 only).
val dotnetOut = rootProject.file("dotnet/out")
val dotnetAbis = mapOf("android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
val targetPlatforms = (project.findProperty("target-platform") as String?)?.split(",") ?: dotnetAbis.keys.toList()

android {
    namespace = "dev.dotpad.dotpad"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.dotpad.dotpad"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (keyProperties.containsKey("storeFile")) {
            create("release") {
                storeFile = rootProject.file(keyProperties.getProperty("storeFile"))
                storePassword = keyProperties.getProperty("storePassword")
                keyAlias = keyProperties.getProperty("keyAlias")
                keyPassword = keyProperties.getProperty("keyPassword")
            }
        }
    }

    sourceSets.getByName("main") {
        jniLibs.srcDir(dotnetOut.resolve("jniLibs"))
        for ((platform, abi) in dotnetAbis) {
            if (platform in targetPlatforms) assets.srcDir(dotnetOut.resolve("assets/$abi"))
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            // Only native code for the ABIs being built (one APK per ABI, see scripts/build-android.sh): otherwise the
            // installer may pick an ABI that has plugin libraries but no Flutter engine or .NET host.
            if (project.hasProperty("target-platform") && !project.hasProperty("split-per-abi")) {
                val abis = mapOf("android-arm" to "armeabi-v7a", "android-arm64" to "arm64-v8a", "android-x64" to "x86_64")
                for ((platform, abi) in abis) {
                    if (platform !in targetPlatforms) excludes += "lib/$abi/**"
                }
            }
        }
    }

    androidResources {
        noCompress += "zip"
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
