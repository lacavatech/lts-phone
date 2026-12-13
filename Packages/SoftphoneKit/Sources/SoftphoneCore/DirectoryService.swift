import Foundation

/// Each account's directory from its PBX (R11), and lamps for one account while its directory is on screen.
@MainActor
public final class DirectoryService: ObservableObject {
    @Published public private(set) var directories: [String: APIClient.Directory] = [:]
    @Published public private(set) var unreachable: Set<String> = []
    /// Lamps for the account being watched; empty when not watching or the PBX could not tell.
    @Published public private(set) var presence: [String: APIClient.Presence] = [:]
    @Published public internal(set) var presenceAccountID: String?

    /// Seconds between lamp updates. The server caches FreeSWITCH's state for 2 s.
    public static let presenceInterval: TimeInterval = 4

    let accounts: AccountService
    private var api: APIClient { accounts.api }

    public init(accounts: AccountService) {
        self.accounts = accounts
    }

    public func refresh(accountID: String) async {
        guard let (server, token) = credentials(accountID) else { return }
        do {
            directories[accountID] = try await api.directory(server: server, token: token)
            unreachable.remove(accountID)
        } catch {
            unreachable.insert(accountID)
            if case APIClient.APIError.unauthorized = error { await accounts.checkAccounts() }
        }
    }

    /// Poll one account's lamps until the calling task is cancelled (the directory left the screen).
    public func watchPresence(accountID: String, interval: TimeInterval = presenceInterval) async {
        presenceAccountID = accountID
        presence = [:]
        defer {
            if presenceAccountID == accountID {
                presenceAccountID = nil
                presence = [:]
            }
        }
        while !Task.isCancelled {
            await updatePresence(accountID: accountID)
            try? await Task.sleep(for: .seconds(interval))
        }
    }

    func updatePresence(accountID: String) async {
        guard let (server, token) = credentials(accountID) else { return }
        do {
            let states = try await api.presence(server: server, token: token)
            if presenceAccountID == accountID { presence = states ?? [:] }
        } catch {
            if presenceAccountID == accountID { presence = [:] }
        }
    }

    private func credentials(_ accountID: String) -> (URL, String)? {
        guard let account = accounts.store.account(id: accountID),
              let token = accounts.secrets.secrets(for: accountID)?.accountToken else { return nil }
        return (account.server, token)
    }
}
