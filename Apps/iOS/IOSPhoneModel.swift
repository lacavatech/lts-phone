import Foundation
import AVFoundation
import CallKit
import PushKit
import UIKit
import SoftphoneCore
import SoftphoneKit

/// iPhone: every call goes through CallKit, and incoming calls arrive as VoIP pushes from the gateway.
/// PushKit is created at launch so a push can wake a closed app; each push is reported to CallKit at once
/// (iOS requires it), then matched to its INVITE by Call-ID when the gateway delivers it.
@MainActor
final class IOSPhoneModel: PhoneModel, CXProviderDelegate, PKPushRegistryDelegate {
    private let provider: CXProvider
    private let callController = CXCallController()
    private let pushRegistry = PKPushRegistry(queue: .main)
    /// Calls CallKit itself ended (user hung up there): no need to report their end back.
    private var endedByCallKit = Set<UUID>()
    /// Outgoing calls waiting for CXStartCallAction: number and account.
    private var pendingOutgoing: [UUID: (String, SoftphoneAccount)] = [:]

    init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 2
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = true
        provider = CXProvider(configuration: config)

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        super.init(platform: .ios, deviceName: UIDevice.current.name, engineConfiguration: SIPEngineConfiguration(
            platform: .ios, userAgent: "LTSPhone-iOS", userAgentVersion: version,
            registrationExpiry: 604_800, usesCallKit: true))
        provider.setDelegate(self, queue: .main)
        pushRegistry.delegate = self
        pushRegistry.desiredPushTypes = [.voIP]
        startEngine()
    }

    // MARK: Push parameters

    /// The token's environment follows the signing profile: development builds get sandbox tokens.
    private static var usesSandboxPush: Bool {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .isoLatin1),
              let range = text.range(of: "<key>aps-environment</key>")
        else { return false } // App Store and TestFlight builds have no embedded profile: production
        return text[range.upperBound...].prefix(60).contains("development")
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        let token = credentials.token
        MainActor.assumeIsolated {
            guard let team = Bundle.main.object(forInfoDictionaryKey: "LTSTeamID") as? String,
                  let bundle = Bundle.main.bundleIdentifier else { return }
            engine.setPushParameters(PushContactParameters(voipToken: token, sandbox: Self.usesSandboxPush,
                                                           teamID: team, bundleID: bundle))
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        MainActor.assumeIsolated { engine.setPushParameters(nil) }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                                  for type: PKPushType, completion: @escaping () -> Void) {
        let dictionary = payload.dictionaryPayload
        MainActor.assumeIsolated {
            let push = IncomingCallPush(payload: dictionary)
            let id = push.callID.map(CallUUID.from(callID:)) ?? UUID()
            if !engine.isStarted { startEngine() }

            let update = CXCallUpdate()
            update.remoteHandle = CXHandle(type: .generic, value: push.fromURI.map(CallerID.number(fromSIPURI:)) ?? "unknown")
            update.localizedCallerName = push.callerTitle
            update.hasVideo = false
            update.supportsDTMF = true
            update.supportsHolding = true
            update.supportsGrouping = false
            update.supportsUngrouping = false

            if store.accounts.isEmpty || push.callID == nil {
                // iOS still requires a reported call; end it straight away.
                provider.reportNewIncomingCall(with: id, update: update) { [provider] _ in
                    provider.reportCall(with: id, endedAt: nil, reason: .failed)
                    completion()
                }
                return
            }
            _ = engine.expectIncomingCall(from: push, id: id)
            provider.reportNewIncomingCall(with: id, update: update) { error in
                // callUUIDAlreadyExists: the INVITE got here first and is already on screen.
                if let error = error as? CXErrorCodeIncomingCallError, error.code != .callUUIDAlreadyExists,
                   let call = self.engine.calls.first(where: { $0.id == id }) {
                    self.engine.end(call)
                }
                completion()
            }
            Task { await self.checkAccounts() }
        }
    }

    // MARK: Engine events

    override func engine(_ engine: SIPEngine, didReceive call: PhoneCall) {
        // An INVITE with no push first (app in the foreground, or the push was late).
        provider.reportNewIncomingCall(with: call.id, update: callUpdate(for: call)) { error in
            if let error = error as? CXErrorCodeIncomingCallError, error.code != .callUUIDAlreadyExists {
                self.engine.end(call)
            }
        }
    }

    override func engine(_ engine: SIPEngine, didUpdate call: PhoneCall) {
        if call.isIncoming {
            // The account is known once the INVITE arrives: put it on the call screen (Phase 0, T3).
            provider.reportCall(with: call.id, updated: callUpdate(for: call))
        } else {
            switch call.state {
            case .remoteRinging: provider.reportOutgoingCall(with: call.id, startedConnectingAt: nil)
            case .active where call.connectedAt != nil: provider.reportOutgoingCall(with: call.id, connectedAt: call.connectedAt)
            default: break
            }
        }
    }

    override func engine(_ engine: SIPEngine, didEnd call: PhoneCall, reason: CallEndReason) {
        guard endedByCallKit.remove(call.id) == nil else { return }
        let cxReason: CXCallEndedReason
        switch reason {
        case .answeredElsewhere: cxReason = .answeredElsewhere
        case .declined: cxReason = .declinedElsewhere
        case .unanswered: cxReason = .unanswered
        case .failed: cxReason = .failed
        case .remoteEnded, .localEnded: cxReason = .remoteEnded
        }
        provider.reportCall(with: call.id, endedAt: Date(), reason: cxReason)
    }

    private func callUpdate(for call: PhoneCall) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: call.remoteNumber.allSatisfy { $0.isNumber || $0 == "+" } ? .phoneNumber : .generic,
                                       value: call.remoteNumber)
        update.localizedCallerName = CallerID.title(caller: call.remoteTitle, accountLabel: call.accountLabel)
        update.hasVideo = false
        update.supportsDTMF = true
        update.supportsHolding = true
        update.supportsGrouping = false
        update.supportsUngrouping = false
        return update
    }

    // MARK: Actions from the app's screens go through CallKit

    override func placeCall(_ number: String, from account: SoftphoneAccount) {
        guard let digits = SIPEngine.dialableNumber(number) else { return }
        // Emergency calls go over the iPhone's own cellular dialer: it sends the phone's real location,
        // which a PBX line cannot. iOS asks the user to confirm. An iPad has no phone dialer, so there
        // (as on the Mac) the call goes through the PBX.
        if Self.isEmergencyNumber(digits), UIDevice.current.userInterfaceIdiom == .phone {
            if let url = URL(string: "tel://\(digits)") { UIApplication.shared.open(url) }
            return
        }
        let id = UUID()
        pendingOutgoing[id] = (digits, account)
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .phoneNumber, value: digits))
        request(action)
        store.lastUsedAccountID = account.id
    }

    static func isEmergencyNumber(_ digits: String) -> Bool {
        ["911", "112"].contains(digits.filter(\.isNumber)) && !digits.contains("*") && !digits.contains("#")
    }

    override func answer(_ call: PhoneCall) { request(CXAnswerCallAction(call: call.id)) }
    override func end(_ call: PhoneCall) { request(CXEndCallAction(call: call.id)) }
    override func setHeld(_ call: PhoneCall, _ held: Bool) { request(CXSetHeldCallAction(call: call.id, onHold: held)) }

    override func setMuted(_ muted: Bool) {
        guard let call = calls.first(where: { $0.state == .active }) ?? calls.first else { engine.setMuted(muted); return }
        request(CXSetMutedCallAction(call: call.id, muted: muted))
    }

    private func request(_ action: CXCallAction) {
        callController.request(CXTransaction(action: action)) { [weak self] error in
            if let error { Task { @MainActor in self?.notice = error.localizedDescription } }
        }
    }

    // MARK: CXProviderDelegate

    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated { engine.calls.forEach { engine.end($0) } }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            guard let (number, account) = pendingOutgoing.removeValue(forKey: action.callUUID) else { action.fail(); return }
            do {
                let call = try engine.startCall(to: number, from: account, id: action.callUUID)
                action.fulfill()
                let update = callUpdate(for: call)
                provider.reportCall(with: call.id, updated: update)
            } catch {
                notice = error.localizedDescription
                action.fail()
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            guard let call = engine.calls.first(where: { $0.id == action.callUUID }) else { action.fail(); return }
            engine.answer(call) // waits for the INVITE if it is not here yet
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if let call = engine.calls.first(where: { $0.id == action.callUUID }) {
                endedByCallKit.insert(call.id)
                engine.end(call)
            }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        MainActor.assumeIsolated {
            guard let call = engine.calls.first(where: { $0.id == action.callUUID }) else { action.fail(); return }
            engine.setHeld(call, action.isOnHold)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            engine.setMuted(action.isMuted)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        MainActor.assumeIsolated {
            guard let call = engine.calls.first(where: { $0.id == action.callUUID }) else { action.fail(); return }
            action.digits.forEach { engine.sendDTMF($0, on: call) }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { engine.activateAudioSession(true) }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { engine.activateAudioSession(false) }
    }
}
