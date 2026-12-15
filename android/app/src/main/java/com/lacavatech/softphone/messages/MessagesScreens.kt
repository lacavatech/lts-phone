package com.lacavatech.softphone.messages

import android.graphics.Bitmap
import android.text.format.DateUtils
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.lacavatech.softphone.accounts.Accounts
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.time.Instant
import java.util.UUID

/** The people in a conversation: contact names where known, else their numbers. */
fun conversationTitle(c: Conversation, names: Map<String, String>): String =
    c.recipients.joinToString(", ") { r -> PhoneFormat.key(r)?.let { names[it] } ?: PhoneFormat.display(r) }

private fun relative(time: Instant): String =
    DateUtils.getRelativeTimeSpanString(time.toEpochMilli(), System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS,
        DateUtils.FORMAT_ABBREV_RELATIVE).toString()

// Inbox

@Composable
fun InboxScreen(open: (ConversationKey) -> Unit, compose: () -> Unit, askContacts: (() -> Unit)?) {
    val inbox by Messaging.inbox.collectAsStateWithLifecycle()
    val numbers by Messaging.numbers.collectAsStateWithLifecycle()
    val unreachable by Messaging.unreachable.collectAsStateWithLifecycle()
    val refreshing by Messaging.refreshing.collectAsStateWithLifecycle()
    val names by DeviceContacts.names.collectAsStateWithLifecycle()
    val accounts by Accounts.list.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()

    Box(Modifier.fillMaxSize()) {
        PullToRefreshBox(isRefreshing = refreshing, onRefresh = { scope.launch { Messaging.refreshInbox() } }, modifier = Modifier.fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize()) {
                if (askContacts != null) item {
                    Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text("Show names from your contacts? They stay on this phone.", Modifier.weight(1f), style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = askContacts) { Text("Allow") }
                    }
                }
                if (unreachable.isNotEmpty()) item {
                    Text("Some accounts could not be reached. Showing what was last loaded.", Modifier.padding(12.dp),
                        color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
                if (inbox.isEmpty()) item {
                    val text = when {
                        accounts.isEmpty() -> "Add an account to send and receive texts."
                        refreshing || !Messaging.loaded -> "Loading…"
                        numbers.isNotEmpty() && numbers.values.all { it.isEmpty() } -> "None of your accounts has a texting number. Ask your administrator."
                        else -> "Conversations appear here."
                    }
                    Text(text, Modifier.fillMaxWidth().padding(32.dp), style = MaterialTheme.typography.bodyLarge)
                }
                items(inbox, key = { it.key.id }) { entry ->
                    val label = accounts.firstOrNull { it.id == entry.accountId }?.label ?: "Account"
                    InboxRow(entry, label, showLocal = (numbers[entry.accountId]?.size ?: 1) > 1,
                        title = conversationTitle(entry.conversation, names)) { open(entry.key) }
                    HorizontalDivider()
                }
                item { Spacer(Modifier.size(88.dp)) }
            }
        }
        if (accounts.isNotEmpty()) {
            Button(onClick = compose, modifier = Modifier.align(Alignment.BottomEnd).padding(16.dp)) { Text("New message") }
        }
    }
}

@Composable
private fun InboxRow(entry: InboxEntry, accountLabel: String, showLocal: Boolean, title: String, onClick: () -> Unit) {
    val c = entry.conversation
    val unread = c.unread > 0
    val text = c.last.text.trim().ifEmpty { if (c.last.hasMedia) "Picture" else "" }
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 12.dp, vertical = 10.dp)) {
        Box(Modifier.padding(top = 7.dp, end = 10.dp).size(9.dp).background(
            if (unread) MaterialTheme.colorScheme.primary else androidx.compose.ui.graphics.Color.Transparent, CircleShape))
        Column(Modifier.weight(1f)) {
            Row {
                Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleMedium,
                    fontWeight = if (unread) FontWeight.Bold else FontWeight.Normal, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(relative(c.last.createdAt), style = MaterialTheme.typography.bodySmall)
            }
            Text(if (c.last.outgoing) "You: $text" else text, style = MaterialTheme.typography.bodyMedium, maxLines = 2,
                overflow = TextOverflow.Ellipsis, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Text(if (showLocal) "$accountLabel · ${PhoneFormat.display(c.local)}" else accountLabel,
                Modifier.padding(top = 4.dp).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.12f), RoundedCornerShape(50))
                    .padding(horizontal = 8.dp, vertical = 2.dp),
                style = MaterialTheme.typography.labelSmall)
        }
    }
}

