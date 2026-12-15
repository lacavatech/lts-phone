package com.lacavatech.softphone.accounts

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * SIP passwords and account tokens, encrypted with an AES key that never leaves the Android Keystore.
 * The app's backups are off, so the ciphertext does not leave the phone either.
 */
class Secrets(context: Context) {
    private val prefs = context.getSharedPreferences("secrets", Context.MODE_PRIVATE)

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build())
        return generator.generateKey()
    }

    fun save(accountId: String, secrets: AccountSecrets) {
        val plain = JSONObject().put("sip", secrets.sipPassword).put("token", secrets.accountToken).toString()
        val cipher = Cipher.getInstance(TRANSFORMATION).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = cipher.iv + cipher.doFinal(plain.toByteArray())
        if (!prefs.edit().putString(accountId, Base64.encodeToString(sealed, Base64.NO_WRAP)).commit()) {
            throw IllegalStateException("Could not store the account's secrets.")
        }
    }

    fun get(accountId: String): AccountSecrets? = try {
        val sealed = Base64.decode(prefs.getString(accountId, null) ?: return null, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, sealed, 0, 12))
        val json = JSONObject(String(cipher.doFinal(sealed, 12, sealed.size - 12)))
        AccountSecrets(json.getString("sip"), json.getString("token"))
    } catch (e: Exception) {
        null
    }

    fun delete(accountId: String) { prefs.edit().remove(accountId).commit() }

    private companion object {
        const val ALIAS = "lts-account-secrets"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
    }
}
