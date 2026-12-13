import Foundation
import Combine
import AVFoundation
import UserNotifications
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import SoftphoneCore
import SoftphoneKit

/// What the screens talk to. The Mac uses it as is; iOS subclasses it to route call actions through CallKit.
@MainActor
class PhoneModel: NSObject, ObservableObject, SIPEngineDelegate {
    let store: AccountStore
    let accounts: AccountService
    let engine: SIPEngine
    let messaging: MessagingService
    let voicemail: VoicemailService
    let history: CallHistoryService
    let callSettings: CallSettingsService
    let directory: DirectoryService
    let deviceContacts = DeviceContacts()
    /// The conversation on screen, so its notifications don't show as banners.
    @Published var visibleThread: ConversationKey?
    /// Set when a message notification is opened; the screens show that conversation.
    @Published var requestedThread: ConversationKey?
    /// Set when a voicemail notification is opened: the voicemail entry ID to show.
    @Published var requestedVoicemail: String?
    /// A one-line message for the user (revocation, errors).
    @Published var notice: String?

    private var cancellables = Set<AnyCancellable>()
    private var lastCheck = Date.distantPast

    init(platform: Platform, deviceName: String?, engineConfiguration: SIPEngineConfiguration) {
        #if DEBUG
        store = Demo.isOn ? AccountStore(defaults: Demo.defaults) : AccountStore()
        let secrets: SecretStore = Demo.isOn ? MemorySecretStore()
            : KeychainSecretStore(service: Bundle.main.bundleIdentifier ?? "com.lacavatech.softphone")
        if Demo.isOn { Demo.install(store: store, secrets: secrets) }
        #else
        store = AccountStore()
        let secrets = KeychainSecretStore(service: Bundle.main.bundleIdentifier ?? "com.lacavatech.softphone")
        #endif
        accounts = AccountService(store: store, secrets: secrets, platform: platform, deviceName: deviceName)
        engine = SIPEngine(configuration: engineConfiguration)
        messaging = MessagingService(accounts: accounts)
        voicemail = VoicemailService(accounts: accounts)
        history = CallHistoryService(accounts: accounts)
        callSettings = CallSettingsService(accounts: accounts)
        directory = DirectoryService(accounts: accounts)
        super.init()
        engine.delegate = self
        accounts.onAccountsChanged = { [weak self] in
            self?.syncEngine()
            self?.accountsChangedForMessaging()
        }
        accounts.onRevoked = { [weak self] account in
            self?.notice = "\(account.label) was signed out by your administrator."
        }
        store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        messaging.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        voicemail.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        history.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        callSettings.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        deviceContacts.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        history.$unseenMissed.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateBadge() }
        }.store(in: &cancellables)
        voicemail.$entries.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateBadge() }
        }.store(in: &cancellables)
    }

    func startEngine() {
        #if DEBUG
        if Demo.isOn { return } // no SIP in screenshots
        #endif
        do {
            try engine.start()
        } catch {
            notice = "The phone could not start: \(error.localizedDescription)"
        }
        syncEngine()
    }

    func syncEngine() {
        engine.apply(accounts: store.accounts, secrets: accounts.secrets)
    }

    // MARK: Accounts

    func enroll(_ text: String) async throws -> SoftphoneAccount {
        let code = try EnrollmentCode.parse(text)
        let account = try await accounts.enroll(code)
        // Ask now: the first incoming call may arrive on a locked phone, where iOS cannot ask (P4).
        await Self.requestMicrophoneAccess()
        requestMessageNotifications()
        return account
    }

    static func requestMicrophoneAccess() async {
        #if os(iOS)
        if AVAudioApplication.shared.recordPermission == .undetermined { _ = await AVAudioApplication.requestRecordPermission() }
        #else
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        #endif
    }

    func signOut(_ account: SoftphoneAccount) async {
        if await !accounts.signOut(account) {
            notice = "\(account.label) was removed from this device, but the server could not be reached. Ask your administrator to revoke it."
        }
    }

    func rename(_ account: SoftphoneAccount, to label: String) {
        accounts.rename(account, to: label)
    }

    /// Asks the server whether each account is still valid. At most once a minute unless forced.
    func checkAccounts(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastCheck) > 60 else { return }
        lastCheck = Date()
        await accounts.checkAccounts()
    }

    func status(of account: SoftphoneAccount) -> RegistrationStatus {
        #if DEBUG
        if Demo.isOn { return .registered }
        #endif
        return engine.registrations[account.id] ?? .off
    }

    // MARK: Messages

    private var messagingRefresh: Task<Void, Never>?

    private func accountsChangedForMessaging() {
        messagingRefresh?.cancel()
        messagingRefresh = Task { [weak self] in
            guard let self else { return }
            await self.messaging.sendPushTokenToNewAccounts()
            await self.messaging.loadNumbers()
            await self.messaging.refreshInbox()
            await self.voicemail.refresh()
            await self.history.refresh()
            await self.callSettings.refresh()
            self.updateBadge()
        }
    }

    /// False when the user turned notifications off for this app: new texts would arrive silently.
    @Published var notificationsAllowed = true

    func refreshMessages() async {
        // Which numbers each account can text from: the inbox, New Message and Contacts need them.
        if messaging.numbers.isEmpty { await messaging.loadNumbers() }
        await messaging.refreshInbox()
        await voicemail.refresh()
        await history.refresh()
        await callSettings.refresh()
        await deviceContacts.loadIfStale()
        updateBadge()
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsAllowed = status != .denied
    }

    func openNotificationSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
        #else
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    /// Unread texts plus unheard voicemail, on the app icon (iPhone) or menu bar (Mac).
    var totalBadge: Int { messaging.totalUnread + voicemail.totalUnheard + history.unseenMissed }

    func updateBadge() {
        UNUserNotificationCenter.current().setBadgeCount(totalBadge)
    }

    /// Asks once for permission to show message notifications, then registers with APNs.
    func requestMessageNotifications() {
        #if DEBUG
        if Demo.isOn { return } // no permission prompt in screenshots
        #endif
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func didRegisterForMessageNotifications(token: Data) {
        Task { await messaging.setPushToken(token, sandbox: Self.usesSandboxAPNs) }
    }

    /// Development-signed builds get sandbox tokens. The signing profile says which.
    static var usesSandboxAPNs: Bool {
        #if os(iOS)
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        let key = "<key>aps-environment</key>"
        #else
        let url: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile")
        let key = "<key>com.apple.developer.aps-environment</key>"
        #endif
        guard let url, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
              let range = text.range(of: key) else { return false } // App Store builds: production
        return text[range.upperBound...].prefix(60).contains("development")
    }

    /// A message notification arrived while the app is open. Returns whether to show it.
    func messageNotificationArrived(_ userInfo: [AnyHashable: Any]) -> Bool {
        if VoicemailService.voicemail(fromNotification: userInfo) != nil {
            Task { await voicemail.refresh() }
            return true
        }
        guard let key = MessagingService.conversation(fromNotification: userInfo) else { return true }
        NotificationCenter.default.post(name: .softphoneMessageArrived, object: key)
        Task { await refreshMessages() }
        guard let visible = visibleThread else { return true }
        return !(visible.local == key.local && visible.remote == key.remote)
    }

    /// The user opened a message notification.
    func openMessageNotification(_ userInfo: [AnyHashable: Any]) {
        if let (accountID, id) = VoicemailService.voicemail(fromNotification: userInfo) {
            Task {
                if voicemail.entry(accountID: accountID, voicemailID: id) == nil { await voicemail.refresh() }
                requestedVoicemail = voicemail.entry(accountID: accountID, voicemailID: id)?.id ?? ""
                showVoicemail()
            }
            return
        }
        guard let key = MessagingService.conversation(fromNotification: userInfo) else { return }
        Task {
            if messaging.resolve(key) == nil { await refreshMessages() }
            requestedThread = messaging.resolve(key)
        }
    }

    /// Brings the voicemail list on screen (the platforms show it their own way).
    func showVoicemail() {}

    /// Shows a conversation, new or existing (the iPhone switches tabs; the Mac opens its Messages window).
    func openConversation(_ key: ConversationKey) {
        requestedThread = key
    }

    /// Start or continue a text with a phone number, loading the texting numbers first if needed.
    func message(_ number: String, preferring accountID: String?) async {
        if textingConversation(to: number, preferring: accountID) == nil { await messaging.loadNumbers() }
        if let key = textingConversation(to: number, preferring: accountID) {
            openConversation(key)
        } else {
            notice = messaging.numbers.values.allSatisfy(\.isEmpty)
                ? "None of your accounts has a texting number. Ask your administrator to add one."
                : "Couldn't start a text: check your connection and try again."
        }
    }

    /// Where a text to this number would go: the given account if it can text, else the last-used or
    /// first account that can. Reuses the number an existing conversation with them is on.
    func textingConversation(to number: String, preferring accountID: String?) -> ConversationKey? {
        guard let remote = PhoneFormat.e164(number) else { return nil }
        let senders = store.accounts.filter { !(messaging.numbers[$0.id] ?? []).isEmpty }
        guard let account = senders.first(where: { $0.id == accountID })
                ?? senders.first(where: { $0.id == store.lastUsedAccountID }) ?? senders.first,
              let numbers = messaging.numbers[account.id] else { return nil }
        let existing = messaging.inbox.first { $0.key.accountID == account.id && $0.key.remote == remote && numbers.contains($0.key.local) }
        return ConversationKey(accountID: account.id, local: existing?.key.local ?? numbers[0], remote: remote)
    }


    // MARK: Calls (overridden on iOS to go through CallKit)

    var calls: [PhoneCall] { engine.calls }

    func placeCall(_ number: String, from account: SoftphoneAccount) {
        do {
            _ = try engine.startCall(to: number, from: account)
            store.lastUsedAccountID = account.id
        } catch {
            notice = error.localizedDescription
        }
    }

    func answer(_ call: PhoneCall) { engine.answer(call) }
    func end(_ call: PhoneCall) { engine.end(call) }
    func setHeld(_ call: PhoneCall, _ held: Bool) { engine.setHeld(call, held) }
    func setMuted(_ muted: Bool) { engine.setMuted(muted) }
    func sendDTMF(_ digit: Character, on call: PhoneCall) { engine.sendDTMF(digit, on: call) }
    func setSpeaker(_ on: Bool) { engine.setSpeaker(on) }

    /// Feedback while typing a number in the dialer (no call yet).
    func playKeyTone(_ digit: Character) {
        #if os(iOS)
        // The Phone app's keypad sounds (1200-1209 for 0-9, 1210 *, 1211 #); they follow the silent switch.
        let index: UInt32? = digit == "*" ? 10 : digit == "#" ? 11 : digit.wholeNumberValue.map(UInt32.init)
        if let index { AudioServicesPlaySystemSound(1200 + index) }
        #else
        engine.playKeyTone(digit)
        #endif
    }

    func blindTransfer(_ call: PhoneCall, to number: String) {
        do { try engine.transfer(call, to: number) } catch { notice = error.localizedDescription }
    }

    /// Attended transfer, step 1: hold the caller and call the transfer target from the same account.
    func startConsultation(for call: PhoneCall, to number: String) {
        guard let account = call.accountID.flatMap(store.account(id:)) else { return }
        setHeld(call, true)
        placeCall(number, from: account)
    }

    /// Attended transfer, step 2: connect the held caller with the person now on the line.
    func completeTransfer(_ held: PhoneCall, to consultation: PhoneCall) {
        do { try engine.transfer(held, to: consultation) } catch { notice = error.localizedDescription }
    }

    // MARK: SIPEngineDelegate (platforms add their call UI)

    func engine(_ engine: SIPEngine, didReceive call: PhoneCall) {}
    func engine(_ engine: SIPEngine, didUpdate call: PhoneCall) {}
    func engine(_ engine: SIPEngine, didEnd call: PhoneCall, reason: CallEndReason) {}
    func engine(_ engine: SIPEngine, registrationRejectedFor account: SoftphoneAccount) {
        Task { await checkAccounts(force: true) }
    }
}
