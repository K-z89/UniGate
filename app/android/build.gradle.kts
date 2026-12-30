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
            // Old plugins also compile Java/Kotlin at mismatched JVM
            // targets (file_picker: Java 11, Kotlin 1.8), which Gradle 9
            // rejects with "Inconsistent JVM-target compatibility".
            // Align every library module on Java 17 like the app.
            androidExtension.compileOptions.sourceCompatibility =
                JavaVersion.VERSION_17
            androidExtension.compileOptions.targetCompatibility =
                JavaVersion.VERSION_17
        }
        // Reflective: the Kotlin Gradle plugin types are not on the
        // root project's script classpath.
        tasks.configureEach {
            if (name.startsWith("compile") && name.endsWith("Kotlin")) {
                val options = try {
                    javaClass.getMethod("getCompilerOptions").invoke(this)
                } catch (e: Exception) {
                    null
                }
                val jvmTarget = try {
                    options?.javaClass?.getMethod("getJvmTarget")
                        ?.invoke(options)
                } catch (e: Exception) {
                    null
                }
                val jvm17 = try {
                    val cls = Class.forName(
                        "org.jetbrains.kotlin.gradle.dsl.JvmTarget"
                    )
                    cls.getField("JVM_17").get(null)
                } catch (e: Exception) {
                    null
                }
                if (jvmTarget != null && jvm17 != null) {
                    try {
                        jvmTarget.javaClass
                            .getMethod("set", Any::class.java)
                            .invoke(jvmTarget, jvm17)
                    } catch (e: Exception) {
                        // Older Kotlin plugin without compilerOptions DSL;
                        // its kotlinOptions jvmTarget is left as declared.
                    }
                }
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
