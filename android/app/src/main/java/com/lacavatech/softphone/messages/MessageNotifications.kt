package com.lacavatech.softphone.messages

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.Person
import com.lacavatech.softphone.MainActivity
import com.lacavatech.softphone.accounts.Accounts

/** One notification per conversation; a new text adds to it (MessagingStyle), like a phone's own messages app. */
object MessageNotifications {
    const val CHANNEL = "messages"
    private const val ID = 100
    private const val GROUP = "com.lacavatech.softphone.MESSAGES"

    fun createChannel(context: Context) {
        val channel = NotificationChannel(CHANNEL, "Messages", NotificationManager.IMPORTANCE_HIGH).apply {
            description = "Texts to your LTS Phone numbers"
        }
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
    }

    private fun tag(key: ConversationKey) = "msg|${key.local}|${key.remote}"

    fun openIntent(context: Context, key: ConversationKey): PendingIntent = PendingIntent.getActivity(
        context, tag(key).hashCode(),
        Intent(context, MainActivity::class.java).setAction(MainActivity.ACTION_OPEN_CONVERSATION)
            .putExtra(MainActivity.EXTRA_ACCOUNT, key.accountId)
            .putExtra(MainActivity.EXTRA_LOCAL, key.local)
            .putExtra(MainActivity.EXTRA_REMOTE, key.remote)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    /**
     * Shows a message push. [sender] is the remote number from the push (its title); [body] its text, or
     * "New picture message" when the server sends no text. The account in the push may be another account on
     * this phone that shares the number.
     */
    @android.annotation.SuppressLint("MissingPermission") // checked by areNotificationsEnabled
    fun show(context: Context, key: ConversationKey, sender: String, body: String) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return
        val resolved = Messaging.resolve(key) ?: key
        val account = Accounts.byId(resolved.accountId)
        val name = DeviceContacts.lookup(context, sender) ?: PhoneFormat.display(sender)
        val person = Person.Builder().setName(name).setKey(PhoneFormat.key(sender) ?: sender).build()
        val me = Person.Builder().setName("You").build()

        // Keep the texts already shown for this conversation.
        val existing = manager.activeNotifications.firstOrNull { it.tag == tag(key) && it.id == ID }?.notification
        val style = existing?.let { NotificationCompat.MessagingStyle.extractMessagingStyleFromNotification(it) }
            ?: NotificationCompat.MessagingStyle(me)
        style.addMessage(body, System.currentTimeMillis(), person)
        val isGroup = key.remote.length == 36 && key.remote.count { it == '-' } == 4
        if (isGroup) style.setGroupConversation(true).setConversationTitle("Group text")

        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.sym_action_chat)
            .setStyle(style)
            .setSubText(account?.let { "${it.label} · ${PhoneFormat.display(key.local)}" } ?: PhoneFormat.display(key.local))
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setGroup(GROUP)
            .setContentIntent(openIntent(context, resolved))
            .build()
        manager.notify(tag(key), ID, notification)
    }

    fun cancel(context: Context, key: ConversationKey) = NotificationManagerCompat.from(context).cancel(tag(key), ID)
}
