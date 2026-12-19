package cc.retroshare.retroshare

import android.app.Service
import android.content.Intent
import android.os.Binder
import android.os.IBinder

/**
 * A service of the app's main process, the one of the interface, that the
 * core's foreground service binds to while it runs.
 *
 * Android freezes a cached process: in the background, nothing of the
 * interface runs any more. The interface is what shows the notifications of
 * new messages and posts, so a phone in the background received them in its
 * core and showed none. A process bound by a foreground service is not
 * cached, so it is not frozen: the interface keeps receiving the core's
 * events. It runs only when the core wakes the phone up for one of them.
 */
class UiProcessAnchor : Service() {
    private val binder = Binder()

    override fun onBind(intent: Intent?): IBinder = binder
}
