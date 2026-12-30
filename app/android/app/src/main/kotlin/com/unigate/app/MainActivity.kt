package com.unigate.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

class MainActivity : FlutterActivity() {
    // Core calls can block (subscription fetch, probing, WARP
    // registration, engine start), so they run off the platform
    // thread; results are posted back to the main thread as
    // MethodChannel requires. A cached pool, not a single thread: a
    // 120s probe queued ahead of buildConfig made connect look hung
    // and the whole app slow. The Go bridge is concurrency-safe.
    private val coreExecutor = Executors.newCachedThreadPool()

    // Separate executor for connect/disconnect confirmation waits, so
    // a long core call cannot delay the connect result.
    private val vpnExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val generationCounter = AtomicLong(0)

    // Connect held while the system VPN-permission dialog is up. The
    // result completes exactly once when the user answers; previously
    // the first connect always errored and needed a second tap.
    private var pendingConfig: String? = null
    private var pendingResult: OnceResult? = null

    /** MethodChannel.Result that completes at most once, on main. */
    private inner class OnceResult(private val result: MethodChannel.Result) {
        private val done = AtomicBoolean(false)

        fun success(value: Any?) {
            if (done.compareAndSet(false, true)) {
                mainHandler.post { result.success(value) }
            }
        }

        fun error(code: String, message: String, details: Any?) {
            if (done.compareAndSet(false, true)) {
                mainHandler.post { result.error(code, message, details) }
            }
        }
    }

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
        pendingResult?.error(
            "activity_destroyed",
            "Connect was interrupted by the app closing.",
            UniGateVpnService.lastDiagnostics
        )
        pendingResult = null
        pendingConfig = null
        coreExecutor.shutdown()
        vpnExecutor.shutdown()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != VPN_REQUEST_CODE) return
        val config = pendingConfig
        val result = pendingResult
        pendingConfig = null
        pendingResult = null
        if (result == null) return
        if (resultCode == RESULT_OK && config != null) {
            dispatchStart(config, result, "permission=granted_after_dialog")
        } else {
            result.error(
                "vpn_permission_denied",
                "VPN permission was not granted; UniGate cannot connect without it.",
                "permission=denied"
            )
        }
    }

    /**
     * Starts the VPN service and only reports success to Dart once
     * the Go core has actually started on the TUN fd for this exact
     * connect generation. Every path completes the result exactly
     * once, with step diagnostics as error details / success value,
     * inside a bounded time: permission denial, foreground-service
     * start failure, core error, or timeout (which also tears the
     * orphan tunnel down instead of leaving it running behind a
     * disconnected UI).
     */
    private fun startVpn(call: MethodCall, result: MethodChannel.Result) {
        val once = OnceResult(result)
        val config = call.argument<String>("configJson") ?: ""
        if (config.isEmpty()) {
            once.error("invalid_config", "Empty core config.", "config=empty")
            return
        }
        requestNotificationPermission()
        val prepare = try {
            VpnService.prepare(this)
        } catch (e: Exception) {
            once.error(
                "vpn_prepare_failed",
                e.message ?: "VpnService.prepare failed",
                "permission=prepare_failed"
            )
            return
        }
        if (prepare != null) {
            if (pendingResult != null) {
                once.error(
                    "vpn_permission_pending",
                    "VPN permission dialog is already open.",
                    "permission=dialog_already_open"
                )
                return
            }
            pendingConfig = config
            pendingResult = once
            try {
                startActivityForResult(prepare, VPN_REQUEST_CODE)
            } catch (e: Exception) {
                pendingConfig = null
                pendingResult = null
                once.error(
                    "vpn_permission_failed",
                    e.message ?: "Could not open VPN permission dialog",
                    "permission=dialog_failed"
                )
            }
            return
        }
        dispatchStart(config, once, "permission=already_granted")
    }

    private fun dispatchStart(config: String, once: OnceResult, permissionStep: String) {
        val generation = generationCounter.incrementAndGet()
        UniGateVpnService.startGeneration = generation
        UniGateVpnService.startState = UniGateVpnService.STATE_STARTING
        UniGateVpnService.startError = null
        UniGateVpnService.lastDiagnostics = "$permissionStep generation=$generation"
        val intent = Intent(this, UniGateVpnService::class.java)
            .putExtra(UniGateVpnService.EXTRA_CONFIG, config)
            .putExtra(UniGateVpnService.EXTRA_GENERATION, generation)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (e: Exception) {
            // ForegroundServiceStartNotAllowedException and friends
            // used to crash/hang the connect with no result at all.
            UniGateVpnService.startState = UniGateVpnService.STATE_ERROR
            UniGateVpnService.startError =
                "foreground_start_failed: ${e.message ?: e.javaClass.simpleName}"
            once.error(
                "foreground_start_failed",
                e.message ?: "Could not start the VPN foreground service",
                UniGateVpnService.lastDiagnostics +
                    " foreground_service=failed:${e.javaClass.simpleName}"
            )
            return
        }
        vpnExecutor.execute {
            val deadline = System.currentTimeMillis() + START_TIMEOUT_MS
            while (System.currentTimeMillis() < deadline) {
                if (UniGateVpnService.startGeneration == generation) {
                    when (UniGateVpnService.startState) {
                        UniGateVpnService.STATE_RUNNING -> {
                            once.success(UniGateVpnService.lastDiagnostics)
                            return@execute
                        }
                        UniGateVpnService.STATE_ERROR -> {
                            val raw = UniGateVpnService.startError
                                ?: "core_start_failed: core failed to start"
                            val code = raw.substringBefore(": ", "core_start_failed")
                                .takeIf { it.matches(Regex("[a-z_]+")) }
                                ?: "core_start_failed"
                            val message = raw.substringAfter(": ", raw)
                            once.error(code, message, UniGateVpnService.lastDiagnostics)
                            return@execute
                        }
                    }
                }
                Thread.sleep(100)
            }
            // Bounded: never leave an orphan tunnel behind a failed
            // connect. The Go start is itself deadline-bounded, so
            // reaching here means the service/core wedged.
            UniGateVpnService.activeInstance?.requestDisconnect()
            once.error(
                "core_start_timeout",
                "Core did not confirm start within ${START_TIMEOUT_MS / 1000}s; " +
                    "the tunnel was torn down. See Diagnostics for the stuck step.",
                UniGateVpnService.lastDiagnostics + " wait=timeout"
            )
        }
    }

    /** Disconnects and waits until the service reports idle/error. */
    private fun stopVpn(result: MethodChannel.Result) {
        val once = OnceResult(result)
        if (UniGateVpnService.startState == UniGateVpnService.STATE_IDLE ||
            UniGateVpnService.startState == UniGateVpnService.STATE_ERROR
        ) {
            UniGateVpnService.startState = UniGateVpnService.STATE_IDLE
            once.success(UniGateVpnService.lastDiagnostics)
            return
        }
        val intent = Intent(this, UniGateVpnService::class.java)
            .setAction(UniGateVpnService.ACTION_DISCONNECT)
        try {
            startService(intent)
        } catch (e: Exception) {
            // Background-start restrictions: ask the live service
            // directly instead of failing the disconnect.
            val service = UniGateVpnService.activeInstance
            if (service == null) {
                once.error(
                    "core_stop_failed",
                    e.message ?: "Could not reach the VPN service",
                    UniGateVpnService.lastDiagnostics
                )
                return
            }
            service.requestDisconnect()
        }
        vpnExecutor.execute {
            val deadline = System.currentTimeMillis() + STOP_TIMEOUT_MS
            while (System.currentTimeMillis() < deadline) {
                val state = UniGateVpnService.startState
                if (state == UniGateVpnService.STATE_IDLE ||
                    state == UniGateVpnService.STATE_ERROR
                ) {
                    UniGateVpnService.startState = UniGateVpnService.STATE_IDLE
                    once.success(UniGateVpnService.lastDiagnostics)
                    return@execute
                }
                Thread.sleep(100)
            }
            once.error(
                "core_stop_timeout",
                "Core did not confirm stop within ${STOP_TIMEOUT_MS / 1000}s.",
                UniGateVpnService.lastDiagnostics + " stop_wait=timeout"
            )
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < 33) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        // Non-blocking: the foreground service runs either way, this
        // only makes its notification (and Disconnect action) visible.
        try {
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_REQUEST_CODE
            )
        } catch (e: Exception) {
            // Cosmetic only; never block connect on it.
        }
    }

    private fun runCore(call: MethodCall, result: MethodChannel.Result) {
        val once = OnceResult(result)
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
                once.success(value)
            } catch (e: CoreUnavailableException) {
                once.error(e.code, e.message ?: e.code, null)
            } catch (e: Exception) {
                once.error("core_error", e.message ?: "core call failed", null)
            }
        }
    }

    companion object {
        private const val VPN_REQUEST_CODE = 1002
        private const val NOTIFICATION_REQUEST_CODE = 1003

        // Core start includes a possible first-run remote rule-set
        // download through the proxy; the Go side bounds the whole
        // start at 60s (25s rule-set attempt + degraded retry).
        private const val START_TIMEOUT_MS = 70_000L
        private const val STOP_TIMEOUT_MS = 15_000L
    }
}
