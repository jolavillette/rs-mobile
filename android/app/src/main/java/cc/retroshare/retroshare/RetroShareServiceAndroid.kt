package cc.retroshare.retroshare

import android.annotation.SuppressLint
import android.app.*
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import kotlin.system.exitProcess
import org.retroshare.service.RetroShareServiceAndroid as RsService

class RetroShareServiceAndroid : RsService() {

    private var wakeLock: PowerManager.WakeLock? = null

    // The application's name as the launcher shows it: RhizoLink, or
    // RhizoLink Debug for the debug build.
    private val appName: String
        get() = applicationInfo.loadLabel(packageManager).toString()

    companion object {
        const val ACTION_SHUTDOWN = "SHUTDOWN"
        const val CHANNEL_ID = "cc.retroshare.retroshare/retroshare"

        // The channel of the notification that a foreground service must
        // show. Android does not let an application change a channel it
        // created: each change of its settings takes a new id, and the
        // older channels are removed.
        const val SERVICE_CHANNEL_ID = "cc.retroshare.retroshare/service-min"
        private val OLD_SERVICE_CHANNEL_IDS = listOf(
            "cc.retroshare.retroshare/service",
        )
        private const val WAKELOCK_TAG = "RetroShareServiceAndroid:Wakelock"

        // MobileLink keep-alive while the phone sleeps.
        private const val ACTION_KEEP_ALIVE = "cc.retroshare.retroshare.MOBILE_LINK_KEEP_ALIVE"
        private const val DEFAULT_KEEP_ALIVE_SECONDS = 240
        // The keep-alive interval on each kind of network: a home router
        // keeps an idle connection open longer than a mobile network does.
        private const val WIFI_KEEP_ALIVE_SECONDS = 900
        private const val MOBILE_KEEP_ALIVE_SECONDS = 540
        private const val KEEP_ALIVE_TIMEOUT_SECONDS = 10
        private const val KEEP_ALIVE_WAKE_MS = 15_000L
        private const val AFTER_KEEP_ALIVE_WAKE_MS = 1_000L
        private const val INCOMING_WAKE_MS = 5_000L

        private val JSON_API_PORT_KEY = RsService::class.java.canonicalName + "/JSON_API_PORT_KEY"
        private val JSON_API_BIND_ADDRESS_KEY =
            RsService::class.java.canonicalName + "/JSON_API_BIND_ADDRESS_KEY"

        private var rsInitialized = false

        fun start(
            ctx: Context,
            jsonApiPort: Int = CorePort.JSON_API,
            jsonApiBindAddress: String = DEFAULT_JSON_API_BINDING_ADDRESS,
        ) {
            val intent = Intent(ctx, RetroShareServiceAndroid::class.java)
            intent.putExtra(JSON_API_PORT_KEY, jsonApiPort)
            intent.putExtra(JSON_API_BIND_ADDRESS_KEY, jsonApiBindAddress)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(intent)
            } else {
                ctx.startService(intent)
            }
        }

        fun stop(ctx: Context) {
            val intent = Intent(ctx, RetroShareServiceAndroid::class.java)
            ctx.stopService(intent)
        }

