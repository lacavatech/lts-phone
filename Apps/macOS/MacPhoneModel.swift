import AppKit
import SwiftUI
import ServiceManagement
import UserNotifications
import SoftphoneCore
import SoftphoneKit

/// Mac: no push, so the app keeps its registrations while it runs and the Mac is awake. Before sleep it
/// unregisters (only this Mac's gateway binding goes; the iPhone keeps ringing, Phase 0 T9) and it
/// registers again on wake. Incoming calls show a floating panel and a notification.
@MainActor
final class MacPhoneModel: PhoneModel, UNUserNotificationCenterDelegate {
    private var panel: NSPanel?
    private var messagesWindow: NSWindow?
    private var checkTimer: Timer?
    /// The ringtone setting; set before the engine starts so the first call rings with it.
    private(set) lazy var ringtones = Ringtones(engine: engine)
    private var observers: [NSObjectProtocol] = []

    init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        super.init(platform: .macos, deviceName: Host.current().localizedName, engineConfiguration: SIPEngineConfiguration(
            platform: .macos, userAgent: "LTSPhone-macOS", userAgentVersion: version,
            registrationExpiry: 3600, usesCallKit: false))
        _ = ringtones
        startEngine()
        observeSleep()
        setUpNotifications()
        #if DEBUG
        if !Demo.isOn { enableLaunchAtLoginOnFirstRun() } // a demo run must not add itself as a login item
        #else
        enableLaunchAtLoginOnFirstRun()
        #endif
        checkTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.checkAccounts() } }
        }
        Task { await checkAccounts(force: true) }
    }

    // MARK: Sleep and wake

    private func observeSleep() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.engine.setRegistrationEnabled(false) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.engine.setRegistrationEnabled(true)
                self.engine.refreshRegistrations()
                Task { await self.checkAccounts(force: true) }
            }
        })
    }

    // MARK: Launch at login

    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                notice = "Could not change Open at Login: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }

    private func enableLaunchAtLoginOnFirstRun() {
        let key = "softphone.launchAtLoginSet"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        launchesAtLogin = true
    }

    // MARK: Enrollment from a link

    /// Opening an `ltsphone://enroll` link is the user's request to add that account; the result is a notification.
    func enroll(link: URL) async {
        let content = UNMutableNotificationContent()
        do {
            let account = try await enroll(link.absoluteString)
            content.title = "Account added"
            content.body = "\(account.label) is ready for calls on this Mac."
        } catch {
            content.title = "Could not add the account"
            content.body = error.localizedDescription
        }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Calls

    override func placeCall(_ number: String, from account: SoftphoneAccount) {
        super.placeCall(number, from: account)
        showPanel()
    }

    override func engine(_ engine: SIPEngine, didReceive call: PhoneCall) {
        showPanel()
        postIncomingNotification(for: call)
    }

    override func engine(_ engine: SIPEngine, didUpdate call: PhoneCall) {
        if call.state != .ringing { removeNotification(for: call) }
    }

    override func engine(_ engine: SIPEngine, didEnd call: PhoneCall, reason: CallEndReason) {
        removeNotification(for: call)
        if reason == .unanswered && call.isIncoming { postMissedNotification(for: call) }
        if case .failed(let message) = reason, !call.isIncoming { notice = "Call failed: \(message)" }
        if engine.calls.isEmpty { panel?.orderOut(nil) }
    }

    /// A small window above other apps, on every Space, holding the current call.
    func showPanel() {
        if panel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 460),
                                styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.title = "LTS Phone"
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.contentView = NSHostingView(rootView: CallPanelView(model: self))
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 360, y: screen.maxY - 20))
            }
            self.panel = panel
        }
        panel?.orderFrontRegardless()
    }

    // MARK: Notifications

    private enum Notify {
        static let incomingCategory = "incoming-call"
        static let answer = "answer"
        static let decline = "decline"
    }

    private func setUpNotifications() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let answer = UNNotificationAction(identifier: Notify.answer, title: "Answer", options: [.foreground])
        let decline = UNNotificationAction(identifier: Notify.decline, title: "Decline", options: [.destructive])
        center.setNotificationCategories([UNNotificationCategory(identifier: Notify.incomingCategory, actions: [answer, decline],
                                                                 intentIdentifiers: [])])
        #if DEBUG
        if !Demo.isOn { center.requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        #else
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #endif
        if !store.accounts.isEmpty { requestMessageNotifications() }
        Task { await refreshMessages() }
    }

    private var aboutWindow: NSWindow?

    func showAbout() {
        if aboutWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
            window.title = "About LTS Phone"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            aboutWindow = window
        }
        NSApp.activate()
        aboutWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Voicemail window

    private var voicemailWindow: NSWindow?

    /// Opened from a voicemail notification (the menu bar panel cannot be opened programmatically).
    override func showVoicemail() {
        if voicemailWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 520),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: VoicemailList(model: self, voicemail: voicemail)
                .frame(minWidth: 360, minHeight: 360))
            window.title = "Voicemail"
            window.isReleasedWhenClosed = false
            window.center()
            voicemailWindow = window
        }
        NSApp.activate()
        voicemailWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Messages window

    override func openConversation(_ key: ConversationKey) {
        showMessages(key)
    }

    #if DEBUG
    var messagesWindowForDemo: NSWindow? { messagesWindow }
    #endif

    /// Opens the Messages window, optionally at one conversation.
    func showMessages(_ key: ConversationKey? = nil) {
        if let key { requestedThread = key }
        if messagesWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Messages"
            window.isReleasedWhenClosed = false
            window.setFrameAutosaveName("LTSPhoneMessages")
            window.contentViewController = NSHostingController(rootView: MacMessagesView(model: self))
            if window.frame.origin == .zero { window.center() }
            messagesWindow = window
        }
        NSApp.activate()
        messagesWindow?.makeKeyAndOrderFront(nil)
    }

    private func postIncomingNotification(for call: PhoneCall) {
        let content = UNMutableNotificationContent()
        content.title = call.remoteTitle
        content.body = "Incoming call" + (call.accountLabel.map { " to \($0)" } ?? "")
        content.categoryIdentifier = Notify.incomingCategory
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: call.id.uuidString, content: content, trigger: nil))
    }

    private func postMissedNotification(for call: PhoneCall) {
        let content = UNMutableNotificationContent()
        content.title = "Missed call"
        content.body = call.remoteTitle + (call.accountLabel.map { " to \($0)" } ?? "")
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "missed-\(call.id)", content: content, trigger: nil))
    }

    private func removeNotification(for call: PhoneCall) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [call.id.uuidString])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let id = response.notification.request.identifier
        let userInfo = response.notification.request.content.userInfo
        MainActor.assumeIsolated {
            if MessagingService.conversation(fromNotification: userInfo) != nil {
                showMessages()
                openMessageNotification(userInfo)
            } else if let call = engine.calls.first(where: { $0.id.uuidString == id }) {
                switch action {
                case Notify.answer, UNNotificationDefaultActionIdentifier:
                    if action == Notify.answer { answer(call) }
                    showPanel()
                case Notify.decline: end(call)
                default: break
                }
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let userInfo = notification.request.content.userInfo
        let show = MainActor.assumeIsolated { messageNotificationArrived(userInfo) }
        completionHandler(show ? [.banner, .sound, .list] : [])
    }
}

