package com.lacavatech.softphone.messages

import android.util.Log
import com.lacavatech.softphone.App
import com.lacavatech.softphone.TAG
import com.lacavatech.softphone.accounts.Account
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.accounts.Api.ApiError
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext

/**
 * Messaging across every account on this phone. Each account talks to its own server with its own token;
 * the server decides what it may see. The phone only merges the results. State changes on the main thread.
 */
object Messaging {
    private val _inbox = MutableStateFlow<List<InboxEntry>>(emptyList())
    val inbox: StateFlow<List<InboxEntry>> = _inbox

    /** Numbers each account may text from, by account ID. */
    private val _numbers = MutableStateFlow<Map<String, List<String>>>(emptyMap())
    val numbers: StateFlow<Map<String, List<String>>> = _numbers

    /** Accounts whose inbox could not be loaded on the last refresh. */
    val unreachable = MutableStateFlow<Set<String>>(emptySet())
    val refreshing = MutableStateFlow(false)
    var loaded = false
        private set

    /** A message push arrived for this conversation, so an open thread reloads. */
    val arrivals = MutableSharedFlow<ConversationKey>(extraBufferCapacity = 16)

    /** The conversation on screen while the app is in the foreground: its pushes do not notify. */
    @Volatile var visibleConversation: ConversationKey? = null

    private fun credentials(accountId: String): Pair<Account, String>? {
        val account = Accounts.byId(accountId) ?: return null
        val token = Accounts.secrets.get(accountId)?.accountToken ?: return null
        return account to token
    }

    /** Runs one API call for an account off the main thread. A 401 means the server revoked this device. */
    private suspend fun <T> call(accountId: String, block: (Account, String) -> T): T {
        val (account, token) = credentials(accountId) ?: throw ApiError.Unauthorized()
        try {
            return withContext(Dispatchers.IO) { block(account, token) }
        } catch (e: ApiError.Unauthorized) {
            App.checkAccounts(force = true)
            throw e
        }
    }

    suspend fun refreshInbox() {
        refreshing.value = true
        val merged = mutableListOf<InboxEntry>()
        val failed = mutableSetOf<String>()
        try {
            for (account in Accounts.list.value) {
                try {
                    merged += call(account.id) { a, t -> MessagesApi.conversations(a.server, t) }.map { InboxEntry(account.id, it) }
                } catch (e: Exception) {
                    Log.w(TAG, "inbox not loaded for ${account.label}: ${e.javaClass.simpleName}")
                    failed += account.id
                    merged += _inbox.value.filter { it.accountId == account.id } // keep what we had
                }
            }
            val live = Accounts.list.value.map { it.id }.toSet()
            _inbox.value = sorted(merged.filter { it.accountId in live })
            unreachable.value = failed
            loaded = true
        } finally {
            refreshing.value = false
        }
    }

    fun sorted(entries: List<InboxEntry>) =
        entries.sortedWith(compareByDescending<InboxEntry> { it.conversation.last.createdAt }.thenBy { it.key.id })

    val totalUnread: Int get() = _inbox.value.sumOf { it.conversation.unread }

    /** Updates one inbox row after reading without refetching everything. */
    fun markLocallyRead(key: ConversationKey) {
        _inbox.value = _inbox.value.map { if (it.key == key) it.copy(conversation = it.conversation.copy(unread = 0)) else it }
    }

    suspend fun loadNumbers() {
        val result = _numbers.value.toMutableMap()
        for (account in Accounts.list.value) {
            try {
                result[account.id] = call(account.id) { a, t -> com.lacavatech.softphone.accounts.Api.account(a.server, t) }.numbers
            } catch (e: Exception) {
                continue
            }
        }
        val live = Accounts.list.value.map { it.id }.toSet()
        _numbers.value = result.filterKeys { it in live }
    }

    suspend fun messages(key: ConversationKey, before: String? = null): MessagePage =
        call(key.accountId) { a, t -> MessagesApi.messages(a.server, t, key.local, key.remote, before) }

    suspend fun send(key: ConversationKey, text: String?, jpeg: ByteArray?, idempotencyKey: String): SentMessage {
        val sent = call(key.accountId) { a, t -> MessagesApi.send(a.server, t, key.local, key.remote, text, jpeg, idempotencyKey) }
        Accounts.lastUsedId = key.accountId
        return sent
    }

    suspend fun markRead(key: ConversationKey, ids: List<String>) {
        if (ids.isEmpty()) return
        try {
            call(key.accountId) { a, t -> MessagesApi.markRead(a.server, t, key.local, key.remote, ids.takeLast(500)) }
            markLocallyRead(key)
        } catch (e: Exception) {
            Log.w(TAG, "mark read failed: ${e.javaClass.simpleName}")
        }
    }

    suspend fun media(accountId: String, path: String): ByteArray = call(accountId) { a, t -> MessagesApi.media(a.server, t, path) }

    /**
     * A notification names the device it was sent to. With a shared number that can be another account on
     * this phone (the server notifies each phone once): use whichever account here sees that conversation.
     */
    fun resolve(key: ConversationKey): ConversationKey? {
        if (Accounts.byId(key.accountId) != null) return key
        _inbox.value.firstOrNull { it.conversation.local == key.local && it.conversation.remote == key.remote }?.let { return it.key }
        val withNumber = _numbers.value.entries.firstOrNull { key.local in it.value }?.key
        return withNumber?.let { key.copy(accountId = it) }
    }

    /** Forget everything when accounts change, then reload. */
    fun accountsChanged() {
        val live = Accounts.list.value.map { it.id }.toSet()
        _inbox.value = _inbox.value.filter { it.accountId in live }
        _numbers.value = _numbers.value.filterKeys { it in live }
    }
}
