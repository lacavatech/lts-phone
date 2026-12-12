import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import SoftphoneCore

@MainActor
final class MessagingServiceTests: XCTestCase {
    var accounts: AccountService!
    var messaging: MessagingService!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "MessagingServiceTests-\(UUID().uuidString)")!
        accounts = AccountService(store: AccountStore(defaults: defaults), secrets: MemorySecretStore(),
                                  api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
        messaging = MessagingService(accounts: accounts)
        for (id, ext, domain) in [("acct-a", "2010", "test.example.com"), ("acct-b", "2010", "test2.example.com")] {
            accounts.store.add(SoftphoneAccount(id: id, server: Fixtures.server, domain: domain, extension: ext,
                                                displayName: ext, sipUsername: ext, transport: "tls",
                                                gatewayHost: "gw.example.com", gatewayPort: 5061))
            try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_\(id)"), for: id)
        }
    }

    private static func conversation(_ local: String, _ remote: String, at date: String, unread: Int = 0) -> [String: Any] {
        ["local": local, "remote": remote, "message_group_uuid": NSNull(), "recipients": [remote], "unread": unread,
         "last_message": ["id": UUID().uuidString, "direction": "in", "text": "hi", "has_media": false, "created_at": date]]
    }

    private func bearer(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }

    func testInboxMergesEveryAccountNewestFirstAndLabelsEachRow() async {
        StubURLProtocol.handler = { request in
            switch self.bearer(request) {
            case "Bearer spa_acct-a":
                return (200, StubURLProtocol.json(["conversations": [Self.conversation("+17705550109", "+14045550001", at: "2026-12-12T10:00:00+00:00", unread: 2)], "has_more": false]))
            default:
                return (200, StubURLProtocol.json(["conversations": [Self.conversation("+16155550001", "+14045550002", at: "2026-12-12T11:00:00.250+00:00")], "has_more": false]))
            }
        }
        await messaging.refreshInbox()

        XCTAssertEqual(messaging.inbox.map(\.accountID), ["acct-b", "acct-a"])
        XCTAssertEqual(messaging.inbox.map(\.conversation.remote), ["+14045550002", "+14045550001"])
        XCTAssertEqual(messaging.totalUnread, 2)
        XCTAssertEqual(Set(StubURLProtocol.requests.compactMap(bearer)), ["Bearer spa_acct-a", "Bearer spa_acct-b"])
    }

    func testAnUnreachableAccountKeepsItsRowsAndARevokedOneIsRemoved() async {
        StubURLProtocol.handler = { _ in
            (200, StubURLProtocol.json(["conversations": [Self.conversation("+1", "+2", at: "2026-12-12T10:00:00Z")], "has_more": false]))
        }
        await messaging.refreshInbox()
        XCTAssertEqual(messaging.inbox.count, 2)

        var revokedNotice: String?
        accounts.onRevoked = { revokedNotice = $0.id }
        StubURLProtocol.handler = { request in
            let path = request.url!.path
            if self.bearer(request) == "Bearer spa_acct-a" { return (path.hasSuffix("/account") ? 401 : 401, Data()) }
            return (503, Data())
        }
        await messaging.refreshInbox()

        XCTAssertEqual(revokedNotice, "acct-a")
        XCTAssertNil(accounts.store.account(id: "acct-a"))
        XCTAssertEqual(messaging.inbox.map(\.accountID), ["acct-b"], "B's rows stay while its server is unreachable")
        XCTAssertEqual(messaging.unreachable, ["acct-a", "acct-b"])
    }

    func testSendPostsMultipartWithTheIdempotencyKeyAndTheAccountsToken() async throws {
        StubURLProtocol.handler = { _ in
            (201, StubURLProtocol.json(["message": ["id": "m-1", "local": "+17705550109", "remote": "+14045550001",
                                                    "text": "hello", "status": "queued", "created_at": "2026-12-12T10:00:00Z"]]))
        }
        let key = ConversationKey(accountID: "acct-b", local: "+17705550109", remote: "+14045550001")
        let sent = try await messaging.send(key, text: "hello",
                                            attachments: [.init(data: Data([1, 2, 3]), filename: "photo 1.jpg", mimeType: "image/jpeg")],
                                            idempotencyKey: "send-1")

        XCTAssertEqual(sent.id, "m-1")
        let request = try XCTUnwrap(StubURLProtocol.requests.last)
        XCTAssertEqual(request.url?.path, "/api/softphone/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "send-1")
        XCTAssertEqual(bearer(request), "Bearer spa_acct-b")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"local\"\r\n\r\n+17705550109\r\n"))
        XCTAssertTrue(body.contains("name=\"text\"\r\n\r\nhello\r\n"))
        XCTAssertTrue(body.contains("name=\"media[]\"; filename=\"photo1.jpg\"\r\nContent-Type: image/jpeg"))
        XCTAssertEqual(accounts.store.lastUsedAccountID, "acct-b")
    }

    func testPushTokenGoesToEachAccountOnceAndToNewAccountsLater() async throws {
        StubURLProtocol.handler = { _ in (204, Data()) }
        await messaging.setPushToken(Data([0xAB, 0x01]), sandbox: true)
        await messaging.setPushToken(Data([0xAB, 0x01]), sandbox: true)

        let puts = StubURLProtocol.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(puts.count, 2)
        let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(puts.first?.httpBody)) as? [String: String]
        XCTAssertEqual(body, ["push_token": "ab01", "push_environment": "sandbox"])

        accounts.store.add(SoftphoneAccount(id: "acct-c", server: Fixtures.server, domain: "test.example.com", extension: "2011",
                                            displayName: "2011", sipUsername: "2011", transport: "tls",
                                            gatewayHost: "gw.example.com", gatewayPort: 5061))
        try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_acct-c"), for: "acct-c")
        await messaging.sendPushTokenToNewAccounts()
        let after = StubURLProtocol.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(after.count, 3)
        XCTAssertEqual(after.last.flatMap(bearer), "Bearer spa_acct-c")
    }

    func testNotificationPayloadOpensItsConversationOrASharingAccount() async {
        let payload: [AnyHashable: Any] = ["aps": ["alert": ["title": "+14045550001"]],
                                           "softphone": ["type": "message", "device_uuid": "elsewhere",
                                                         "local": "+17705550109", "remote": "+14045550001"]]
        let key = MessagingService.conversation(fromNotification: payload)
        XCTAssertEqual(key, ConversationKey(accountID: "elsewhere", local: "+17705550109", remote: "+14045550001"))
        XCTAssertNil(MessagingService.conversation(fromNotification: ["softphone": ["type": "call"]]))

        // The phone was notified through another of its accounts on the same shared number.
        StubURLProtocol.handler = { request in
            self.bearer(request) == "Bearer spa_acct-a"
                ? (200, StubURLProtocol.json(["conversations": [Self.conversation("+17705550109", "+14045550001", at: "2026-12-12T10:00:00Z")], "has_more": false]))
                : (200, StubURLProtocol.json(["conversations": [], "has_more": false]))
        }
        await messaging.refreshInbox()
        XCTAssertEqual(messaging.resolve(key!)?.accountID, "acct-a")
    }

    func testMediaPathsMustBeTheModulesOwn() async {
        do {
            _ = try await messaging.media(accountID: "acct-a", path: "https://evil.example.com/x")
            XCTFail("followed a foreign URL with the account token")
        } catch {
            XCTAssertTrue(StubURLProtocol.requests.isEmpty)
        }
    }

    func testPicturesAreScaledToJPEG() throws {
        let width = 4000, height = 3000
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let png = NSMutableData()
        let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let jpeg = try XCTUnwrap(PictureEncoder.jpeg(from: png as Data))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(jpeg as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 1600)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 1200)
        XCTAssertNil(PictureEncoder.jpeg(from: Data("not a picture".utf8)))
    }
}
