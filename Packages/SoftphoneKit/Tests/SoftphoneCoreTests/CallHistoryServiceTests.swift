import XCTest
@testable import SoftphoneCore

@MainActor
final class CallHistoryServiceTests: XCTestCase {
    var accounts: AccountService!
    var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "CallHistoryServiceTests-\(UUID().uuidString)")!
        accounts = AccountService(store: AccountStore(defaults: defaults), secrets: MemorySecretStore(),
                                  api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
        for (id, domain) in [("acct-a", "test.example.com"), ("acct-b", "test2.example.com")] {
            accounts.store.add(SoftphoneAccount(id: id, server: Fixtures.server, domain: domain, extension: "2010",
                                                displayName: "2010", sipUsername: "2010", transport: "tls",
                                                gatewayHost: "gw.example.com", gatewayPort: 5061))
            try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_\(id)"), for: id)
        }
    }

    private static func call(_ id: String, _ direction: String, _ result: String, at date: String) -> [String: Any] {
        ["id": id, "direction": direction, "result": result, "name": NSNull(), "number": "+14045550001",
         "started_at": date, "duration": 0, "via": NSNull()]
    }

    func testCallsMergeNewestFirstAndOnlyNewMissedCallsCountUntilSeen() async {
        defaults.set(Date(timeIntervalSince1970: 1_590_969_600).timeIntervalSince1970, forKey: "callHistory.seenUntil")
        let history = CallHistoryService(accounts: accounts, defaults: defaults)
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/calls")
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_acct-a" {
                return (200, StubURLProtocol.json(["calls": [Self.call("a1", "in", "missed", at: "2026-01-15T09:00:00Z"),
                                                            Self.call("a0", "in", "missed", at: "2026-01-15T07:00:00Z")], "has_more": false]))
            }
            return (200, StubURLProtocol.json(["calls": [Self.call("b1", "out", "cancelled", at: "2026-01-15T08:00:00Z"),
                                                        Self.call("b2", "in", "voicemail", at: "2020-01-01T00:00:00Z")], "has_more": false]))
        }
        await history.refresh()
        XCTAssertEqual(history.entries.map(\.call.id), ["a1", "b1", "a0", "b2"])
        XCTAssertEqual(history.unseenMissed, 2) // a1 and a0; b2 is older than the last look (June 2020), b1 is outgoing
        history.markSeen()
        XCTAssertEqual(history.unseenMissed, 0)
    }

    func testTheGroupsSettingIsSentAndRemembered() async {
        let history = CallHistoryService(accounts: accounts, defaults: defaults)
        StubURLProtocol.handler = { _ in (200, StubURLProtocol.json(["calls": [], "has_more": false])) }
        history.includeGroups = true
        await history.refresh()
        XCTAssertTrue(StubURLProtocol.requests.last?.url?.query?.contains("groups=1") ?? false)
        XCTAssertTrue(CallHistoryService(accounts: accounts, defaults: defaults).includeGroups)
    }
}
