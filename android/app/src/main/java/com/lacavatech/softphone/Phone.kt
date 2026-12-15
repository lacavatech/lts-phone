package com.lacavatech.softphone

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.lacavatech.softphone.accounts.Account
import com.lacavatech.softphone.accounts.Accounts
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import org.linphone.core.Address
import org.linphone.core.AudioDevice
import org.linphone.core.Call
import org.linphone.core.Core
import org.linphone.core.CoreListenerStub
import org.linphone.core.Factory
import org.linphone.core.LogLevel
import org.linphone.core.MediaEncryption
import org.linphone.core.Reason
import org.linphone.core.RegistrationState
import java.io.File
import java.util.UUID

const val TAG = "LTS"

/** The SIP Call-ID: how a push, Telecom and the notifications refer to a call. */
val Call.id: String get() = callLog.callId ?: ""

enum class CallState { WaitingForInvite, Ringing, Dialing, RemoteRinging, Active, Held, HeldByRemote, Ended }

data class CallRow(
    val id: String, val incoming: Boolean, val accountId: String?, val accountLabel: String,
    val name: String?, val number: String, val state: CallState, val connectedAt: Long?,
)

data class AccountRow(val id: String, val label: String, val state: RegistrationState)

data class PhoneState(
    val accounts: List<AccountRow> = emptyList(),
    val calls: List<CallRow> = emptyList(),
    val muted: Boolean = false,
    val speaker: Boolean = false,
    val pushReady: Boolean = false,
)

/**
 * Linphone, set up the way the Apple app is: every account registers through the push gateway over TLS
 * with its own domain, SRTP is mandatory, and each account carries RFC 8599 push parameters for FCM.
 * Everything here runs on the main thread.
 */
@SuppressLint("StaticFieldLeak") // application context only
object Phone {
    private const val EXPIRES = 7 * 24 * 3600 // 7 days, as on iPhone: the gateway keeps the device while it sleeps
    private const val DEVICE_PARAM = "lts-dev"
    private const val PENDING_TIMEOUT_MS = 25_000L
    private val PUSH_KEYS = listOf("pn-provider", "pn-prid", "pn-param")

    private lateinit var context: Context
    var core: Core? = null
        private set
    private val main = Handler(Looper.getMainLooper())

    private val _state = MutableStateFlow(PhoneState())
    val state: StateFlow<PhoneState> = _state

    /** Calls announced by a push whose INVITE has not arrived yet, by Call-ID. */
    private data class Pending(val name: String?, val number: String, val account: Account?, var answer: Boolean = false)
    private val pending = linkedMapOf<String, Pending>()
    private var speaker = false

    private val prefs get() = context.getSharedPreferences("phone", Context.MODE_PRIVATE)

    /** Starts Linphone once per process: at app launch, and when a push wakes the app. */
    fun start(appContext: Context) {
        if (core != null) return
        context = appContext.applicationContext
        Accounts.init(context)
        val factory = Factory.instance()
        factory.enableLogcatLogs(BuildConfig.DEBUG)
        factory.loggingService.setLogLevel(if (BuildConfig.DEBUG) LogLevel.Message else LogLevel.Warning)

        val core = factory.createCore(null, null, context)
        // One stable instance ID per installation (+sip.instance), so a restart replaces this device's
        // registration at the gateway instead of adding another one.
        core.config.setString("misc", "uuid", instanceId())
        core.setUserAgent("LTSPhone-Android", BuildConfig.VERSION_NAME)

        val transports = factory.createTransports()
        transports.udpPort = 0
        transports.tcpPort = 0
        transports.tlsPort = -1 // random local port, TLS only
        core.setTransports(transports)
        rootCaPath()?.let { core.rootCa = it }
        core.verifyServerCertificates(true)
        core.verifyServerCn(true)

        core.setMediaEncryption(MediaEncryption.SRTP)
        core.setMediaEncryptionMandatory(true)
        core.isVideoCaptureEnabled = false
        core.isVideoDisplayEnabled = false
        core.maxCalls = 3 // one active, one held, one for an attended transfer
        core.incTimeout = 45
        core.isKeepAliveEnabled = true
        core.isPushNotificationEnabled = false // the app owns FCM; push params are set per account below
        core.setRing(null) // the incoming-call notification rings, so silent mode and Do Not Disturb apply

        core.addListener(listener)
        core.start()
        this.core = core
        Accounts.onChanged = {
            apply(Accounts.list.value)
            com.lacavatech.softphone.messages.Messaging.accountsChanged()
            App.refreshMessages()
        }
        apply(Accounts.list.value)
    }

