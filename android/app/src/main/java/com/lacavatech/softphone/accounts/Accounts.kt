package com.lacavatech.softphone.accounts

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.util.Log
import com.lacavatech.softphone.TAG
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import org.json.JSONArray

/** Enrolled accounts: enrollment, sign-out, and the server check that notices a revoked device. */
@SuppressLint("StaticFieldLeak") // application context only
object Accounts {
    private lateinit var context: Context
    lateinit var secrets: Secrets
        private set
    private val prefs get() = context.getSharedPreferences("accounts", Context.MODE_PRIVATE)

    private val _list = MutableStateFlow<List<Account>>(emptyList())
    val list: StateFlow<List<Account>> = _list

    /** A message for the user, such as an account removed by the server. */
    val notice = MutableStateFlow<String?>(null)

    /** Called after an account is added, removed or changed, so the SIP engine can follow. */
    var onChanged: (() -> Unit)? = null

    fun init(appContext: Context) {
        if (::context.isInitialized) return
        context = appContext.applicationContext
        secrets = Secrets(context)
        val json = prefs.getString("list", null)
        _list.value = if (json == null) emptyList() else JSONArray(json).let { a -> (0 until a.length()).map { Account.fromJson(a.getJSONObject(it)) } }
    }

    var lastUsedId: String?
        get() = prefs.getString("lastUsed", null)
        set(value) { prefs.edit().putString("lastUsed", value).apply() }

    fun byId(id: String?) = _list.value.firstOrNull { it.id == id }

    /** The account a call is placed from by default: the last used one, else the first. */
    val defaultAccount: Account? get() = byId(lastUsedId) ?: _list.value.firstOrNull()

    private fun save(list: List<Account>) {
        prefs.edit().putString("list", JSONArray(list.map { it.toJson() }).toString()).commit()
        _list.value = list
        onChanged?.invoke()
    }

    private val deviceName: String
        get() = Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME)
            ?: "${Build.MANUFACTURER} ${Build.MODEL}"

    private val pushToken: String? get() = context.getSharedPreferences("phone", Context.MODE_PRIVATE).getString("fcmToken", null)

    /** Redeems a one-time code. Enrolling an extension that is already on this phone replaces it. */
    suspend fun enroll(code: EnrollmentCode): Account = withContext(Dispatchers.IO) {
        val result = Api.enroll(code, deviceName, pushToken)
        val account = Account(
            id = result.deviceUuid, server = code.server, domain = result.sipDomain, extension = result.extension,
            displayName = result.displayName ?: result.extension,
            label = Account.defaultLabel(result.extension, result.sipDomain),
            sipUsername = result.sipUsername, transport = result.transport,
            gatewayHost = result.gatewayHost, gatewayPort = result.gatewayPort, enrolledAt = System.currentTimeMillis(),
        )
        try {
            secrets.save(account.id, AccountSecrets(result.sipPassword, result.accountToken))
        } catch (e: Exception) {
            // Without its secrets the account is useless here: release the new device on the server.
            secrets.delete(account.id)
            runCatching { Api.signOut(code.server, result.accountToken) }
            throw IllegalStateException("This phone could not store the account securely. Nothing was added; try again.")
        }
        val replaced = _list.value.filter { it.aor == account.aor && it.id != account.id }
        withContext(Dispatchers.Main) {
            save(_list.value.filterNot { it in replaced } + account)
            if (lastUsedId == null || byId(lastUsedId) == null) lastUsedId = account.id
        }
        replaced.forEach { old -> secrets.get(old.id)?.let { runCatching { Api.signOut(old.server, it.accountToken) } }; secrets.delete(old.id) }
        Log.i(TAG, "account enrolled: ${account.label}")
        account
    }

    /** Signs out on the server, then removes the account here. False if the server could not be reached. */
    suspend fun signOut(account: Account): Boolean {
        val reached = withContext(Dispatchers.IO) {
            val token = secrets.get(account.id)?.accountToken ?: return@withContext true
            runCatching { Api.signOut(account.server, token) }.isSuccess
        }
        removeLocally(account)
        return reached
    }

    /** Asks the server about every account; removes those it no longer accepts. Network errors change nothing. */
    suspend fun checkAll() {
        for (account in _list.value) {
            val token = secrets.get(account.id)?.accountToken ?: continue
            try {
                val info = withContext(Dispatchers.IO) { Api.account(account.server, token) }
                if (info.displayName != account.displayName) {
                    save(_list.value.map { if (it.id == account.id) it.copy(displayName = info.displayName) else it })
                }
            } catch (e: Api.ApiError.Unauthorized) {
                if (byId(account.id) == null) continue
                removeLocally(account)
                notice.value = "${account.label} was signed out by your administrator."
                Log.i(TAG, "account revoked: ${account.label}")
            } catch (e: Exception) {
                continue
            }
        }
    }

    /** A new FCM token: every account's server learns it, for message and voicemail notifications. */
    suspend fun pushTokenChanged(token: String) {
        for (account in _list.value) {
            val accountToken = secrets.get(account.id)?.accountToken ?: continue
            try {
                withContext(Dispatchers.IO) { Api.updatePushToken(account.server, accountToken, token) }
            } catch (e: Api.ApiError.Unauthorized) {
                checkAll()
                return
            } catch (e: Exception) {
                Log.w(TAG, "push token not sent for ${account.label}: ${e.javaClass.simpleName}")
            }
        }
    }

    fun rename(account: Account, label: String) {
        val trimmed = label.trim().take(40).ifEmpty { Account.defaultLabel(account.extension, account.domain) }
        save(_list.value.map { if (it.id == account.id) it.copy(label = trimmed) else it })
    }

    private fun removeLocally(account: Account) {
        secrets.delete(account.id)
        save(_list.value.filter { it.id != account.id })
        if (lastUsedId == account.id) lastUsedId = _list.value.firstOrNull()?.id
    }
}
