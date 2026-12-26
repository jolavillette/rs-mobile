package cc.retroshare.retroshare

import android.app.DownloadManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.util.Log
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

    private const val TAG = "DownloadFolder"

    /** Starts [intent] in a new task; false (and logged) when it cannot. */
    private fun tryStart(context: Context, what: String, intent: Intent): Boolean =
        try {
            context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            Log.i(TAG, "openFolder: $what started")
            true
        } catch (e: Exception) {
            // Not installed (ActivityNotFoundException), refused (SecurityException)...
            Log.i(TAG, "openFolder: $what failed: $e")
            false
        }

    /**
     * Opens a file manager on [path], a folder of the phone's shared storage:
     * "folder" when one opened there, "downloads" when only the system's
     * Downloads view did, null when nothing did. Tried in order: Samsung's
     * My Files, which takes a path; the Files app (DocumentsUI) on the
     * folder's document; the Downloads view.
     */
    @Suppress("DEPRECATION")
    private fun openFolder(context: Context, path: String): String? {
        val myFiles = Intent("samsung.myfiles.intent.action.LAUNCH_MY_FILES")
            .setPackage("com.sec.android.app.myfiles")
            .putExtra("samsung.myfiles.intent.extra.START_PATH", path)
        if (tryStart(context, "My Files", myFiles)) return "folder"

        val root = Environment.getExternalStorageDirectory().absolutePath
        if (path.startsWith("$root/")) {
            val uri = DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents",
                "primary:" + path.substring(root.length + 1),
            )
            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, DocumentsContract.Document.MIME_TYPE_DIR)
            if (tryStart(context, "document $uri", view)) return "folder"
        }

        return if (tryStart(context, "Downloads view", Intent(DownloadManager.ACTION_VIEW_DOWNLOADS))) {
            "downloads"
        } else {
            null
        }
    }
}
