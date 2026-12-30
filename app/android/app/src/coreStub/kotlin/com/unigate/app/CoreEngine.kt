package com.unigate.app

class CoreUnavailableException(val code: String, message: String) :
    Exception(message)

/**
 * Compile-safe stand-in compiled only when the gomobile AAR is absent
 * (see `android/app/build.gradle.kts`). It exists so debug builds and
 * `flutter analyze`-style workflows work without the Go toolchain; every
 * call fails with the structured `core_unavailable` error. Release builds
 * refuse to build in this state unless `-PallowMissingCore=true` is set.
 * The real implementation lives in `src/coreReal`.
 */
object CoreEngine {
    val isAvailable: Boolean = false

    private fun unavailable(): Nothing = throw CoreUnavailableException(
        "core_unavailable",
        "Go core AAR is not bundled in this build. Run " +
            "scripts/build_android_core.sh (writes " +
            "app/android/app/libs/unigate.aar), then rebuild."
    )

    fun parseImport(raw: String): String = unavailable()

    fun buildConfig(settingsJson: String): String = unavailable()

    fun start(configJson: String) {
        unavailable()
    }

    fun stop() {
        // Stopping a core that was never bundled is a no-op.
    }

    fun switchNode(tag: String) {
        unavailable()
    }

    fun status(): String = unavailable()

    fun probe(nodesJson: String, kind: String): String = unavailable()

    fun stats(): String = unavailable()

    fun registerWarp(): String = unavailable()

    fun version(): String = unavailable()

    fun startTun(fd: Int, configJson: String, protector: (Long) -> Boolean): String {
        unavailable()
    }

    fun clearProtector() {
        // No core, no protector to clear.
    }
}
