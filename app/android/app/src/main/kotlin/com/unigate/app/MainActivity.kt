package com.unigate.app

import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    // Core calls can block (subscription fetch, probing, WARP registration,
    // engine start), so they run off the platform thread; results are
    // posted back to the main thread as MethodChannel requires.
    private val coreExecutor = Executors.newSingleThreadExecutor()

    // Separate executor for connect/disconnect confirmation waits, so a
    // long probe on coreExecutor cannot delay the connect result.
    private val vpnExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unigate/core")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> startVpn(call, result)
                    "stop" -> stopVpn(result)
                    "parseImport", "buildConfig", "switchNode", "status",
                    "probe", "stats", "registerWarp" -> runCore(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        coreExecutor.shutdown()
        vpnExecutor.shutdown()
        super.onDestroy()
    }

    /**
     * Starts the VPN service and only reports success to Dart once the
     * Go core has actually started on the TUN fd. Previously this
     * returned success as soon as the intent was sent, so the UI
     * showed Connected (timer running, zero traffic) even when the
     * core had failed to start behind the established TUN.
     */
    private fun startVpn(call: MethodCall, result: MethodChannel.Result) {
        val config = call.argument<String>("configJson") ?: ""
        val prepare = VpnService.prepare(this)
        if (prepare != null) {
            startActivityForResult(prepare, VPN_REQUEST_CODE)
            result.error(
                "vpn_permission_required",
                "Grant VPN permission, then connect again.",
                null
            )
            return
        }
        UniGateVpnService.startState = UniGateVpnService.STATE_STARTING
        UniGateVpnService.startError = null
        val intent = Intent(this, UniGateVpnService::class.java)
            .putExtra(UniGateVpnService.EXTRA_CONFIG, config)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        vpnExecutor.execute {
            val deadline = System.currentTimeMillis() + START_TIMEOUT_MS
            while (System.currentTimeMillis() < deadline) {
                when (UniGateVpnService.startState) {
                    UniGateVpnService.STATE_RUNNING -> {
                        mainHandler.post { result.success(null) }
                        return@execute
                    }
                    UniGateVpnService.STATE_ERROR -> {
                        val message = UniGateVpnService.startError
                            ?: "core failed to start"
                        mainHandler.post {
                            result.error("core_start_failed", message, null)
                        }
                        return@execute
                    }
                }
                Thread.sleep(200)
            }
            mainHandler.post {
                result.error(
                    "core_start_timeout",
                    "Core did not confirm start within " +
                        "${START_TIMEOUT_MS / 1000}s; it may still come up, " +
                        "check the notification or disconnect and retry.",
                    null
                )
            }
        }
    }

    /** Disconnects and waits until the service reports idle. */
    private fun stopVpn(result: MethodChannel.Result) {
        if (UniGateVpnService.startState == UniGateVpnService.STATE_IDLE ||
            UniGateVpnService.startState == UniGateVpnService.STATE_ERROR
        ) {
            UniGateVpnService.startState = UniGateVpnService.STATE_IDLE
            result.success(null)
            return
        }
        val intent = Intent(this, UniGateVpnService::class.java)
            .setAction(UniGateVpnService.ACTION_DISCONNECT)
        startService(intent)
        vpnExecutor.execute {
            val deadline = System.currentTimeMillis() + STOP_TIMEOUT_MS
            while (System.currentTimeMillis() < deadline) {
                if (UniGateVpnService.startState == UniGateVpnService.STATE_IDLE) {
                    mainHandler.post { result.success(null) }
                    return@execute
                }
                Thread.sleep(200)
            }
            mainHandler.post {
                result.error(
                    "core_stop_timeout",
                    "Core did not confirm stop within ${STOP_TIMEOUT_MS / 1000}s.",
                    null
                )
            }
        }
    }

    private fun runCore(call: MethodCall, result: MethodChannel.Result) {
        coreExecutor.execute {
            try {
                val value: Any? = when (call.method) {
                    "parseImport" ->
                        CoreEngine.parseImport(call.argument<String>("raw") ?: "")
                    "buildConfig" -> CoreEngine.buildConfig(
                        call.argument<String>("settingsJson") ?: "{}"
                    )
                    "switchNode" -> {
                        CoreEngine.switchNode(call.argument<String>("tag") ?: "")
                        null
                    }
                    "status" -> CoreEngine.status()
                    "probe" -> CoreEngine.probe(
                        call.argument<String>("nodesJson") ?: "[]",
                        call.argument<String>("kind") ?: "tcp"
                    )
                    "stats" -> CoreEngine.stats()
                    "registerWarp" -> CoreEngine.registerWarp()
                    else -> null
                }
                mainHandler.post { result.success(value) }
            } catch (e: CoreUnavailableException) {
                mainHandler.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("core_error", e.message ?: "core call failed", null)
                }
            }
        }
    }

    companion object {
        private const val VPN_REQUEST_CODE = 1002

        // Core start includes a possible first-run remote rule-set
        // download through the proxy; the Go side allows 60s.
        private const val START_TIMEOUT_MS = 70_000L
        private const val STOP_TIMEOUT_MS = 15_000L
    }
}
