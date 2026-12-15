package com.lacavatech.softphone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import androidx.core.app.NotificationCompat
import androidx.core.app.Person

object CallNotifications {
    const val INCOMING_CHANNEL = "incoming-calls"
    const val ONGOING_CHANNEL = "ongoing-calls"
    const val INCOMING_ID = 1
    const val ONGOING_ID = 2

    fun createChannels(context: Context) {
        val manager = context.getSystemService(NotificationManager::class.java)
        val incoming = NotificationChannel(INCOMING_CHANNEL, "Incoming calls", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "Rings for calls to your LTS Phone accounts"
            setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE),
                     AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                         .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build())
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 800, 800)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        val ongoing = NotificationChannel(ONGOING_CHANNEL, "Calls in progress", NotificationManager.IMPORTANCE_LOW)
        manager.createNotificationChannels(listOf(incoming, ongoing))
    }

    private fun callScreen(context: Context, callId: String, action: String, request: Int): PendingIntent =
        PendingIntent.getActivity(context, request,
            Intent(context, CallActivity::class.java).setAction(action).putExtra(CallActivity.EXTRA_CALL_ID, callId)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun action(context: Context, callId: String, action: String, request: Int): PendingIntent =
        PendingIntent.getBroadcast(context, request,
            Intent(context, CallActionReceiver::class.java).setAction(action).putExtra(CallActivity.EXTRA_CALL_ID, callId),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    private fun person(row: CallRow?): Person =
        Person.Builder().setName(row?.name ?: row?.number?.ifEmpty { null } ?: "Unknown caller").setImportant(true).build()

    /** Posting again with the same ID updates the shown call without ringing from the start. */
    fun showIncoming(context: Context, callId: String) {
        val row = Phone.describe(callId)
        val caller = person(row)
        val text = when {
            row == null || row.accountLabel.isEmpty() -> "Incoming call"
            else -> "Incoming call · ${row.accountLabel}"
        }
        val notification = NotificationCompat.Builder(context, INCOMING_CHANNEL)
            .setSmallIcon(android.R.drawable.sym_call_incoming)
            .setContentTitle(caller.name)
            .setContentText(text)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setFullScreenIntent(callScreen(context, callId, CallActivity.ACTION_SHOW, 10), true)
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(caller,
                action(context, callId, CallActionReceiver.DECLINE, 11),
                callScreen(context, callId, CallActivity.ACTION_ANSWER, 12)))
            .build()
        notification.flags = notification.flags or Notification.FLAG_INSISTENT // ring until answered
        context.getSystemService(NotificationManager::class.java).notify(INCOMING_ID, notification)
    }

    fun cancelIncoming(context: Context) =
        context.getSystemService(NotificationManager::class.java).cancel(INCOMING_ID)

    fun ongoing(context: Context): Notification {
        val row = Phone.state.value.calls.firstOrNull { it.state != CallState.Ringing && it.state != CallState.WaitingForInvite }
            ?: Phone.state.value.calls.firstOrNull()
        val callId = row?.id ?: ""
        return NotificationCompat.Builder(context, ONGOING_CHANNEL)
            .setSmallIcon(android.R.drawable.sym_action_call)
            .setContentTitle(person(row).name)
            .setContentText(row?.accountLabel ?: "")
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setUsesChronometer(row?.connectedAt != null)
            .setWhen(row?.connectedAt ?: System.currentTimeMillis())
            .setContentIntent(callScreen(context, callId, CallActivity.ACTION_SHOW, 13))
            .setStyle(NotificationCompat.CallStyle.forOngoingCall(person(row), action(context, callId, CallActionReceiver.HANG_UP, 14)))
            .build()
    }
}
