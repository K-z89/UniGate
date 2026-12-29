package com.unigate.app

import java.lang.reflect.InvocationTargetException

class CoreUnavailableException(val code: String, message: String) : Exception(message)

object CoreEngine {
    private const val GOMOBILE_CLASS = "unigate.core.Core"

    private fun coreClass(): Class<*> {
        return try {
            Class.forName(GOMOBILE_CLASS)
        } catch (e: ClassNotFoundException) {
            throw CoreUnavailableException(
                "core_unavailable",
                "Go core AAR is not bundled in this build. " +
                    "Run app/scripts/build_android_core.sh and add the AAR " +
                    "to android/app/libs, then wire the TODO integration " +
                    "points in CoreEngine."
            )
        }
    }

    private fun callStatic(name: String, vararg args: Any?): Any? {
        val method = coreClass().methods.firstOrNull { it.name == name }
            ?: throw CoreUnavailableException(
                "core_unavailable",
                "Go core method $name is not present in the bundled AAR."
            )
        return try {
            method.invoke(null, *args)
        } catch (e: InvocationTargetException) {
            throw CoreUnavailableException(
                "core_error",
                e.targetException?.message ?: "core call failed"
            )
        }
    }

    fun parseImport(raw: String): String =
        callStatic("parseImport", raw) as? String
            ?: throw CoreUnavailableException("bad_response", "parseImport returned no JSON")

    fun buildConfig(settingsJson: String): String =
        callStatic("buildConfig", settingsJson) as? String
            ?: throw CoreUnavailableException("bad_response", "buildConfig returned no JSON")

    fun start(configJson: String) {
        callStatic("start", configJson)
    }

    fun stop() {
        callStatic("stop")
    }

    fun switchNode(tag: String) {
        callStatic("switchNode", tag)
    }

    fun status(): String =
        callStatic("status") as? String
            ?: throw CoreUnavailableException("bad_response", "status returned no JSON")

    fun probe(nodesJson: String, kind: String): String =
        callStatic("probe", nodesJson, kind) as? String
            ?: throw CoreUnavailableException("bad_response", "probe returned no JSON")

    fun stats(): String =
        callStatic("stats") as? String
            ?: throw CoreUnavailableException("bad_response", "stats returned no JSON")

    fun registerWarp(): String =
        callStatic("registerWarp") as? String
            ?: throw CoreUnavailableException("bad_response", "registerWarp returned no JSON")

    fun startTun(fd: Int, configJson: String) {
        callStatic("startTun", fd, configJson)
    }

    fun protectSocket(fd: Int): Boolean {
        return callStatic("protectSocket", fd) as? Boolean ?: false
    }
}