struct CallPanelView: View {
    @ObservedObject var model: MacPhoneModel

    var body: some View {
        if let call = model.calls.first(where: { $0.state == .ringing }) ?? model.calls.first(where: { $0.state != .held }) ?? model.calls.first {
            CallView(model: model, call: call).frame(width: 340)
        } else {
            Text("No calls").foregroundStyle(.secondary).frame(width: 340, height: 120)
        }
    }
}

struct MacMessagesView: View {
    @ObservedObject var model: MacPhoneModel
    @State private var selection: ConversationKey?
    @State private var composing = false

    var body: some View {
        NavigationSplitView {
            InboxList(model: model, messaging: model.messaging, open: { selection = $0; composing = false }, selection: selection)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
                .toolbar {
                    ToolbarItem {
                        Button { composing = true; selection = nil } label: { Image(systemName: "square.and.pencil") }
                            .help("New message")
                            .disabled(model.store.accounts.isEmpty)
                    }
                    ToolbarItem {
                        Button { Task { await model.refreshMessages() } } label: { Image(systemName: "arrow.clockwise") }
                            .help("Refresh")
                    }
                }
        } detail: {
            if composing {
                NewMessageForm(model: model, messaging: model.messaging) { key in
                    composing = false
                    selection = key
                }
                .formStyle(.grouped)
                .frame(maxWidth: 420)
            } else if let selection {
                ThreadView(model: model, key: selection).id(selection)
            } else {
                ContentUnavailableView("Select a conversation", systemImage: "message")
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .onChange(of: model.requestedThread) { _, key in
            guard let key else { return }
            composing = false
            selection = key
            model.requestedThread = nil
        }
        .onAppear {
            if let key = model.requestedThread { selection = key; model.requestedThread = nil }
            Task { await model.refreshMessages() }
        }
    }
}
