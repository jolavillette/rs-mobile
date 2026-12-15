package cc.retroshare.retroshare

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.os.SystemClock

/**
 * Quit: the core shuts down in its own process (":retroshare") after the
 * service has stopped, and closes its links to the friends near the end.
 * Android blocks the network of an app that has nothing on screen, so the
 * activity stays until that process is gone (30 s at most): the friends get
 * the close and see the phone offline at once. Then the app leaves the recent
 * apps list.
 */
fun Activity.finishAndRemoveTaskWhenCoreGone() {
    Thread {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val end = SystemClock.elapsedRealtime() + 30_000
        while (SystemClock.elapsedRealtime() < end &&
            am.runningAppProcesses.orEmpty().any { it.processName.endsWith(":retroshare") }
        ) Thread.sleep(200)
        runOnUiThread { finishAndRemoveTask() }
    }.start()
}