// One conversation

private class Pending(val id: String, val text: String, val picture: ByteArray?, failed: String? = null) {
    var failed by mutableStateOf(failed)
}

@Composable
fun ThreadScreen(start: ConversationKey, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val names by DeviceContacts.names.collectAsStateWithLifecycle()
    val inbox by Messaging.inbox.collectAsStateWithLifecycle()
    var key by remember { mutableStateOf(start) }
    val messages = remember { mutableStateListOf<Message>() }
    val pending = remember { mutableStateListOf<Pending>() }
    val markedRead = remember { mutableSetOf<String>() }
    var hasMore by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var draft by remember { mutableStateOf("") }
    var picture by remember { mutableStateOf<ByteArray?>(null) }
    var viewing by remember { mutableStateOf<Bitmap?>(null) }
    val account = Accounts.byId(key.accountId)
    val conversation = inbox.firstOrNull { it.key == key }?.conversation
    val title = conversation?.let { conversationTitle(it, names) }
        ?: (PhoneFormat.key(key.remote)?.let { names[it] } ?: PhoneFormat.display(key.remote))

    fun merge(incoming: List<Message>) {
        val byId = LinkedHashMap<String, Message>()
        messages.forEach { byId[it.id] = it }
        incoming.forEach { byId[it.id] = it }
        val sorted = byId.values.sortedWith(compareBy<Message> { it.createdAt ?: Instant.EPOCH }.thenBy { it.id })
        messages.clear()
        messages.addAll(sorted)
    }

    suspend fun refresh() {
        try {
            val page = Messaging.messages(key)
            val first = messages.isEmpty()
            merge(page.messages)
            if (first) hasMore = page.hasMore
            error = null
            val unread = messages.filter { !it.outgoing && it.id !in markedRead }.map { it.id }
            if (unread.isNotEmpty()) {
                markedRead += unread
                Messaging.markRead(key, unread)
            }
        } catch (e: Exception) {
            if (messages.isEmpty()) error = e.message ?: "The conversation could not be loaded."
        } finally {
            loading = false
        }
    }

    suspend fun deliver(p: Pending) {
        try {
            val sent = Messaging.send(key, p.text.ifEmpty { null }, p.picture, p.id)
            if (sent.remote != key.remote) key = key.copy(remote = sent.remote) // the server normalized a new number
            pending.remove(p)
            refresh()
            Messaging.refreshInbox()
        } catch (e: Exception) {
            p.failed = e.message ?: "Not sent."
        }
    }

    LaunchedEffect(key) {
        Messaging.visibleConversation = key
        MessageNotifications.cancel(context, key)
        refresh()
    }
    LaunchedEffect(Unit) {
        Messaging.arrivals.collect { arrived ->
            if (arrived.local == key.local && arrived.remote == key.remote) {
                refresh()
                MessageNotifications.cancel(context, key)
            }
        }
    }
    androidx.compose.runtime.DisposableEffect(Unit) { onDispose { Messaging.visibleConversation = null } }

    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) scope.launch {
            val jpeg = withContext(Dispatchers.IO) { Pictures.jpeg(context, uri) }
            if (jpeg == null) error = "That picture could not be read." else picture = jpeg
        }
    }

    val list = rememberLazyListState()
    // Newest at the bottom: the list is reversed, so index 0 is the newest.
    val rows = remember(messages.toList(), pending.toList()) { (messages.map { it as Any } + pending.toList()).reversed() }
    LaunchedEffect(list, hasMore) {
        snapshotFlow { list.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }.collect { last ->
            if (hasMore && last >= rows.size - 3 && messages.isNotEmpty()) {
                hasMore = false
                try {
                    val page = Messaging.messages(key, before = messages.first().id)
                    merge(page.messages)
                    hasMore = page.hasMore
                } catch (e: Exception) {
                    error = e.message
                }
            }
        }
    }

    Column(Modifier.fillMaxSize().imePadding()) {
        Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = close) { Text("‹ Back") }
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text("${account?.label ?: ""} · ${PhoneFormat.display(key.local)}", style = MaterialTheme.typography.bodySmall)
            }
        }
        HorizontalDivider()
        Box(Modifier.weight(1f).fillMaxWidth()) {
            when {
                loading && messages.isEmpty() -> CircularProgressIndicator(Modifier.align(Alignment.Center))
                error != null && messages.isEmpty() -> Text(error ?: "", Modifier.align(Alignment.Center).padding(24.dp))
                else -> LazyColumn(Modifier.fillMaxSize().padding(horizontal = 8.dp), state = list, reverseLayout = true,
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    item { Spacer(Modifier.size(4.dp)) }
                    items(rows, key = { (it as? Message)?.id ?: (it as Pending).id }) { row ->
                        when (row) {
                            is Message -> Bubble(row, key.accountId) { viewing = it }
                            is Pending -> PendingBubble(row, retry = { row.failed = null; scope.launch { deliver(row) } },
                                discard = { pending.remove(row) })
                        }
                    }
                }
            }
        }
        if (error != null && messages.isNotEmpty()) Text(error ?: "", Modifier.padding(8.dp), color = MaterialTheme.colorScheme.error)
        picture?.let { jpeg ->
            Row(Modifier.padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val bitmap = remember(jpeg) { Pictures.decode("draft-${jpeg.size}-${jpeg.contentHashCode()}", jpeg, 400) }
                bitmap?.let { Image(it.asImageBitmap(), null, Modifier.size(64.dp), contentScale = ContentScale.Crop) }
                TextButton(onClick = { picture = null }) { Text("Remove picture") }
            }
        }
        Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.Bottom) {
            TextButton(onClick = { pick.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)) }) { Text("📷") }
            OutlinedTextField(draft, { draft = it }, Modifier.weight(1f).heightIn(max = 160.dp), placeholder = { Text("Text message") },
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences))
            TextButton(enabled = draft.isNotBlank() || picture != null, onClick = {
                val p = Pending("send-${UUID.randomUUID()}", draft.trim(), picture)
                draft = ""
                picture = null
                pending += p
                scope.launch { deliver(p) }
            }) { Text("Send") }
        }
    }

    viewing?.let { bitmap ->
        Dialog(onDismissRequest = { viewing = null }) {
            Image(bitmap.asImageBitmap(), "Picture", Modifier.fillMaxWidth().clickable { viewing = null }, contentScale = ContentScale.Fit)
        }
    }
}

