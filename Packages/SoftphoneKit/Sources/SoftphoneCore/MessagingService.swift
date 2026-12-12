import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One conversation in the merged inbox, labeled with the account it belongs to.
public struct InboxEntry: Identifiable, Equatable, Sendable {
    public let accountID: String
    public let conversation: APIClient.Conversation
    public var id: String { ConversationKey(accountID: accountID, local: conversation.local, remote: conversation.remote).id }
    public var key: ConversationKey { ConversationKey(accountID: accountID, local: conversation.local, remote: conversation.remote) }
}

/// Which account, which of its numbers, which remote party (a number or a group UUID).
public struct ConversationKey: Hashable, Sendable, Identifiable {
    public let accountID: String
    public let local: String
    public let remote: String
    public var id: String { "\(accountID)|\(local)|\(remote)" }
    public init(accountID: String, local: String, remote: String) {
        self.accountID = accountID
        self.local = local
        self.remote = remote
    }
}

/// Messaging across every account on this device. Each account talks to its own server with its own
/// token; the server decides what it may see. The device only merges the results.
@MainActor
public final class MessagingService: ObservableObject {
    @Published public private(set) var inbox: [InboxEntry] = []
    /// Numbers each account may text from, by account ID.
    @Published public private(set) var numbers: [String: [String]] = [:]
    /// Accounts whose inbox could not be loaded on the last refresh (network or server error).
    @Published public private(set) var unreachable: Set<String> = []
    @Published public private(set) var refreshing = false

    public var totalUnread: Int { inbox.reduce(0) { $0 + $1.conversation.unread } }

    let accounts: AccountService
    private var api: APIClient { accounts.api }
    private var pushToken: (token: String, sandbox: Bool)?
    /// Accounts that already have the current push token on their server.
    private var pushTokenSent: Set<String> = []

    public init(accounts: AccountService) {
        self.accounts = accounts
    }

    private func token(_ accountID: String) -> (SoftphoneAccount, String)? {
        guard let account = accounts.store.account(id: accountID),
              let token = accounts.secrets.secrets(for: accountID)?.accountToken else { return nil }
        return (account, token)
    }

    /// A 401 means the server revoked this device: let the account check remove it and say so.
    private func handle(_ error: Error) async {
        if case APIClient.APIError.unauthorized = error { await accounts.checkAccounts() }
    }

    // MARK: Inbox

    public func refreshInbox() async {
        refreshing = true
        defer { refreshing = false }
        var merged: [InboxEntry] = []
        var failed: Set<String> = []
        for account in accounts.store.accounts {
            guard let (_, token) = token(account.id) else { continue }
            do {
                let page = try await api.conversations(server: account.server, token: token)
                merged += page.conversations.map { InboxEntry(accountID: account.id, conversation: $0) }
            } catch {
                failed.insert(account.id)
                // Keep what we had for an account the network could not reach.
                merged += inbox.filter { $0.accountID == account.id }
                await handle(error)
            }
        }
        let live = Set(accounts.store.accounts.map(\.id))
        inbox = Self.sorted(merged.filter { live.contains($0.accountID) })
        unreachable = failed
    }

    static func sorted(_ entries: [InboxEntry]) -> [InboxEntry] {
        entries.sorted {
            let a = $0.conversation.last_message.created_at, b = $1.conversation.last_message.created_at
            return a != b ? a > b : $0.id < $1.id
        }
    }

    /// Updates one inbox row after reading or sending without refetching everything.
    public func markLocallyRead(_ key: ConversationKey) {
        guard let index = inbox.firstIndex(where: { $0.key == key }), inbox[index].conversation.unread > 0 else { return }
        let c = inbox[index].conversation
        inbox[index] = InboxEntry(accountID: key.accountID, conversation: APIClient.Conversation(
            local: c.local, remote: c.remote, message_group_uuid: c.message_group_uuid, recipients: c.recipients,
            unread: 0, last_message: c.last_message))
    }

