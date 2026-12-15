package com.lacavatech.softphone

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import com.lacavatech.softphone.features.AccountDetailScreen
import com.lacavatech.softphone.features.CallSettingsStore
import com.lacavatech.softphone.features.ContactsScreen
import com.lacavatech.softphone.features.RecentsScreen
import com.lacavatech.softphone.features.VoicemailScreen
import com.lacavatech.softphone.features.Voicemails
import androidx.compose.runtime.LaunchedEffect
import com.lacavatech.softphone.messages.ConversationKey
import com.lacavatech.softphone.messages.DeviceContacts
import com.lacavatech.softphone.messages.InboxScreen
import com.lacavatech.softphone.messages.Messaging
import com.lacavatech.softphone.messages.NewMessageScreen
import com.lacavatech.softphone.messages.ThreadScreen
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.lacavatech.softphone.accounts.Accounts
import com.lacavatech.softphone.accounts.EnrollmentCode
import kotlinx.coroutines.launch
import org.linphone.core.RegistrationState
import java.net.URI

class MainActivity : ComponentActivity() {
    private val recheck = mutableIntStateOf(0)
    private val tab = mutableIntStateOf(0)
    private val linkCode = mutableStateOf<EnrollmentCode?>(null)
    private val linkError = mutableStateOf<String?>(null)
    private val conversation = mutableStateOf<ConversationKey?>(null)
    private val composing = mutableStateOf(false)
    private val accountDetail = mutableStateOf<String?>(null)
    private val emergency = mutableStateOf<String?>(null)
    /** The tab to return to from Accounts or Setup. */
    private var lastTab = 0
    private val contacts = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        recheck.intValue++
        if (granted) App.scope.launch { DeviceContacts.loadIfStale(applicationContext, force = true) }
    }
    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { recheck.intValue++ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Phone.start(applicationContext)
        handle(intent)
        if (Accounts.list.value.isEmpty() && savedInstanceState == null) tab.intValue = TAB_ACCOUNTS
        setContent { AppTheme { Main() } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent) // onResume reads it: Add call must not bounce back to the call screen
        handle(intent)
    }

    /** An `ltsphone://enroll` link opened from email or chat: confirm before using it. */
    private fun handle(intent: Intent?) {
        when {
            intent?.action == Intent.ACTION_VIEW && intent.data?.scheme == EnrollmentCode.SCHEME -> {
                tab.intValue = TAB_ACCOUNTS
                try { linkCode.value = EnrollmentCode.parse(intent.dataString ?: "") }
                catch (e: EnrollmentCode.ParseError) { linkError.value = e.message }
                setIntent(Intent(this, MainActivity::class.java)) // do not enroll again on rotation
            }
            intent?.action == ACTION_ADD_CALL -> tab.intValue = 0
            intent?.action == ACTION_OPEN_VOICEMAIL -> {
                tab.intValue = TAB_VOICEMAIL
                setIntent(Intent(this, MainActivity::class.java))
            }
            intent?.action == ACTION_OPEN_CONVERSATION -> {
                val account = intent.getStringExtra(EXTRA_ACCOUNT)
                val local = intent.getStringExtra(EXTRA_LOCAL)
                val remote = intent.getStringExtra(EXTRA_REMOTE)
                if (account != null && local != null && remote != null) {
                    val key = ConversationKey(account, local, remote)
                    tab.intValue = TAB_MESSAGES
                    composing.value = false
                    conversation.value = Messaging.resolve(key) ?: key
                }
                setIntent(Intent(this, MainActivity::class.java))
            }
        }
    }

    override fun onResume() {
        super.onResume()
        recheck.intValue++
        Phone.core?.enterForeground()
        Phone.refresh()
        App.checkAccounts()
        App.refreshMessages()
        App.scope.launch { DeviceContacts.loadIfStale(applicationContext) }
        if (intent?.action != ACTION_ADD_CALL && Phone.state.value.calls.isNotEmpty()) CallActivity.show(this)
    }

    override fun onPause() {
        super.onPause()
        Phone.core?.enterBackground()
    }

    private fun granted(permission: String) =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    /**
     * Places a call from an account, from any tab. 911 and 112 go to the phone's own dialer (cellular, with
     * location); Android lets only the user start that call.
     */
    private fun dial(number: String, accountId: String) {
        val digits = Phone.dialableNumber(number) ?: return
        if (Phone.isEmergencyNumber(digits)) { emergency.value = digits; return }
        if (needsMicrophone()) return
        Telecom.placeCall(this, digits, accountId)
        setIntent(Intent(this, MainActivity::class.java)) // an added call is placed
    }

    private fun open(target: Int) {
        if (tab.intValue < TAB_ACCOUNTS) lastTab = tab.intValue
        tab.intValue = target
    }

    @OptIn(ExperimentalMaterial3Api::class)
    @Composable
    private fun Main() {
        val state by Phone.state.collectAsStateWithLifecycle()
        val notice by Accounts.notice.collectAsStateWithLifecycle()
        val accounts by Accounts.list.collectAsStateWithLifecycle()
        val titles = listOf("Keypad", "Recents", "Voicemail", "Contacts", "Messages", "Accounts", "Setup")
        val icons = listOf("⌨", "🕘", "📼", "📇", "💬")
        val inbox by Messaging.inbox.collectAsStateWithLifecycle()
        val voicemail by Voicemails.entries.collectAsStateWithLifecycle()
        val unread = inbox.sumOf { it.conversation.unread }
        val unheard = voicemail.count { !it.message.heard }
        val open = conversation.value
        val detail = accountDetail.value?.let { id -> accounts.firstOrNull { it.id == id } }
        val current = tab.intValue
        BackHandler(enabled = open != null || composing.value || detail != null || current >= TAB_ACCOUNTS) {
            when {
                open != null -> conversation.value = null
                composing.value -> composing.value = false
                detail != null -> accountDetail.value = null
                else -> tab.intValue = lastTab
            }
        }
        val askContacts: (() -> Unit)? = run {
            @Suppress("UNUSED_VARIABLE") val tick = recheck.intValue
            if (DeviceContacts.canRead(this@MainActivity)) null else ({ contacts.launch(Manifest.permission.READ_CONTACTS) })
        }
        Scaffold(
            topBar = {
                val fullScreen = (current == TAB_MESSAGES && (open != null || composing.value)) || (current == TAB_ACCOUNTS && detail != null)
                if (!fullScreen) TopAppBar(
                    title = { Text(if (current == 0) "LTS Phone" else titles[current]) },
                    navigationIcon = { if (current >= TAB_ACCOUNTS) TextButton(onClick = { tab.intValue = lastTab }) { Text("‹ Back") } },
                    actions = {
                        if (current < TAB_ACCOUNTS) {
                            TextButton(onClick = { open(TAB_ACCOUNTS) }) { Text("👤 Accounts") }
                            TextButton(onClick = { open(TAB_SETUP) }) { Text("⚙") }
                        }
                    })
            },
            bottomBar = {
                NavigationBar {
                    for (i in 0 until TAB_ACCOUNTS) {
                        val count = when (i) { TAB_MESSAGES -> unread; TAB_VOICEMAIL -> unheard; else -> 0 }
                        NavigationBarItem(selected = current == i, onClick = { tab.intValue = i },
                            icon = {
                                BadgedBox(badge = { if (count > 0) Badge { Text(if (count > 99) "99+" else "$count") } }) { Text(icons[i]) }
                            }, label = { Text(titles[i], maxLines = 1) })
                    }
                }
            },
        ) { padding ->
            Box(Modifier.padding(padding).fillMaxSize()) {
                when (current) {
                    0 -> Dialer(state)
                    TAB_RECENTS -> RecentsScreen(::dial)
                    TAB_VOICEMAIL -> VoicemailScreen(::dial)
                    TAB_CONTACTS -> ContactsScreen(::dial, askContacts)
                    TAB_MESSAGES -> when {
                        open != null -> ThreadScreen(open, close = { conversation.value = null })
                        composing.value -> NewMessageScreen(start = { composing.value = false; conversation.value = it },
                            close = { composing.value = false })
                        else -> InboxScreen(open = { conversation.value = it }, compose = { composing.value = true }, askContacts = askContacts)
                    }
                    TAB_ACCOUNTS -> if (detail != null) {
                        AccountDetailScreen(detail, close = { accountDetail.value = null }, signOut = { signingOut.value = detail })
                    } else AccountsTab(state)
                    else -> Setup(state)
                }
            }
            if (state.calls.isNotEmpty()) {
                Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.TopCenter) {
                    Button(onClick = { CallActivity.show(this@MainActivity) }, modifier = Modifier.padding(4.dp)) {
                        Text("Return to call")
                    }
                }
            }
        }
        notice?.let { text ->
            AlertDialog(onDismissRequest = { Accounts.notice.value = null }, text = { Text(text) },
                confirmButton = { TextButton(onClick = { Accounts.notice.value = null }) { Text("OK") } })
        }
        emergency.value?.let { digits ->
            AlertDialog(onDismissRequest = { emergency.value = null },
                title = { Text("Emergency call") },
                text = { Text("Emergency calls go through your phone's own dialer, which sends your location to the emergency service. Tap Call in the dialer to place it.") },
                confirmButton = {
                    TextButton(onClick = {
                        // ACTION_DIAL fills in the number; Android lets only the user start the call.
                        startActivity(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", digits, null)))
                        emergency.value = null
                    }) { Text("Open dialer") }
                },
                dismissButton = { TextButton(onClick = { emergency.value = null }) { Text("Cancel") } })
        }
        SignOutDialog()
    }

    // Keypad

    @Composable
    private fun Dialer(state: PhoneState) {
        val accounts by Accounts.list.collectAsStateWithLifecycle()
        var number by remember { mutableStateOf("") }
        // During a call (Add call), default to that call's account: transfers stay within one domain.
        val inCall = state.calls.firstOrNull { it.accountId != null }?.accountId
        var chosen by remember(inCall) { mutableStateOf(inCall ?: Accounts.defaultAccount?.id) }
        var menu by remember { mutableStateOf(false) }
        val account = accounts.firstOrNull { it.id == chosen } ?: accounts.firstOrNull()

        Column(Modifier.fillMaxSize().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            if (accounts.isEmpty()) {
                Text("Add an account to make calls.", modifier = Modifier.padding(24.dp))
                Button(onClick = { open(TAB_ACCOUNTS) }) { Text("Add account") }
                return
            }
            Box {
                OutlinedButton(onClick = { menu = accounts.size > 1 }) {
                    Text("From: ${account?.label ?: ""}" + if (accounts.size > 1) "  ▾" else "")
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    for (a in accounts) {
                        val row = state.accounts.firstOrNull { it.id == a.id }
                        DropdownMenuItem(text = { Text("${a.label} · ${a.displayName}" + if (row?.state == RegistrationState.Ok) "" else " (offline)") },
                            onClick = { chosen = a.id; menu = false })
                    }
                }
            }
            Spacer(Modifier.weight(1f))
            Text(number.ifEmpty { " " }, style = MaterialTheme.typography.displaySmall, textAlign = TextAlign.Center, maxLines = 1)
            Spacer(Modifier.height(16.dp))
            Keypad { number += it }
            Spacer(Modifier.height(16.dp))
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                Spacer(Modifier.padding(36.dp))
                RoundButton("Call", Color(0xFF2E7D32)) {
                    val from = account ?: return@RoundButton
                    if (Phone.dialableNumber(number) == null) return@RoundButton
                    dial(number, from.id)
                    number = ""
                }
                TextButton(onClick = { number = number.dropLast(1) }, enabled = number.isNotEmpty()) { Text("⌫", style = MaterialTheme.typography.headlineSmall) }
            }
            Spacer(Modifier.height(16.dp))
        }

    }

    private fun needsMicrophone(): Boolean {
        if (granted(Manifest.permission.RECORD_AUDIO)) return false
        permissions.launch(arrayOf(Manifest.permission.RECORD_AUDIO))
        return true
    }

    // Accounts

    @Composable
    private fun AccountsTab(state: PhoneState) {
        val accounts by Accounts.list.collectAsStateWithLifecycle()
        val scope = rememberCoroutineScope()
        var scanning by remember { mutableStateOf(false) }
        var pasting by remember { mutableStateOf(false) }
        var working by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf<String?>(null) }
        val settings by CallSettingsStore.settings.collectAsStateWithLifecycle()
        LaunchedEffect(accounts.map { it.id }) { CallSettingsStore.loadAll() }
        val code by linkCode
        val codeError by linkError

        fun enroll(found: EnrollmentCode) {
            working = true
            error = null
            scope.launch {
                try {
                    Accounts.enroll(found)
                } catch (e: Exception) {
                    error = e.message ?: "The account could not be added."
                } finally {
                    working = false
                }
            }
        }

        fun parse(text: String) {
            scanning = false
            pasting = false
            try { linkCode.value = EnrollmentCode.parse(text) } catch (e: EnrollmentCode.ParseError) { error = e.message }
        }

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            for (account in accounts) {
                val row = state.accounts.firstOrNull { it.id == account.id }
                val callSettings = settings[account.id]
                Card(onClick = { accountDetail.value = account.id }, modifier = Modifier.fillMaxWidth()) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text(account.label, style = MaterialTheme.typography.titleMedium)
                            Text("${account.displayName} · ${account.sipUsername}@${account.domain}", style = MaterialTheme.typography.bodySmall)
                            Text(registration(row?.state), style = MaterialTheme.typography.bodySmall,
                                color = if (row?.state == RegistrationState.Ok) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                            when {
                                callSettings?.dnd == true -> Text("Do not disturb is on", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                                callSettings?.forwardingAllTo != null -> Text("Forwarding all calls to ${com.lacavatech.softphone.messages.PhoneFormat.display(callSettings.forwardingAllTo!!)}",
                                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.error)
                            }
                        }
                        Text("›", style = MaterialTheme.typography.headlineSmall)
                    }
                }
            }
            if (accounts.isEmpty() && !scanning) {
                Text("Your administrator gives you a QR code or a link for each phone extension. Scan it here to add the extension to this phone.")
            }
            when {
                working -> Text("Adding the account…")
                scanning -> {
                    Text("Point the camera at the enrollment QR code.")
                    QrScanner(Modifier.fillMaxWidth().aspectRatio(1f)) { parse(it) }
                    OutlinedButton(onClick = { scanning = false }) { Text("Cancel") }
                }
                pasting -> {
                    var text by remember { mutableStateOf("") }
                    OutlinedTextField(text, { text = it }, label = { Text("Enrollment link") }, modifier = Modifier.fillMaxWidth())
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Button(onClick = { parse(text) }, enabled = text.isNotBlank()) { Text("Continue") }
                        OutlinedButton(onClick = { pasting = false }) { Text("Cancel") }
                    }
                }
                else -> Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Button(onClick = {
                        if (granted(Manifest.permission.CAMERA)) scanning = true
                        else permissions.launch(arrayOf(Manifest.permission.CAMERA))
                    }) { Text("Scan QR code") }
                    OutlinedButton(onClick = { pasting = true }) { Text("Enter link") }
                }
            }
            (error ?: codeError)?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }

        code?.let { found ->
            val host = runCatching { URI(found.server).host }.getOrNull() ?: found.server
            AlertDialog(onDismissRequest = { linkCode.value = null },
                title = { Text("Add account?") },
                text = { Text("This adds a phone extension from $host to this phone. Use only codes from your administrator.") },
                confirmButton = { TextButton(onClick = { linkCode.value = null; linkError.value = null; enroll(found) }) { Text("Add") } },
                dismissButton = { TextButton(onClick = { linkCode.value = null }) { Text("Cancel") } })
        }

    }

    private val signingOut = mutableStateOf<com.lacavatech.softphone.accounts.Account?>(null)

    @Composable
    private fun SignOutDialog() {
        val account = signingOut.value ?: return
        AlertDialog(onDismissRequest = { signingOut.value = null },
            title = { Text("Sign out of ${account.label}?") },
            text = { Text("Calls to this extension stop ringing on this phone. To add it again you need a new code from your administrator.") },
            confirmButton = {
                TextButton(onClick = {
                    signingOut.value = null
                    accountDetail.value = null
                    App.scope.launch {
                        if (!Accounts.signOut(account)) Accounts.notice.value =
                            "${account.label} was removed from this phone, but the server could not be reached. Ask your administrator to revoke it."
                    }
                }) { Text("Sign out") }
            },
            dismissButton = { TextButton(onClick = { signingOut.value = null }) { Text("Cancel") } })
    }

    private fun registration(state: RegistrationState?) = when (state) {
        RegistrationState.Ok -> "Ready for calls"
        RegistrationState.Progress, RegistrationState.Refreshing -> "Connecting…"
        // Android closes the connection when the app is in the background; the gateway still has this
        // phone and wakes it by push.
        RegistrationState.Failed -> "Not connected (calls still arrive by push)"
        RegistrationState.Cleared, RegistrationState.None, null -> "Not connected"
        else -> state.name
    }

    // Setup

    @Composable
    private fun Setup(state: PhoneState) {
        @Suppress("UNUSED_VARIABLE") val tick = recheck.intValue // re-read the settings below on resume
        val notifications = Build.VERSION.SDK_INT < 33 || granted(Manifest.permission.POST_NOTIFICATIONS)
        val microphone = granted(Manifest.permission.RECORD_AUDIO)
        val fullScreen = Build.VERSION.SDK_INT < 34 || getSystemService(NotificationManager::class.java).canUseFullScreenIntent()
        val battery = getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(packageName)
        val prefs = getSharedPreferences("setup", MODE_PRIVATE)
        var smartManager by remember { mutableStateOf(prefs.getBoolean("smartManager", false)) }
        val tcl = Build.MANUFACTURER.equals("TCL", ignoreCase = true)

        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
            Text("Calls ring only if all of these are on.", style = MaterialTheme.typography.bodyMedium)
            Check("Notifications and microphone", notifications && microphone) {
                permissions.launch(buildList {
                    add(Manifest.permission.RECORD_AUDIO)
                    if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
                    if (Build.VERSION.SDK_INT >= 31) add(Manifest.permission.BLUETOOTH_CONNECT)
                }.toTypedArray())
            }
            Check("Calls over the lock screen", fullScreen) {
                startActivity(Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName")))
            }
            // Google Play restricts the direct exemption request; the app's own settings page needs no permission.
            Check("Battery: unrestricted", battery) {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
            }
            if (!battery) Text("In the settings that open, tap App battery usage (or Battery), choose Unrestricted, then come back.",
                style = MaterialTheme.typography.bodySmall)
            if (tcl) {
                HorizontalDivider()
                Text("TCL phones", style = MaterialTheme.typography.titleMedium)
                Text("TCL's Smart Manager stops apps from starting in the background, which stops calls from ringing. " +
                    "Open it, find LTS Phone and turn it on, then come back and tap Done.", style = MaterialTheme.typography.bodySmall)
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    OutlinedButton(onClick = { openSmartManager() }) { Text("Open Smart Manager") }
                    if (smartManager) Text("Done") else TextButton(onClick = {
                        prefs.edit().putBoolean("smartManager", true).apply(); smartManager = true
                    }) { Text("Done") }
                }
            }
            HorizontalDivider()
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text("Push")
                Text(if (state.pushReady) "Ready" else "Waiting for Firebase")
            }
            Text("Version ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})", style = MaterialTheme.typography.bodySmall)
        }
    }

    /** TCL's auto-launch list, found in A0. Other phones, or a TCL without it, get the app's settings. */
    private fun openSmartManager() {
        val tcl = Intent("com.tct.onetouchbooster.module.AutoLaunch", Uri.parse("smartmanager://appoptimise"))
        try {
            startActivity(tcl)
        } catch (e: Exception) {
            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
        }
    }

    @Composable
    private fun Check(label: String, ok: Boolean, fix: () -> Unit) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            Text(label)
            if (ok) Text("On", color = MaterialTheme.colorScheme.primary) else Button(onClick = fix) { Text("Turn on") }
        }
    }

    companion object {
        const val ACTION_ADD_CALL = "com.lacavatech.softphone.ADD_CALL"
        const val ACTION_OPEN_CONVERSATION = "com.lacavatech.softphone.OPEN_CONVERSATION"
        const val EXTRA_ACCOUNT = "com.lacavatech.softphone.ACCOUNT"
        const val EXTRA_LOCAL = "com.lacavatech.softphone.LOCAL"
        const val EXTRA_REMOTE = "com.lacavatech.softphone.REMOTE"
        const val ACTION_OPEN_VOICEMAIL = "com.lacavatech.softphone.OPEN_VOICEMAIL"
        const val TAB_RECENTS = 1
        const val TAB_VOICEMAIL = 2
        const val TAB_CONTACTS = 3
        const val TAB_MESSAGES = 4
        const val TAB_ACCOUNTS = 5
        const val TAB_SETUP = 6
    }
}
