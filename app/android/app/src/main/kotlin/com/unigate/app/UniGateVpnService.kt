package com.unigate.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.InetAddress
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

/**
 * Android VPN tunnel owner.
 *
 * The sing-box config (built by the Go core's configbuilder) is the
 * source of truth for TUN addresses, MTU and per-app split rules; this
 * service mirrors them onto [VpnService.Builder] so the platform TUN
 * and the core's tun inbound agree. Previously the Builder hardcoded
 * a single IPv4 address, no IPv6 address despite a ::/0 route, and
 * 1.1.1.1 as DNS — while sing-box expects its DNS hijack addresses
 * (next address after each TUN address, e.g. 172.19.0.2) to be the
 * advertised DNS servers, and the config carried a second IPv6 TUN
 * address the platform interface never had.
 *
 * Start is confirmed, not assumed: [startState] only becomes
 * [STATE_RUNNING] after the Go core's StartTun returns success, and a
 * failed core start tears the TUN down instead of leaving an
 * established interface blackholing all traffic while the UI shows
 * "Connected". MainActivity waits on this state before reporting the
 * connect result to Dart.
 */
class UniGateVpnService : VpnService() {
    private var tunInterface: ParcelFileDescriptor? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val coreExecutor = Executors.newSingleThreadExecutor()
    private var statsPoller: ScheduledExecutorService? = null

    // Connect step diagnostics: "step=+123ms detail" lines published
    // to lastDiagnostics as they happen, so a hang/error reports the
    // exact stuck stage to Dart instead of a silent spinner.
    private var diagStartedAtMs: Long = 0
    private val diagLines = mutableListOf<String>()

    @Synchronized
    private fun diagReset(generation: Long) {
        diagStartedAtMs = System.currentTimeMillis()
        diagLines.clear()
        diagLines.add("generation=$generation")
        lastDiagnostics = diagLines.joinToString(" ")
    }

    @Synchronized
    private fun diag(step: String, detail: String = "") {
        val elapsed = System.currentTimeMillis() - diagStartedAtMs
        diagLines.add(if (detail.isEmpty()) "$step=+${elapsed}ms" else "$step=+${elapsed}ms:$detail")
        lastDiagnostics = diagLines.joinToString(" ")
    }

    /** Direct disconnect for callers that cannot startService. */
    fun requestDisconnect() {
        coreExecutor.execute {
            diag("disconnect_requested")
            stopTunnel()
            stopSelf()
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DISCONNECT -> {
                coreExecutor.execute {
                    stopTunnel()
                    stopSelf()
                }
                return START_NOT_STICKY
            }
            ACTION_SWITCH -> {
                val tag = intent.getStringExtra(EXTRA_TAG)
                if (tag != null) {
                    coreExecutor.execute {
                        try {
                            CoreEngine.switchNode(tag)
                        } catch (e: CoreUnavailableException) {
                            updateNotification("Core unavailable")
                        }
                    }
                }
                return START_STICKY
            }
            else -> {
                val config = intent?.getStringExtra(EXTRA_CONFIG) ?: ""
                val generation = intent?.getLongExtra(EXTRA_GENERATION, 0L) ?: 0L
                diagReset(generation)
                startGeneration = generation
                startState = STATE_STARTING
                startError = null
                try {
                    // Must foreground promptly after
                    // startForegroundService; the (potentially slow)
                    // core start runs on the executor. Explicit
                    // specialUse type on Android 14+ matches the
                    // manifest + FOREGROUND_SERVICE_SPECIAL_USE.
                    if (Build.VERSION.SDK_INT >= 34) {
                        startForeground(
                            NOTIFICATION_ID,
                            buildNotification("Connecting"),
                            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
                        )
                    } else {
                        startForeground(NOTIFICATION_ID, buildNotification("Connecting"))
                    }
                    diag("foreground")
                } catch (e: Exception) {
                    diag("foreground_failed", e.javaClass.simpleName)
                    startState = STATE_ERROR
                    startError = "foreground_start_failed: " +
                        (e.message ?: e.javaClass.simpleName)
                    stopSelf()
                    return START_NOT_STICKY
                }
                coreExecutor.execute { startTunnel(config, generation) }
                return START_STICKY
            }
        }
    }

