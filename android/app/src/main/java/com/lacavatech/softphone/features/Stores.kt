package com.lacavatech.softphone.features

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import com.lacavatech.softphone.MainActivity
import com.lacavatech.softphone.TAG
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.accounts.withAccount
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import java.io.File
import java.time.Instant
import kotlin.coroutines.coroutineContext

private fun live(): Set<String> = Accounts.list.value.map { it.id }.toSet()

/** R9: every account's calls from its PBX, merged, newest first. */
object CallHistory {
    data class Entry(val accountId: String, val call: CallRecord) { val key get() = "$accountId|${call.id}" }

    private val _entries = MutableStateFlow<List<Entry>>(emptyList())
    val entries: StateFlow<List<Entry>> = _entries
    val unreachable = MutableStateFlow<Set<String>>(emptySet())
    val refreshing = MutableStateFlow(false)
    private val hasMore = mutableMapOf<String, Boolean>()

    private const val PREFS = "history"
    fun includeGroups(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean("groups", false)
    fun setIncludeGroups(context: Context, on: Boolean) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean("groups", on).apply()

    suspend fun refresh(context: Context) {
        refreshing.value = true
        val groups = includeGroups(context)
        val merged = mutableListOf<Entry>()
        val failed = mutableSetOf<String>()
        try {
            for (account in Accounts.list.value) {
                try {
                    val (calls, more) = withAccount(account.id) { a, t -> FeatureApi.calls(a.server, t, groups) }
                    hasMore[account.id] = more
                    merged += calls.map { Entry(account.id, it) }
                } catch (e: Exception) {
                    failed += account.id
                    merged += _entries.value.filter { it.accountId == account.id }
                }
            }
            _entries.value = merged.filter { it.accountId in live() }.sortedByDescending { it.call.startedAt }
            unreachable.value = failed
        } finally {
            refreshing.value = false
        }
    }

    val canLoadMore: Boolean get() = hasMore.any { it.value && it.key in live() }

    /** The next page for each account that has more, before its oldest call shown. */
    suspend fun loadMore(context: Context) {
        val groups = includeGroups(context)
        val added = mutableListOf<Entry>()
        for (account in Accounts.list.value.filter { hasMore[it.id] == true }) {
            val oldest = _entries.value.filter { it.accountId == account.id }.minOfOrNull { it.call.startedAt } ?: continue
            try {
                val (calls, more) = withAccount(account.id) { a, t -> FeatureApi.calls(a.server, t, groups, oldest) }
                hasMore[account.id] = more
                added += calls.map { Entry(account.id, it) }
            } catch (e: Exception) {
                continue
            }
        }
        _entries.value = (_entries.value + added).distinctBy { it.key }.sortedByDescending { it.call.startedAt }
    }
}

/** R8: each account's own mailbox. Recordings are cached in the app's cache folder, which Android may clear. */
@SuppressLint("StaticFieldLeak") // application context only
object Voicemails {
    data class Entry(val accountId: String, val message: Voicemail) { val key get() = "$accountId|${message.id}" }

    private val _entries = MutableStateFlow<List<Entry>>(emptyList())
    val entries: StateFlow<List<Entry>> = _entries
    val unreachable = MutableStateFlow<Set<String>>(emptySet())
    val refreshing = MutableStateFlow(false)
    val playing = MutableStateFlow<String?>(null)
    val position = MutableStateFlow(0 to 0) // ms played, ms total
    private var player: MediaPlayer? = null

    val unheard: Int get() = _entries.value.count { !it.message.heard }

    suspend fun refresh(context: Context) {
        refreshing.value = true
        val merged = mutableListOf<Entry>()
        val failed = mutableSetOf<String>()
        try {
            for (account in Accounts.list.value) {
                try {
                    merged += withAccount(account.id) { a, t -> FeatureApi.voicemails(a.server, t) }.map { Entry(account.id, it) }
                } catch (e: Exception) {
                    failed += account.id
                    merged += _entries.value.filter { it.accountId == account.id }
                }
            }
            _entries.value = merged.filter { it.accountId in live() }.sortedByDescending { it.message.receivedAt ?: Instant.EPOCH }
            unreachable.value = failed
            prune(context)
        } finally {
            refreshing.value = false
        }
    }

    private fun dir(context: Context) = File(context.cacheDir, "voicemail")
    private fun file(context: Context, e: Entry) =
        File(dir(context), (e.accountId + "_" + e.message.id).filter { it.isLetterOrDigit() || it == '-' || it == '_' })

    private fun prune(context: Context) {
        val keep = _entries.value.map { file(context, it).name }.toSet()
        dir(context).listFiles()?.filter { it.name !in keep }?.forEach { it.delete() }
    }

    private fun replace(e: Entry, heard: Boolean) {
        _entries.value = _entries.value.map { if (it.key == e.key) it.copy(message = it.message.copy(heard = heard)) else it }
    }

