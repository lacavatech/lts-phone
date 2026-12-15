package com.lacavatech.softphone

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.telecom.Connection
import android.telecom.ConnectionRequest
import android.telecom.ConnectionService
import android.telecom.DisconnectCause
import android.telecom.PhoneAccount
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.util.Log
import org.linphone.core.Call

/** Android's calling system (Telecom), as a self-managed calling app: the equivalent of CallKit. */
object Telecom {
    private const val EXTRA_CALL_ID = "com.lacavatech.softphone.CALL_ID"
    private const val EXTRA_NUMBER = "com.lacavatech.softphone.NUMBER"
    private const val EXTRA_ACCOUNT = "com.lacavatech.softphone.ACCOUNT"
    private val connections = mutableMapOf<String, CallConnection>()

    private fun handle(context: Context) =
        PhoneAccountHandle(ComponentName(context, CallConnectionService::class.java), "lts")

    fun register(context: Context) {
        val account = PhoneAccount.builder(handle(context), "LTS Phone")
            .setCapabilities(PhoneAccount.CAPABILITY_SELF_MANAGED)
            .setSupportedUriSchemes(listOf(PhoneAccount.SCHEME_SIP, PhoneAccount.SCHEME_TEL))
            .build()
        context.getSystemService(TelecomManager::class.java).registerPhoneAccount(account)
    }

    fun has(callId: String) = callId in connections

    fun reportIncoming(context: Context, callId: String) {
        val extras = Bundle().apply { putString(EXTRA_CALL_ID, callId) }
        try {
            context.getSystemService(TelecomManager::class.java).addNewIncomingCall(handle(context), extras)
        } catch (e: Exception) {
            // Without Telecom the call still rings through the notification.
            Log.w(TAG, "Telecom refused the call: ${e.javaClass.simpleName}")
            CallNotifications.showIncoming(context, callId)
        }
    }

    /**
     * Asks Telecom for an outgoing call; it calls back [CallConnectionService.onCreateOutgoingConnection].
     * A self-managed app needs only MANAGE_OWN_CALLS (granted at install), not CALL_PHONE.
     */
    @android.annotation.SuppressLint("MissingPermission")
    fun placeCall(context: Context, number: String, accountId: String) {
        val extras = Bundle().apply {
            putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, handle(context))
            putBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS, Bundle().apply {
                putString(EXTRA_NUMBER, number)
                putString(EXTRA_ACCOUNT, accountId)
            })
        }
        try {
            context.getSystemService(TelecomManager::class.java).placeCall(Uri.fromParts(PhoneAccount.SCHEME_TEL, number, null), extras)
        } catch (e: Exception) {
            Log.w(TAG, "Telecom refused the outgoing call: ${e.javaClass.simpleName}")
            Phone.startCall(number, accountId)?.let { CallActivity.show(context) }
        }
    }

    /** The caller's name and number, once the INVITE has arrived. */
    fun update(context: Context, callId: String) { connections[callId]?.describe() }

    fun setDialing(callId: String) { connections[callId]?.let { if (it.state != Connection.STATE_DIALING) it.setDialing() } }
    fun setActive(callId: String) { connections[callId]?.setActive() }
    fun setHeld(callId: String) { connections[callId]?.setOnHold() }

    fun ended(callId: String, status: Call.Status) {
        val connection = connections.remove(callId) ?: return
        val cause = when (status) {
            Call.Status.Missed -> DisconnectCause.MISSED
            Call.Status.Declined -> DisconnectCause.REJECTED
            Call.Status.AcceptedElsewhere, Call.Status.DeclinedElsewhere -> DisconnectCause.ANSWERED_ELSEWHERE
            Call.Status.Aborted -> DisconnectCause.CANCELED
            else -> DisconnectCause.REMOTE
        }
        connection.setDisconnected(DisconnectCause(cause))
        connection.destroy()
    }

    internal fun add(connection: CallConnection) { connections[connection.callId] = connection }
    internal fun callId(request: ConnectionRequest): String? = request.extras?.getString(EXTRA_CALL_ID)
    internal fun outgoing(request: ConnectionRequest): Pair<String, String>? {
        val extras = request.extras ?: return null
        val number = extras.getString(EXTRA_NUMBER) ?: return null
        val account = extras.getString(EXTRA_ACCOUNT) ?: return null
        return number to account
    }
}

class CallConnection(private val context: Context, val callId: String) : Connection() {
    init {
        connectionProperties = PROPERTY_SELF_MANAGED
        connectionCapabilities = CAPABILITY_HOLD or CAPABILITY_SUPPORT_HOLD or CAPABILITY_MUTE
        audioModeIsVoip = true
        describe()
    }

    fun describe() {
        val row = Phone.describe(callId) ?: return
        if (row.number.isNotEmpty()) setAddress(Uri.fromParts(PhoneAccount.SCHEME_TEL, row.number, null), TelecomManager.PRESENTATION_ALLOWED)
        setCallerDisplayName(row.name ?: row.number, TelecomManager.PRESENTATION_ALLOWED)
    }

    override fun onShowIncomingCallUi() = CallNotifications.showIncoming(context, callId)
    override fun onAnswer() = Phone.answer(callId)
    override fun onAnswer(videoState: Int) = Phone.answer(callId)
    override fun onReject() = Phone.decline(callId)
    override fun onDisconnect() = Phone.hangUp(callId)
    override fun onAbort() = Phone.hangUp(callId)
    override fun onHold() = Phone.setHeld(callId, true)
    override fun onUnhold() = Phone.setHeld(callId, false)
}

class CallConnectionService : ConnectionService() {
    override fun onCreateIncomingConnection(account: PhoneAccountHandle?, request: ConnectionRequest): Connection {
        val callId = Telecom.callId(request) ?: return Connection.createFailedConnection(DisconnectCause(DisconnectCause.ERROR))
        val connection = CallConnection(applicationContext, callId)
        connection.setRinging()
        Telecom.add(connection)
        return connection
    }

    override fun onCreateIncomingConnectionFailed(account: PhoneAccountHandle?, request: ConnectionRequest) {
        // Android refuses a new call while the user is on a cellular call it cannot hold: still show ours.
        val callId = Telecom.callId(request) ?: return
        Log.w(TAG, "Telecom could not add the incoming call")
        CallNotifications.showIncoming(applicationContext, callId)
    }

    override fun onCreateOutgoingConnection(account: PhoneAccountHandle?, request: ConnectionRequest): Connection {
        val (number, accountId) = Telecom.outgoing(request)
            ?: return Connection.createFailedConnection(DisconnectCause(DisconnectCause.ERROR))
        val callId = Phone.startCall(number, accountId)
            ?: return Connection.createFailedConnection(DisconnectCause(DisconnectCause.ERROR, "The call could not be started."))
        val connection = CallConnection(applicationContext, callId)
        connection.setDialing()
        Telecom.add(connection)
        CallActivity.show(applicationContext)
        return connection
    }

    override fun onCreateOutgoingConnectionFailed(account: PhoneAccountHandle?, request: ConnectionRequest) {
        Log.w(TAG, "Telecom could not place the call")
        App.notice("Android could not start the call. End any other call and try again.")
    }
}
