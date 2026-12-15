package com.lacavatech.softphone.accounts

import android.net.Uri
import org.json.JSONObject
import java.net.URI

/**
 * What an admin hands to a user: the QR content (`{"v":1,"url":…,"token":…}`), or the same as a link
 * (`ltsphone://enroll?url=…&token=…`). Only HTTPS servers and `spe_` codes are accepted. Same rules as the
 * Apple app's EnrollmentCode.
 */
data class EnrollmentCode(val server: String, val token: String) {
    class ParseError(message: String) : Exception(message)

    companion object {
        const val SCHEME = "ltsphone"

        fun parse(input: String): EnrollmentCode {
            val text = input.trim()
            val server: String?
            val token: String?
            if (text.startsWith("{")) {
                val json = try { JSONObject(text) } catch (e: Exception) { throw unrecognized() }
                if (json.has("v") && json.optInt("v", -1) != 1) throw unrecognized()
                server = json.optString("url").ifEmpty { null }
                token = json.optString("token").ifEmpty { null }
            } else {
                val uri = try { URI(text) } catch (e: Exception) { throw unrecognized() }
                if (!SCHEME.equals(uri.scheme, ignoreCase = true) || uri.host != "enroll") throw unrecognized()
                val query = query(uri.rawQuery ?: "")
                server = query["url"]
                token = query["token"]
            }

            val url = try { URI(server ?: throw unrecognized()) } catch (e: ParseError) { throw e } catch (e: Exception) { throw unrecognized() }
            if (url.host.isNullOrEmpty()) throw unrecognized()
            if (!"https".equals(url.scheme, ignoreCase = true)) throw ParseError("The enrollment code points to a server without HTTPS.")
            if (token == null || !token.startsWith("spe_") || token.length !in 20..100 ||
                !token.all { it.code < 128 && (it.isLetterOrDigit() || it == '_' || it == '-') }) {
                throw ParseError("The enrollment code is incomplete.")
            }
            return EnrollmentCode(server!!.trimEnd('/'), token)
        }

        private fun unrecognized() = ParseError("This is not a softphone enrollment code.")

        private fun query(raw: String): Map<String, String> = raw.split('&').mapNotNull { part ->
            val i = part.indexOf('=')
            if (i <= 0) null else part.substring(0, i) to java.net.URLDecoder.decode(part.substring(i + 1), "UTF-8")
        }.toMap()
    }

    /** The link form. */
    val link: String get() = Uri.Builder().scheme(SCHEME).authority("enroll")
        .appendQueryParameter("url", server).appendQueryParameter("token", token).build().toString()
}
