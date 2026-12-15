package com.lacavatech.softphone

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Decline and Hang Up buttons in the call notifications. */
class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val callId = intent.getStringExtra(CallActivity.EXTRA_CALL_ID) ?: return
        when (intent.action) {
            DECLINE -> Phone.decline(callId)
            HANG_UP -> Phone.hangUp(callId)
        }
    }

    companion object {
        const val DECLINE = "com.lacavatech.softphone.DECLINE"
        const val HANG_UP = "com.lacavatech.softphone.HANG_UP"
    }
}