        fun isRunning(ctx: Context): Boolean {
            val manager = ctx.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            for (service in manager.getRunningServices(Int.MAX_VALUE)) {
                if (RetroShareServiceAndroid::class.java.name == service.service.className) {
                    return true
                }
            }
            return false
        }
    }

    @SuppressLint("WakelockTimeout")
    override fun onCreate() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            // Android requires a notification while the service runs. It is
            // as discreet as Android allows: no sound, no icon in the status
            // bar, folded at the bottom of the notifications, no number on
            // the application's icon. The user can swipe it away, or turn
            // the channel off in the system settings: the service goes on.
            val channel = NotificationChannel(
                SERVICE_CHANNEL_ID,
                "$appName in the background",
                NotificationManager.IMPORTANCE_MIN,
            )
            channel.setShowBadge(false)
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).apply {
                createNotificationChannel(channel)
                deleteNotificationChannel(CHANNEL_ID)
                OLD_SERVICE_CHANNEL_IDS.forEach { deleteNotificationChannel(it) }
            }
        }

        val notification = NotificationCompat.Builder(this, SERVICE_CHANNEL_ID)
            .setContentTitle(appName)
            .setContentText("Connected to your friends.")
            .setSmallIcon(R.drawable.ic_stat_retroshare)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            // A tap opens the app.
            .setContentIntent(
                PendingIntent.getActivity(
                    this, 0,
                    Intent(this, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            .setSilent(true)
            .setOngoing(false)
            .setShowWhen(false)
            .build()

        wakeLock = (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKELOCK_TAG)
            .apply {
                setReferenceCounted(false)
                acquire()
            }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                1,
                notification,
                android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(1, notification)
        }

        EnergyLog.serviceStarted(this)

        // Keeps the interface's process from being frozen in the background:
        // it shows the notifications. See UiProcessAnchor.
        uiAnchorBound = bindService(
            Intent(this, UiProcessAnchor::class.java),
            uiAnchor,
            Context.BIND_AUTO_CREATE,
        )

        super.onCreate()

        // The keep-alive interval follows the network: the callback gives
        // the current one at once, then each change.
        (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
            .registerDefaultNetworkCallback(networkCallback)
        networkCallbackRegistered = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == EnergyLog.ACTION_SAMPLE) {
            EnergyLog.sampleNow(this, sleepAllowed)
            return START_NOT_STICKY
        }
        if (intent?.action == ACTION_SHUTDOWN) {
            @Suppress("DEPRECATION")
            stopForeground(true)
            stopSelf()
        } else if (!rsInitialized) {
            rsInitialized = true
            super.onStartCommand(intent, flags, startId)
        }
        // Android 12+ may not recreate a foreground service while the app is in
        // the background. Let the visible activity explicitly start it instead.
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Defensive fallback for Android foreground-service limits. A service
        // must stop promptly after this callback or Android crashes its process.
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelf(startId)
    }

    override fun onDestroy() {
        rsInitialized = false
        if (uiAnchorBound) {
            unbindService(uiAnchor)
            uiAnchorBound = false
        }
        cancelKeepAlive()
        if (networkCallbackRegistered) {
            (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
                .unregisterNetworkCallback(networkCallback)
            networkCallbackRegistered = false
        }
        if (keepAliveReceiverRegistered) {
            unregisterReceiver(keepAliveReceiver)
            keepAliveReceiverRegistered = false
        }
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        super.onDestroy()

        // libretroshare keeps process-wide native singletons (including
        // AuthSSL) after the Android Service is destroyed. This service runs
        // in its own :retroshare process so terminating that now-empty process
        // is required to unlock a different location safely.
        if (android.app.Application.getProcessName().endsWith(":retroshare")) {
            exitProcess(0)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = super.onBind(intent)

    // MobileLink: while the phone is in background with a home that spares
    // it, libretroshare allows it to sleep. The service then drops its wake
    // lock, and an alarm wakes the phone every keep-alive interval to tell
    // the home it is still there. An item that arrives wakes the phone by
    // itself; the service keeps it awake a few seconds to handle it. The
    // interval follows the network the phone is on: longer on Wi-Fi or
    // Ethernet than on a mobile network.

    @Volatile
    private var sleepAllowed = false

    private val shortWakeLock: PowerManager.WakeLock by lazy {
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$WAKELOCK_TAG:short")
            .apply { setReferenceCounted(false) }
    }

    private var keepAliveReceiverRegistered = false

    private var uiAnchorBound = false

    private val uiAnchor = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {}
        override fun onServiceDisconnected(name: ComponentName?) {}
    }

    private val keepAliveReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val pending = goAsync()
            stayAwake(KEEP_ALIVE_WAKE_MS)
            // The keep-alive waits for the home's answer: off the main thread.
            Thread {
                try {
                    RsService.nativeMobileLinkKeepAlive(KEEP_ALIVE_TIMEOUT_SECONDS)
                    if (sleepAllowed) scheduleKeepAlive()
                    // The home answered or the wait ended: the phone goes
                    // back to sleep at once, except for an item being handled.
                    stayAwake(AFTER_KEEP_ALIVE_WAKE_MS, replace = true)
                    EnergyLog.keepAlive(this@RetroShareServiceAndroid, sleepAllowed)
                } finally {
                    pending.finish()
                }
            }.start()
        }
    }

    @SuppressLint("WakelockTimeout")
    override fun onMobileLinkSleepAllowed(allowed: Boolean) {
        sleepAllowed = allowed
        EnergyLog.sleepAllowedChanged(this, allowed)
        if (allowed) {
            if (!keepAliveReceiverRegistered) {
                ContextCompat.registerReceiver(
                    this,
                    keepAliveReceiver,
                    IntentFilter(ACTION_KEEP_ALIVE),
                    ContextCompat.RECEIVER_NOT_EXPORTED,
                )
                keepAliveReceiverRegistered = true
            }
            updateKeepAliveInterval()
            scheduleKeepAlive()
            wakeLock?.let { if (it.isHeld) it.release() }
        } else {
            cancelKeepAlive()
            wakeLock?.acquire()
        }
    }

    override fun onMobileLinkWakeUp() {
        EnergyLog.incomingWake()
        synchronized(shortWakeLock) {
            incomingAwakeUntil = SystemClock.elapsedRealtime() + INCOMING_WAKE_MS
        }
        stayAwake(INCOMING_WAKE_MS)
    }

    // End of the time an arrived item asked for, on the elapsedRealtime clock.
    private var incomingAwakeUntil = 0L
    private var awakeUntil = 0L

    // Keeps the phone awake for the given time. A new call never shortens
    // the time already asked for, unless replace is set: then only what an
    // arrived item asked for is kept.
    private fun stayAwake(ms: Long, replace: Boolean = false) {
        synchronized(shortWakeLock) {
            val now = SystemClock.elapsedRealtime()
            val floor = if (replace) incomingAwakeUntil else awakeUntil
            val before = maxOf(awakeUntil, now)
            awakeUntil = maxOf(floor, now + ms)
            EnergyLog.shortLock(awakeUntil - before)
            shortWakeLock.acquire(awakeUntil - now)
        }
    }

    private fun keepAliveIntent(): PendingIntent = PendingIntent.getBroadcast(
        this,
        0,
        Intent(ACTION_KEEP_ALIVE).setPackage(packageName),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun scheduleKeepAlive() {
        val seconds = RsService.nativeMobileLinkKeepAliveInterval()
            .takeIf { it > 0 } ?: DEFAULT_KEEP_ALIVE_SECONDS
        val at = SystemClock.elapsedRealtime() + seconds * 1000L
        val alarms = getSystemService(Context.ALARM_SERVICE) as AlarmManager
        // An exact alarm needs the user's grant from Android 12 on; without
        // it Android may delay the alarm a little, which the home tolerates.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !alarms.canScheduleExactAlarms()) {
            alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, keepAliveIntent())
        } else {
            alarms.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, at, keepAliveIntent())
        }
    }

    private fun cancelKeepAlive() {
        (getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(keepAliveIntent())
    }

    // The keep-alive interval of the current network, 0 until the callback
    // gave it.
    @Volatile
    private var networkKeepAliveSeconds = 0
    private var networkCallbackRegistered = false

    private val networkCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
            networkKeepAliveSeconds =
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                ) WIFI_KEEP_ALIVE_SECONDS else MOBILE_KEEP_ALIVE_SECONDS
            // The next alarm comes after the new interval.
            if (updateKeepAliveInterval() && sleepAllowed) scheduleKeepAlive()
        }
    }

    // Gives the core the interval of the current network, which tells the
    // homes. Returns true when the interval changed. Before login the core
    // has none to change: the next call after it does.
    private fun updateKeepAliveInterval(): Boolean {
        val seconds = networkKeepAliveSeconds
        val current = RsService.nativeMobileLinkKeepAliveInterval()
        if (seconds <= 0 || current <= 0 || current == seconds) return false
        RsService.nativeMobileLinkSetKeepAliveInterval(seconds)
        return true
    }

}
