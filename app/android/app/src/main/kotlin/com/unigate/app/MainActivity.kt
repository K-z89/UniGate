package com.unigate.app

import android.content.Intent
import android.os.Build
import android.net.VpnService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "unigate/core")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "parseImport" -> result.success(
                            CoreEngine.parseImport(call.argument<String>("raw") ?: "")
                        )
                        "buildConfig" -> result.success(
                            CoreEngine.buildConfig(
                                call.argument<String>("settingsJson") ?: "{}"
                            )
                        )
                        "start" -> {
                            val config = call.argument<String>("configJson") ?: ""
                            val prepare = VpnService.prepare(this)
                            if (prepare != null) {
                                startActivityForResult(prepare, VPN_REQUEST_CODE)
                                result.error(
                                    "vpn_permission_required",
                                    "Grant VPN permission, then connect again.",
                                    null
                                )
                            } else {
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
                        }
                        "stop" -> {
                            val intent = Intent(this, UniGateVpnService::class.java)
                                .setAction(UniGateVpnService.ACTION_DISCONNECT)
                            startService(intent)
                            result.success(null)
                        }
                        "switchNode" -> {
                            CoreEngine.switchNode(call.argument<String>("tag") ?: "")
                            result.success(null)
                        }
                        "status" -> result.success(CoreEngine.status())
                        "probe" -> result.success(
                            CoreEngine.probe(
                                call.argument<String>("nodesJson") ?: "[]",
                                call.argument<String>("kind") ?: "tcp"
                            )
                        )
                        "stats" -> result.success(CoreEngine.stats())
                        "registerWarp" -> result.success(CoreEngine.registerWarp())
                        else -> result.notImplemented()
                    }
                } catch (e: CoreUnavailableException) {
                    result.error(e.code, e.message, null)
                }
            }
    }

    companion object {
        private const val VPN_REQUEST_CODE = 1002
    }
}
