package com.lacavatech.softphone.features

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.lacavatech.softphone.accounts.Account
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.messages.DeviceContacts
import com.lacavatech.softphone.messages.PhoneFormat
import kotlinx.coroutines.launch
import java.time.Instant

/** Places a call from an account; the activity handles 911/112, the microphone permission and Telecom. */
typealias Dial = (number: String, accountId: String) -> Unit

private fun relative(t: Instant) = DateUtils.getRelativeTimeSpanString(t.toEpochMilli(), System.currentTimeMillis(),
    DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE).toString()

private fun duration(seconds: Int) = if (seconds >= 3600) "%d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60)
    else "%d:%02d".format(seconds / 60, seconds % 60)

private fun label(accounts: List<Account>, id: String) = accounts.firstOrNull { it.id == id }?.label ?: "Account"

@Composable
private fun Unreachable(show: Boolean) {
    if (show) Text("Some accounts could not be reached. Showing what was last loaded.", Modifier.padding(12.dp),
        color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
}

@Composable
private fun Empty(text: String) = Text(text, Modifier.fillMaxWidth().padding(32.dp), style = MaterialTheme.typography.bodyLarge)

// R9 Recents

@Composable
fun RecentsScreen(dial: Dial) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val entries by CallHistory.entries.collectAsStateWithLifecycle()
    val refreshing by CallHistory.refreshing.collectAsStateWithLifecycle()
    val unreachable by CallHistory.unreachable.collectAsStateWithLifecycle()
    val accounts by Accounts.list.collectAsStateWithLifecycle()
    val names by DeviceContacts.names.collectAsStateWithLifecycle()
    var missedOnly by remember { mutableStateOf(false) }
    var groups by remember { mutableStateOf(CallHistory.includeGroups(context)) }
    LaunchedEffect(Unit) { CallHistory.refresh(context) }
    val shown = if (missedOnly) entries.filter { it.call.missed } else entries

    PullToRefreshBox(refreshing, { scope.launch { CallHistory.refresh(context) } }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize()) {
            item {
                Row(Modifier.padding(horizontal = 12.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    FilterChip(!missedOnly, { missedOnly = false }, { Text("All") })
                    FilterChip(missedOnly, { missedOnly = true }, { Text("Missed") })
                    Spacer(Modifier.weight(1f))
                    Text("Ring groups", style = MaterialTheme.typography.bodySmall)
                    Switch(groups, { on ->
                        groups = on
                        CallHistory.setIncludeGroups(context, on)
                        scope.launch { CallHistory.refresh(context) }
                    })
                }
            }
            item { Unreachable(unreachable.isNotEmpty()) }
            if (shown.isEmpty() && !refreshing) item { Empty(if (accounts.isEmpty()) "Add an account to see its calls." else "No calls.") }
            items(shown, key = { it.key }) { e ->
                val c = e.call
                val title = c.name?.takeIf { it.isNotBlank() && it != c.number }
                    ?: PhoneFormat.key(c.number)?.let { names[it] } ?: PhoneFormat.display(c.number).ifEmpty { "Unknown" }
                val arrow = if (c.incoming) "↙" else "↗"
                val detail = listOfNotNull(
                    when (c.result) {
                        "answered" -> if (c.duration > 0) duration(c.duration) else "Answered"
                        "answered_elsewhere" -> "Answered elsewhere"
                        "missed" -> "Missed"; "voicemail" -> "Voicemail"; "cancelled" -> "Cancelled"; "failed" -> "Failed"
                        else -> c.result
                    },
                    c.viaName?.let { "via $it" },
                ).joinToString(" · ")
                Row(Modifier.fillMaxWidth().clickable(enabled = c.number.isNotEmpty()) { dial(c.number, e.accountId) }
                    .padding(horizontal = 16.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(arrow, Modifier.padding(end = 12.dp), color = if (c.missed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
                    Column(Modifier.weight(1f)) {
                        Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            color = if (c.missed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface)
                        Text(detail, style = MaterialTheme.typography.bodySmall)
                        Text(label(accounts, e.accountId), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.primary)
                    }
                    Text(relative(c.startedAt), style = MaterialTheme.typography.bodySmall)
                }
                HorizontalDivider()
            }
            if (CallHistory.canLoadMore && shown.isNotEmpty()) item {
                TextButton(onClick = { scope.launch { CallHistory.loadMore(context) } }, Modifier.fillMaxWidth()) { Text("Load older calls") }
            }
        }
    }
}

// R8 Voicemail

@Composable
fun VoicemailScreen(dial: Dial) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val entries by Voicemails.entries.collectAsStateWithLifecycle()
    val refreshing by Voicemails.refreshing.collectAsStateWithLifecycle()
    val unreachable by Voicemails.unreachable.collectAsStateWithLifecycle()
    val playing by Voicemails.playing.collectAsStateWithLifecycle()
    val position by Voicemails.position.collectAsStateWithLifecycle()
    val accounts by Accounts.list.collectAsStateWithLifecycle()
    val names by DeviceContacts.names.collectAsStateWithLifecycle()
    var open by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<Voicemails.Entry?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        Voicemails.cancelNotifications(context)
        Voicemails.refresh(context)
    }
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { Voicemails.stop() } }

    PullToRefreshBox(refreshing, { scope.launch { Voicemails.refresh(context) } }, Modifier.fillMaxSize()) {
        LazyColumn(Modifier.fillMaxSize()) {
            item { Unreachable(unreachable.isNotEmpty()) }
            error?.let { item { Text(it, Modifier.padding(12.dp), color = MaterialTheme.colorScheme.error) } }
            if (entries.isEmpty() && !refreshing) item { Empty(if (accounts.isEmpty()) "Add an account to see its voicemail." else "No voicemail.") }
            items(entries, key = { it.key }) { e ->
                val m = e.message
                val name = m.callerName.trim().takeIf { it.isNotEmpty() && it != m.callerNumber }
                    ?: PhoneFormat.key(m.callerNumber)?.let { names[it] } ?: PhoneFormat.display(m.caller)
                val expanded = open == e.key
                Column(Modifier.fillMaxWidth().clickable { open = if (expanded) null else e.key }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.padding(end = 10.dp).size(9.dp).background(
                            if (!m.heard) MaterialTheme.colorScheme.primary else Color.Transparent, CircleShape))
                        Column(Modifier.weight(1f)) {
                            Text(name, style = MaterialTheme.typography.titleMedium, fontWeight = if (m.heard) FontWeight.Normal else FontWeight.Bold)
                            Text("${label(accounts, e.accountId)} · ${duration(m.duration)}", style = MaterialTheme.typography.bodySmall)
                        }
                        m.receivedAt?.let { Text(relative(it), style = MaterialTheme.typography.bodySmall) }
                    }
                    if (expanded) {
                        m.transcription?.let { Text("“$it”", Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodyMedium) }
                        if (playing == e.key && position.second > 0) {
                            Slider(position.first.toFloat(), { Voicemails.seek(it.toInt()) }, valueRange = 0f..position.second.toFloat())
                            Text("${duration(position.first / 1000)} / ${duration(position.second / 1000)}", style = MaterialTheme.typography.labelSmall)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                            TextButton(onClick = {
                                error = null
                                scope.launch { try { Voicemails.toggle(context, e) } catch (ex: Exception) { error = ex.message ?: "Could not play it." } }
                            }) { Text(if (playing == e.key) "Stop" else "Play") }
                            if (m.callerNumber.isNotEmpty()) TextButton(onClick = { dial(m.callerNumber, e.accountId) }) { Text("Call back") }
                            TextButton(onClick = { scope.launch { Voicemails.setHeard(e, !m.heard) } }) { Text(if (m.heard) "Mark unheard" else "Mark heard") }
                            TextButton(onClick = { deleting = e }) { Text("Delete", color = MaterialTheme.colorScheme.error) }
                        }
                    }
                }
                HorizontalDivider()
            }
        }
    }
    deleting?.let { e ->
        AlertDialog(onDismissRequest = { deleting = null }, title = { Text("Delete this voicemail?") },
            text = { Text("It is deleted from the PBX mailbox for every phone on ${label(accounts, e.accountId)}.") },
            confirmButton = { TextButton(onClick = {
                deleting = null
                scope.launch { try { Voicemails.delete(context, e) } catch (ex: Exception) { error = ex.message ?: "Not deleted." } }
            }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { deleting = null }) { Text("Cancel") } })
    }
}

