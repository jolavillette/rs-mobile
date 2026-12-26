package cc.retroshare.retroshare

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import androidx.annotation.RequiresApi
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Pictures shown in the app (chats, rooms, forum and channel posts): saved in
 * the phone's Pictures/<app name> folder, or copied to the clipboard; and
 * downloaded files copied to the clipboard.
 */
object ImageExport {
    private const val TAG = "ImageExport"
    private const val CHANNEL_NAME = "cc.retroshare.retroshare/image_export"
    private const val COPY_DIR = "copied_images"

    fun registerChannel(engine: FlutterEngine, context: Context) {
        val main = Handler(Looper.getMainLooper())
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME).setMethodCallHandler { call, result ->
            if (call.method == "copyFile") {
                try {
                    copyFile(context, call.argument<String>("path") ?: "")
                    result.success(null)
                } catch (e: Exception) {
                    Log.e(TAG, "copyFile failed", e)
                    result.error("FAILED", e.message, null)
                }
                return@setMethodCallHandler
            }
            val bytes = call.argument<ByteArray>("bytes")
            if (bytes == null || bytes.isEmpty()) {
                result.error("NO_IMAGE", "No picture", null)
                return@setMethodCallHandler
            }
            when (call.method) {
                "save", "copy" -> Thread {
                    try {
                        val answer = if (call.method == "save") save(context, bytes) else copy(context, bytes)
                        main.post { result.success(answer) }
                    } catch (e: OldAndroidException) {
                        main.post { result.error("OLD_ANDROID", e.message, null) }
                    } catch (e: Exception) {
                        Log.e(TAG, "${call.method} failed", e)
                        main.post { result.error("FAILED", e.message, null) }
                    }
                }.start()
                else -> result.notImplemented()
            }
        }
    }

    private class OldAndroidException : Exception("Android 10 or later is needed")

    private class Picture(val bytes: ByteArray, val mime: String, val extension: String)

    /** The picture as it came when its format is a common one, else as PNG. */
    private fun picture(bytes: ByteArray): Picture {
        fun at(i: Int) = if (i < bytes.size) bytes[i].toInt() and 0xff else -1
        fun ascii(from: Int, text: String) = text.indices.all { at(from + it) == text[it].code }
        return when {
            at(0) == 0x89 && ascii(1, "PNG") -> Picture(bytes, "image/png", "png")
            at(0) == 0xff && at(1) == 0xd8 && at(2) == 0xff -> Picture(bytes, "image/jpeg", "jpg")
            ascii(0, "GIF8") -> Picture(bytes, "image/gif", "gif")
            ascii(0, "RIFF") && ascii(8, "WEBP") -> Picture(bytes, "image/webp", "webp")
            else -> {
                val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
                    ?: throw IllegalArgumentException("Unknown picture format")
                val png = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, png)
                Picture(png.toByteArray(), "image/png", "png")
            }
        }
    }

    fun appName(context: Context): String =
        context.applicationInfo.loadLabel(context.packageManager).toString()
            .replace(Regex("[\\\\/:*?\"<>|]"), " ").trim().ifEmpty { "RetroShare" }

    /** Saves in Pictures/<app name>; returns that folder. */
    private fun save(context: Context, bytes: ByteArray): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) throw OldAndroidException()
        return saveInMediaStore(context, bytes)
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveInMediaStore(context: Context, bytes: ByteArray): String {
        val picture = picture(bytes)
        val folder = Environment.DIRECTORY_PICTURES + "/" + appName(context)
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.ROOT).format(Date())
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, "${appName(context)}_$stamp.${picture.extension}")
            put(MediaStore.MediaColumns.MIME_TYPE, picture.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("The gallery refused the picture")
        try {
            resolver.openOutputStream(uri)?.use { it.write(picture.bytes) }
                ?: throw IllegalStateException("Cannot write the picture")
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        return folder
    }

    /**
     * Puts a downloaded file on the clipboard, as it is: its content URI,
     * given to the app that pastes it through the FileProvider of the
     * manifest. Nothing is copied.
     */
    private fun copyFile(context: Context, path: String) {
        val file = File(path)
        if (!file.isFile) throw IllegalArgumentException("No file at $path")
        val uri = FileProvider.getUriForFile(context, context.packageName + ".images", file)
        val clipboard = context.getSystemService(ClipboardManager::class.java)
            ?: throw IllegalStateException("No clipboard")
        clipboard.setPrimaryClip(ClipData.newUri(context.contentResolver, file.name, uri))
    }

    /**
     * Puts the picture on the clipboard: a file in the app's cache, given to
     * the app that pastes it through the FileProvider declared in the manifest.
     */
    private fun copy(context: Context, bytes: ByteArray): String? {
        val picture = picture(bytes)
        val dir = File(context.cacheDir, COPY_DIR)
        dir.mkdirs()
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, "picture_${System.currentTimeMillis()}.${picture.extension}")
        file.writeBytes(picture.bytes)
        val uri = FileProvider.getUriForFile(context, context.packageName + ".images", file)
        val clipboard = context.getSystemService(ClipboardManager::class.java)
            ?: throw IllegalStateException("No clipboard")
        clipboard.setPrimaryClip(ClipData.newUri(context.contentResolver, "Picture", uri))
        return null
    }
}
