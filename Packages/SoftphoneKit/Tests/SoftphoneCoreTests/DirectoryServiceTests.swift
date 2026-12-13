import XCTest
@testable import SoftphoneCore

@MainActor
final class DirectoryServiceTests: XCTestCase {
    var accounts: AccountService!
    var service: DirectoryService!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "DirectoryServiceTests-\(UUID().uuidString)")!
        accounts = AccountService(store: AccountStore(defaults: defaults), secrets: MemorySecretStore(),
                                  api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
        service = DirectoryService(accounts: accounts)
        for (id, domain) in [("acct-a", "test.example.com"), ("acct-b", "test2.example.com")] {
            accounts.store.add(SoftphoneAccount(id: id, server: Fixtures.server, domain: domain, extension: "2010",
                                                displayName: "2010", sipUsername: "2010", transport: "tls",
                                                gatewayHost: "gw.example.com", gatewayPort: 5061))
            try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_\(id)"), for: id)
        }
    }

    func testEachAccountGetsItsOwnDirectory() async {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/directory")
            let a = request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_acct-a"
            return (200, StubURLProtocol.json([
                "extensions": [["extension": a ? "2010" : "300", "name": a ? "Me" : "Front Desk", "me": a]],
                "contacts": a ? [["id": "c1", "name": "Acme", "number": "+14045550100", "phonebook": "Vendors"]] : [],
            ]))
        }
        await service.refresh(accountID: "acct-a")
        await service.refresh(accountID: "acct-b")
        XCTAssertEqual(service.directories["acct-a"]?.extensions.first?.extension_, "2010")
        XCTAssertEqual(service.directories["acct-a"]?.contacts.first?.number, "+14045550100")
        XCTAssertEqual(service.directories["acct-b"]?.extensions.first?.name, "Front Desk")
        XCTAssertEqual(service.directories["acct-b"]?.contacts, [])
    }

    func testLampsAreForTheWatchedAccountAndClearWhenWatchingStops() async {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/directory/presence")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer spa_acct-b")
            return (200, StubURLProtocol.json(["states": ["300": "busy", "301": "ringing", "302": "something-new"]]))
        }
        let watch = Task { await service.watchPresence(accountID: "acct-b", interval: 60) }
        for _ in 0..<100 where service.presence.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(service.presenceAccountID, "acct-b")
        XCTAssertEqual(service.presence, ["300": .busy, "301": .ringing])
        watch.cancel()
        await watch.value
        XCTAssertNil(service.presenceAccountID)
        XCTAssertEqual(service.presence, [:])
    }

    func testNoLampsWhenThePBXCannotTell() async {
        StubURLProtocol.handler = { _ in (200, StubURLProtocol.json(["states": NSNull()])) }
        service.presenceAccountID = "acct-a"
        await service.updatePresence(accountID: "acct-a")
        XCTAssertEqual(service.presence, [:])
    }
}
