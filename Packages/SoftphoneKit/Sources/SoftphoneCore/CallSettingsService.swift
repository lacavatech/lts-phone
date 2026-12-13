import Foundation

/// Do not disturb and forwarding for each account (R10), as the PBX has them. Changes go to the PBX and
/// the list shows what it answered; DND flips at once and flips back if the PBX refuses.
@MainActor
public final class CallSettingsService: ObservableObject {
    public typealias Settings = APIClient.CallSettings

    @Published public private(set) var settings: [String: Settings] = [:]
    @Published public private(set) var unreachable: Set<String> = []

    let accounts: AccountService
    private var api: APIClient { accounts.api }

    public init(accounts: AccountService) {
        self.accounts = accounts
    }

    public func refresh() async {
        for account in accounts.store.accounts { await refresh(accountID: account.id) }
        settings = settings.filter { id, _ in accounts.store.account(id: id) != nil }
    }

    public func refresh(accountID: String) async {
        guard let (server, token) = credentials(accountID) else { return }
        do {
            settings[accountID] = try await api.callSettings(server: server, token: token)
            unreachable.remove(accountID)
        } catch {
            unreachable.insert(accountID)
            if case APIClient.APIError.unauthorized = error { await accounts.checkAccounts() }
        }
    }

    public func doNotDisturb(accountID: String) -> Bool {
        settings[accountID]?.do_not_disturb.enabled ?? false
    }

    public func setDoNotDisturb(_ enabled: Bool, accountID: String) async throws {
        guard let (server, token) = credentials(accountID) else { return }
        let before = settings[accountID]
        settings[accountID]?.do_not_disturb.enabled = enabled
        do {
            settings[accountID] = try await api.setDoNotDisturb(server: server, token: token, enabled)
        } catch {
            settings[accountID] = before
            throw error
        }
    }

    /// Turn a forwarding rule on or off. A destination is checked and cleaned up first; nil keeps the saved one.
    public func setForwarding(_ type: APIClient.ForwardType, enabled: Bool, destination: String?,
                              accountID: String) async throws {
        guard let (server, token) = credentials(accountID) else { return }
        var cleaned: String?
        if let destination, !destination.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let number = APIClient.dialableDestination(destination) else {
                throw APIClient.APIError.server(status: 422, message: "Enter an extension or phone number.")
            }
            cleaned = number
        }
        settings[accountID] = try await api.setForwarding(server: server, token: token, type, enabled: enabled,
                                                           destination: cleaned ?? settings[accountID]?.forward(type).destination)
    }

    private func credentials(_ accountID: String) -> (URL, String)? {
        guard let account = accounts.store.account(id: accountID),
              let token = accounts.secrets.secrets(for: accountID)?.accountToken else { return nil }
        return (account.server, token)
    }
}
