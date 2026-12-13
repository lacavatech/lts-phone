import SwiftUI
import SoftphoneCore
import SoftphoneKit

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: MacPhoneModel!

    /// Quit from the menu: unregister, so the gateway stops sending calls here at once.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Self.model?.engine.shutdown() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            _ = Self.shared
            #if DEBUG
            if let folder = DemoCapture.folder { Task { await DemoCapture.run(model: Self.shared, to: folder) } }
            #endif
        }
    }

    /// Link form of an enrollment code: ltsphone://enroll?url=…&token=…
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            guard let url = urls.first(where: { $0.scheme == EnrollmentCode.urlScheme }) else { return }
            Task { await Self.shared.enroll(link: url) }
        }
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { Self.shared.didRegisterForMessageNotifications(token: deviceToken) }
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    @MainActor static var shared: MacPhoneModel {
        if model == nil { model = MacPhoneModel() }
        return model
    }
}

@main
struct MacSoftphoneApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: MacAppDelegate.shared)
        } label: {
            MenuBarIcon(model: MacAppDelegate.shared)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuBarIcon: View {
    @ObservedObject var model: MacPhoneModel
    var body: some View {
        let accounts = model.store.accounts
        let allReady = !accounts.isEmpty && accounts.allSatisfy { model.status(of: $0) == .registered }
        let symbol = model.calls.isEmpty ? (allReady ? "phone.fill" : "phone.badge.waveform") : "phone.connection.fill"
        let unread = model.totalBadge
        // The menu bar draws a single image, so the unread count is drawn into it.
        Image(nsImage: Self.render(symbol: symbol, count: unread))
            .accessibilityLabel((allReady ? "LTS Phone, ready" : "LTS Phone, not connected")
                                + (unread > 0 ? ", \(unread) unread" : ""))
    }

    @MainActor static func render(symbol: String, count: Int) -> NSImage {
        let content = HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
            if count > 0 { Text(count > 99 ? "99+" : "\(count)").font(.system(size: 12, weight: .semibold)).monospacedDigit() }
        }
        .foregroundStyle(.black)
        .padding(.vertical, 1)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true // follows the menu bar's light or dark appearance
        return image
    }
}

struct MenuContent: View {
    @ObservedObject var model: MacPhoneModel
    @State private var page: Page

    init(model: MacPhoneModel, page: Page = .dialer) {
        self.model = model
        _page = State(initialValue: page)
    }
    @State private var code = ""
    @State private var settingsAccount: SoftphoneAccount?

    enum Page { case dialer, recents, contacts, messages, voicemail, accounts, add, callSettings, settings }

    var body: some View {
        content
            // Opening the menu is the Mac's "foreground": ask the server about revoked accounts (rate-limited).
            .onAppear { Task { await model.checkAccounts() } }
    }

    private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TabButton(title: "Keypad", icon: "circle.grid.3x3.fill", page: .dialer, selection: $page)
                TabButton(title: "Recents", icon: "clock.fill", page: .recents, selection: $page, badge: model.history.unseenMissed)
                TabButton(title: "Contacts", icon: "person.crop.circle.fill", page: .contacts, selection: $page)
                TabButton(title: "Messages", icon: "message.fill", page: .messages, selection: $page, badge: model.messaging.totalUnread)
                TabButton(title: "Voicemail", icon: "recordingtape", page: .voicemail, selection: $page, badge: model.voicemail.totalUnheard)
                TabButton(title: "Accounts", icon: "person.2.fill", page: .accounts, selection: $page)
            }
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .opacity(page == .add || page == .callSettings ? 0 : 1)

            if let notice = model.notice {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(notice).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { model.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
                .padding([.horizontal, .top])
            }

            Group {
                switch page {
                case .dialer:
                    if model.calls.isEmpty {
                        DialerView(model: model)
                    } else {
                        Button("Show Call") { model.showPanel() }.padding(40)
                    }
                case .messages:
                    VStack(spacing: 0) {
                        InboxList(model: model, messaging: model.messaging) { model.showMessages($0) }
                            .frame(height: 300)
                        Button("Open Messages") { model.showMessages() }.padding(8)
                    }
                    .task { await model.refreshMessages() }
                case .recents:
                    RecentsList(model: model, history: model.history).frame(height: 340)
                case .contacts:
                    DirectoryView(model: model, directory: model.directory, contacts: model.deviceContacts).frame(height: 400)
                case .voicemail:
                    VoicemailList(model: model, voicemail: model.voicemail).frame(height: 340)
                case .accounts:
                    AccountsView(model: model, addAccount: { code = ""; page = .add },
                                 openSettings: { settingsAccount = $0; page = .callSettings }).frame(height: 300)
                case .callSettings:
                    if let account = settingsAccount {
                        VStack(alignment: .leading, spacing: 0) {
                            Button { page = .accounts } label: { Label("Accounts", systemImage: "chevron.left") }
                                .buttonStyle(.borderless).padding([.horizontal, .top])
                            Text(account.label).font(.headline).padding(.horizontal)
                            CallSettingsView(model: model, service: model.callSettings, account: account)
                        }
                        .frame(height: 400)
                    }
                case .settings:
                    MacSettingsView(model: model, ringtones: model.ringtones).frame(height: 300)
                case .add:
                    AddAccountForm(model: model, onDone: { page = .accounts }, code: code).padding()
                }
            }
            .frame(width: 420)

            Divider()
            HStack {
                Button { page = .settings } label: { Label("Settings", systemImage: "gearshape") }
                Spacer()
                Button("About") { model.showAbout() }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .padding(10)
            .font(.callout)
        }
    }
}

/// One icon tab in the menu bar panel, like the iPhone's tab bar: icon, small title, red count badge.
private struct TabButton: View {
    let title: String
    let icon: String
    let page: MenuContent.Page
    @Binding var selection: MenuContent.Page
    var badge = 0

    var body: some View {
        Button { selection = page } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17))
                    .frame(height: 22)
                    .overlay(alignment: .topTrailing) {
                        if badge > 0 {
                            Text(badge > 99 ? "99+" : "\(badge)")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                                .background(Capsule().fill(.red))
                                .offset(x: 10, y: -6)
                        }
                    }
                Text(title).font(.system(size: 10))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .foregroundStyle(selection == page ? Color.accentColor : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(badge > 0 ? "\(title) (\(badge))" : title)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) new" : title)
        .accessibilityAddTraits(selection == page ? .isSelected : [])
    }
}
