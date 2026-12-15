package com.lacavatech.softphone.features

import com.lacavatech.softphone.accounts.Api
import com.lacavatech.softphone.accounts.Api.ApiError
import com.lacavatech.softphone.messages.Parse
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLEncoder
import java.time.Instant

// R8 voicemail, R9 call history, R10 DND and forwarding, R11 directory and BLF.
// The server scopes everything to the account's own extension and domain.

data class CallRecord(
    val id: String, val incoming: Boolean, val result: String, val name: String?, val number: String,
    val startedAt: Instant, val duration: Int, val viaType: String?, val viaName: String?,
) {
    /** answered, answered_elsewhere, missed, voicemail, cancelled, failed */
    val missed: Boolean get() = incoming && (result == "missed" || result == "voicemail")
}

data class Voicemail(
    val id: String, val callerName: String, val callerNumber: String, val receivedAt: Instant?, val duration: Int,
    val heard: Boolean, val transcription: String?,
) {
    val caller: String get() = callerName.trim().ifEmpty { callerNumber.ifEmpty { "Unknown" } }
}

enum class ForwardType(val key: String, val title: String) {
    All("all", "Forward all calls"),
    Busy("busy", "When busy"),
    NoAnswer("no_answer", "When not answered"),
    NotRegistered("not_registered", "When no phone is connected"),
}

data class Forward(val enabled: Boolean, val destination: String?, val allowed: Boolean)

data class CallSettings(val dnd: Boolean, val dndAllowed: Boolean, val forwarding: Map<ForwardType, Forward>) {
    fun forward(type: ForwardType) = forwarding[type] ?: Forward(false, null, false)
    val forwardingAllTo: String? get() = forward(ForwardType.All).takeIf { it.enabled }?.destination
}

data class DirectoryExtension(val extension: String, val name: String, val me: Boolean)
data class PhonebookContact(val id: String, val name: String, val number: String, val phonebook: String)
data class Directory(val extensions: List<DirectoryExtension>, val contacts: List<PhonebookContact>)

enum class Presence { Idle, Ringing, Busy, Dnd, Offline }

object FeatureParse {
    private fun str(o: JSONObject, key: String) = o.optString(key).takeIf { it.isNotEmpty() && it != "null" }

    fun calls(o: JSONObject): Pair<List<CallRecord>, Boolean> {
        val list = o.optJSONArray("calls") ?: JSONArray()
        return (0 until list.length()).map { i ->
            val c = list.getJSONObject(i)
            val via = c.optJSONObject("via")
            CallRecord(c.getString("id"), c.optString("direction") == "in", c.optString("result"), str(c, "name"),
                c.optString("number"), Parse.time(c.optString("started_at")) ?: Instant.EPOCH, c.optInt("duration"),
                via?.let { str(it, "type") }, via?.let { str(it, "name") })
        } to o.optBoolean("has_more")
    }

    fun voicemails(o: JSONObject): List<Voicemail> {
        val list = o.optJSONArray("messages") ?: JSONArray()
        return (0 until list.length()).map { i ->
            val v = list.getJSONObject(i)
            Voicemail(v.getString("id"), v.optString("caller_name"), v.optString("caller_number"),
                Parse.time(v.optString("received_at")), v.optInt("duration"), v.optBoolean("heard"), str(v, "transcription"))
        }
    }

    fun callSettings(o: JSONObject): CallSettings {
        val dnd = o.optJSONObject("do_not_disturb") ?: JSONObject()
        val fw = o.optJSONObject("forwarding") ?: JSONObject()
        return CallSettings(dnd.optBoolean("enabled"), dnd.optBoolean("allowed"),
            ForwardType.entries.associateWith { t ->
                val f = fw.optJSONObject(t.key) ?: JSONObject()
                Forward(f.optBoolean("enabled"), str(f, "destination"), f.optBoolean("allowed"))
            })
    }

    fun directory(o: JSONObject): Directory {
        val ext = o.optJSONArray("extensions") ?: JSONArray()
        val con = o.optJSONArray("contacts") ?: JSONArray()
        return Directory(
            (0 until ext.length()).map { val e = ext.getJSONObject(it); DirectoryExtension(e.getString("extension"), e.optString("name"), e.optBoolean("me")) },
            (0 until con.length()).map { val c = con.getJSONObject(it); PhonebookContact(c.getString("id"), c.optString("name"), c.optString("number"), c.optString("phonebook")) },
        )
    }

