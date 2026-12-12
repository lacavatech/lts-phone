import Foundation
import Combine

/// The enrolled accounts on this device and the account last used for an outgoing call.
/// Non-secret fields only; persisted in UserDefaults.
@MainActor
public final class AccountStore: ObservableObject {
    @Published public private(set) var accounts: [SoftphoneAccount] = []
    @Published public var lastUsedAccountID: String? { didSet { defaults.set(lastUsedAccountID, forKey: Keys.lastUsed) } }

    private let defaults: UserDefaults
    private enum Keys { static let accounts = "softphone.accounts.v1"; static let lastUsed = "softphone.lastUsedAccount" }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.accounts),
           let saved = try? JSONDecoder().decode([SoftphoneAccount].self, from: data) {
            accounts = saved
        }
        lastUsedAccountID = defaults.string(forKey: Keys.lastUsed)
    }

    public func account(id: String) -> SoftphoneAccount? { accounts.first { $0.id == id } }

    /// The account that owns a SIP address-of-record (`ext@domain`), as FreeSWITCH puts it in the To header.
    public func account(aor: String) -> SoftphoneAccount? {
        let aor = aor.lowercased()
        return accounts.first { $0.aor == aor }
    }

    /// Default for an outgoing call: last used, else the first.
    public var defaultOutgoingAccount: SoftphoneAccount? {
        lastUsedAccountID.flatMap(account(id:)) ?? accounts.first
    }

    public func add(_ account: SoftphoneAccount) {
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        save()
    }

    public func update(_ account: SoftphoneAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        save()
    }

    public func remove(id: String) {
        accounts.removeAll { $0.id == id }
        if lastUsedAccountID == id { lastUsedAccountID = nil }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accounts) { defaults.set(data, forKey: Keys.accounts) }
    }
}
