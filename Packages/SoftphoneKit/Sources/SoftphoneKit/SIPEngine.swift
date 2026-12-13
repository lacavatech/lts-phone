import Foundation
import Combine
import linphonesw
import SoftphoneCore

public struct SIPEngineConfiguration: Sendable {
    public var platform: Platform
    public var userAgent: String
    public var userAgentVersion: String
    /// iPhone: 7 days, so FreeSWITCH and the gateway keep the device while the app sleeps (Phase 0: 1 hour
    /// lost incoming calls). Mac: 1 hour, since it has no push and drops its registration on sleep.
    public var registrationExpiry: Int
    /// iOS: the app drives the audio session from CallKit.
    public var usesCallKit: Bool
    public var verboseLogging: Bool
    /// Stable per installation; see `SIPEngine.start()`.
    public var instanceID: UUID

    public init(platform: Platform, userAgent: String, userAgentVersion: String, registrationExpiry: Int,
                usesCallKit: Bool, verboseLogging: Bool = false, instanceID: UUID = SIPEngineConfiguration.storedInstanceID()) {
        self.instanceID = instanceID
        self.platform = platform
        self.userAgent = userAgent
        self.userAgentVersion = userAgentVersion
        self.registrationExpiry = registrationExpiry
        self.usesCallKit = usesCallKit
        self.verboseLogging = verboseLogging
    }
}

extension SIPEngineConfiguration {
    public static func storedInstanceID(defaults: UserDefaults = .standard) -> UUID {
        let key = "softphone.sipInstanceID"
        if let saved = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) { return saved }
        let id = UUID()
        defaults.set(id.uuidString, forKey: key)
        return id
    }
}

public enum RegistrationStatus: Equatable, Sendable {
    case off, progress, registered, failed(String)
}

@MainActor
public protocol SIPEngineDelegate: AnyObject {
    /// An INVITE arrived. On iOS the call may already be on screen from its push (same `id`).
    func engine(_ engine: SIPEngine, didReceive call: PhoneCall)
    func engine(_ engine: SIPEngine, didUpdate call: PhoneCall)
    func engine(_ engine: SIPEngine, didEnd call: PhoneCall, reason: CallEndReason)
    /// The PBX refused the account's credentials: the device may have been revoked.
    func engine(_ engine: SIPEngine, registrationRejectedFor account: SoftphoneAccount)
}

/// Linphone, set up the way Phase 0 proved works: every account registers through the push gateway over
/// TLS with its own domain, SRTP is mandatory, and the iPhone adds RFC 8599 push parameters.
@MainActor
public final class SIPEngine: ObservableObject {
    @Published public private(set) var calls: [PhoneCall] = []
    @Published public private(set) var registrations: [String: RegistrationStatus] = [:]
    @Published public private(set) var isMicrophoneMuted = false
    @Published public private(set) var isSpeakerOn = false

    public weak var delegate: SIPEngineDelegate?
    public let configuration: SIPEngineConfiguration

    private var core: Core?
    private var coreDelegate: CoreDelegateStub?
    private var iterateTimer: Timer?
    private var accounts: [String: SoftphoneAccount] = [:]
    private var wantedAccounts: [SoftphoneAccount] = []
    private var secretStore: SecretStore?
    private var pushParameters: PushContactParameters?
    private var registrationEnabled = true
    private var pendingPushTimeouts: [UUID: Task<Void, Never>] = [:]

    public init(configuration: SIPEngineConfiguration) {
        self.configuration = configuration
    }

    // MARK: Lifecycle

    public var isStarted: Bool { core != nil }