    /** Plays (or stops) a message; the first play downloads it and marks it heard. */
    suspend fun toggle(context: Context, e: Entry) {
        if (playing.value == e.key) return stop()
        stop()
        val f = file(context, e)
        if (!f.exists()) {
            val bytes = withAccount(e.accountId) { a, t -> FeatureApi.voicemailAudio(a.server, t, e.message.id) }
            withContext(Dispatchers.IO) { dir(context).mkdirs(); f.writeBytes(bytes) }
        }
        val p = MediaPlayer()
        p.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
        withContext(Dispatchers.IO) { f.inputStream().use { p.setDataSource(it.fd); p.prepare() } }
        p.setOnCompletionListener { stop() }
        p.start()
        player = p
        playing.value = e.key
        if (!e.message.heard) setHeard(e, true)
        while (coroutineContext.isActive && playing.value == e.key) {
            position.value = (player?.currentPosition ?: 0) to (player?.duration ?: 0)
            delay(250)
        }
    }

    fun seek(ms: Int) { player?.seekTo(ms) }

    fun stop() {
        player?.let { runCatching { it.stop() }; it.release() }
        player = null
        playing.value = null
        position.value = 0 to 0
    }

    suspend fun setHeard(e: Entry, heard: Boolean) {
        try {
            withAccount(e.accountId) { a, t -> FeatureApi.markVoicemails(a.server, t, listOf(e.message.id), heard) }
            replace(e, heard)
        } catch (ex: Exception) {
            Log.w(TAG, "voicemail heard not saved: ${ex.javaClass.simpleName}")
        }
    }

    suspend fun delete(context: Context, e: Entry) {
        if (playing.value == e.key) stop()
        withAccount(e.accountId) { a, t -> FeatureApi.deleteVoicemail(a.server, t, e.message.id) }
        file(context, e).delete()
        _entries.value = _entries.value.filter { it.key != e.key }
    }

    // Notifications

    private const val CHANNEL = "voicemail"
    private const val NOTIFICATION_TAG = "voicemail"

    fun createChannel(context: Context) {
        context.getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "Voicemail", NotificationManager.IMPORTANCE_DEFAULT).apply {
                description = "New voicemails for your LTS Phone accounts"
            })
    }

    /** A voicemail push: title "New voicemail", body "From …" (from the server); one notification per message. */
    @SuppressLint("MissingPermission") // checked by areNotificationsEnabled
    fun notify(context: Context, accountId: String?, voicemailId: String?, body: String) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return
        val account = accountId?.let { Accounts.byId(it) }
        val intent = PendingIntent.getActivity(context, 7,
            Intent(context, MainActivity::class.java).setAction(MainActivity.ACTION_OPEN_VOICEMAIL)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_voicemail)
            .setContentTitle("New voicemail")
            .setContentText(body)
            .setSubText(account?.label)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setAutoCancel(true)
            .setContentIntent(intent)
            .build()
        manager.notify(NOTIFICATION_TAG, (voicemailId ?: body).hashCode(), notification)
    }

    fun cancelNotifications(context: Context) {
        val manager = NotificationManagerCompat.from(context)
        manager.activeNotifications.filter { it.tag == NOTIFICATION_TAG }.forEach { manager.cancel(it.tag, it.id) }
    }
}

/** R10: DND and forwarding are the extension's own PBX settings, shared by every phone on it. */
object CallSettingsStore {
    private val _settings = MutableStateFlow<Map<String, CallSettings>>(emptyMap())
    val settings: StateFlow<Map<String, CallSettings>> = _settings

    suspend fun load(accountId: String): CallSettings {
        val s = withAccount(accountId) { a, t -> FeatureApi.callSettings(a.server, t) }
        _settings.value = _settings.value + (accountId to s)
        return s
    }

    suspend fun loadAll() {
        for (a in Accounts.list.value) runCatching { load(a.id) }
        _settings.value = _settings.value.filterKeys { it in live() }
    }

    suspend fun setDnd(accountId: String, on: Boolean) {
        val s = withAccount(accountId) { a, t -> FeatureApi.setDnd(a.server, t, on) }
        _settings.value = _settings.value + (accountId to s)
    }

    suspend fun setForwarding(accountId: String, type: ForwardType, on: Boolean, destination: String?) {
        val s = withAccount(accountId) { a, t -> FeatureApi.setForwarding(a.server, t, type, on, destination) }
        _settings.value = _settings.value + (accountId to s)
    }
}

/** R11: the chosen account's domain directory, and its lamps while the Contacts tab is on screen. */
object DirectoryStore {
    private val _directory = MutableStateFlow<Map<String, Directory>>(emptyMap())
    val directory: StateFlow<Map<String, Directory>> = _directory
    val presence = MutableStateFlow<Map<String, Presence>>(emptyMap())
    /** False when the PBX could not report lamps. */
    val presenceKnown = MutableStateFlow(true)

    suspend fun load(accountId: String) {
        val d = withAccount(accountId) { a, t -> FeatureApi.directory(a.server, t) }
        _directory.value = (_directory.value + (accountId to d)).filterKeys { it in live() }
    }

    /** Seconds between lamp updates. The server caches FreeSWITCH's state for 2 s. */
    private const val INTERVAL_MS = 4_000L

    /** Polls the lamps until cancelled (when the tab leaves the screen or the app goes to the background). */
    suspend fun watch(accountId: String) {
        presence.value = emptyMap()
        try {
            while (coroutineContext.isActive) {
                try {
                    val states = withAccount(accountId) { a, t -> FeatureApi.presence(a.server, t) }
                    presenceKnown.value = states != null
                    presence.value = states ?: emptyMap()
                } catch (e: Exception) {
                    presenceKnown.value = false
                }
                delay(INTERVAL_MS)
            }
        } finally {
            presence.value = emptyMap()
        }
    }
}
