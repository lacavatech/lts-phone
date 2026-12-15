package com.lacavatech.softphone.messages

import org.json.JSONObject
import java.time.Instant
import java.time.OffsetDateTime

/** Which account, which of its numbers, which remote party (a number or a group UUID). */
data class ConversationKey(val accountId: String, val local: String, val remote: String) {
    val id: String get() = "$accountId|$local|$remote"
}

data class LastMessage(val id: String, val outgoing: Boolean, val text: String, val hasMedia: Boolean, val createdAt: Instant)

data class Conversation(
    val local: String, val remote: String, val groupUuid: String?, val recipients: List<String>,
    val unread: Int, val last: LastMessage,
)

/** One conversation in the merged inbox, labeled with the account it belongs to. */
data class InboxEntry(val accountId: String, val conversation: Conversation) {
    val key: ConversationKey get() = ConversationKey(accountId, conversation.local, conversation.remote)
}

data class Media(val index: Int, val name: String?, val mimeType: String?, val path: String)

data class Message(
    val id: String, val outgoing: Boolean, val text: String, val status: String?, val source: String?,
    val createdAt: Instant?, val media: List<Media>,
)

data class MessagePage(val messages: List<Message>, val hasMore: Boolean)

data class SentMessage(val id: String, val local: String, val remote: String)

/** JSON from the module's API (`/api/softphone/v1`). */
object Parse {
    fun time(value: String?): Instant? = value?.takeIf { it.isNotEmpty() && it != "null" }?.let {
        try { OffsetDateTime.parse(it).toInstant() } catch (e: Exception) { null }
    }

    fun conversation(o: JSONObject): Conversation {
        val last = o.getJSONObject("last_message")
        val recipients = o.optJSONArray("recipients")
        val remote = o.getString("remote")
        return Conversation(
            local = o.getString("local"),
            remote = remote,
            groupUuid = o.optString("message_group_uuid").takeIf { it.isNotEmpty() && it != "null" },
            recipients = if (recipients == null || recipients.length() == 0) listOf(remote)
                else (0 until recipients.length()).map { recipients.getString(it) },
            unread = o.optInt("unread", 0),
            last = LastMessage(
                id = last.getString("id"),
                outgoing = last.optString("direction") == "out",
                text = last.optString("text"),
                hasMedia = last.optBoolean("has_media"),
                createdAt = time(last.optString("created_at")) ?: Instant.EPOCH,
            ),
        )
    }

    fun message(o: JSONObject): Message {
        val media = o.optJSONArray("media")
        return Message(
            id = o.getString("id"),
            outgoing = o.optString("direction") == "out",
            text = o.optString("text"),
            status = o.optString("status").takeIf { it.isNotEmpty() && it != "null" },
            source = o.optString("source").takeIf { it.isNotEmpty() && it != "null" },
            createdAt = time(o.optString("created_at")),
            media = (0 until (media?.length() ?: 0)).map { i ->
                val m = media!!.getJSONObject(i)
                Media(m.optInt("index", i), m.optString("name").takeIf { it.isNotEmpty() && it != "null" },
                    m.optString("mime_type").takeIf { it.isNotEmpty() && it != "null" }, m.getString("path"))
            },
        )
    }
}

object PhoneFormat {
    /** +17705550109 → (770) 555-0109; anything else unchanged. */
    fun display(number: String): String {
        val digits = number.filter { it.isDigit() }
        val national = if (digits.length == 11 && digits.startsWith("1")) digits.drop(1) else digits
        if (national.length != 10 || !(number.startsWith("+1") || digits.length == 10)) return number
        return "(${national.take(3)}) ${national.substring(3, 6)}-${national.takeLast(4)}"
    }

    /** US numbers as E.164, and + numbers kept; null when it isn't a phone number. The server checks again. */
    fun e164(input: String): String? {
        val digits = input.filter { it.code < 128 && it.isDigit() }
        if (digits.length == 10) return "+1$digits"
        if (digits.length == 11 && digits.startsWith("1")) return "+$digits"
        if (input.trim().startsWith("+") && digits.length in 8..15) return "+$digits"
        return null
    }

    /** The same number however it is written: digits only, US numbers without the leading 1. */
    fun key(number: String): String? {
        var digits = number.filter { it.code < 128 && it.isDigit() }
        if (digits.length == 11 && digits.startsWith("1")) digits = digits.drop(1)
        return if (digits.length >= 7) digits else null
    }
}