    public func start() throws {
        guard core == nil else { return }
        LoggingService.Instance.logLevel = configuration.verboseLogging ? .Message : .Warning

        // No config file: nothing persists between launches except what the app sets here, and no
        // default Linphone services (presence, chat, sip.linphone.org) are configured.
        let core = try Factory.Instance.createCore(configPath: nil, factoryConfigPath: nil, systemContext: nil)
        // One stable instance ID per installation (+sip.instance), so a relaunch replaces this device's
        // registration at the gateway instead of adding another one.
        core.config?.setString(section: "misc", key: "uuid", value: configuration.instanceID.uuidString.lowercased()) // Linphone adds "urn:uuid:"
        core.setUserAgent(name: configuration.userAgent, version: configuration.userAgentVersion)

        let transports = try Factory.Instance.createTransports()
        transports.udpPort = 0
        transports.tcpPort = 0
        transports.tlsPort = -1 // random local port, TLS only
        try core.setTransports(newValue: transports)
        if let rootCA = Self.bundledRootCA { core.rootCa = rootCA }
        core.verifyServerCertificates(yesno: true)
        core.verifyServerCn(yesno: true)

        try core.setMediaencryption(newValue: .SRTP)
        core.mediaEncryptionMandatory = true
        core.videoCaptureEnabled = false
        core.videoDisplayEnabled = false
        core.maxCalls = 3 // one active, one held, one for an attended transfer
        core.incTimeout = 45
        core.keepAliveEnabled = true
        core.pushNotificationEnabled = false // the app owns PushKit; push params are set per account below
        core.callkitEnabled = configuration.usesCallKit
        #if os(iOS)
        core.autoIterateEnabled = true
        #endif

        let stub = CoreDelegateStub(
            onCallStateChanged: { [weak self] _, call, state, message in
                MainActor.assumeIsolated { self?.callStateChanged(call, state: state, message: message) }
            },
            onAccountRegistrationStateChanged: { [weak self] _, account, state, message in
                MainActor.assumeIsolated { self?.registrationChanged(account, state: state, message: message) }
            })
        core.addDelegate(delegate: stub)
        coreDelegate = stub
        try core.start()
        self.core = core
        defaultRing = core.ring
        if let ringtonePath { core.ring = ringtonePath }

        #if !os(iOS)
        let timer = Timer(timeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.core?.iterate() }
        }
        RunLoop.main.add(timer, forMode: .common)
        iterateTimer = timer
        #endif
        if let secretStore { apply(accounts: wantedAccounts, secrets: secretStore) }
    }

    /// Unregisters every account and waits briefly for the server to confirm, then stops. For app quit.
    public func shutdown(timeout: TimeInterval = 1.5) {
        guard let core else { return }
        setRegistrationEnabled(false)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, core.accountList.contains(where: { $0.state == .Ok || $0.state == .Progress }) {
            core.iterate()
            Thread.sleep(forTimeInterval: 0.02)
        }
        stop()
    }

    public func stop() {
        iterateTimer?.invalidate()
        iterateTimer = nil
        core?.stop()
        if let coreDelegate { core?.removeDelegate(delegate: coreDelegate) }
        core = nil
    }

    // MARK: Ringtone (Mac; the iPhone rings through CallKit)

    /// The sound for incoming calls: a WAV or MKV file. nil is the SDK's default. Applies to the next call.
    public var ringtonePath: String? {
        didSet { core?.ring = ringtonePath ?? defaultRing }
    }

    private var defaultRing: String?

    /// Plays a ringtone once, through the same device calls ring on. Not while a call is ringing.
    public func previewRingtone(_ path: String) {
        guard let core, !calls.contains(where: { $0.state == .ringing }) else { return }
        core.stopRinging()
        try? core.playLocal(audiofile: path)
    }

    public func stopRingtonePreview() {
        guard let core, !calls.contains(where: { $0.state == .ringing }) else { return }
        core.stopRinging()
    }

    /// The WAV ring sounds that ship with the Linphone SDK, by file name. Its .mkv melodies are Opus,
    /// which this SDK build can't decode (they ring as static): the Mac app ships WAV copies instead.
    public static var bundledRingtones: [String: String] {
        var found: [String: String] = [:]
        for bundle in Bundle.allFrameworks where bundle.bundlePath.hasSuffix("linphone.framework") {
            for path in bundle.paths(forResourcesOfType: "wav", inDirectory: nil) {
                found[(path as NSString).lastPathComponent] = path
            }
        }
        return found
    }

    /// Linphone ships Mozilla's CA list inside linphone.framework.
    static var bundledRootCA: String? {
        for bundle in Bundle.allFrameworks where bundle.bundlePath.hasSuffix("linphone.framework") {
            if let path = bundle.path(forResource: "rootca", ofType: "pem") { return path }
        }
        return nil
    }

    // MARK: Accounts

    /// Makes Linphone's accounts match `accounts`. Secrets are read here and handed only to Linphone.
    public func apply(accounts list: [SoftphoneAccount], secrets: SecretStore) {
        wantedAccounts = list
        secretStore = secrets
        guard let core else { return }
        let wanted = Swift.Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })

        for existing in core.accountList {
            guard let id = existing.params?.idkey else { continue }
            if wanted[id] == nil || wanted[id] != accounts[id] { remove(existing, from: core) }
        }
        for account in list where core.accountList.first(where: { $0.params?.idkey == account.id }) == nil {
            guard let secret = secrets.secrets(for: account.id) else { continue }
            add(account, password: secret.sipPassword, to: core)
        }
        accounts = wanted
        registrations = registrations.filter { wanted[$0.key] != nil }
    }

    /// The iPhone's VoIP push token, as Contact parameters for every account. nil removes them.
    public func setPushParameters(_ parameters: PushContactParameters?) {
        guard parameters != pushParameters else { return }
        pushParameters = parameters
        guard let core else { return }
        for account in core.accountList {
            guard let params = account.params?.clone() else { continue }
            Self.setPushParameters(parameters, on: params)
            account.params = params
        }
    }

    /// The Mac unregisters before sleep and registers again on wake.
    public func setRegistrationEnabled(_ enabled: Bool) {
        registrationEnabled = enabled
        guard let core else { return }
        for account in core.accountList {
            guard let params = account.params?.clone() else { continue }
            params.registerEnabled = enabled
            account.params = params
        }
    }

    private static let pushKeys = ["pn-provider", "pn-prid", "pn-param"]
    static let deviceParameter = "lts-dev"

    private static func setPushParameters(_ parameters: PushContactParameters?, on params: AccountParams) {
        pushKeys.forEach { params.removeContactUriParameter(key: $0) }
        parameters?.pairs.forEach { params.addContactUriParameter(key: $0.key, value: $0.value) }
    }

    public func refreshRegistrations() {
        core?.refreshRegisters()
    }

    private func add(_ account: SoftphoneAccount, password: String, to core: Core) {
        do {
            let gateway = "sips:\(account.gatewayHost):\(account.gatewayPort);transport=tls"
            let params = try core.createAccountParams()
            let identity = try Factory.Instance.createAddress(addr: "sip:\(account.sipUsername)@\(account.domain)")
            try identity.setDisplayname(newValue: account.displayName)
            try params.setIdentityaddress(newValue: identity)
            try params.setServeraddress(newValue: try Factory.Instance.createAddress(addr: gateway))
            try params.setRoutesaddresses(newValue: [try Factory.Instance.createAddress(addr: gateway)])
            params.idkey = account.id
            params.expires = configuration.registrationExpiry
            params.registerEnabled = registrationEnabled
            params.publishEnabled = false
            params.pushNotificationAllowed = false
            params.remotePushNotificationAllowed = false
            Self.setPushParameters(configuration.platform == .ios ? pushParameters : nil, on: params)
            // Names this device's binding at the gateway, so the server can have exactly it removed on revoke.
            params.addContactUriParameter(key: Self.deviceParameter, value: account.id)

            let auth = try Factory.Instance.createAuthInfo(username: account.sipUsername, userid: nil, passwd: password,
                                                           ha1: nil, realm: nil, domain: account.domain)
            core.addAuthInfo(info: auth)
            let linphoneAccount = try core.createAccount(params: params)
            try core.addAccount(account: linphoneAccount)
            if core.defaultAccount == nil { core.defaultAccount = linphoneAccount }
            registrations[account.id] = registrationEnabled ? .progress : .off
        } catch {
            registrations[account.id] = .failed("Could not set up this account.")
        }
    }

    /// Removes an account. The un-REGISTER is challenged by FreeSWITCH, so the password stays until the
    /// server confirms (or 10 s pass); removing it first left the device registered at the gateway.
    private func remove(_ account: Account, from core: Core) {
        let auth = account.findAuthInfo()
        let wasRegistered = account.state == .Ok || account.state == .Progress || account.state == .Refreshing
        if let id = account.params?.idkey { removing[id] = account }
        core.removeAccount(account: account) // sends the un-REGISTER
        guard let auth else { return }
        guard wasRegistered else { core.removeAuthInfo(info: auth); return }
        let id = account.params?.idkey
        Task { @MainActor [weak self] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(200))
                if account.state == .Cleared || account.state == .Failed || account.state == .None { break }
            }
            guard let self, let core = self.core else { return }
            // Keep the password if the same extension was enrolled again meanwhile.
            let reused = core.accountList.contains { $0.findAuthInfo() === auth || ($0.params?.identityAddress?.username == auth.username && $0.params?.identityAddress?.domain == auth.domain) }
            if !reused { core.removeAuthInfo(info: auth) }
            if let id { self.removing[id] = nil }
        }
    }

    /// Accounts being unregistered after removal (kept alive until the server answers).
    private var removing: [String: Account] = [:]

    private func registrationChanged(_ account: Account, state: RegistrationState, message: String) {
        guard let id = account.params?.idkey, accounts[id] != nil else { return } // removed accounts report nothing
        switch state {
        case .Ok: registrations[id] = .registered
        case .Progress, .Refreshing: registrations[id] = .progress
        case .Cleared, .None: registrations[id] = .off
        case .Failed:
            let code = account.errorInfo?.protocolCode ?? 0
            registrations[id] = .failed(code > 0 ? "\(code) \(account.errorInfo?.phrase ?? message)" : message)
            if [401, 403, 404].contains(code), let mine = accounts[id] {
                delegate?.engine(self, registrationRejectedFor: mine)
            }
        @unknown default: break
        }
    }

    /// What Linphone was actually given for an account, for tests.
    struct AccountSummary: Equatable {
        let identity: String?
        let server: String?
        let routes: [String]
        let expires: Int
        let registerEnabled: Bool
        let contactParameters: String?
        let authUsername: String?
        let authDomain: String?
    }

    func summary(ofAccount id: String) -> AccountSummary? {
        guard let account = core?.accountList.first(where: { $0.params?.idkey == id }), let params = account.params else { return nil }
        let auth = core?.authInfoList.first { $0.domain == params.identityAddress?.domain && $0.username == params.identityAddress?.username }
        return AccountSummary(identity: params.identityAddress?.asStringUriOnly(), server: params.serverAddress?.asStringUriOnly(),
                              routes: params.routesAddresses.map { $0.asStringUriOnly() }, expires: params.expires,
                              registerEnabled: params.registerEnabled, contactParameters: Self.pushContactString(params),
                              authUsername: auth?.username, authDomain: auth?.domain)
    }

    /// For tests: one Contact URI parameter of an account.
    public func contactParameter(_ key: String, ofAccount id: String) -> String? {
        guard let dictionary = core?.accountList.first(where: { $0.params?.idkey == id })?.params?.contactUriParametersDictionary,
              dictionary.keys.contains(key) else { return nil }
        return dictionary.getString(key: key)
    }

    private static func pushContactString(_ params: AccountParams) -> String? {
        guard let dictionary = params.contactUriParametersDictionary else { return nil }
        let present = pushKeys.filter { dictionary.keys.contains($0) }
        return present.isEmpty ? nil : present.map { "\($0)=\(dictionary.getString(key: $0))" }.joined(separator: ";")
    }

    var instanceSetting: String? { core?.config?.getString(section: "misc", key: "uuid", defaultString: nil) }

    var mediaSettings: (encryption: MediaEncryption, mandatory: Bool?, tlsOnly: Bool) {
        let t = core?.transports
        return (core?.mediaEncryption ?? .None, core?.mediaEncryptionMandatory, t?.udpPort == 0 && t?.tcpPort == 0 && (t?.tlsPort ?? 0) != 0)
    }

    // MARK: Push (iOS)

    /// Reports a call from a VoIP push before its INVITE arrives. The INVITE is matched by Call-ID.
    public func expectIncomingCall(from push: IncomingCallPush, id: UUID) -> PhoneCall {
        if let existing = calls.first(where: { $0.id == id }) { return existing }
        let call = PhoneCall(id: id, isIncoming: true, accountID: nil, accountLabel: nil,
                             remoteNumber: push.fromURI.map(CallerID.number(fromSIPURI:)) ?? "",
                             remoteName: push.displayName, state: .waitingForInvite, callID: push.callID)
        calls.append(call)
        core?.processPushNotification(callId: push.callID)
        // The gateway holds the call while the phone wakes; if nothing comes, clear the screen.
        pendingPushTimeouts[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard let self, !Task.isCancelled, let call = self.calls.first(where: { $0.id == id }),
                  call.state == .waitingForInvite else { return }
            self.finish(call, reason: .unanswered)
        }
        return call
    }

    // MARK: Calls

    public enum CallError: LocalizedError {
        case notStarted, badNumber, failed
        public var errorDescription: String? {
            switch self {
            case .notStarted: "The phone is not connected yet."
            case .badNumber: "Enter a number to call."
            case .failed: "The call could not be started."
            }
        }
    }

    /// Digits, *, #, + and a leading + only; anything else is dropped. Calls stay in the account's domain.
    public static func dialableNumber(_ input: String) -> String? {
        let kept = input.filter { $0.isASCII && ($0.isNumber || "*#+".contains($0)) }
        guard !kept.isEmpty, !kept.dropFirst().contains("+") else { return nil }
        return kept
    }

    public func startCall(to input: String, from account: SoftphoneAccount, id: UUID = UUID()) throws -> PhoneCall {
        guard let core else { throw CallError.notStarted }
        guard let number = Self.dialableNumber(input) else { throw CallError.badNumber }
        guard let linphoneAccount = core.accountList.first(where: { $0.params?.idkey == account.id }) else { throw CallError.failed }
        let encoded = number.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "+*"))) ?? number
        let address = try Factory.Instance.createAddress(addr: "sip:\(encoded)@\(account.domain)")
        let params = try core.createCallParams(call: nil)
        params.account = linphoneAccount
        params.videoEnabled = false
        params.mediaEncryption = .SRTP
        if configuration.usesCallKit { core.configureAudioSession() }
        guard let linphoneCall = core.inviteAddressWithParams(addr: address, params: params) else { throw CallError.failed }

        let call = PhoneCall(id: id, isIncoming: false, accountID: account.id, accountLabel: account.label,
                             remoteNumber: number, remoteName: nil, state: .dialing, callID: linphoneCall.callLog?.callId)
        call.linphoneCall = linphoneCall
        calls.append(call)
        return call
    }

    public func answer(_ call: PhoneCall) {
        guard let linphoneCall = call.linphoneCall else {
            call.answerWhenInviteArrives = true
            return
        }
        if configuration.usesCallKit { core?.configureAudioSession() }
        do {
            let params = try core?.createCallParams(call: linphoneCall)
            params?.videoEnabled = false
            if let params { try linphoneCall.acceptWithParams(params: params) } else { try linphoneCall.accept() }
        } catch {
            finish(call, reason: .failed("Could not answer."))
        }
    }

    public func end(_ call: PhoneCall) {
        call.endedLocally = true
        guard let linphoneCall = call.linphoneCall else {
            finish(call, reason: .localEnded)
            return
        }
        if call.isIncoming && call.state == .ringing {
            try? linphoneCall.decline(reason: .Declined)
        } else {
            try? linphoneCall.terminate()
        }
    }

    public func setHeld(_ call: PhoneCall, _ held: Bool) {
        guard let linphoneCall = call.linphoneCall else { return }
        if held { try? linphoneCall.pause() } else { try? linphoneCall.resume() }
    }

    public func setMuted(_ muted: Bool) {
        core?.micEnabled = !muted
        isMicrophoneMuted = muted
        calls.forEach { $0.isMuted = muted }
    }

    public func sendDTMF(_ digit: Character, on call: PhoneCall) {
        guard let linphoneCall = call.linphoneCall, let ascii = digit.asciiValue, "0123456789*#ABCD".contains(digit) else { return }
        try? linphoneCall.sendDtmf(dtmf: CChar(bitPattern: ascii))
        // Digits travel as RFC 2833 events, not audio: play the tone locally so the user hears the press.
        core?.playDtmf(dtmf: CChar(bitPattern: ascii), durationMs: 150)
    }

    /// A keypad tone with no call (the dialer). On iOS the app plays the system keypad sounds instead.
    public func playKeyTone(_ digit: Character) {
        guard let ascii = digit.asciiValue, "0123456789*#".contains(digit) else { return }
        core?.playDtmf(dtmf: CChar(bitPattern: ascii), durationMs: 120)
    }

    /// Speaker on or off. With CallKit the route is the shared audio session; Linphone follows it.
    public func setSpeaker(_ on: Bool) {
        guard let core else { return }
        let wanted: AudioDevice.Kind = on ? .Speaker : (configuration.platform == .ios ? .Earpiece : .Speaker)
        if let device = core.audioDevices.first(where: { $0.type == wanted && $0.hasCapability(capability: .CapabilityPlay) }) {
            core.outputAudioDevice = device
            for call in core.calls { call.outputAudioDevice = device }
        }
        isSpeakerOn = on
    }

    /// Blind transfer: the other party is sent to `input` and this call ends.
    public func transfer(_ call: PhoneCall, to input: String) throws {
        guard let linphoneCall = call.linphoneCall, let accountID = call.accountID ?? accountID(for: linphoneCall),
              let account = accounts[accountID] else { throw CallError.failed }
        guard let number = Self.dialableNumber(input) else { throw CallError.badNumber }
        let address = try Factory.Instance.createAddress(addr: "sip:\(number)@\(account.domain)")
        try linphoneCall.transferTo(referTo: address)
    }

    /// Attended transfer: connects the party on `call` with the party on `consultation`.
    public func transfer(_ call: PhoneCall, to consultation: PhoneCall) throws {
        guard let linphoneCall = call.linphoneCall, let other = consultation.linphoneCall else { throw CallError.failed }
        try linphoneCall.transferToAnother(dest: other)
    }

    // MARK: App lifecycle (iOS)

    public func enterBackground() { core?.enterBackground() }

    public func enterForeground() {
        core?.enterForeground()
        core?.refreshRegisters()
    }

    // MARK: Audio session (iOS, from CallKit)

    public func activateAudioSession(_ active: Bool) {
        core?.activateAudioSession(activated: active)
    }

    // MARK: Linphone call events

    private func accountID(for linphoneCall: Call) -> String? {
        if let id = linphoneCall.params?.account?.params?.idkey { return id }
        // FreeSWITCH sets the To header to ext@domain (Phase 0, sip_invite_to_uri): match it.
        if let to = linphoneCall.toAddress, let user = to.username, let domain = to.domain {
            let aor = "\(user)@\(domain)".lowercased()
            return accounts.values.first { $0.aor == aor }?.id
        }
        return nil
    }

    private func phoneCall(for linphoneCall: Call) -> PhoneCall? {
        if let match = calls.first(where: { $0.linphoneCall === linphoneCall }) { return match }
        guard let callID = linphoneCall.callLog?.callId else { return nil }
        return calls.first { $0.callID == callID && $0.linphoneCall == nil }
    }

    private func callStateChanged(_ linphoneCall: Call, state: Call.State, message: String) {
        switch state {
        case .IncomingReceived, .PushIncomingReceived:
            guard state == .IncomingReceived else { return }
            incomingInvite(linphoneCall)
        case .OutgoingRinging, .OutgoingEarlyMedia:
            update(linphoneCall) { $0.state = .remoteRinging }
        case .Connected, .StreamsRunning, .Resuming, .UpdatedByRemote:
            update(linphoneCall) { call in
                call.state = .active
                if call.connectedAt == nil { call.connectedAt = Date() }
                call.isSecure = linphoneCall.currentParams?.mediaEncryption == .SRTP
            }
        case .Paused, .Pausing:
            update(linphoneCall) { $0.state = .held }
        case .PausedByRemote:
            update(linphoneCall) { $0.state = .heldByRemote }
        case .End, .Error:
            guard let call = phoneCall(for: linphoneCall) else { return }
            finish(call, reason: endReason(linphoneCall, call: call, state: state, message: message))
        default:
            break
        }
    }

    private func incomingInvite(_ linphoneCall: Call) {
        let accountID = accountID(for: linphoneCall)
        let account = accountID.flatMap { accounts[$0] }
        let remote = linphoneCall.remoteAddress
        let number = remote?.username.map { $0.removingPercentEncoding ?? $0 } ?? "Unknown"
        let name = remote?.displayName

        if let call = phoneCall(for: linphoneCall) {
            // Already on screen from the push.
            pendingPushTimeouts.removeValue(forKey: call.id)?.cancel()
            call.linphoneCall = linphoneCall
            call.remoteNumber = number
            if let name, !name.isEmpty { call.remoteName = name }
            call.accountLabel = account?.label
            call.state = .ringing
            delegate?.engine(self, didUpdate: call)
            if account == nil {
                // Not one of ours (e.g. removed after revocation): refuse it.
                try? linphoneCall.decline(reason: .NotFound)
            } else if call.answerWhenInviteArrives {
                answer(call)
            }
            return
        }

        guard let account else {
            try? linphoneCall.decline(reason: .NotFound)
            return
        }
        let id = linphoneCall.callLog?.callId.map(CallUUID.from(callID:)) ?? UUID()
        let call = PhoneCall(id: id, isIncoming: true, accountID: account.id, accountLabel: account.label,
                             remoteNumber: number, remoteName: name, state: .ringing, callID: linphoneCall.callLog?.callId)
        call.linphoneCall = linphoneCall
        calls.append(call)
        delegate?.engine(self, didReceive: call)
    }

    private func update(_ linphoneCall: Call, _ change: (PhoneCall) -> Void) {
        guard let call = phoneCall(for: linphoneCall) else { return }
        change(call)
        delegate?.engine(self, didUpdate: call)
    }

    private func endReason(_ linphoneCall: Call, call: PhoneCall, state: Call.State, message: String) -> CallEndReason {
        let code = linphoneCall.errorInfo?.protocolCode ?? 0
        if call.endedLocally { return .localEnded }
        if call.connectedAt != nil { return .remoteEnded }
        if call.isIncoming {
            // FreeSWITCH cancels the other devices with "Call completed elsewhere" (Reason cause=200).
            if code == 200 || linphoneCall.reason == .None && linphoneCall.callLog?.status == .AcceptedElsewhere { return .answeredElsewhere }
            if linphoneCall.reason == .Declined { return .declined }
            return .unanswered
        }
        return state == .Error ? .failed(code > 0 ? "\(code) \(linphoneCall.errorInfo?.phrase ?? message)" : message) : .remoteEnded
    }

    private func finish(_ call: PhoneCall, reason: CallEndReason) {
        guard call.state != .ended else { return }
        pendingPushTimeouts.removeValue(forKey: call.id)?.cancel()
        call.state = .ended
        calls.removeAll { $0.id == call.id }
        if calls.isEmpty {
            setMuted(false)
            isSpeakerOn = false
        }
        delegate?.engine(self, didEnd: call, reason: reason)
    }
}
