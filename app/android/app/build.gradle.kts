import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Go core (gomobile) AAR, produced by scripts/build_android_core.sh:
//   gomobile bind -javapkg=com.unigate -o app/android/app/libs/unigate.aar ./mobile
// `unigate-core.aar` is accepted as a legacy filename. When the AAR is
// present the real CoreEngine (src/coreReal, direct com.unigate.mobile.Mobile
// calls) is compiled and the AAR is linked; when it is absent a compile-safe
// stub (src/coreStub) keeps debug builds working with structured
// `core_unavailable` errors, and release builds fail fast with instructions
// instead of silently shipping a core-less APK.
val coreAar: File? = listOf("libs/unigate.aar", "libs/unigate-core.aar")
    .map { file(it) }
    .firstOrNull { it.exists() }
val allowMissingCore = (findProperty("allowMissingCore") as String?) == "true"

if (coreAar == null) {
    val message = "UniGate Go core AAR not found in android/app/libs " +
        "(looked for unigate.aar, unigate-core.aar). Run " +
        "scripts/build_android_core.sh first (needs Go, gomobile and the " +
        "Android NDK), or pass -PallowMissingCore=true for a core-less build."
    val isReleaseBuild = gradle.startParameter.taskNames.any {
        it.contains("Release") || it.contains("release")
    }
    if (isReleaseBuild && !allowMissingCore) {
        throw GradleException(message)
    }
    logger.warn("WARNING: $message Debug builds will use the core stub.")
}

repositories {
    flatDir {
        dirs("libs")
    }
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

android {
    namespace = "com.unigate.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.unigate.app"
        // gomobile bind uses -androidapi 24; never go below it.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // No ndk.abiFilters here: AGP rejects it together with the
        // splits.abi configuration that `flutter build apk
        // --split-per-abi` sets ("Conflicting configuration ... in ndk
        // abiFilters cannot be present when splits abi filters are
        // set"). Split builds restrict ABIs themselves, and Flutter
        // sets abiFilters automatically for non-split release builds.
        // The gomobile AAR ships arm64-v8a, armeabi-v7a and x86_64.
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")
                    ?.let { file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            // Explicitly no R8/minify: gomobile JNI reflection and
            // the Go-invoked SocketProtector interface break
            // silently under obfuscation, and a shrunk-but-dead VPN
            // is worse than a larger APK. proguard-rules.pro carries
            // the keep rules required before flipping this on.
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            // Real signing when android/key.properties exists (CI writes it
            // from secrets); debug keys otherwise so local release builds
            // still run. Never ship a debug-signed APK publicly.
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    sourceSets {
        getByName("main") {
            java.srcDirs(
                "src/main/java",
                "src/main/kotlin",
                if (coreAar != null) {
                    "src/coreReal/kotlin"
                } else {
                    "src/coreStub/kotlin"
                }
            )
        }
    }

    packaging {
        jniLibs {
            // gomobile ships libgojni.so per ABI inside the AAR.
            useLegacyPackaging = true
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

dependencies {
    if (coreAar != null) {
        implementation(files(coreAar))
    }
}
