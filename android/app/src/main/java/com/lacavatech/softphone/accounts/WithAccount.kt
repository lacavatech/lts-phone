package com.lacavatech.softphone.accounts

import com.lacavatech.softphone.App
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * Runs one API call with an account's server and token, off the main thread. A 401 means the server
 * revoked this device: the account check runs at once and removes it with a message.
 */
suspend fun <T> withAccount(accountId: String, block: (Account, String) -> T): T {
    val account = Accounts.byId(accountId) ?: throw Api.ApiError.Unauthorized()
    val token = Accounts.secrets.get(accountId)?.accountToken ?: throw Api.ApiError.Unauthorized()
    try {
        return withContext(Dispatchers.IO) { block(account, token) }
    } catch (e: Api.ApiError.Unauthorized) {
        App.checkAccounts(force = true)
        throw e
    }
}
