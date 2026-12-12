package cc.retroshare.retroshare

import android.app.DownloadManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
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
                "openFolder" -> result.success(openFolder(context, call.argument<String>("path") ?: ""))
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

    /**
     * Opens the Files app on [path], a folder of the phone's shared storage:
     * "folder" when it opened there, "downloads" when only the system's
     * Downloads view would open (a file manager that does not take a folder),
     * null when nothing did.
     */
    @Suppress("DEPRECATION")
    private fun openFolder(context: Context, path: String): String? {
        val root = Environment.getExternalStorageDirectory().absolutePath
        if (path.startsWith("$root/")) {
            val uri = DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents",
                "primary:" + path.substring(root.length + 1),
            )
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, DocumentsContract.Document.MIME_TYPE_DIR)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            try {
                context.startActivity(intent)
                return "folder"
            } catch (e: ActivityNotFoundException) {
                // Below: the Downloads view.
            }
        }
        return try {
            context.startActivity(
                Intent(DownloadManager.ACTION_VIEW_DOWNLOADS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            "downloads"
        } catch (e: ActivityNotFoundException) {
            null
        }
    }
}