    private fun instanceId(): String =
        prefs.getString("uuid", null) ?: UUID.randomUUID().toString().also { prefs.edit().putString("uuid", it).apply() }

    /** Linphone's own list of root certificates, copied out of the library's assets. */
    private fun rootCaPath(): String? = try {
        val file = File(context.filesDir, "rootca.pem")
        if (!file.exists()) {
            context.assets.open("org.linphone.core/share/linphone/rootca.pem").use { input ->
                file.outputStream().use { input.copyTo(it) }
            }
        }
        file.path
    } catch (e: Exception) {
        Log.w(TAG, "No bundled root certificates: ${e.javaClass.simpleName}")
        null
    }

    // Accounts

    /** Makes Linphone's accounts match the enrolled ones. A removed account unregisters from the gateway. */
    fun apply(accounts: List<Account>) {
        val core = core ?: return
        val wanted = accounts.associateBy { it.id }
        for (linphone in core.accountList) {
            if (linphone.params.idkey !in wanted) {
                val identity = linphone.params.identityAddress
                core.removeAccount(linphone)
                core.findAuthInfo(null, identity?.username, identity?.domain)?.let { core.removeAuthInfo(it) }
            }
        }
        val present = core.accountList.mapNotNull { it.params.idkey }.toSet()
        val factory = Factory.instance()
        for (account in accounts) {
            if (account.id in present) continue
            val password = Accounts.secrets.get(account.id)?.sipPassword ?: continue
            val params = core.createAccountParams()
            val identity = factory.createAddress("sip:${account.sipUsername}@${account.domain}") ?: continue
            identity.displayName = account.displayName
            params.setIdentityAddress(identity)
            val gateway = factory.createAddress("sips:${account.gatewayHost}:${account.gatewayPort};transport=tls")
            params.setServerAddress(gateway)
            params.setRoutesAddresses(arrayOf(gateway))
            params.expires = EXPIRES
            params.isRegisterEnabled = true
            params.pushNotificationAllowed = false
            params.remotePushNotificationAllowed = false
            params.idkey = account.id
            // Names this device's binding at the gateway, so the server can remove exactly it on revoke.
            params.addContactUriParameter(DEVICE_PARAM, account.id)
            applyPush(params)
            core.addAuthInfo(factory.createAuthInfo(account.sipUsername, null, password, null, null, account.domain))
            core.addAccount(core.createAccount(params))
        }
        Log.i(TAG, "accounts applied: ${accounts.size}")
        refresh()
    }

    private fun applyPush(params: org.linphone.core.AccountParams) {
        PUSH_KEYS.forEach { params.removeContactUriParameter(it) }
        val token = prefs.getString("fcmToken", null) ?: return
        params.addContactUriParameter("pn-provider", "fcm")
        params.addContactUriParameter("pn-prid", token)
        params.addContactUriParameter("pn-param", BuildConfig.FIREBASE_PROJECT_NUMBER)
    }

    /** A new or first FCM token: every account registers again with it. Returns whether it changed. */
    fun setPushToken(token: String): Boolean {
        val changed = prefs.getString("fcmToken", null) != token
        prefs.edit().putString("fcmToken", token).apply()
        val core = core
        if (changed && core != null) {
            for (account in core.accountList) {
                val params = account.params.clone()
                applyPush(params)
                account.params = params
            }
            core.refreshRegisters()
        }
        refresh()
        return changed
    }

