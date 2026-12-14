import SwiftUI
import UserNotifications
import SoftphoneCore
import SoftphoneKit

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// Created at launch, before any scene, so a VoIP push that launched the app finds PushKit ready.
    @MainActor static var model: IOSPhoneModel!

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        MainActor.assumeIsolated {
            Self.model = IOSPhoneModel()
            UNUserNotificationCenter.current().delegate = self
            // Message notifications: register each launch (the token can change); ask only once there is an account.
            if !Self.model.store.accounts.isEmpty { Self.model.requestMessageNotifications() }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { Self.model?.didRegisterForMessageNotifications(token: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let userInfo = notification.request.content.userInfo
        let show = MainActor.assumeIsolated { Self.model?.messageNotificationArrived(userInfo) ?? true }
        completionHandler(show ? [.banner, .sound, .list] : [])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        MainActor.assumeIsolated { Self.model?.openMessageNotification(userInfo) }
        completionHandler()
    }
}

@main
struct SoftphoneApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView(model: AppDelegate.model)
                .onOpenURL { url in
                    guard url.scheme == EnrollmentCode.urlScheme else { return }
                    RootView.pendingLink = url.absoluteString
                    NotificationCenter.default.post(name: .enrollmentLink, object: nil)
                }
        }
        .onChange(of: scenePhase) { _, phase in
            guard let model = AppDelegate.model else { return }
            switch phase {
            case .active:
                model.engine.enterForeground()
                Task {
                    await model.checkAccounts()
                    await model.refreshMessages()
                }
            case .background:
                model.engine.enterBackground()
            default: break
            }
        }
    }
}

extension Notification.Name {
    static let enrollmentLink = Notification.Name("LTSPhoneEnrollmentLink")
}

struct RootView: View {
    @MainActor static var pendingLink: String?
    @ObservedObject var model: IOSPhoneModel
    @State private var tab = 0
    @State private var addingAccount = false
    @State private var linkCode: String?
    @State private var messagePath: [ConversationKey] = []
    /// iPad (regular width): the conversation shown beside the inbox.
    @State private var selectedThread: ConversationKey?
    @State private var messageColumns: NavigationSplitViewVisibility = .all
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var composing = false
    /// iPad Messages: Accounts shown beside the inbox instead of a conversation.
    @State private var showingAccounts = false

    /// Shows a conversation: beside the inbox on iPad, pushed on iPhone.
    private func open(_ key: ConversationKey) {
        if sizeClass == .regular { selectedThread = key } else { messagePath = [key] }
    }

    private var newMessageButton: some View {
        Button { composing = true } label: { Image(systemName: "square.and.pencil") }
            .accessibilityLabel("New message")
            .disabled(model.store.accounts.isEmpty)
    }

    /// The Accounts icon, top left on every tab: pushes Accounts onto that tab.
    private var accountsLink: some View {
        NavigationLink {
            AccountsScreen(model: model) { addingAccount = true }
        } label: { Image(systemName: "person.2.circle") }
        .accessibilityLabel("Accounts")
    }

    private func withAccounts(_ content: some View) -> some View {
        content.toolbar { ToolbarItem(placement: .topBarLeading) { accountsLink } }
    }