@Composable
private fun Bubble(message: Message, accountId: String, view: (Bitmap) -> Unit) {
    val mine = message.outgoing
    Column(Modifier.fillMaxWidth(), horizontalAlignment = if (mine) Alignment.End else Alignment.Start) {
        Surface(color = if (mine) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.surfaceVariant,
            shape = RoundedCornerShape(16.dp), modifier = Modifier.widthIn(max = 300.dp)) {
            Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                message.media.filter { it.mimeType?.startsWith("image/") != false }.forEach { RemotePicture(accountId, it, view) }
                message.media.filter { it.mimeType?.startsWith("image/") == false }.forEach { Text("Attachment: ${it.name ?: it.mimeType}") }
                if (message.text.isNotBlank()) Text(message.text,
                    color = if (mine) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        val failed = mine && message.status?.contains("fail", ignoreCase = true) == true
        Text(listOfNotNull(message.createdAt?.let { relative(it) }, if (failed) "Not delivered" else null).joinToString(" · "),
            style = MaterialTheme.typography.labelSmall,
            color = if (failed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun RemotePicture(accountId: String, media: Media, view: (Bitmap) -> Unit) {
    val cacheKey = "$accountId|${media.path}"
    var bitmap by remember(cacheKey) { mutableStateOf(Pictures.cached(cacheKey)) }
    var failed by remember(cacheKey) { mutableStateOf(false) }
    LaunchedEffect(cacheKey) {
        if (bitmap == null) try {
            val bytes = Messaging.media(accountId, media.path)
            bitmap = withContext(Dispatchers.Default) { Pictures.decode(cacheKey, bytes) }
            failed = bitmap == null
        } catch (e: Exception) {
            failed = true
        }
    }
    when {
        bitmap != null -> Image(bitmap!!.asImageBitmap(), "Picture", Modifier.widthIn(max = 260.dp).heightIn(max = 320.dp)
            .clickable { view(bitmap!!) }, contentScale = ContentScale.Fit)
        failed -> Text("Picture could not be loaded")
        else -> Box(Modifier.size(120.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator(Modifier.size(24.dp)) }
    }
}

@Composable
private fun PendingBubble(p: Pending, retry: () -> Unit, discard: () -> Unit) {
    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.End) {
        Surface(color = MaterialTheme.colorScheme.primary.copy(alpha = 0.6f), shape = RoundedCornerShape(16.dp),
            modifier = Modifier.widthIn(max = 300.dp)) {
            Column(Modifier.padding(10.dp)) {
                if (p.picture != null) Text("Picture", color = MaterialTheme.colorScheme.onPrimary)
                if (p.text.isNotEmpty()) Text(p.text, color = MaterialTheme.colorScheme.onPrimary)
            }
        }
        val failed = p.failed
        if (failed == null) Text("Sending…", style = MaterialTheme.typography.labelSmall)
        else Row(verticalAlignment = Alignment.CenterVertically) {
            Text(failed, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.error)
            TextButton(onClick = retry) { Text("Retry") }
            TextButton(onClick = discard) { Text("Delete") }
        }
    }
}

// New message

@Composable
fun NewMessageScreen(start: (ConversationKey) -> Unit, close: () -> Unit) {
    val accounts by Accounts.list.collectAsStateWithLifecycle()
    val numbers by Messaging.numbers.collectAsStateWithLifecycle()
    val names by DeviceContacts.names.collectAsStateWithLifecycle()
    val senders = accounts.filter { !numbers[it.id].isNullOrEmpty() }
    var accountId by remember { mutableStateOf<String?>(null) }
    var local by remember { mutableStateOf<String?>(null) }
    var to by remember { mutableStateOf("") }
    var menu by remember { mutableStateOf(0) }

    LaunchedEffect(Unit) { if (numbers.isEmpty()) Messaging.loadNumbers() }
    val chosen = senders.firstOrNull { it.id == accountId } ?: senders.firstOrNull { it.id == Accounts.lastUsedId } ?: senders.firstOrNull()
    val choices = chosen?.let { numbers[it.id] } ?: emptyList()
    val from = local?.takeIf { it in choices } ?: choices.firstOrNull()
    val remote = if (to.any { it.isLetter() }) null else PhoneFormat.e164(to)

    Column(Modifier.fillMaxSize().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = close) { Text("‹ Back") }
            Text("New message", style = MaterialTheme.typography.titleLarge)
        }
        if (senders.isEmpty()) {
            Text(if (numbers.isEmpty()) "Loading your texting numbers…" else "None of your accounts has a texting number.")
            return
        }
        Box {
            OutlinedButton(onClick = { menu = 1 }, enabled = senders.size > 1, modifier = Modifier.fillMaxWidth()) {
                Text("From account: ${chosen?.label}" + if (senders.size > 1) "  ▾" else "")
            }
            DropdownMenu(expanded = menu == 1, onDismissRequest = { menu = 0 }) {
                senders.forEach { a -> DropdownMenuItem(text = { Text(a.label) }, onClick = { accountId = a.id; local = null; menu = 0 }) }
            }
        }
        Box {
            OutlinedButton(onClick = { menu = 2 }, enabled = choices.size > 1, modifier = Modifier.fillMaxWidth()) {
                Text("From number: ${from?.let { PhoneFormat.display(it) }}" + if (choices.size > 1) "  ▾" else "")
            }
            DropdownMenu(expanded = menu == 2, onDismissRequest = { menu = 0 }) {
                choices.forEach { n -> DropdownMenuItem(text = { Text(PhoneFormat.display(n)) }, onClick = { local = n; menu = 0 }) }
            }
        }
        OutlinedTextField(to, { to = it }, Modifier.fillMaxWidth(), label = { Text("To: name or number") }, singleLine = true,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, capitalization = KeyboardCapitalization.Words))
        remote?.let { r -> PhoneFormat.key(r)?.let { names[it] }?.let { Text("👤 $it", style = MaterialTheme.typography.bodyMedium) } }
        if (remote == null) {
            DeviceContacts.suggestions(to).forEach { e ->
                Column(Modifier.fillMaxWidth().clickable { to = e.number }.padding(vertical = 6.dp)) {
                    Text(e.name, style = MaterialTheme.typography.bodyLarge)
                    Text(if (e.label.isEmpty()) e.number else "${e.label} · ${e.number}", style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        Button(enabled = remote != null && from != null && chosen != null, onClick = {
            start(ConversationKey(chosen!!.id, from!!, remote!!))
        }) { Text("Next") }
    }
}