    // Incoming calls announced by push

    /**
     * A call push: show the call now, so the phone rings while it reconnects (several seconds on cellular),
     * then reconnect so the gateway can deliver the INVITE it is holding.
     */
    fun handleCallPush(callId: String, name: String?, fromUri: String?, toUri: String?) {
        val core = core ?: return
        core.processPushNotification(callId)
        if (core.calls.any { it.id == callId } || callId in pending) return
        val number = fromUri?.let { numberOf(it) } ?: ""
        val toAor = toUri?.let { numberOf(it) + "@" + it.substringAfter('@').substringBefore(';').substringBefore('>') }?.lowercase()
        val account = Accounts.list.value.firstOrNull { it.aor == toAor }
        pending[callId] = Pending(name?.takeIf { it.isNotBlank() && it != number }, number, account)
        refresh()
        Telecom.reportIncoming(context, callId)
        main.postDelayed({
            if (pending.remove(callId) != null) {
                Log.i(TAG, "call ${callId.take(8)}: no INVITE after the push")
                Telecom.ended(callId, Call.Status.Missed)
                CallNotifications.cancelIncoming(context)
                refresh()
            }
        }, PENDING_TIMEOUT_MS)
    }

    private fun numberOf(uri: String): String =
        uri.removePrefix("sip:").removePrefix("sips:").substringBefore('@').substringBefore(';')

    // Outgoing calls

    /** Digits, *, #, + and a leading + only; anything else is dropped. Calls stay in the account's domain. */
    fun dialableNumber(input: String): String? = Dialing.dialableNumber(input)

    fun isEmergencyNumber(digits: String) = Dialing.isEmergencyNumber(digits)

    /** Starts the SIP call for Telecom's outgoing connection. Returns its Call-ID, or null. */
    fun startCall(number: String, accountId: String): String? {
        val core = core ?: return null
        val account = Accounts.byId(accountId) ?: return null
        val linphoneAccount = core.accountList.firstOrNull { it.params.idkey == accountId } ?: return null
        val encoded = java.net.URLEncoder.encode(number, "UTF-8").replace("%2B", "+").replace("%2A", "*")
        val address = Factory.instance().createAddress("sip:$encoded@${account.domain}") ?: return null
        val params = core.createCallParams(null) ?: return null
        params.account = linphoneAccount
        params.isVideoEnabled = false
        params.mediaEncryption = MediaEncryption.SRTP
        holdOthers(null)
        val call = core.inviteAddressWithParams(address, params) ?: return null
        Accounts.lastUsedId = accountId
        refresh()
        return call.id
    }

    // Call controls

    private fun find(callId: String): Call? = core?.calls?.firstOrNull { it.id == callId }

    /** Only one call has audio: the others go on hold. */
    private fun holdOthers(except: String?) {
        core?.calls?.filter { it.id != except && (it.state == Call.State.StreamsRunning || it.state == Call.State.Connected) }
            ?.forEach { it.pause() }
    }

    fun answer(callId: String) {
        Log.i(TAG, "action answer ${callId.take(8)} from ${caller()}")
        val call = find(callId)
        if (call == null) {
            pending[callId]?.answer = true // answered before the INVITE arrived
            refresh()
            return
        }
        if (call.state == Call.State.IncomingReceived || call.state == Call.State.IncomingEarlyMedia) {
            holdOthers(callId)
            val params = core?.createCallParams(call)
            params?.isVideoEnabled = false
            if (params != null) call.acceptWithParams(params) else call.accept()
        }
    }

    fun decline(callId: String) {
        Log.i(TAG, "action decline ${callId.take(8)} from ${caller()}")
        if (pending.remove(callId) != null) {
            Telecom.ended(callId, Call.Status.Declined)
            CallNotifications.cancelIncoming(context)
            refresh()
        }
        find(callId)?.decline(Reason.Declined)
    }