    public func loadNumbers() async {
        for account in accounts.store.accounts {
            guard let (_, token) = token(account.id) else { continue }
            do {
                numbers[account.id] = try await api.account(server: account.server, token: token).numbers
            } catch {
                await handle(error)
            }
        }
        let live = Set(accounts.store.accounts.map(\.id))
        numbers = numbers.filter { live.contains($0.key) }
    }

    // MARK: One conversation

    public func messages(_ key: ConversationKey, before: String? = nil) async throws -> APIClient.MessagePage {
        guard let (account, token) = token(key.accountID) else { throw APIClient.APIError.unauthorized }
        do {
            return try await api.messages(server: account.server, token: token, local: key.local, remote: key.remote, before: before)
        } catch {
            await handle(error)
            throw error
        }
    }

    public func send(_ key: ConversationKey, text: String?, attachments: [APIClient.Attachment],
                     idempotencyKey: String) async throws -> APIClient.SentMessage {
        guard let (account, token) = token(key.accountID) else { throw APIClient.APIError.unauthorized }
        do {
            let sent = try await api.send(server: account.server, token: token, local: key.local, remote: key.remote,
                                          text: text, attachments: attachments, idempotencyKey: idempotencyKey)
            accounts.store.lastUsedAccountID = account.id
            return sent
        } catch {
            await handle(error)
            throw error
        }
    }

    public func markRead(_ key: ConversationKey, messageIDs: [String]) async {
        guard !messageIDs.isEmpty, let (account, token) = token(key.accountID) else { return }
        do {
            try await api.markRead(server: account.server, token: token, local: key.local, remote: key.remote, messageIDs: messageIDs)
            markLocallyRead(key)
        } catch {
            await handle(error)
        }
    }

    public func media(accountID: String, path: String) async throws -> Data {
        guard let (account, token) = token(accountID) else { throw APIClient.APIError.unauthorized }
        return try await api.media(server: account.server, token: token, path: path)
    }

    // MARK: Notifications

    /// The APNs token for message notifications. Sent to every account's server, now and after enrollment.
    public func setPushToken(_ deviceToken: Data, sandbox: Bool) async {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        if pushToken?.token != hex || pushToken?.sandbox != sandbox { pushTokenSent = [] }
        pushToken = (hex, sandbox)
        await sendPushTokenToNewAccounts()
    }

    /// Call after accounts change: a new account learns the token; a removed one is forgotten.
    public func sendPushTokenToNewAccounts() async {
        let live = Set(accounts.store.accounts.map(\.id))
        pushTokenSent.formIntersection(live)
        guard let pushToken else { return }
        for account in accounts.store.accounts where !pushTokenSent.contains(account.id) {
            guard let (_, token) = token(account.id) else { continue }
            do {
                try await api.setPushToken(server: account.server, token: token, pushToken: pushToken.token, sandbox: pushToken.sandbox)
                pushTokenSent.insert(account.id)
            } catch {
                await handle(error)
            }
        }
    }

    /// Reads the conversation a message notification points at. `device_uuid` is the account ID.
    public static func conversation(fromNotification userInfo: [AnyHashable: Any]) -> ConversationKey? {
        guard let info = userInfo["softphone"] as? [String: Any], info["type"] as? String == "message",
              let account = info["device_uuid"] as? String, let local = info["local"] as? String,
              let remote = info["remote"] as? String else { return nil }
        return ConversationKey(accountID: account, local: local, remote: remote)
    }

    /// The notification may name another account on this device that shares the number: use whichever
    /// account on this device can see that conversation.
    public func resolve(_ key: ConversationKey) -> ConversationKey? {
        if accounts.store.account(id: key.accountID) != nil { return key }
        return inbox.first { $0.conversation.local == key.local && $0.conversation.remote == key.remote }?.key
    }
}

/// Pictures for MMS: re-encoded as JPEG and scaled so the long side is at most `maxPixels`.
/// Also strips metadata such as location.
public enum PictureEncoder {
    public static func jpeg(from data: Data, maxPixels: Int = 1600, quality: Double = 0.75) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
