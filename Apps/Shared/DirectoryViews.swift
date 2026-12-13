import SwiftUI
import SoftphoneCore
import SoftphoneKit

/// R11: the account's domain (extensions with lamps), its PBX phonebooks, and the device's own contacts.
/// Lamps update only while this is on screen.
struct DirectoryView: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var directory: DirectoryService
    @ObservedObject var contacts: DeviceContacts
    @State private var accountID: String?
    @State private var search = ""
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            if model.store.accounts.count > 1 {
                AccountPicker(model: model, selection: $accountID)
            }
            if let account {
                pbxSections(account)
                deviceSection(account)
            } else {
                ContentUnavailableView("No accounts", systemImage: "person.crop.circle.badge.plus",
                                       description: Text("Add an account with the code from your administrator."))
            }
        }
        .searchable(text: $search, prompt: "Name or number")
        .refreshable { await reload() }
        .task(id: accountID) { await reload() }
        // Lamps: only while the app is in front and this list is showing; cancelled otherwise.
        .task(id: "\(accountID ?? "")|\(scenePhase == .active)") {
            guard scenePhase == .active, let accountID else { return }
            await directory.watchPresence(accountID: accountID)
        }
        .onAppear { if accountID == nil { accountID = model.store.defaultOutgoingAccount?.id ?? model.store.accounts.first?.id } }
        .onChange(of: model.store.accounts) { _, accounts in
            if accountID.flatMap(model.store.account(id:)) == nil { accountID = model.store.defaultOutgoingAccount?.id ?? accounts.first?.id }
        }
    }

    private var account: SoftphoneAccount? { accountID.flatMap(model.store.account(id:)) }

    private func reload() async {
        if let accountID { await directory.refresh(accountID: accountID) }
        await contacts.load()
    }

    private func matches(_ fields: String...) -> Bool {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        let digits = query.filter(\.isNumber)
        return fields.contains { field in
            field.localizedCaseInsensitiveContains(query) || (!digits.isEmpty && field.filter(\.isNumber).contains(digits))
        }
    }

    @ViewBuilder
    private func pbxSections(_ account: SoftphoneAccount) -> some View {
        if let book = directory.directories[account.id] {
            let extensions = book.extensions.filter { matches($0.name, $0.extension_) }
            if !extensions.isEmpty {
                Section("Extensions") {
                    ForEach(extensions) { ext in
                        let lamp = directory.presenceAccountID == account.id ? directory.presence[ext.extension_] : nil
                        DirectoryRow(name: ext.me ? "\(ext.name) (you)" : ext.name, detail: ext.extension_,
                                     lamp: lamp, showsLamp: true, number: ext.me ? nil : ext.extension_) { call($0, account) }
                    }
                }
            }
            let phonebook = book.contacts.filter { matches($0.name, $0.number) }
            if !phonebook.isEmpty {
                let books = Set(book.contacts.map(\.phonebook)).count
                Section("Phonebook") {
                    ForEach(phonebook) { contact in
                        DirectoryRow(name: contact.name, detail: books > 1 ? "\(PhoneFormat.display(contact.number)) · \(contact.phonebook)" : PhoneFormat.display(contact.number),
                                     lamp: nil, showsLamp: false, number: contact.number, call: { call($0, account) },
                                     message: messageAction(contact.number, account))
                    }
                }
            }
        } else if directory.unreachable.contains(account.id) {
            Section { Label("Can't reach the PBX. Pull to try again.", systemImage: "wifi.exclamationmark").foregroundStyle(.secondary) }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity) }
        }
    }

    @ViewBuilder
    private func deviceSection(_ account: SoftphoneAccount) -> some View {
        Section {
            if contacts.canRead {
                ForEach(contacts.entries.filter { matches($0.name, $0.number) }) { entry in
                    DirectoryRow(name: entry.name, detail: entry.label.isEmpty ? PhoneFormat.display(entry.number) : "\(entry.label) · \(PhoneFormat.display(entry.number))",
                                 lamp: nil, showsLamp: false, number: entry.number, call: { call($0, account) },
                                 message: messageAction(entry.number, account))
                }
            } else if contacts.undecided {
                Button { Task { await contacts.requestAccess() } } label: {
                    Label("Show My Contacts", systemImage: "person.crop.circle")
                }
            } else {
                Text("To show your contacts here, allow LTS Phone in Settings → Privacy & Security → Contacts.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("My Contacts")
        } footer: {
            if contacts.canRead { Text("From this device. They are not sent to the PBX.") }
        }
    }

    /// Any phone number can be texted; which account and number it goes from is worked out on tap.
    private func messageAction(_ number: String, _ account: SoftphoneAccount) -> (() -> Void)? {
        guard PhoneFormat.e164(number) != nil else { return nil }
        return { Task { await model.message(number, preferring: account.id) } }
    }

    private func call(_ number: String, _ account: SoftphoneAccount) {
        guard let dialable = SIPEngine.dialableNumber(number) else { return }
        model.placeCall(dialable, from: account)
    }
}

struct DirectoryRow: View {
    let name: String
    let detail: String
    let lamp: APIClient.Presence?
    let showsLamp: Bool
    /// What a tap calls; nil for rows that can't be called (your own extension).
    let number: String?
    let call: (String) -> Void
    /// Opens a text conversation with this row's number; nil when it can't be texted.
    var message: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Button { if let number { call(number) } } label: {
                HStack(spacing: 12) {
                    if showsLamp { LampView(presence: lamp) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).foregroundStyle(.primary).lineLimit(1)
                        HStack(spacing: 6) {
                            Text(detail)
                            if let text = lamp?.text { Text("· \(text)") }
                        }
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(number == nil || SIPEngine.dialableNumber(number ?? "") == nil)
            .accessibilityHint(number == nil ? "" : "Calls \(name)")

            if let message {
                Button(action: message) { Image(systemName: "message.fill").foregroundStyle(Color.accentColor) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Send a message to \(name)")
            }
            if number != nil {
                Button { if let number { call(number) } } label: { Image(systemName: "phone.fill").foregroundStyle(.green) }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Call \(name)")
            }
        }
        .contextMenu {
            if let number {
                Button { call(number) } label: { Label("Call", systemImage: "phone") }
                if let message { Button(action: message) { Label("Send Message", systemImage: "message") } }
                Button { copy(number) } label: { Label("Copy Number", systemImage: "doc.on.doc") }
            }
        }
    }

    private func copy(_ number: String) {
        #if os(iOS)
        UIPasteboard.general.string = number
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(number, forType: .string)
        #endif
    }
}

/// A BLF lamp: green idle, red busy, orange ringing, purple DND, grey offline; hollow when unknown.
struct LampView: View {
    let presence: APIClient.Presence?

    var body: some View {
        Group {
            if let presence {
                Circle().fill(color(presence))
            } else {
                Circle().strokeBorder(.secondary.opacity(0.5), lineWidth: 1)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityLabel(presence?.text ?? "Status unknown")
    }

    private func color(_ presence: APIClient.Presence) -> Color {
        switch presence {
        case .idle: .green
        case .ringing: .orange
        case .busy: .red
        case .dnd: .purple
        case .offline: .gray
        }
    }
}

extension APIClient.Presence {
    var text: String? {
        switch self {
        case .idle: nil
        case .ringing: "Ringing"
        case .busy: "On a call"
        case .dnd: "Do Not Disturb"
        case .offline: "Offline"
        }
    }
}