    /** Runs on [coreExecutor]: core start can block on rule-set fetch. */
    private fun startTunnel(config: String, generation: Long) {
        try {
            // Switching nodes while running is a restart: the running
            // selector only contains the previous config's nodes, and
            // the bridge rejects a second start. Stop the old core
            // before establishing the new TUN so there is never a
            // window with an established fd nobody reads.
            stopStatsPolling()
            try {
                CoreEngine.stop()
            } catch (e: Exception) {
                diag("stop_previous_failed", e.message ?: e.javaClass.simpleName)
            }
            tunInterface?.close()
            tunInterface = null
            diag("stop_previous")

            val tun = TunConfig.parse(config)
            diag(
                "tun_config",
                "mtu=${tun.mtu},addresses=${tun.addresses.size}," +
                    "include=${tun.includePackages.size},exclude=${tun.excludePackages.size}"
            )
            if (tun.gaming) acquireWakeLock() else releaseWakeLock()

            val builder = Builder()
                .setSession("UniGate")
                .setMtu(tun.mtu)
                .setBlocking(false)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                builder.setMetered(false)
            }
            var hasV4 = false
            var hasV6 = false
            for ((address, prefix) in tun.addresses) {
                builder.addAddress(address, prefix)
                if (address.contains(':')) hasV6 = true else hasV4 = true
            }
            if (hasV4) builder.addRoute("0.0.0.0", 0)
            if (hasV6) builder.addRoute("::", 0)
            // Advertise sing-box's DNS hijack addresses (next address
            // after each TUN address) so app DNS is intercepted by the
            // core deterministically instead of depending on sniffing
            // packets addressed to a public resolver, which then has
            // to be carried as UDP through the proxy node.
            val dnsServers = tun.dnsHijackAddresses()
            if (dnsServers.isEmpty()) {
                builder.addDnsServer("1.1.1.1")
            } else {
                dnsServers.forEach { builder.addDnsServer(it) }
            }
            applySplitTunnel(builder, tun)

            val established = builder.establish()
                ?: throw CoreUnavailableException(
                    "vpn_not_established",
                    "VPN permission not granted"
                )
            tunInterface = established
            diag("tun_established", "fd=${established.fd}")
            val status = CoreEngine.startTun(
                established.fd,
                withCacheFilePath(config)
            ) {
                protect(it.toInt())
            }
            diag("core_start", status.replace(" ", ""))
            if (startGeneration == generation) {
                startState = STATE_RUNNING
                startError = null
            }
            diag("running")
            updateNotification("Connected")
            startStatsPolling()
        } catch (e: Exception) {
            // Never leave an established TUN behind a dead core: that
            // blackholes every app's traffic while looking connected.
            val message = (e as? CoreUnavailableException)?.let {
                "${it.code}: ${it.message}"
            } ?: "core_start_failed: ${e.message ?: e.javaClass.simpleName}"
            diag("error", message.replace(" ", "_"))
            val current = startGeneration == generation
            if (current) {
                startState = STATE_ERROR
                startError = message
            }
            // A stale generation must not clear the state a newer
            // connect already published.
            stopTunnel(clearState = current)
            updateNotification("Failed: $message")
            stopForeground(STOP_FOREGROUND_DETACH)
            stopSelf()
        }
    }

    /**
     * Per-app split tunnel from the config's tun inbound. With an
     * include list only those packages enter the VPN (our own package
     * is kept out so core/probe sockets bypass by construction, with
     * VpnService.protect as the second line of defence); otherwise
     * everything enters except our own package and the exclude list.
     * Allowed and disallowed lists cannot be mixed on Android.
     */
    private fun applySplitTunnel(builder: Builder, tun: TunConfig) {
        val include = tun.includePackages.filter { it != packageName }
        if (include.isNotEmpty()) {
            for (pkg in include) {
                try {
                    builder.addAllowedApplication(pkg)
                } catch (e: Exception) {
                    // Package not installed; skip it.
                }
            }
            return
        }
        try {
            builder.addDisallowedApplication(packageName)
        } catch (e: Exception) {
            // Own-package exclusion is best-effort; outbound sockets are
            // also protected through VpnService.protect in the core.
        }
        for (pkg in tun.excludePackages) {
            if (pkg == packageName) continue
            try {
                builder.addDisallowedApplication(pkg)
            } catch (e: Exception) {
                // Package not installed; skip it.
            }
        }
    }

    /**
     * Injects an absolute cache_file path in private storage. Without
     * one the core disables cache_file (its cwd default is unwritable
     * on Android and fatal at start), which also means remote
     * rule-sets are re-downloaded on every start; with it they are
     * cached after the first successful fetch.
     */
    private fun withCacheFilePath(config: String): String {
        return try {
            val root = JSONObject(config)
            val experimental = root.optJSONObject("experimental") ?: JSONObject()
            val cacheFile = experimental.optJSONObject("cache_file") ?: JSONObject()
            cacheFile.put("enabled", true)
            cacheFile.put(
                "path",
                File(filesDir, "sing-box-cache.db").absolutePath
            )
            experimental.put("cache_file", cacheFile)
            root.put("experimental", experimental)
            root.toString()
        } catch (e: Exception) {
            config
        }
    }

    /** Protects an outbound socket from being routed into the tunnel. */
    fun protectSocket(fd: Int): Boolean = protect(fd)

    private fun startStatsPolling() {
        stopStatsPolling()
        val poller = Executors.newSingleThreadScheduledExecutor()
        statsPoller = poller
        poller.scheduleWithFixedDelay(
            {
                try {
                    val stats = JSONObject(CoreEngine.stats())
                    updateSpeed(
                        stats.optLong("downlink_bps"),
                        stats.optLong("uplink_bps")
                    )
                } catch (e: Exception) {
                    // Stats are cosmetic; never tear the tunnel down for them.
                }
            },
            2,
            2,
            TimeUnit.SECONDS
        )
    }

    private fun stopStatsPolling() {
        statsPoller?.shutdownNow()
        statsPoller = null
    }

    /** Runs on [coreExecutor] (or best-effort from [onDestroy]). */
    private fun stopTunnel(clearState: Boolean = true) {
        stopStatsPolling()
        try {
            CoreEngine.stop()
        } catch (e: Exception) {
            // Stopping must always proceed to TUN teardown.
            diag("core_stop_failed", e.message ?: e.javaClass.simpleName)
        }
        // The registered protector captures this service; clear it so
        // probes after disconnect do not call protect() on a dead
        // service and fail every dial.
        CoreEngine.clearProtector()
        tunInterface?.close()
        tunInterface = null
        releaseWakeLock()
        if (clearState && startState != STATE_ERROR) {
            startState = STATE_IDLE
        }
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    override fun onRevoke() {
        coreExecutor.execute {
            stopTunnel()
            stopSelf()
        }
        super.onRevoke()
    }

    override fun onDestroy() {
        if (activeInstance === this) activeInstance = null
        // Best effort: queued executor work may not run during destroy.
        stopStatsPolling()
        tunInterface?.close()
        tunInterface = null
        releaseWakeLock()
        if (startState == STATE_RUNNING || startState == STATE_STARTING) {
            startState = STATE_IDLE
        }
        coreExecutor.shutdown()
        super.onDestroy()
    }

    fun updateSpeed(downBps: Long, upBps: Long) {
        updateNotification("Down ${formatBps(downBps)}  Up ${formatBps(upBps)}")
    }

    private fun formatBps(bps: Long): String {
        val kb = bps / 1024.0
        return if (kb < 1024) String.format("%.0f KB/s", kb)
        else String.format("%.1f MB/s", kb / 1024)
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = power.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "UniGate:GamingMode"
        ).apply { acquire(12 * 60 * 60 * 1000L) }
    }

    private fun releaseWakeLock() {
        if (wakeLock?.isHeld == true) wakeLock?.release()
        wakeLock = null
    }

    private fun buildNotification(text: String): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "UniGate VPN",
                NotificationManager.IMPORTANCE_LOW
            )
            manager.createNotificationChannel(channel)
        }
        val disconnectIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, UniGateVpnService::class.java).setAction(ACTION_DISCONNECT),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val openIntent = PendingIntent.getActivity(
            this,
            3,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            Notification.Builder(this)
        }
        return builder
            .setContentTitle("UniGate")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.stat_sys_upload_done)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .addAction(
                Notification.Action.Builder(null, "Disconnect", disconnectIntent).build()
            )
            .build()
    }

    private fun updateNotification(text: String) {
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager.notify(NOTIFICATION_ID, buildNotification(text))
        } catch (e: Exception) {
            // Notification failures never affect the tunnel.
        }
    }

    /** TUN parameters mirrored from the sing-box config. */
    private data class TunConfig(
        val mtu: Int,
        val addresses: List<Pair<String, Int>>,
        val includePackages: List<String>,
        val excludePackages: List<String>,
        val gaming: Boolean
    ) {
        /** Next address after each TUN address: sing-box's DNS hijack IPs. */
        fun dnsHijackAddresses(): List<String> = addresses.mapNotNull { (address, prefix) ->
            val isV6 = address.contains(':')
            // The next address must stay inside the TUN prefix.
            if (isV6 && prefix > 126) return@mapNotNull null
            if (!isV6 && prefix > 30) return@mapNotNull null
            try {
                val bytes = InetAddress.getByName(address).address
                var i = bytes.size - 1
                while (i >= 0) {
                    bytes[i] = (bytes[i] + 1).toByte()
                    if (bytes[i].toInt() != 0) break
                    i--
                }
                InetAddress.getByAddress(bytes).hostAddress
            } catch (e: Exception) {
                null
            }
        }

        companion object {
            fun parse(config: String): TunConfig {
                var mtu = 1500
                var addresses = listOf(
                    "172.19.0.1" to 30,
                    "fdfe:dcba:9876::1" to 126
                )
                var include: List<String> = emptyList()
                var exclude: List<String> = emptyList()
                var gaming = false
                try {
                    val root = JSONObject(config)
                    val inbounds = root.optJSONArray("inbounds")
                    if (inbounds != null) {
                        for (i in 0 until inbounds.length()) {
                            val inbound = inbounds.optJSONObject(i) ?: continue
                            if (inbound.optString("type") != "tun") continue
                            val configMtu = inbound.optInt("mtu", 0)
                            if (configMtu > 0) mtu = configMtu
                            val parsed = parseAddresses(inbound.optJSONArray("address"))
                            if (parsed.isNotEmpty()) addresses = parsed
                            include = parseStrings(inbound.optJSONArray("include_package"))
                            exclude = parseStrings(inbound.optJSONArray("exclude_package"))
                        }
                    }
                    val outbounds = root.optJSONArray("outbounds")
                    if (outbounds != null) {
                        for (i in 0 until outbounds.length()) {
                            val outbound = outbounds.optJSONObject(i) ?: continue
                            if (outbound.optString("tag") == "gaming") gaming = true
                        }
                    }
                } catch (e: Exception) {
                    // Fall back to the configbuilder defaults above; the
                    // core will reject a truly invalid config with a
                    // structured error and the TUN is torn down.
                }
                // The platform TUN is a real interface; cap at Ethernet
                // MTU to match the core's StartTun normalization.
                return TunConfig(
                    mtu = mtu.coerceIn(576, 1500),
                    addresses = addresses,
                    includePackages = include,
                    excludePackages = exclude,
                    gaming = gaming
                )
            }

            private fun parseAddresses(array: JSONArray?): List<Pair<String, Int>> {
                if (array == null) return emptyList()
                val out = mutableListOf<Pair<String, Int>>()
                for (i in 0 until array.length()) {
                    val cidr = array.optString(i)
                    val slash = cidr.lastIndexOf('/')
                    if (slash <= 0) continue
                    val prefix = cidr.substring(slash + 1).toIntOrNull() ?: continue
                    out.add(cidr.substring(0, slash) to prefix)
                }
                return out
            }

            private fun parseStrings(array: JSONArray?): List<String> {
                if (array == null) return emptyList()
                return (0 until array.length())
                    .map { array.optString(it) }
                    .filter { it.isNotEmpty() }
            }
        }
    }

    companion object {
        const val ACTION_DISCONNECT = "com.unigate.app.DISCONNECT"
        const val ACTION_SWITCH = "com.unigate.app.SWITCH"
        const val EXTRA_CONFIG = "config"
        const val EXTRA_TAG = "tag"
        const val EXTRA_GENERATION = "generation"

        const val STATE_IDLE = "idle"
        const val STATE_STARTING = "starting"
        const val STATE_RUNNING = "running"
        const val STATE_ERROR = "error"

        /** Core start state, polled by MainActivity to confirm connects. */
        @Volatile
        var startState: String = STATE_IDLE

        @Volatile
        var startError: String? = null

        /** Connect generation the state above belongs to. */
        @Volatile
        var startGeneration: Long = 0

        /** Latest connect step diagnostics, read by MainActivity. */
        @Volatile
        var lastDiagnostics: String = "idle"

        @Volatile
        var activeInstance: UniGateVpnService? = null
            private set

        fun isTunnelRunning(): Boolean =
            startState == STATE_RUNNING && activeInstance != null

        private const val CHANNEL_ID = "unigate_vpn"
        private const val NOTIFICATION_ID = 1001
    }
}
