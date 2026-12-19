@file:Suppress("DEPRECATION")
package cn.lotuslink.lianxin

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// Open-source edition: binds AndroidKeyStore sealing to the app's own
// BuildConfig.APPLICATION_ID so self-hosted & Google Play App Signing builds
// work seamlessly without hardcoding a single private certificate digest.
internal object AccountVault {
    private const val ALIAS = "${BuildConfig.APPLICATION_ID}.account.v1"
    private const val STORE = "AndroidKeyStore"
    private val aad = ALIAS.toByteArray(Charsets.UTF_8)
    private val pattern = Regex("[a-zA-Z0-9_-]{43}")

    fun checkRelease(app: Context) {
        check(app.packageName == BuildConfig.APPLICATION_ID)
    }

    @Synchronized private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance(STORE).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        // Never replace an existing or unavailable key while opening an account.
        check(create && !store.containsAlias(ALIAS))
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE).apply {
            init(KeyGenParameterSpec.Builder(ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build())
        }.generateKey()
    }

    private fun open(blob: String, secret: SecretKey): String {
        require(blob.length in 90..104)
        val bytes = Base64.decode(blob, Base64.NO_WRAP)
        require(bytes.size == 12 + 43 + 16)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, bytes, 0, 12))
        cipher.updateAAD(aad)
        return String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.US_ASCII)
            .also { require(pattern.matches(it)) }
    }

    private fun seal(seed: String): String {
        require(pattern.matches(seed))
        val secret = key(true)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secret)
        cipher.updateAAD(aad)
        val bytes = cipher.iv + cipher.doFinal(seed.toByteArray(Charsets.US_ASCII))
        return Base64.encodeToString(bytes, Base64.NO_WRAP).also {
            // A failed migration must leave the previous file untouched.
            check(open(it, secret) == seed)
        }
    }

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        val main = Handler(Looper.getMainLooper())
        MethodChannel(messenger, "lotus/account").setMethodCallHandler { call, result ->
            if (call.method != "seal" && call.method != "open") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            // One operation per account load, not per message or file chunk.
            val token = Membership.session
            Thread({
                val value = runCatching {
                    checkRelease(app)
                    Membership.requireForAccount(app)
                    val input = call.arguments as String
                    if (call.method == "seal") seal(input) else open(input, key(false))
                }.getOrNull()
                main.post {
                    if (value == null || !Membership.permits(token)) result.error("ACCOUNT", "Local identity verification failed", null)
                    else result.success(value)
                }
            }, "lotus-account").start()
        }
    }
}
