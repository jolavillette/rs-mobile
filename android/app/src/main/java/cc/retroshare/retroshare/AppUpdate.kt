package cc.retroshare.retroshare

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The app installs a newer APK of itself, downloaded by RetroShare from the
 * channel of its updates (lib/apiUtils/app_update.dart). Android's installer
 * checks that the APK is signed with the key of the installed app.
 */
object AppUpdate {
    private const val TAG = "AppUpdate"
    private const val CHANNEL_NAME = "cc.retroshare.retroshare/update"
    const val ACTION_STATUS = "cc.retroshare.retroshare.UPDATE_STATUS"

    /** Shared with app_update.dart. */
    const val NOTIFICATION_CHANNEL = "app_updates"
    private const val NOTIFICATION_ID = 0x5551

    /** The app's end of the channel, to tell its updates page what the installer answered. */
    private var channel: MethodChannel? = null

    /** The installer refused the APK, or the user cancelled it: the updates page offers Update again. */
    fun installFailed(message: String) {
        Handler(Looper.getMainLooper()).post { channel?.invokeMethod("installFailed", message) }
    }

    fun registerChannel(engine: FlutterEngine, context: Context) {
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "packageInfo" -> result.success(packageInfo(context))
                "openInstallSettings" -> {
                    val intent = Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:" + context.packageName),
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(intent)
                    result.success(null)
                }
                "install" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("NO_PATH", "no APK path", null)
                        return@setMethodCallHandler
                    }
                    // Copying the APK into the installer session takes some 30
                    // seconds: on the main thread it froze the whole screen.
                    val main = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            install(context, File(path))
                            main.post { result.success(null) }
                        } catch (e: Exception) {
                            Log.e(TAG, "install failed", e)
                            main.post { result.error("INSTALL_FAILED", e.message, null) }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun packageInfo(context: Context): Map<String, Any> {
        val info = context.packageManager.getPackageInfo(context.packageName, 0)
        return mapOf(
            "packageName" to context.packageName,
            "lastUpdateTime" to info.lastUpdateTime,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "canInstall" to context.packageManager.canRequestPackageInstalls(),
        )
    }

    /**
     * Writes the APK into an installer session and commits it. Android tells
     * the result to [AppUpdateReceiver]; when it wants the user to confirm,
     * the receiver shows its confirmation. From Android 12 on, the session
     * asks for no confirmation: Android grants it only when this app is the
     * installer of the installed version (it installed itself before).
     */
    private fun install(context: Context, apk: File) {
        val installer = context.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(apk.length())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val sessionId = installer.createSession(params)
        installer.openSession(sessionId).use { session ->
            apk.inputStream().use { input ->
                session.openWrite("base.apk", 0, apk.length()).use { output ->
                    input.copyTo(output)
                    session.fsync(output)
                }
            }
            val intent = Intent(context, AppUpdateReceiver::class.java).setAction(ACTION_STATUS)
            // Mutable: the installer adds the status to it.
            val pending = PendingIntent.getBroadcast(
                context, sessionId, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            session.commit(pending.intentSender)
        }
        Log.i(TAG, "session $sessionId committed: ${apk.name}")
    }

    /** After the app replaced itself: a notification opens it again. */
    fun notifyUpdated(context: Context) {
        val label = context.applicationInfo.loadLabel(context.packageManager)
        notify(context, "Update: $label updated", "Tap to open it.")
    }

    /**
     * A notification of the updates channel; a tap opens [target], or the
     * app. Each one replaces the previous one.
     */
    fun notify(context: Context, title: String, text: String, target: Intent? = null) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        manager.createNotificationChannel(
            NotificationChannel(NOTIFICATION_CHANNEL, "App updates", NotificationManager.IMPORTANCE_DEFAULT),
        )
        val launch = target ?: context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        val open = PendingIntent.getActivity(
            context, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = android.app.Notification.Builder(context, NOTIFICATION_CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_retroshare)
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(android.app.Notification.BigTextStyle().bigText(text))
            .setContentIntent(open)
            .setAutoCancel(true)
            .build()
        manager.notify(NOTIFICATION_ID, notification)
    }
}

/** The installer's answers, and the replacement of the app by a new version. */
class AppUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            AppUpdate.ACTION_STATUS -> {
                val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
                if (status != PackageInstaller.STATUS_SUCCESS && status != PackageInstaller.STATUS_PENDING_USER_ACTION) {
                    AppUpdate.installFailed(
                        intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                            ?: "Android refused the APK (status $status).",
                    )
                }
                if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                    @Suppress("DEPRECATION")
                    val confirm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    } else {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT)
                    }
                    if (confirm != null) {
                        confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        // Shown at once when the app is on screen; Android
                        // keeps an app in the background from opening it,
                        // so a notification opens it too.
                        context.startActivity(confirm)
                        AppUpdate.notify(context, "Update: ready to install", "Tap to install the new version.", confirm)
                    }
                } else if (status != PackageInstaller.STATUS_SUCCESS) {
                    val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                    Log.w("AppUpdate", "install status $status: $message")
                    // A tap opens the updates page, where the user can try again.
                    val updates = Intent(context, MainActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                        .putExtra(ExternalLinks.EXTRA_TARGET, "/app_update")
                    AppUpdate.notify(
                        context, "Update: not installed",
                        message ?: "Android refused the APK (status $status).", updates,
                    )
                }
            }
            Intent.ACTION_MY_PACKAGE_REPLACED -> AppUpdate.notifyUpdated(context)
        }
    }
}
