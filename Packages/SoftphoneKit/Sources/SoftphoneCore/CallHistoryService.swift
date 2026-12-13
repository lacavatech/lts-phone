import Foundation

/// One call record with the account it belongs to.
public struct CallHistoryEntry: Identifiable, Equatable, Sendable {
    public let accountID: String
    public let accountLabel: String
    public let call: APIClient.CallRecord
    public var id: String { accountID + "/" + call.id }
}

/// Recent calls across every account (R9), from the PBX's records. Each account asks its own server; the
/// device merges the lists newest first and counts missed calls the user has not seen yet.
@MainActor
public final class CallHistoryService: ObservableObject {
    @Published public private(set) var entries: [CallHistoryEntry] = []
    @Published public private(set) var unreachable: Set<String> = []
    @Published public private(set) var refreshing = false
    /// Also list calls to the ring groups and queues the accounts belong to.
    @Published public var includeGroups: Bool {
        didSet { defaults.set(includeGroups, forKey: Self.groupsKey); Task { await refresh() } }
    }
    /// Missed calls newer than the last time the list was looked at.
    @Published public private(set) var unseenMissed = 0

    let accounts: AccountService
    private let defaults: UserDefaults
    private var api: APIClient { accounts.api }
    private static let groupsKey = "callHistory.includeGroups"
    private static let seenKey = "callHistory.seenUntil"

    public init(accounts: AccountService, defaults: UserDefaults = .standard) {
        self.accounts = accounts
        self.defaults = defaults
        includeGroups = defaults.bool(forKey: Self.groupsKey)
        // A fresh install starts with nothing unseen rather than 90 days of missed calls.
        if defaults.object(forKey: Self.seenKey) == nil { defaults.set(Date().timeIntervalSince1970, forKey: Self.seenKey) }
    }

    public func refresh() async {
        refreshing = true
        defer { refreshing = false }
        var merged: [CallHistoryEntry] = []
        var failed: Set<String> = []
        for account in accounts.store.accounts {
            guard let token = accounts.secrets.secrets(for: account.id)?.accountToken else { continue }
            do {
                let page = try await api.calls(server: account.server, token: token, groups: includeGroups)
                merged += page.calls.map { CallHistoryEntry(accountID: account.id, accountLabel: account.label, call: $0) }
            } catch {
                failed.insert(account.id)
                merged += entries.filter { $0.accountID == account.id }
                if case APIClient.APIError.unauthorized = error { await accounts.checkAccounts() }
            }
        }
        entries = merged.sorted { $0.call.started_at > $1.call.started_at }
        unreachable = failed
        countUnseen()
    }

    /// The user is looking at the list: missed calls so far count as seen.
    public func markSeen() {
        defaults.set(Date().timeIntervalSince1970, forKey: Self.seenKey)
        countUnseen()
    }

    private func countUnseen() {
        let seen = Date(timeIntervalSince1970: defaults.double(forKey: Self.seenKey))
        unseenMissed = entries.filter { $0.call.isMissed && $0.call.started_at > seen }.count
    }
}
