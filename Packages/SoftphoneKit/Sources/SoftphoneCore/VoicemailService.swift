import Foundation

/// One voicemail with the account whose mailbox it is in.
public struct VoicemailEntry: Identifiable, Equatable, Sendable {
    public let accountID: String
    public let accountLabel: String
    public var message: APIClient.Voicemail
    public var id: String { accountID + "/" + message.id }
}

/// Voicemail across every account on this device (R8). Each account asks its own server with its own
/// token; the server returns only that extension's mailbox. The device merges the lists, newest first.
@MainActor
public final class VoicemailService: ObservableObject {
    @Published public private(set) var entries: [VoicemailEntry] = []
    /// Accounts whose mailbox could not be loaded on the last refresh.
    @Published public private(set) var unreachable: Set<String> = []
    @Published public private(set) var refreshing = false

    public var totalUnheard: Int { entries.filter { !$0.message.heard }.count }

    let accounts: AccountService
    private var api: APIClient { accounts.api }
    /// Downloaded recordings, kept in the caches folder (the system may clear it).
    private let cacheDirectory: URL

    public init(accounts: AccountService) {
        self.accounts = accounts
        cacheDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Voicemail", isDirectory: true)
    }

    private func token(_ accountID: String) -> (SoftphoneAccount, String)? {
        guard let account = accounts.store.account(id: accountID),
              let token = accounts.secrets.secrets(for: accountID)?.accountToken else { return nil }
        return (account, token)
    }

    private func handle(_ error: Error) async {
        if case APIClient.APIError.unauthorized = error { await accounts.checkAccounts() }
    }

    public func refresh() async {
        refreshing = true
        defer { refreshing = false }
        var merged: [VoicemailEntry] = []
        var failed: Set<String> = []
        for account in accounts.store.accounts {
            guard let (_, token) = token(account.id) else { continue }
            do {
                let box = try await api.voicemails(server: account.server, token: token)
                merged += box.messages.map { VoicemailEntry(accountID: account.id, accountLabel: account.label, message: $0) }
            } catch {
                failed.insert(account.id)
                // Keep what we had for an account we could not reach.
                merged += entries.filter { $0.accountID == account.id }
                await handle(error)
            }
        }
        entries = Self.sorted(merged)
        unreachable = failed
        pruneCache()
    }

    static func sorted(_ entries: [VoicemailEntry]) -> [VoicemailEntry] {
        entries.sorted { ($0.message.received_at ?? .distantPast) > ($1.message.received_at ?? .distantPast) }
    }

    /// A local file with the recording, downloading it once.
    public func audioFile(for entry: VoicemailEntry) async throws -> URL {
        let file = cacheFile(entry)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        guard let (account, token) = token(entry.accountID) else { throw APIClient.APIError.unauthorized }
        do {
            let data = try await api.voicemailAudio(server: account.server, token: token, id: entry.message.id)
            try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
            return file
        } catch {
            await handle(error)
            throw error
        }
    }

    public func setHeard(_ entry: VoicemailEntry, _ heard: Bool) async {
        guard entry.message.heard != heard, let (account, token) = token(entry.accountID) else { return }
        update(entry.id) { $0.message.heard = heard }
        do {
            try await api.markVoicemails(server: account.server, token: token, ids: [entry.message.id], heard: heard)
        } catch {
            update(entry.id) { $0.message.heard = !heard }
            await handle(error)
        }
    }

    public func delete(_ entry: VoicemailEntry) async throws {
        guard let (account, token) = token(entry.accountID) else { return }
        do {
            try await api.deleteVoicemail(server: account.server, token: token, id: entry.message.id)
        } catch {
            await handle(error)
            throw error
        }
        entries.removeAll { $0.id == entry.id }
        try? FileManager.default.removeItem(at: cacheFile(entry))
    }

    public func entry(accountID: String, voicemailID: String) -> VoicemailEntry? {
        entries.first { $0.accountID == accountID && $0.message.id == voicemailID }
    }

    /// Reads a voicemail notification: `device_uuid` is the account ID.
    public nonisolated static func voicemail(fromNotification userInfo: [AnyHashable: Any]) -> (accountID: String, voicemailID: String)? {
        guard let info = userInfo["softphone"] as? [String: Any], info["type"] as? String == "voicemail",
              let account = info["device_uuid"] as? String, let id = info["voicemail_uuid"] as? String else { return nil }
        return (account, id)
    }

    private func update(_ id: String, _ change: (inout VoicemailEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }

    private func cacheFile(_ entry: VoicemailEntry) -> URL {
        let safe = (entry.accountID + "-" + entry.message.id).filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return cacheDirectory.appendingPathComponent(safe)
    }

    /// Removes recordings of voicemails that are no longer listed (deleted elsewhere, or a removed account).
    private func pruneCache() {
        let keep = Set(entries.map { cacheFile($0).lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)) ?? []
        for file in files where !keep.contains(file) {
            try? FileManager.default.removeItem(at: cacheDirectory.appendingPathComponent(file))
        }
    }
}
