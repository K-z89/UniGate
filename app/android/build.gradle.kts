allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

// Some plugins still declare an old compileSdk (file_picker 8.x uses 34)
// while depending on libraries compiled against the current Flutter
// compileSdk (flutter_plugin_android_lifecycle uses 36). AGP's AAR
// metadata check then fails the release build:
//   Dependency ':flutter_plugin_android_lifecycle' requires libraries
//   and applications that depend on it to compile against version 36
//   or later of the Android APIs. :file_picker is currently compiled
//   against android-34.
// Raise every Android library subproject to at least the app's
// compileSdk so plugin lag cannot break assembleRelease again.
subprojects {
    afterEvaluate {
        val androidExtension = extensions.findByName("android")
        if (androidExtension is com.android.build.api.dsl.LibraryExtension) {
            val flutterExtension =
                rootProject.project(":app").extensions.findByName("flutter")
            val appCompileSdk = try {
                flutterExtension?.javaClass
                    ?.getMethod("getCompileSdkVersion")
                    ?.invoke(flutterExtension) as? Int
            } catch (e: Exception) {
                null
            } ?: 36
            val current = androidExtension.compileSdk ?: 0
            if (current < appCompileSdk) {
                androidExtension.compileSdk = appCompileSdk
            }
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
