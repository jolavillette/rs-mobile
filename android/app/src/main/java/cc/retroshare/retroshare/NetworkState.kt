package cc.retroshare.retroshare

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** The kind of network the phone is on, for the app's own choices. */
object NetworkState {
    private const val CHANNEL_NAME = "cc.retroshare.retroshare/network"

    fun registerChannel(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                // Wi-Fi or Ethernet: the downloads the user keeps off mobile data.
                "isWifi" -> result.success(isWifi(context))
                else -> result.notImplemented()
            }
        }
    }

    private fun isWifi(context: Context): Boolean {
        val manager = context.getSystemService(ConnectivityManager::class.java) ?: return false
        val caps = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
    }
}
