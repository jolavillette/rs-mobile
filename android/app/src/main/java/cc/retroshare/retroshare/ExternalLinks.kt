package cc.retroshare.retroshare

import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * retroshare:// links touched in another app (browser, mail, messages, QR
 * code reader): Android starts this app with the link (intent filter of the
 * manifest), which goes to the Flutter side to be opened as in a chat.
 */
object ExternalLinks {
    private const val CHANNEL_NAME = "cc.retroshare.retroshare/links"

    private var channel: MethodChannel? = null

    /** The last link received, kept until the Flutter side takes it. */
    private var pending: String? = null

    /**
     * Extra of an intent that names what the app opens, as the payload of a
     * Flutter notification does (openNotificationTarget): a native
     * notification's tap, e.g. "/app_update" for an update not installed.
     */
    const val EXTRA_TARGET = "cc.retroshare.retroshare.NOTIFICATION_TARGET"

    /** The last target received, kept until the Flutter side takes it. */
    private var pendingTarget: String? = null

    fun registerChannel(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> {
                        result.success(pending)
                        pending = null
                    }
                    "takeTarget" -> {
                        result.success(pendingTarget)
                        pendingTarget = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Keeps the link or the target of [intent], if it carries one, and tells Flutter. */
    fun handle(intent: Intent?) {
        // Not again when Android restores the app from the recent apps with the intent that started it.
        val fromHistory = intent != null && (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        val target = intent?.getStringExtra(EXTRA_TARGET)
        if (target != null && !fromHistory) {
            pendingTarget = target
            intent?.removeExtra(EXTRA_TARGET)
            channel?.invokeMethod("targetWaiting", null)
        }
        val data = intent?.data ?: return
        if (intent.action != Intent.ACTION_VIEW || !data.scheme.equals("retroshare", ignoreCase = true)) return
        pending = intent.dataString
        // Flutter takes it at once when it listens, else at its next look.
        channel?.invokeMethod("linkWaiting", null)
    }
}
