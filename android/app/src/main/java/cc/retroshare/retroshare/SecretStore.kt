package cc.retroshare.retroshare

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Small secrets of the app, such as the node's password for "Stay logged in
 * on this device": encrypted (AES-GCM) with a key that Android's keystore
 * holds and never lets out. Only this app can read them, and they are of no
 * use away from this phone; the app's data is kept out of backups too.
 */
object SecretStore {
    private const val TAG = "SecretStore"
    private const val KEY_ALIAS = "rs_secret_store"
    private const val PREFS = "secret_store"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val IV_SIZE = 12
    private const val TAG_BITS = 128

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return generator.generateKey()
    }

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun set(context: Context, name: String, value: String): Boolean {
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, key())
            val iv = cipher.iv
            if (iv.size != IV_SIZE) throw IllegalStateException("IV of ${iv.size} bytes")
            val sealed = iv + cipher.doFinal(value.toByteArray(Charsets.UTF_8))
            prefs(context).edit().putString(name, Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()
        } catch (e: Exception) {
            Log.w(TAG, "set $name: $e")
            false
        }
    }

    fun get(context: Context, name: String): String? {
        val text = prefs(context).getString(name, null) ?: return null
        return try {
            val sealed = Base64.decode(text, Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(TAG_BITS, sealed, 0, IV_SIZE))
            String(cipher.doFinal(sealed, IV_SIZE, sealed.size - IV_SIZE), Charsets.UTF_8)
        } catch (e: Exception) {
            // A key the system dropped (lock screen reset...): the password is
            // asked again, and kept anew if the box stays ticked.
            Log.w(TAG, "get $name: $e")
            null
        }
    }

    fun delete(context: Context, name: String): Boolean =
        prefs(context).edit().remove(name).commit()
}