// R11 Contacts: domain directory with lamps, the PBX phonebook, and the phone's own contacts

@Composable
private fun Lamp(p: Presence?) {
    val color = when (p) {
        Presence.Idle -> Color(0xFF2E7D32); Presence.Ringing -> Color(0xFFF9A825); Presence.Busy -> Color(0xFFD32F2F)
        Presence.Dnd -> Color(0xFF6A1B9A); Presence.Offline, null -> Color(0xFF9E9E9E)
    }
    Box(Modifier.padding(end = 12.dp).size(12.dp).background(color, CircleShape))
}

private fun lampText(p: Presence?) = when (p) {
    Presence.Idle -> "Available"; Presence.Ringing -> "Ringing"; Presence.Busy -> "On a call"
    Presence.Dnd -> "Do not disturb"; Presence.Offline -> "Offline"; null -> ""
}

@Composable
fun ContactsScreen(dial: Dial, askContacts: (() -> Unit)?) {
    val accounts by Accounts.list.collectAsStateWithLifecycle()
    val directories by DirectoryStore.directory.collectAsStateWithLifecycle()
    val presence by DirectoryStore.presence.collectAsStateWithLifecycle()
    val presenceKnown by DirectoryStore.presenceKnown.collectAsStateWithLifecycle()
    var accountId by remember { mutableStateOf(Accounts.defaultAccount?.id) }
    var menu by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    val account = accounts.firstOrNull { it.id == accountId } ?: accounts.firstOrNull()
    val lifecycle = LocalLifecycleOwner.current.lifecycle

    if (account == null) { Empty("Add an account to see its directory."); return }
    LaunchedEffect(account.id) {
        error = null
        try { DirectoryStore.load(account.id) } catch (e: Exception) { error = e.message ?: "The directory could not be loaded." }
    }
    // Lamps only while this tab is on screen and the app is in the foreground.
    LaunchedEffect(account.id, lifecycle) { lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) { DirectoryStore.watch(account.id) } }

    val d = directories[account.id]
    val q = query.trim()
    fun matches(name: String, number: String) = q.isEmpty() || name.contains(q, true) || number.filter { it.isDigit() }.contains(q.filter { it.isDigit() }.ifEmpty { "\u0000" })
    val extensions = d?.extensions?.filter { !it.me && matches(it.name, it.extension) } ?: emptyList()
    val phonebook = d?.contacts?.filter { matches(it.name, it.number) } ?: emptyList()
    val device = if (q.isEmpty()) emptyList() else DeviceContacts.suggestions(q, limit = 20)

    LazyColumn(Modifier.fillMaxSize()) {
        item {
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (accounts.size > 1) Box {
                    OutlinedButton(onClick = { menu = true }) { Text("Directory: ${account.label}  ▾") }
                    DropdownMenu(menu, { menu = false }) {
                        accounts.forEach { a -> DropdownMenuItem({ Text(a.label) }, { accountId = a.id; menu = false }) }
                    }
                }
                OutlinedTextField(query, { query = it }, Modifier.fillMaxWidth(), placeholder = { Text("Search name or number") }, singleLine = true)
                if (!presenceKnown) Text("Status lights are unavailable right now.", style = MaterialTheme.typography.bodySmall)
                error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        }
        if (extensions.isNotEmpty()) item { Header("Extensions · ${account.domain.substringBefore('.')}") }
        items(extensions, key = { "x" + it.extension }) { x ->
            val p = presence[x.extension]
            Row(Modifier.fillMaxWidth().clickable { dial(x.extension, account.id) }.padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Lamp(p)
                Column(Modifier.weight(1f)) {
                    Text(x.name.ifBlank { x.extension }, style = MaterialTheme.typography.titleMedium)
                    Text(listOf(x.extension, lampText(p)).filter { it.isNotEmpty() }.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        if (phonebook.isNotEmpty()) item { Header("Phonebook") }
        items(phonebook, key = { "p" + it.id }) { c ->
            Column(Modifier.fillMaxWidth().clickable { dial(c.number, account.id) }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Text(c.name, style = MaterialTheme.typography.titleMedium)
                Text(listOf(PhoneFormat.display(c.number), c.phonebook).filter { it.isNotEmpty() }.joinToString(" · "), style = MaterialTheme.typography.bodySmall)
            }
        }
        if (askContacts != null) item {
            Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Text("Search your phone's contacts too? They stay on this phone.", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                TextButton(onClick = askContacts) { Text("Allow") }
            }
        }
        if (device.isNotEmpty()) item { Header("On this phone") }
        items(device, key = { "d" + it.name + it.number }) { c ->
            Column(Modifier.fillMaxWidth().clickable { dial(c.number, account.id) }.padding(horizontal = 16.dp, vertical = 10.dp)) {
                Text(c.name, style = MaterialTheme.typography.titleMedium)
                Text(if (c.label.isEmpty()) c.number else "${c.label} · ${c.number}", style = MaterialTheme.typography.bodySmall)
            }
        }
        if (d != null && extensions.isEmpty() && phonebook.isEmpty() && device.isEmpty()) item { Empty(if (q.isEmpty()) "No one else in this directory." else "No matches.") }
    }
}

@Composable
private fun Header(text: String) = Text(text, Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceVariant)
    .padding(horizontal = 16.dp, vertical = 6.dp), style = MaterialTheme.typography.labelLarge)

// R10 per-account page: DND and forwarding

@Composable
fun AccountDetailScreen(account: Account, close: () -> Unit, signOut: () -> Unit) {
    val scope = rememberCoroutineScope()
    val all by CallSettingsStore.settings.collectAsStateWithLifecycle()
    val settings = all[account.id]
    var error by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<ForwardType?>(null) }
    LaunchedEffect(account.id) {
        try { CallSettingsStore.load(account.id) } catch (e: Exception) { error = e.message ?: "The settings could not be loaded." }
    }
    fun save(block: suspend () -> Unit) {
        saving = true; error = null
        scope.launch { try { block() } catch (e: Exception) { error = e.message ?: "Not saved." } finally { saving = false } }
    }

    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = close) { Text("‹ Accounts") }
        }
        Text(account.label, style = MaterialTheme.typography.headlineSmall)
        Text("${account.displayName} · ${account.sipUsername}@${account.domain}", style = MaterialTheme.typography.bodyMedium)
        Text("These are the extension's PBX settings: they apply to every phone on ${account.extension}.", style = MaterialTheme.typography.bodySmall)
        error?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        if (settings == null) { if (error == null) Text("Loading…") } else {
            Card(Modifier.fillMaxWidth()) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("Do not disturb", style = MaterialTheme.typography.titleMedium)
                        Text(if (settings.dndAllowed) "Calls go to voicemail; no phone rings." else "Not allowed for your PBX account.",
                            style = MaterialTheme.typography.bodySmall)
                    }
                    Switch(settings.dnd, { on -> save { CallSettingsStore.setDnd(account.id, on) } }, enabled = settings.dndAllowed && !saving)
                }
            }
            Card(Modifier.fillMaxWidth()) {
                Column(Modifier.padding(vertical = 8.dp)) {
                    Text("Call forwarding", Modifier.padding(horizontal = 16.dp, vertical = 4.dp), style = MaterialTheme.typography.titleMedium)
                    ForwardType.entries.forEach { t ->
                        val f = settings.forward(t)
                        Row(Modifier.fillMaxWidth().clickable(enabled = f.allowed && !saving) { editing = t }.padding(horizontal = 16.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Column(Modifier.weight(1f)) {
                                Text(t.title)
                                Text(when {
                                    !f.allowed -> "Not allowed for your PBX account"
                                    f.enabled -> "To ${f.destination?.let { PhoneFormat.display(it) } ?: "?"}"
                                    else -> "Off"
                                }, style = MaterialTheme.typography.bodySmall)
                            }
                            Switch(f.enabled, { on ->
                                if (on && f.destination.isNullOrBlank()) editing = t
                                else save { CallSettingsStore.setForwarding(account.id, t, on, f.destination) }
                            }, enabled = f.allowed && !saving)
                        }
                    }
                }
            }
        }
        Spacer(Modifier.size(12.dp))
        OutlinedButton(onClick = signOut) { Text("Sign out of ${account.label}", color = MaterialTheme.colorScheme.error) }
    }

    editing?.let { t ->
        var number by remember(t) { mutableStateOf(settings?.forward(t)?.destination ?: "") }
        var bad by remember(t) { mutableStateOf(false) }
        AlertDialog(onDismissRequest = { editing = null }, title = { Text(t.title) },
            text = {
                Column {
                    OutlinedTextField(number, { number = it; bad = false }, label = { Text("Forward to") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone))
                    if (bad) Text("Enter a number or extension.", color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
            },
            confirmButton = { TextButton(onClick = {
                val dest = FeatureApi.dialableDestination(number)
                if (dest == null) bad = true else { editing = null; save { CallSettingsStore.setForwarding(account.id, t, true, dest) } }
            }) { Text("Turn on") } },
            dismissButton = { TextButton(onClick = { editing = null }) { Text("Cancel") } })
    }
}
