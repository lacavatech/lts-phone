package com.lacavatech.softphone.messages

import com.lacavatech.softphone.accounts.Api
import com.lacavatech.softphone.accounts.Api.ApiError
import org.json.JSONArray
import org.json.JSONObject
import java.net.URL
import java.net.URLEncoder
import java.util.UUID

/** Messages endpoints of the module. Each call uses one account's token; the server decides what it may see. */
object MessagesApi {
    private fun json(bytes: ByteArray): JSONObject {
        val text = String(bytes)
        return if (text.trimStart().startsWith("{")) JSONObject(text) else JSONObject()
    }

    private fun message(bytes: ByteArray): String? = json(bytes).optString("message").ifEmpty { null }

    private fun query(vararg pairs: Pair<String, String?>) = pairs.filter { it.second != null }
        .joinToString("&") { "${it.first}=${URLEncoder.encode(it.second, "UTF-8")}" }

    private fun get(server: String, path: String, token: String): JSONObject {
        val (status, body) = Api.request("GET", Api.endpointUrl(server, path), token, null, null)
        when (status) {
            200 -> return json(body)
            401 -> throw ApiError.Unauthorized()
            else -> throw ApiError.Server(status, message(body))
        }
    }

    fun conversations(server: String, token: String, limit: Int = 100): List<Conversation> {
        val o = get(server, "conversations?" + query("limit" to limit.toString()), token)
        val list = o.optJSONArray("conversations") ?: JSONArray()
        return (0 until list.length()).map { Parse.conversation(list.getJSONObject(it)) }
    }

    fun messages(server: String, token: String, local: String, remote: String, before: String?, limit: Int = 50): MessagePage {
        val o = get(server, "conversations/messages?" + query("local" to local, "remote" to remote,
            "before" to before, "limit" to limit.toString()), token)
        val list = o.optJSONArray("messages") ?: JSONArray()
        return MessagePage((0 until list.length()).map { Parse.message(list.getJSONObject(it)) }, o.optBoolean("has_more"))
    }

    fun markRead(server: String, token: String, local: String, remote: String, ids: List<String>) {
        val body = JSONObject().put("local", local).put("remote", remote).put("message_uuids", JSONArray(ids))
        val (status, response) = Api.request("POST", Api.endpointUrl(server, "conversations/read"), token,
            body.toString().toByteArray(), "application/json")
        when (status) {
            200 -> return
            401 -> throw ApiError.Unauthorized()
            else -> throw ApiError.Server(status, message(response))
        }
    }

    /** Sends text and/or one JPEG picture. Reusing `idempotencyKey` after a timeout returns the first send. */
    fun send(server: String, token: String, local: String, remote: String, text: String?, jpeg: ByteArray?,
             idempotencyKey: String): SentMessage {
        val boundary = "softphone-${UUID.randomUUID()}"
        val out = java.io.ByteArrayOutputStream()
        fun field(name: String, value: String) =
            out.write("--$boundary\r\nContent-Disposition: form-data; name=\"$name\"\r\n\r\n$value\r\n".toByteArray())
        field("local", local)
        field("remote", remote)
        if (!text.isNullOrEmpty()) field("text", text)
        if (jpeg != null) {
            out.write("--$boundary\r\nContent-Disposition: form-data; name=\"media[]\"; filename=\"picture.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".toByteArray())
            out.write(jpeg)
            out.write("\r\n".toByteArray())
        }
        out.write("--$boundary--\r\n".toByteArray())
        val (status, body) = Api.request("POST", Api.endpointUrl(server, "messages"), token, out.toByteArray(),
            "multipart/form-data; boundary=$boundary", mapOf("Idempotency-Key" to idempotencyKey), readTimeoutMs = 60_000)
        when (status) {
            200, 201 -> {
                val m = json(body).getJSONObject("message")
                return SentMessage(m.getString("id"), m.getString("local"), m.getString("remote"))
            }
            401 -> throw ApiError.Unauthorized()
            403 -> throw ApiError.Server(403, "This account cannot text from that number.")
            413 -> throw ApiError.Server(413, "The picture is too large to send.")
            else -> throw ApiError.Server(status, message(body) ?: "The message could not be sent.")
        }
    }

    /** Downloads an attachment. `path` is the server-relative path from a message's media item. */
    fun media(server: String, token: String, path: String): ByteArray {
        if (!path.startsWith("/api/softphone/v1/media/") || path.contains("..")) throw ApiError.Server(0, "Bad attachment path.")
        val (status, body) = Api.request("GET", URL(server.trimEnd('/') + path), token, null, null, readTimeoutMs = 60_000)
        when (status) {
            200 -> return body
            401 -> throw ApiError.Unauthorized()
            else -> throw ApiError.Server(status, "The picture could not be loaded.")
        }
    }
}
