import SwiftUI
import SoftphoneCore

/// Do not disturb and call forwarding for one account (R10). These live on the PBX, so they apply to every
/// phone on the extension, desk phones included.
struct CallSettingsView: View {
    @ObservedObject var model: PhoneModel
    @ObservedObject var service: CallSettingsService
    let account: SoftphoneAccount

    @State private var working = false
    @State private var failure: String?
    @State private var editing: APIClient.ForwardType?
    /// Turn the rule on once a number is saved (the user flipped its switch with no number set).
    @State private var enableAfterEdit = false
    @State private var number = ""

    var body: some View {
        Form {
            if let settings = service.settings[account.id] {
                Section {
                    Toggle(isOn: Binding(get: { settings.do_not_disturb.enabled },
                                         set: { on in run { try await service.setDoNotDisturb(on, accountID: account.id) } })) {
                        Label("Do Not Disturb", systemImage: "moon.fill")
                    }
                    .disabled(!settings.do_not_disturb.allowed || working)
                } footer: {
                    Text(settings.do_not_disturb.allowed
                         ? "Calls to \(account.extension) go to voicemail on every phone on this extension, desk phones included."
                         : "Your PBX account can't change Do Not Disturb. Ask your administrator.")
                }

                Section {
                    ForEach(APIClient.ForwardType.allCases) { type in
                        forwardRow(type, settings.forward(type))
                    }
                } header: {
                    Text("Call Forwarding")
                } footer: {
                    Text(settings.do_not_disturb.enabled
                         ? "Do Not Disturb is on: calls go to voicemail before any forwarding."
                         : "Forwarding is set on the PBX, so it works even when this app is closed.")
                }
            } else if service.unreachable.contains(account.id) {
                ContentUnavailableView("Can't reach the PBX", systemImage: "wifi.exclamationmark",
                                       description: Text("Check your connection and try again."))
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .task { await service.refresh(accountID: account.id) }
        .refreshable { await service.refresh(accountID: account.id) }
        .alert(editing.map { "\($0.title)" } ?? "", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Extension or phone number", text: $number)
                #if os(iOS)
                .keyboardType(.phonePad)
                #endif
            Button("Save") { saveNumber() }
            Button("Cancel", role: .cancel) { enableAfterEdit = false }
        } message: {
            Text("Calls are sent to this number.")
        }
        .alert("Couldn't change the setting", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func forwardRow(_ type: APIClient.ForwardType, _ forward: APIClient.CallSettings.Forward) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(type.title)
                HStack(spacing: 6) {
                    Text(forward.destination ?? "No number set").foregroundStyle(.secondary)
                    if forward.allowed {
                        Button(forward.destination == nil ? "Set" : "Change") { edit(type, enable: false) }
                            .buttonStyle(.borderless)
                            .disabled(working)
                    }
                }
                .font(.caption)
            }
            Spacer()
            Toggle(type.title, isOn: Binding(get: { forward.enabled }, set: { on in
                if on && forward.destination == nil {
                    edit(type, enable: true)
                } else {
                    run { try await service.setForwarding(type, enabled: on, destination: nil, accountID: account.id) }
                }
            }))
            .labelsHidden()
            .disabled(!forward.allowed || working)
        }
    }

    private func edit(_ type: APIClient.ForwardType, enable: Bool) {
        number = service.settings[account.id]?.forward(type).destination ?? ""
        enableAfterEdit = enable
        editing = type
    }

    private func saveNumber() {
        guard let type = editing, let current = service.settings[account.id]?.forward(type) else { return }
        let enabled = enableAfterEdit || current.enabled
        enableAfterEdit = false
        run { try await service.setForwarding(type, enabled: enabled, destination: number, accountID: account.id) }
    }

    private func run(_ change: @escaping () async throws -> Void) {
        working = true
        Task {
            defer { working = false }
            do { try await change() } catch { failure = error.localizedDescription }
        }
    }
}

/// The one-line state under an account: DND, or where calls are forwarded.
struct CallSettingsSummary: View {
    let settings: APIClient.CallSettings?

    var body: some View {
        if let settings {
            if settings.do_not_disturb.enabled {
                Label("Do Not Disturb", systemImage: "moon.fill").foregroundStyle(.purple)
            } else if let to = settings.forwardingAllTo {
                Label("Forwarding to \(to)", systemImage: "arrowshape.turn.up.right.fill").foregroundStyle(.orange)
            }
        }
    }
}
