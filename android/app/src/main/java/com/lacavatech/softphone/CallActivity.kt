package com.lacavatech.softphone

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconToggleButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import kotlinx.coroutines.delay

/** The incoming and ongoing call screen. It shows over the lock screen. */
class CallActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handle(intent)
        setContent { AppTheme { Surface(Modifier.fillMaxSize()) { Screen() } } }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent?) {
        val callId = intent?.getStringExtra(EXTRA_CALL_ID) ?: return
        if (intent.action == ACTION_ANSWER) {
            CallNotifications.cancelIncoming(this)
            Phone.answer(callId)
        }
    }

    @Composable
    private fun Screen() {
        val state by Phone.state.collectAsStateWithLifecycle()
        val calls = state.calls
        LaunchedEffect(calls.isEmpty()) { if (calls.isEmpty()) { delay(600); if (Phone.state.value.calls.isEmpty()) finish() } }
        if (calls.isEmpty()) {
            Centered("Call ended")
            return
        }
        val ringing = calls.firstOrNull { it.incoming && (it.state == CallState.Ringing || it.state == CallState.WaitingForInvite) }
        val focus = ringing
            ?: calls.firstOrNull { it.state == CallState.Active || it.state == CallState.HeldByRemote }
            ?: calls.firstOrNull { it.state == CallState.Dialing || it.state == CallState.RemoteRinging }
            ?: calls.first()
        val others = calls.filter { it.id != focus.id }

        var keypad by remember { mutableStateOf(false) }
        var transfer by remember { mutableStateOf(false) }
        var digits by remember { mutableStateOf("") }

        Column(Modifier.safeDrawingPadding().padding(24.dp).fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
            for (other in others) OtherCall(other, ringing == null)
            Spacer(Modifier.height(32.dp))
            if (focus.accountLabel.isNotEmpty()) {
                Text(focus.accountLabel, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.primary)
            }
            Text(focus.name ?: focus.number.ifEmpty { "Unknown caller" }, style = MaterialTheme.typography.headlineLarge, textAlign = TextAlign.Center)
            if (focus.name != null && focus.number.isNotEmpty()) Text(focus.number, style = MaterialTheme.typography.bodyLarge)
            Status(focus)
            val showKeypad = keypad && focus !== ringing
            if (showKeypad) Text(digits, style = MaterialTheme.typography.headlineSmall, modifier = Modifier.padding(top = 8.dp))
            Spacer(Modifier.weight(1f))

            if (focus === ringing) {
                if (others.any { it.state == CallState.Active }) {
                    Text("Answering puts your current call on hold.", style = MaterialTheme.typography.bodySmall)
                    Spacer(Modifier.height(12.dp))
                }
                Row(horizontalArrangement = Arrangement.spacedBy(48.dp)) {
                    RoundButton("Decline", Color(0xFFD32F2F)) { Phone.decline(focus.id) }
                    RoundButton("Answer", Color(0xFF2E7D32)) {
                        CallNotifications.cancelIncoming(this@CallActivity)
                        Phone.answer(focus.id)
                    }
                }
            } else if (showKeypad) {
                Keypad { d -> digits += d; Phone.sendDtmf(focus.id, d) }
                TextButton(onClick = { keypad = false }) { Text("Hide keypad") }
            } else {
                val connected = focus.state == CallState.Active || focus.state == CallState.Held || focus.state == CallState.HeldByRemote
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Toggle("Mute", state.muted, Modifier.weight(1f)) { Phone.setMuted(!state.muted) }
                    Toggle("Speaker", state.speaker, Modifier.weight(1f)) { Phone.setSpeaker(!state.speaker) }
                    Toggle("Hold", focus.state == CallState.Held, Modifier.weight(1f), enabled = connected) { Phone.setHeld(focus.id, focus.state != CallState.Held) }
                }
                Spacer(Modifier.height(12.dp))
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Toggle("Keypad", false, Modifier.weight(1f), enabled = connected) { keypad = true; digits = "" }
                    Toggle("Transfer", false, Modifier.weight(1f), enabled = connected) { transfer = true }
                    Toggle("Add call", false, Modifier.weight(1f), enabled = connected && calls.size < 3) {
                        startActivity(Intent(this@CallActivity, MainActivity::class.java).setAction(MainActivity.ACTION_ADD_CALL)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                    }
                }
            }
            if (focus !== ringing) {
                Spacer(Modifier.height(24.dp))
                RoundButton("End", Color(0xFFD32F2F)) { Phone.hangUp(focus.id) }
            }
            Spacer(Modifier.height(32.dp))
        }

        if (transfer) TransferDialog(focus, others.firstOrNull { it.state == CallState.Held || it.state == CallState.Active }) { transfer = false }
    }

    @Composable
    private fun Centered(text: String) {
        Column(Modifier.fillMaxSize(), verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally) {
            Text(text, style = MaterialTheme.typography.titleLarge)
        }
    }

    @Composable
    private fun Status(call: CallRow) {
        var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
        LaunchedEffect(call.id) { while (true) { delay(1000); now = System.currentTimeMillis() } }
        val text = when (call.state) {
            CallState.WaitingForInvite -> "Incoming call · connecting…"
            CallState.Ringing -> "Incoming call"
            CallState.Dialing -> "Calling…"
            CallState.RemoteRinging -> "Ringing…"
            CallState.Held -> "On hold"
            CallState.HeldByRemote -> "Held by the other party"
            CallState.Ended -> "Call ended"
            CallState.Active -> call.connectedAt?.let { elapsed(now - it) } ?: "Connected"
        }
        Text(text, style = MaterialTheme.typography.bodyMedium)
    }

    /** A second call: held, ringing or connecting. Swap makes a held call the active one. */
    @Composable
    private fun OtherCall(call: CallRow, canSwap: Boolean) {
        Card(Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
            Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(call.name ?: call.number, style = MaterialTheme.typography.titleSmall)
                    Text(listOf(call.accountLabel, if (call.state == CallState.Held) "On hold" else "").filter { it.isNotEmpty() }.joinToString(" · "),
                        style = MaterialTheme.typography.bodySmall)
                }
                if (canSwap && call.state == CallState.Held) TextButton(onClick = { Phone.setHeld(call.id, false) }) { Text("Swap") }
                TextButton(onClick = { Phone.hangUp(call.id) }) { Text("End") }
            }
        }
    }

    @Composable
    private fun TransferDialog(call: CallRow, other: CallRow?, dismiss: () -> Unit) {
        var number by remember { mutableStateOf("") }
        var error by remember { mutableStateOf<String?>(null) }
        AlertDialog(
            onDismissRequest = dismiss,
            title = { Text("Transfer ${call.name ?: call.number}") },
            text = {
                Column {
                    OutlinedTextField(number, { number = it; error = null }, label = { Text("Number or extension") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone))
                    error?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
                    if (other == null) {
                        Spacer(Modifier.height(12.dp))
                        Text("To speak to the other person first, cancel, tap Add call and call them, then use Transfer to connect the two calls.",
                            style = MaterialTheme.typography.bodySmall)
                    } else {
                        Spacer(Modifier.height(16.dp))
                        Text("Or connect the two calls (attended transfer):", style = MaterialTheme.typography.bodySmall)
                        TextButton(onClick = {
                            // The held call goes to the party on the active call; this phone leaves both.
                            val (held, active) = if (call.state == CallState.Held) call to other else other to call
                            if (Phone.connect(held.id, active.id)) dismiss() else error = "The calls could not be connected."
                        }) { Text("Connect to ${other.name ?: other.number}") }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    if (Phone.dialableNumber(number) == null) error = "Enter a number."
                    else if (Phone.transferTo(call.id, number)) dismiss() else error = "The transfer could not be started."
                }) { Text("Transfer") }
            },
            dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
        )
    }

    companion object {
        const val EXTRA_CALL_ID = "com.lacavatech.softphone.CALL_ID"
        const val ACTION_SHOW = "com.lacavatech.softphone.SHOW_CALL"
        const val ACTION_ANSWER = "com.lacavatech.softphone.ANSWER"

        fun show(context: Context) {
            context.startActivity(Intent(context, CallActivity::class.java).setAction(ACTION_SHOW)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
        }

        fun elapsed(ms: Long): String {
            val s = (ms / 1000).coerceAtLeast(0)
            return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
        }
    }
}

@Composable
fun RoundButton(label: String, color: Color, onClick: () -> Unit) {
    Button(onClick = onClick, colors = ButtonDefaults.buttonColors(containerColor = color, contentColor = Color.White),
        modifier = Modifier.size(width = 120.dp, height = 56.dp)) { Text(label) }
}

/** A call control; three share a row, so they fit narrow phones (the TCL is 360 dp wide). */
@Composable
fun Toggle(label: String, on: Boolean, modifier: Modifier = Modifier, enabled: Boolean = true, onClick: () -> Unit) {
    FilledTonalIconToggleButton(checked = on, onCheckedChange = { onClick() }, enabled = enabled,
        modifier = modifier.height(56.dp)) { Text(label, maxLines = 1) }
}

private val KEYS = listOf("123", "456", "789", "*0#")

/** The 12-key pad, for dialing and for tones during a call. */
@Composable
fun Keypad(onKey: (Char) -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        for (row in KEYS) {
            Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                for (key in row) {
                    FilledTonalButton(onClick = { onKey(key) }, modifier = Modifier.size(76.dp)) {
                        Text(key.toString(), style = MaterialTheme.typography.headlineSmall)
                    }
                }
            }
        }
    }
}
