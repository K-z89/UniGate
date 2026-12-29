package com.unigate.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

class UniGateVpnService : VpnService() {
    private var tunInterface: ParcelFileDescriptor? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var currentConfig: String = ""
    private val coreExecutor = Executors.newSingleThreadExecutor()
    private var statsPoller: ScheduledExecutorService? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DISCONNECT -> {
                stopTunnel()
                stopSelf()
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
                val gaming = intent?.getBooleanExtra(EXTRA_GAMING, false) ?: false
                startTunnel(config, gaming)
                return START_STICKY
            }
        }
    }

    private fun startTunnel(config: String, gaming: Boolean) {
        currentConfig = config
        startForeground(NOTIFICATION_ID, buildNotification("Connecting"))
        if (gaming) acquireWakeLock()
        val builder = Builder()
            .setSession("UniGate")
            .setMtu(if (gaming) 1280 else 1500)
            .addAddress("172.19.0.1", 30)
            .addRoute("0.0.0.0", 0)
            .addRoute("::", 0)
            .addDnsServer("1.1.1.1")
            .setBlocking(true)
        try {
            builder.addDisallowedApplication(packageName)
        } catch (e: Exception) {
            // Own package exclusion is best-effort; core sockets are
            // protected through VpnService.protect in the engine link.
        }
        tunInterface?.close()
        tunInterface = builder.establish()
        val fd = tunInterface?.fd
        if (fd == null) {
            updateNotification("VPN permission not granted")
            return
        }
        // Engine start can block; keep it off the service main thread.
        coreExecutor.execute {
            try {
                CoreEngine.startTun(fd, config) { protect(it.toInt()) }
                updateNotification("Connected")
                startStatsPolling()
            } catch (e: CoreUnavailableException) {
                updateNotification("Core unavailable: ${e.code}")
            }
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

    private fun stopTunnel() {
        stopStatsPolling()
        try {
            CoreEngine.stop()
        } catch (e: CoreUnavailableException) {
            // Stopping an unavailable core is a no-op.
        }
        tunInterface?.close()
        tunInterface = null
        releaseWakeLock()
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    override fun onRevoke() {
        stopTunnel()
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        stopTunnel()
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
        val switchIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, UniGateVpnService::class.java).setAction(ACTION_SWITCH),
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
            .addAction(
                Notification.Action.Builder(null, "Switch", switchIntent).build()
            )
            .build()
    }

    private fun updateNotification(text: String) {
        val manager = getSystemService(NotificationManager::class.java)
        manager.notify(NOTIFICATION_ID, buildNotification(text))
    }

    companion object {
        const val ACTION_DISCONNECT = "com.unigate.app.DISCONNECT"
        const val ACTION_SWITCH = "com.unigate.app.SWITCH"
        const val EXTRA_CONFIG = "config"
        const val EXTRA_GAMING = "gaming"
        const val EXTRA_TAG = "tag"
        private const val CHANNEL_ID = "unigate_vpn"
        private const val NOTIFICATION_ID = 1001
    }
}
