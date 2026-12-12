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

    fun registerChannel(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "takePending" -> {
                        result.success(pending)
                        pending = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Keeps the link of [intent], if it carries one, and tells Flutter. */
    fun handle(intent: Intent?) {
        val data = intent?.data ?: return
        if (intent.action != Intent.ACTION_VIEW || !data.scheme.equals("retroshare", ignoreCase = true)) return
        pending = intent.dataString
        // Flutter takes it at once when it listens, else at its next look.
        channel?.invokeMethod("linkWaiting", null)
    }
}
