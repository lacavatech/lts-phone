package com.lacavatech.softphone

import android.app.Application
import android.util.Log
import com.google.firebase.messaging.FirebaseMessaging
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.messages.MessageNotifications
import com.lacavatech.softphone.messages.Messaging
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

class LtsApp : Application() {
    override fun onCreate() {
        super.onCreate()
        CallNotifications.createChannels(this)
        MessageNotifications.createChannel(this)
        com.lacavatech.softphone.features.Voicemails.createChannel(this)
        Telecom.register(this)
        Phone.start(this)
        FirebaseMessaging.getInstance().token
            .addOnSuccessListener { if (Phone.setPushToken(it)) App.pushTokenChanged(it) }
            .addOnFailureListener { Log.w(TAG, "No push token: ${it.javaClass.simpleName}: ${it.message}") }
        App.checkAccounts()
    }
}

/** App-wide work that outlives a screen. Runs on the main thread. */
object App {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var lastCheck = 0L

    /** Asks the servers whether each account is still allowed; at most once a minute unless [force]d (a 401). */
    fun checkAccounts(force: Boolean = false) {
        val now = System.currentTimeMillis()
        if (!force && now - lastCheck < 60_000) return
        lastCheck = now
        scope.launch { Accounts.checkAll() }
    }

    private var messagesJob: kotlinx.coroutines.Job? = null

    /** Reloads the merged inbox (one refresh at a time). */
    fun refreshMessages() {
        if (messagesJob?.isActive == true) return
        messagesJob = scope.launch {
            if (Messaging.numbers.value.isEmpty()) Messaging.loadNumbers()
            Messaging.refreshInbox()
        }
    }

    fun pushTokenChanged(token: String) { scope.launch { Accounts.pushTokenChanged(token) } }

    fun notice(text: String) { Accounts.notice.value = text }
}
