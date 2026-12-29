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
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unigate/core")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> startVpn(call, result)
                    "stop" -> {
                        val intent = Intent(this, UniGateVpnService::class.java)
                            .setAction(UniGateVpnService.ACTION_DISCONNECT)
                        startService(intent)
                        result.success(null)
                    }
                    "parseImport", "buildConfig", "switchNode", "status",
                    "probe", "stats", "registerWarp" -> runCore(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        coreExecutor.shutdown()
        super.onDestroy()
    }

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
        val intent = Intent(this, UniGateVpnService::class.java)
            .putExtra(UniGateVpnService.EXTRA_CONFIG, config)
            .putExtra(
                UniGateVpnService.EXTRA_GAMING,
                config.contains("\"gaming\"") &&
                    config.contains("\"enabled\":true")
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        result.success(null)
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
    }
}
