package com.lacavatech.softphone

import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.features.Voicemails
import kotlinx.coroutines.launch
import com.lacavatech.softphone.messages.ConversationKey
import com.lacavatech.softphone.messages.MessageNotifications
import com.lacavatech.softphone.messages.Messaging

/**
 * Firebase push. The gateway sends one when a call arrives for any account on this phone (call-id,
 * from-uri, display-name); the PBX module sends message and voicemail notices (type).
 */
class PushService : FirebaseMessagingService() {
    // Firebase calls these on a worker thread; Linphone runs on the main thread only.
    private val main = Handler(Looper.getMainLooper())

    override fun onNewToken(token: String) {
        main.post {
            Phone.start(applicationContext)
            if (Phone.setPushToken(token)) App.pushTokenChanged(token)
        }
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        // Field names only: values can hold phone numbers.
        Log.i(TAG, "push received: priority=${message.priority}/${message.originalPriority} keys=${data.keys.sorted()}")
        val callId = data["call-id"]
        if (callId.isNullOrEmpty()) {
            when (data["type"]) {
                "message" -> message(data)
                "voicemail" -> {
                    Accounts.init(applicationContext)
                    Voicemails.notify(applicationContext, data["device_uuid"], data["voicemail_uuid"], data["body"] ?: "New voicemail")
                    main.post { App.scope.launch { Voicemails.refresh(applicationContext) } }
                }
            }
            return
        }
        // Hold the CPU while Linphone reconnects and the gateway delivers the call.
        getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "lts:push").acquire(30_000)
        main.post {
            Phone.start(applicationContext)
            Phone.handleCallPush(callId, data["display-name"], data["from-uri"], data["to-uri"])
        }
    }

    /** A text to one of this phone's numbers. Shown unless that conversation is open on screen. */
    private fun message(data: Map<String, String>) {
        val account = data["device_uuid"] ?: return
        val local = data["local"] ?: return
        val remote = data["remote"] ?: return
        val key = ConversationKey(account, local, remote)
        Accounts.init(applicationContext)
        val visible = Messaging.visibleConversation
        val onScreen = visible != null && visible.local == local && visible.remote == remote
        if (!onScreen) MessageNotifications.show(applicationContext, key, data["title"] ?: "", data["body"] ?: "New message")
        main.post {
            Messaging.arrivals.tryEmit(key)
            App.refreshMessages()
        }
    }
}