    fun hangUp(callId: String) {
        Log.i(TAG, "action hangUp ${callId.take(8)} from ${caller()}")
        if (pending.containsKey(callId)) return decline(callId)
        val call = find(callId) ?: return
        if (call.dir == Call.Dir.Incoming && call.state == Call.State.IncomingReceived) call.decline(Reason.Declined) else call.terminate()
    }

    fun setHeld(callId: String, held: Boolean) {
        Log.i(TAG, "action held=$held ${callId.take(8)} from ${caller()}")
        val call = find(callId) ?: return
        if (held) call.pause() else { holdOthers(callId); call.resume() }
    }

    fun setMuted(muted: Boolean) {
        core?.isMicEnabled = !muted
        refresh()
    }

    fun setSpeaker(on: Boolean) {
        val core = core ?: return
        val type = if (on) AudioDevice.Type.Speaker else AudioDevice.Type.Earpiece
        val device = core.audioDevices.firstOrNull { it.type == type } ?: return
        core.calls.forEach { it.outputAudioDevice = device }
        speaker = on
        refresh()
    }

    /** Sends the digit to the PBX (RFC 2833) and plays its tone locally, so the user hears the key. */
    fun sendDtmf(callId: String, digit: Char) {
        find(callId)?.sendDtmf(digit)
        playKeyTone(digit)
    }

    // Linphone's own key tones stay silent during a call on some phones (the TCL); Android's play on the call stream.
    private var toneGenerator: ToneGenerator? = null

    private fun playKeyTone(digit: Char) {
        val tone = when (digit) {
            in '0'..'9' -> ToneGenerator.TONE_DTMF_0 + (digit - '0')
            '*' -> ToneGenerator.TONE_DTMF_S
            '#' -> ToneGenerator.TONE_DTMF_P
            else -> return
        }
        try {
            val generator = toneGenerator ?: ToneGenerator(AudioManager.STREAM_VOICE_CALL, 70).also { toneGenerator = it }
            generator.startTone(tone, 150)
        } catch (e: RuntimeException) {
            Log.w(TAG, "No key tone: ${e.javaClass.simpleName}")
        }
    }

    /** Blind transfer to a number in the call's own domain. */
    fun transferTo(callId: String, input: String): Boolean {
        Log.i(TAG, "action blind transfer ${callId.take(8)}")
        val call = find(callId) ?: return false
        val number = dialableNumber(input) ?: return false
        val domain = accountFor(call)?.domain ?: return false
        val target: Address = Factory.instance().createAddress("sip:$number@$domain") ?: return false
        return call.transferTo(target) == 0
    }

    /** Attended transfer: connects the held call to the consultation call. */
    fun connect(callId: String, toCallId: String): Boolean {
        Log.i(TAG, "action attended transfer ${callId.take(8)} -> ${toCallId.take(8)}")
        val call = find(callId) ?: return false
        val other = find(toCallId) ?: return false
        return call.transferToAnother(other) == 0
    }

    /** Which part of the app asked for a call action: the first app frame on the stack. */
    private fun caller(): String = Throwable().stackTrace.drop(2)
        .firstOrNull { it.className.startsWith("com.lacavatech") && !it.className.contains("Phone") }
        ?.let { "${it.className.substringAfterLast('.')}.${it.methodName}" } ?: "?"

    // State

    private fun accountFor(call: Call): Account? {
        Accounts.byId(call.params.account?.params?.idkey)?.let { return it }
        val to = call.toAddress
        val aor = "${to.username}@${to.domain}".lowercase()
        return Accounts.list.value.firstOrNull { it.aor == aor }
    }

    fun callerName(call: Call): String? =
        call.remoteAddress.displayName?.takeIf { it.isNotBlank() && it != call.remoteAddress.username }