    @ViewBuilder private var messagesTab: some View {
        if sizeClass == .regular {
            NavigationSplitView(columnVisibility: $messageColumns) {
                InboxList(model: model, messaging: model.messaging) { selectedThread = $0 }
                    .navigationTitle("Messages")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { selectedThread = nil; showingAccounts = true } label: { Image(systemName: "person.2.circle") }
                                .accessibilityLabel("Accounts")
                        }
                        ToolbarItem(placement: .primaryAction) { newMessageButton }
                    }
            } detail: {
                if showingAccounts {
                    NavigationStack { AccountsScreen(model: model) { addingAccount = true } }
                } else if let key = selectedThread {
                    NavigationStack {
                        ThreadView(model: model, key: key)
                            .id(key)
                            .navigationBarTitleDisplayMode(.inline)
                    }
                } else {
                    ContentUnavailableView("No Conversation Selected", systemImage: "message",
                                           description: Text("Choose a conversation, or start a new one."))
                }
            }
            .navigationSplitViewStyle(.balanced) // keep the inbox beside the conversation, in portrait too
            .onChange(of: selectedThread) { _, key in if key != nil { showingAccounts = false } }
        } else {
            NavigationStack(path: $messagePath) {
                InboxList(model: model, messaging: model.messaging) { messagePath = [$0] }
                    .navigationTitle("Messages")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { accountsLink }
                        ToolbarItem(placement: .primaryAction) { newMessageButton }
                    }
                    .navigationDestination(for: ConversationKey.self) { key in
                        ThreadView(model: model, key: key)
                            .id(key)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(.hidden, for: .tabBar)
                    }
            }
        }
    }

    var body: some View {
        ZStack {
            TabView(selection: $tab) {
                NavigationStack {
                    withAccounts(DialerView(model: model).navigationTitle("Keypad"))
                }
                .tabItem { Label("Keypad", systemImage: "circle.grid.3x3.fill") }.tag(0)
                NavigationStack { withAccounts(RecentsList(model: model, history: model.history).navigationTitle("Recents")) }
                    .tabItem { Label("Recents", systemImage: "clock.fill") }
                    .badge(model.history.unseenMissed)
                    .tag(4)
                messagesTab
                .tabItem { Label("Messages", systemImage: "message.fill") }
                .badge(model.messaging.totalUnread)
                .tag(2)
                NavigationStack {
                    withAccounts(VoicemailList(model: model, voicemail: model.voicemail).navigationTitle("Voicemail"))
                }
                .tabItem { Label("Voicemail", systemImage: "recordingtape") }
                .badge(model.voicemail.totalUnheard)
                .tag(3)
                NavigationStack {
                    withAccounts(DirectoryView(model: model, directory: model.directory, contacts: model.deviceContacts)
                        .navigationTitle("Contacts"))
                }
                .tabItem { Label("Contacts", systemImage: "person.crop.circle.fill") }.tag(5)
            }
            if let call = model.calls.first(where: { $0.state == .active || $0.state == .dialing || $0.state == .remoteRinging })
                ?? model.calls.first {
                CallView(model: model, call: call)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
                    .transition(.move(edge: .bottom))
            }
        }
        .sheet(isPresented: $addingAccount) {
            AddAccountSheet(model: model, initialCode: linkCode) { addingAccount = false; linkCode = nil }
        }
        .alert(model.notice ?? "", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .sheet(isPresented: $composing) {
            NavigationStack {
                NewMessageForm(model: model, messaging: model.messaging) { key in
                    composing = false
                    open(key)
                }
                .navigationTitle("New Message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { composing = false } } }
            }
        }
        .onChange(of: model.requestedVoicemail) { _, id in
            if id != nil { tab = 3 }
        }
        .onChange(of: model.requestedThread) { _, key in
            guard let key else { return }
            tab = 2
            open(key)
            model.requestedThread = nil
        }
        .onChange(of: sizeClass) { _, size in
            // Folding or unfolding (or resizing on iPad) keeps the open conversation open.
            if size == .regular, let key = messagePath.last {
                selectedThread = key
                messagePath = []
            } else if size != .regular, let key = selectedThread {
                messagePath = [key]
            }
        }
        .task { await model.refreshMessages() }
        #if DEBUG
        .onAppear {
            switch Demo.screen {
            case "recents": tab = 4
            case "messages": tab = 2
            case "thread": tab = 2; open(Demo.threadKey)
            case "voicemail": tab = 3
            case "contacts": tab = 5
            default: tab = 0
            }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .enrollmentLink)) { _ in openPendingLink() }
        .onAppear(perform: openPendingLink)
    }

    private func openPendingLink() {
        guard let link = Self.pendingLink else { return }
        Self.pendingLink = nil
        linkCode = link
        tab = 0
        addingAccount = true
    }
}

struct AddAccountSheet: View {
    @ObservedObject var model: IOSPhoneModel
    let initialCode: String?
    let onDone: () -> Void
    @State private var scanning = true
    @State private var scanError: String?
    @State private var working = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if scanning && initialCode == nil {
                    QRScannerView { code in Task { await redeem(code) } }
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay { if working { ProgressView().controlSize(.large) } }
                        .frame(maxHeight: 360)
                    Text("Scan the QR code from your administrator.").foregroundStyle(.secondary)
                    if let scanError { Text(scanError).foregroundStyle(.red).multilineTextAlignment(.center) }
                    Button("Enter a code instead") { scanning = false }
                } else {
                    AddAccountForm(model: model, onDone: onDone, code: initialCode ?? "")
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Add Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onDone) } }
        }
    }

    private func redeem(_ code: String) async {
        working = true
        defer { working = false }
        do {
            _ = try await model.enroll(code)
            onDone()
        } catch {
            scanError = error.localizedDescription
            // Let the scanner try again with a fresh view.
            scanning = false
            scanning = true
        }
    }
}

/// Accounts, with each one's call settings, reached from the Keypad.
struct AccountsScreen: View {
    @ObservedObject var model: IOSPhoneModel
    let addAccount: () -> Void
    @State private var settingsAccount: SoftphoneAccount?

    var body: some View {
        AccountsView(model: model, addAccount: addAccount, openSettings: { settingsAccount = $0 })
            .navigationTitle("Accounts")
            .navigationDestination(item: $settingsAccount) { account in
                CallSettingsView(model: model, service: model.callSettings, account: account)
                    .navigationTitle(account.label)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { AboutView().navigationTitle("About") } label: { Image(systemName: "info.circle") }
                        .accessibilityLabel("About LTS Phone")
                }
            }
    }
}
