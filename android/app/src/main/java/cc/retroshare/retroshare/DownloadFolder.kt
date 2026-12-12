package cc.retroshare.retroshare

import android.content.Context
import android.os.Build
import android.os.Environment
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * The phone's own Download folder, where the user can choose to have the
 * finished downloads, to see, move and delete them with the Files app.
 */
object DownloadFolder {
    private const val CHANNEL_NAME = "cc.retroshare.retroshare/download_folder"

    fun registerChannel(engine: FlutterEngine, context: Context) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "publicFolder" -> result.success(publicFolder(context))
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Download/<app name>, or null before Android 11: from Android 11 on, an
     * app (and its core, a native library of the same app) writes there with
     * plain file paths, without any permission.
     */
    @Suppress("DEPRECATION")
    private fun publicFolder(context: Context): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        return downloads.absolutePath + "/" + ImageExport.appName(context)
    }
}