    private val listener = object : CoreListenerStub() {
        override fun onAccountRegistrationStateChanged(core: Core, account: org.linphone.core.Account, state: RegistrationState, message: String) {
            Log.i(TAG, "registration ${account.params.idkey?.take(8)}: $state")
            // The PBX refused the credentials: the device may have been revoked.
            val code = account.errorInfo?.protocolCode ?: 0
            if (state == RegistrationState.Failed && (code == 401 || code == 403)) App.checkAccounts()
            refresh()
        }

        override fun onCallStateChanged(core: Core, call: Call, state: Call.State, message: String) {
            val callId = call.id
            Log.i(TAG, "call ${callId.take(8)}: $state")
            when (state) {
                Call.State.IncomingReceived -> {
                    val waiting = pending.remove(callId)
                    refresh()
                    if (Telecom.has(callId)) {
                        Telecom.update(context, callId)
                        CallNotifications.showIncoming(context, callId)
                    } else {
                        Telecom.reportIncoming(context, callId)
                    }
                    if (waiting?.answer == true) answer(callId)
                }
                Call.State.OutgoingRinging, Call.State.OutgoingEarlyMedia -> Telecom.setDialing(callId)
                Call.State.Connected, Call.State.StreamsRunning, Call.State.Resuming -> {
                    Telecom.setActive(callId)
                    CallNotifications.cancelIncoming(context)
                    CallService.start(context)
                }
                Call.State.Paused, Call.State.PausedByRemote -> Telecom.setHeld(callId)
                Call.State.End, Call.State.Error, Call.State.Released -> {
                    Telecom.ended(callId, call.callLog.status)
                    val live = core.calls.any { it.state != Call.State.End && it.state != Call.State.Released && it.state != Call.State.Error }
                    if (!live && pending.isEmpty()) {
                        CallNotifications.cancelIncoming(context)
                        CallService.stop(context)
                        speaker = false
                    }
                }
                else -> {}
            }
            refresh()
        }
    }

    private fun rowState(call: Call): CallState = when (call.state) {
        Call.State.IncomingReceived, Call.State.IncomingEarlyMedia, Call.State.PushIncomingReceived -> CallState.Ringing
        Call.State.OutgoingInit, Call.State.OutgoingProgress -> CallState.Dialing
        Call.State.OutgoingRinging, Call.State.OutgoingEarlyMedia -> CallState.RemoteRinging
        Call.State.Paused, Call.State.Pausing -> CallState.Held
        Call.State.PausedByRemote -> CallState.HeldByRemote
        Call.State.End, Call.State.Released, Call.State.Error -> CallState.Ended
        else -> CallState.Active
    }

    fun refresh() {
        val core = core ?: return
        val accounts = Accounts.list.value.map { account ->
            val linphone = core.accountList.firstOrNull { it.params.idkey == account.id }
            AccountRow(account.id, account.label, linphone?.state ?: RegistrationState.None)
        }
        val live = core.calls.filter { rowState(it) != CallState.Ended }.map { call ->
            val account = accountFor(call)
            val connected = if (call.duration > 0) System.currentTimeMillis() - call.duration * 1000L else null
            CallRow(call.id, call.dir == Call.Dir.Incoming, account?.id, account?.label ?: "", callerName(call),
                call.remoteAddress.username ?: "", rowState(call), connected)
        }
        val waiting = pending.map { (id, p) -> CallRow(id, true, p.account?.id, p.account?.label ?: "", p.name, p.number, CallState.WaitingForInvite, null) }
        _state.value = PhoneState(accounts, waiting + live, !core.isMicEnabled, speaker, prefs.getString("fcmToken", null) != null)
    }

    /** What the notification and Telecom show for a call, live or announced by push. */
    fun describe(callId: String): CallRow? = _state.value.calls.firstOrNull { it.id == callId }
}

/** Number rules shared with the Apple app; plain functions so they can be unit tested. */
object Dialing {
    fun dialableNumber(input: String): String? {
        val kept = input.filter { it.code < 128 && (it.isDigit() || it in "*#+") }
        return if (kept.isEmpty() || kept.drop(1).contains('+')) null else kept
    }

    fun isEmergencyNumber(digits: String) =
        digits.filter { it.isDigit() } in setOf("911", "112") && !digits.contains('*') && !digits.contains('#')
}