    /** Extension → lamp, or null when the PBX could not tell. Unknown states are left out. */
    fun presence(o: JSONObject): Map<String, Presence>? {
        val states = o.optJSONObject("states") ?: return null
        return states.keys().asSequence().mapNotNull { ext ->
            Presence.entries.firstOrNull { it.name.equals(states.optString(ext), ignoreCase = true) }?.let { ext to it }
        }.toMap()
    }
}

object FeatureApi {
    private fun json(bytes: ByteArray): JSONObject = String(bytes).let { if (it.trimStart().startsWith("{")) JSONObject(it) else JSONObject() }
    private fun msg(bytes: ByteArray) = json(bytes).optString("message").ifEmpty { null }

    private fun call(method: String, server: String, path: String, token: String, body: JSONObject? = null): JSONObject {
        val (status, response) = Api.request(method, Api.endpointUrl(server, path), token, body?.toString()?.toByteArray(),
            if (body != null) "application/json" else null)
        when (status) {
            200 -> return json(response)
            204 -> return JSONObject()
            401 -> throw ApiError.Unauthorized()
            403 -> throw ApiError.Server(403, msg(response) ?: "Your PBX account is not allowed to change this setting.")
            404 -> throw ApiError.Server(404, msg(response) ?: "Not found.")
            422 -> throw ApiError.Server(422, msg(response) ?: "Check the number and try again.")
            else -> throw ApiError.Server(status, msg(response))
        }
    }

    fun calls(server: String, token: String, groups: Boolean, before: Instant? = null, limit: Int = 100): Pair<List<CallRecord>, Boolean> {
        var q = "calls?limit=$limit&groups=${if (groups) 1 else 0}"
        if (before != null) q += "&before=" + URLEncoder.encode(before.toString(), "UTF-8")
        return FeatureParse.calls(call("GET", server, q, token))
    }

    fun voicemails(server: String, token: String) = FeatureParse.voicemails(call("GET", server, "voicemails", token))

    /** The recording (WAV or MP3). */
    fun voicemailAudio(server: String, token: String, id: String): ByteArray {
        val (status, body) = Api.request("GET", Api.endpointUrl(server, "voicemails/${enc(id)}/audio"), token, null, null, readTimeoutMs = 60_000)
        when (status) {
            200 -> return body
            401 -> throw ApiError.Unauthorized()
            404 -> throw ApiError.Server(404, "This voicemail is no longer available.")
            else -> throw ApiError.Server(status, "The recording could not be loaded.")
        }
    }

    fun markVoicemails(server: String, token: String, ids: List<String>, heard: Boolean) {
        call("POST", server, "voicemails/heard", token, JSONObject().put("ids", JSONArray(ids)).put("heard", heard))
    }

    fun deleteVoicemail(server: String, token: String, id: String) {
        try { call("DELETE", server, "voicemails/${enc(id)}", token) } catch (e: ApiError.Server) { if (e.status != 404) throw e }
    }

    fun callSettings(server: String, token: String) = FeatureParse.callSettings(call("GET", server, "call-settings", token))

    fun setDnd(server: String, token: String, enabled: Boolean) =
        FeatureParse.callSettings(call("PATCH", server, "call-settings", token, JSONObject().put("do_not_disturb", enabled)))

    fun setForwarding(server: String, token: String, type: ForwardType, enabled: Boolean, destination: String?) =
        FeatureParse.callSettings(call("PATCH", server, "call-settings", token, JSONObject().put("forwarding",
            JSONObject().put(type.key, JSONObject().put("enabled", enabled).put("destination", destination ?: JSONObject.NULL)))))

    fun directory(server: String, token: String) = FeatureParse.directory(call("GET", server, "directory", token))

    fun presence(server: String, token: String) = FeatureParse.presence(call("GET", server, "directory/presence", token))

    private fun enc(id: String) = URLEncoder.encode(id, "UTF-8")

    /** A typed or pasted number as the PBX wants it: digits with an optional leading +. */
    fun dialableDestination(input: String): String? {
        val trimmed = input.trim()
        val digits = trimmed.filter { it.code < 128 && it.isDigit() }
        if (digits.length !in 2..15) return null
        if (!trimmed.all { (it.code < 128 && it.isDigit()) || it in " -().+" }) return null
        if (trimmed.drop(1).contains('+')) return null
        return (if (trimmed.startsWith("+")) "+" else "") + digits
    }
}
