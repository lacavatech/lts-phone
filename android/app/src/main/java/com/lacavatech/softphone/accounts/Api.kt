package com.lacavatech.softphone.accounts

import org.json.JSONObject
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

/** Client for the FS PBX Softphone module (`/api/softphone/v1`). Never logs tokens or passwords. */
object Api {
    sealed class ApiError(message: String) : Exception(message) {
        /** The account token is no longer valid: the device was revoked or the extension changed. */
        class Unauthorized : ApiError("This account was signed out by the server.")
        class InvalidCode(message: String) : ApiError(message)
        class Conflict(message: String) : ApiError(message)
        class Server(val status: Int, message: String?) : ApiError(message ?: "The server returned an error ($status).")
        class Network(message: String) : ApiError(message)
    }

    data class Enrollment(
        val deviceUuid: String, val accountToken: String, val domain: String, val extension: String,
        val displayName: String?, val sipUsername: String, val sipPassword: String, val sipDomain: String,
        val transport: String, val gatewayHost: String, val gatewayPort: Int,
    )

    data class AccountInfo(val domain: String, val extension: String, val displayName: String, val numbers: List<String>)

    private fun endpoint(server: String, path: String) = URL("${server.trimEnd('/')}/api/softphone/v1/$path")

    fun enroll(code: EnrollmentCode, deviceName: String?, pushToken: String?): Enrollment {
        val body = JSONObject().put("token", code.token).put("platform", "android")
        deviceName?.takeIf { it.isNotBlank() }?.let { body.put("name", it.take(100)) }
        pushToken?.let { body.put("push_token", it) }
        val (status, json) = send("POST", endpoint(code.server, "enroll"), null, body)
        when (status) {
            201 -> {
                val account = json.getJSONObject("account")
                val sip = json.getJSONObject("sip")
                val gateway = json.getJSONObject("gateway")
                return Enrollment(
                    json.getString("device_uuid"), json.getString("account_token"), account.getString("domain"),
                    account.getString("extension"), account.optString("display_name").ifEmpty { null },
                    sip.getString("username"), sip.getString("password"), sip.getString("domain"),
                    sip.getString("transport"), gateway.getString("host"), gateway.getInt("port"),
                )
            }
            422 -> throw ApiError.InvalidCode(message(json) ?: "This enrollment code is invalid or has expired.")
            409 -> throw ApiError.Conflict(message(json) ?: "This extension cannot be enrolled yet.")
            429 -> throw ApiError.Server(429, "Too many attempts. Wait a minute and try again.")
            else -> throw ApiError.Server(status, message(json))
        }
    }

    fun account(server: String, token: String): AccountInfo {
        val (status, json) = send("GET", endpoint(server, "account"), token, null)
        when (status) {
            200 -> {
                val a = json.getJSONObject("account")
                val numbers = a.optJSONArray("numbers")
                return AccountInfo(a.getString("domain"), a.getString("extension"), a.getString("display_name"),
                    (0 until (numbers?.length() ?: 0)).map { numbers!!.getString(it) })
            }
            401 -> throw ApiError.Unauthorized()
            else -> throw ApiError.Server(status, message(json))
        }
    }

    /** Sign this account out on the server: ends its token and, for the last device, restores the extension. */
    fun signOut(server: String, token: String) {
        val (status, json) = send("DELETE", endpoint(server, "device"), token, null)
        if (status != 204 && status != 401) throw ApiError.Server(status, message(json))
    }

    fun updatePushToken(server: String, token: String, pushToken: String) {
        val (status, json) = send("PUT", endpoint(server, "push-token"), token, JSONObject().put("push_token", pushToken))
        when (status) {
            204 -> return
            401 -> throw ApiError.Unauthorized()
            else -> throw ApiError.Server(status, message(json))
        }
    }

    private fun message(json: JSONObject): String? = json.optString("message").ifEmpty { null }

    private fun send(method: String, url: URL, token: String?, body: JSONObject?): Pair<Int, JSONObject> {
        val (status, bytes) = request(method, url, token, body?.toString()?.toByteArray(), if (body != null) "application/json" else null)
        val text = String(bytes)
        return status to (if (text.trimStart().startsWith("{")) JSONObject(text) else JSONObject())
    }

    internal fun endpointUrl(server: String, path: String) = endpoint(server, path)

    /** One HTTP request; returns the status and the raw response body. Never logs tokens or bodies. */
    internal fun request(
        method: String, url: URL, token: String?, body: ByteArray?, contentType: String?,
        headers: Map<String, String> = emptyMap(), readTimeoutMs: Int = 20_000,
    ): Pair<Int, ByteArray> {
        val connection = try { url.openConnection() as HttpURLConnection } catch (e: IOException) {
            throw ApiError.Network("Could not reach the server.")
        }
        return try {
            connection.requestMethod = method
            connection.connectTimeout = 15_000
            connection.readTimeout = readTimeoutMs
            connection.useCaches = false
            connection.instanceFollowRedirects = false // a redirect could carry the token elsewhere
            connection.setRequestProperty("Accept", "application/json")
            token?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            headers.forEach { (k, v) -> connection.setRequestProperty(k, v) }
            if (body != null) {
                connection.doOutput = true
                contentType?.let { connection.setRequestProperty("Content-Type", it) }
                connection.setFixedLengthStreamingMode(body.size)
                connection.outputStream.use { it.write(body) }
            }
            val status = connection.responseCode
            val stream = if (status >= 400) connection.errorStream else connection.inputStream
            status to (stream?.use { it.readBytes() } ?: ByteArray(0))
        } catch (e: ApiError) {
            throw e
        } catch (e: IOException) {
            throw ApiError.Network("Could not reach the server. Check the connection and try again.")
        } finally {
            connection.disconnect()
        }
    }
}
