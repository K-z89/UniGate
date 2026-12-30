package com.unigate.app

import com.unigate.mobile.Mobile
import com.unigate.mobile.SocketProtector
import org.json.JSONArray
import org.json.JSONObject

class CoreUnavailableException(val code: String, message: String) :
    Exception(message)

/**
 * Direct link to the gomobile-bound Go core.
 *
 * The AAR is produced by `scripts/build_android_core.sh`
 * (`gomobile bind -javapkg=com.unigate ./mobile`, package `core/mobile`),
 * which generates `com.unigate.mobile.Mobile` with static methods mirroring
 * the Go functions in `core/mobile/mobile.go`: start, stop, switchNode,
 * reload, version, setSocketProtector, startTun, statusJSON, statsJSON,
 * probeJSON, parseImportJSON,
 * buildConfigJSON, registerWarpJSON, importWarpLicenseJSON. Every call
 * returns the JSON envelope `{"ok":bool,"data":...}` /
 * `{"ok":false,"error":{"code","message"}}`; this object unwraps it and
 * surfaces failures as [CoreUnavailableException] with the core's code.
 *
 * This source set is only compiled when `android/app/libs/unigate.aar`
 * (or `unigate-core.aar`) exists; see `android/app/build.gradle.kts`. The
 * `coreStub` source set provides the same API for core-less debug builds.
 */
object CoreEngine {
    val isAvailable: Boolean = true

    private fun unwrap(envelopeJson: String?): String {
        if (envelopeJson.isNullOrEmpty()) {
            throw CoreUnavailableException(
                "bad_response",
                "Go core returned an empty payload."
            )
        }
        val envelope = try {
            JSONObject(envelopeJson)
        } catch (e: Exception) {
            throw CoreUnavailableException(
                "bad_response",
                "Go core returned a non-JSON payload."
            )
        }
        if (!envelope.has("ok")) return envelopeJson
        if (envelope.optBoolean("ok")) {
            val data = envelope.opt("data")
            return data?.toString() ?: "{}"
        }
        val error = envelope.optJSONObject("error")
        throw CoreUnavailableException(
            error?.optString("code")?.takeIf { it.isNotEmpty() } ?: "core_error",
            error?.optString("message")?.takeIf { it.isNotEmpty() }
                ?: "core call failed"
        )
    }

    fun parseImport(raw: String): String = unwrap(Mobile.parseImportJSON(raw))

    fun buildConfig(settingsJson: String): String =
        unwrap(Mobile.buildConfigJSON(settingsJson))

    fun start(configJson: String) {
        unwrap(Mobile.start(configJson))
    }

    fun stop() {
        unwrap(Mobile.stop())
    }

    fun switchNode(tag: String) {
        unwrap(Mobile.switchNode(tag))
    }

    fun status(): String = unwrap(Mobile.statusJSON())

    fun probe(nodesJson: String, kind: String): String {
        // Probe sockets must bypass a running VPN or they route into
        // the TUN and every node reports timeout. Register the live
        // service's protect() when the tunnel is up; clear any stale
        // protector (capturing a destroyed service) when it is not.
        val service = UniGateVpnService.activeInstance
        if (UniGateVpnService.startState == UniGateVpnService.STATE_STARTING) {
            // A connect is registering its protector right now;
            // clearing/replacing it mid-start could strip socket
            // protection from the starting core. Probe unprotected
            // this once (own package is excluded from the VPN).
        } else if (service != null && UniGateVpnService.isTunnelRunning()) {
            unwrap(
                Mobile.setSocketProtector(
                    object : SocketProtector {
                        override fun protect(fd: Long): Boolean =
                            service.protectSocket(fd.toInt())
                    }
                )
            )
        } else {
            clearProtector()
        }
        val payload = JSONObject()
            .put("mode", kind)
            .put("nodes", JSONArray(nodesJson))
            .toString()
        return unwrap(Mobile.probeJSON(payload))
    }

    fun stats(): String = unwrap(Mobile.statsJSON())

    fun registerWarp(): String {
        // Empty account path: the core returns the account JSON and the app
        // stores it in flutter_secure_storage; nothing is written to disk
        // by the core and the payload is never logged.
        return unwrap(Mobile.registerWarpJSON(""))
    }

    fun version(): String = unwrap(Mobile.version())

    /** Removes the registered socket protector, if any. */
    fun clearProtector() {
        try {
            unwrap(Mobile.clearSocketProtector())
        } catch (e: CoreUnavailableException) {
            // Clearing is best-effort cleanup.
        }
    }

    /**
     * Starts the core on the TUN [fd] established by [UniGateVpnService].
     * [protector] wraps `VpnService.protect` so outbound sockets bypass
     * the tunnel; it is registered with the core before start. The core
     * duplicates [fd], so the service may close its copy afterwards.
     */
    fun startTun(fd: Int, configJson: String, protector: (Long) -> Boolean): String {
        unwrap(
            Mobile.setSocketProtector(
                object : SocketProtector {
                    override fun protect(fd: Long): Boolean = protector(fd)
                }
            )
        )
        // Returns the core status JSON (last_start_ms, degraded
        // flag) for connect diagnostics.
        return unwrap(Mobile.startTun(fd.toLong(), configJson))
    }
}
