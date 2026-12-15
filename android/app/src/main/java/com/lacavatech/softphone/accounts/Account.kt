package com.lacavatech.softphone.accounts

import org.json.JSONObject

/**
 * One enrolled extension on this phone. Secrets (SIP password, account token) live in [Secrets], never
 * here. `id` is the server's device UUID, so the same extension enrolled twice is two accounts.
 */
data class Account(
    val id: String,
    val server: String,
    val domain: String,
    val extension: String,
    val displayName: String,
    val label: String,
    val sipUsername: String,
    val transport: String,
    val gatewayHost: String,
    val gatewayPort: Int,
    val enrolledAt: Long,
) {
    /** The address-of-record, which is how calls are matched to accounts. */
    val aor: String get() = "$sipUsername@$domain".lowercase()

    fun toJson(): JSONObject = JSONObject()
        .put("id", id).put("server", server).put("domain", domain).put("extension", extension)
        .put("displayName", displayName).put("label", label).put("sipUsername", sipUsername)
        .put("transport", transport).put("gatewayHost", gatewayHost).put("gatewayPort", gatewayPort)
        .put("enrolledAt", enrolledAt)

    companion object {
        /** "2010 · test" for 2010@test.pbx.lacavatech.com: short enough for the call screen. */
        fun defaultLabel(extension: String, domain: String) = "$extension · ${domain.substringBefore('.')}"

        fun fromJson(o: JSONObject) = Account(
            o.getString("id"), o.getString("server"), o.getString("domain"), o.getString("extension"),
            o.getString("displayName"), o.getString("label"), o.getString("sipUsername"), o.getString("transport"),
            o.getString("gatewayHost"), o.getInt("gatewayPort"), o.getLong("enrolledAt"),
        )
    }
}

data class AccountSecrets(val sipPassword: String, val accountToken: String)
