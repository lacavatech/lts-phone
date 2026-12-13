import XCTest
@testable import SoftphoneCore

@MainActor
final class CallSettingsServiceTests: XCTestCase {
    var accounts: AccountService!
    var service: CallSettingsService!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "CallSettingsServiceTests-\(UUID().uuidString)")!
        accounts = AccountService(store: AccountStore(defaults: defaults), secrets: MemorySecretStore(),
                                  api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
        service = CallSettingsService(accounts: accounts)
        for (id, domain) in [("acct-a", "test.example.com"), ("acct-b", "test2.example.com")] {
            accounts.store.add(SoftphoneAccount(id: id, server: Fixtures.server, domain: domain, extension: "2010",
                                                displayName: "2010", sipUsername: "2010", transport: "tls",
                                                gatewayHost: "gw.example.com", gatewayPort: 5061))
            try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_\(id)"), for: id)
        }
    }

    static func body(dnd: Bool, all: (Bool, String?) = (false, nil)) -> [String: Any] {
        func forward(_ enabled: Bool, _ destination: String?) -> [String: Any] {
            ["enabled": enabled, "destination": destination ?? NSNull(), "allowed": true]
        }
        return ["do_not_disturb": ["enabled": dnd, "allowed": true],
                "forwarding": ["all": forward(all.0, all.1), "busy": forward(false, nil),
                               "no_answer": forward(false, nil), "not_registered": forward(false, nil)]]
    }

    func testEachAccountKeepsItsOwnSettings() async {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/call-settings")
            let a = request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_acct-a"
            return (200, StubURLProtocol.json(Self.body(dnd: a, all: a ? (false, nil) : (true, "+14045550001"))))
        }
        await service.refresh()
        XCTAssertTrue(service.doNotDisturb(accountID: "acct-a"))
        XCTAssertFalse(service.doNotDisturb(accountID: "acct-b"))
        XCTAssertNil(service.settings["acct-a"]?.forwardingAllTo)
        XCTAssertEqual(service.settings["acct-b"]?.forwardingAllTo, "+14045550001")
    }

    func testDoNotDisturbRollsBackWhenThePBXRefuses() async throws {
        StubURLProtocol.handler = { request in
            if request.httpMethod == "GET" { return (200, StubURLProtocol.json(Self.body(dnd: false))) }
            XCTAssertEqual(request.httpMethod, "PATCH")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer spa_acct-b")
            return (403, StubURLProtocol.json(["message": "Your PBX account is not allowed to change this setting."]))
        }
        await service.refresh()
        do {
            try await service.setDoNotDisturb(true, accountID: "acct-b")
            XCTFail("expected a refusal")
        } catch APIClient.APIError.server(let status, let message) {
            XCTAssertEqual(status, 403)
            XCTAssertEqual(message, "Your PBX account is not allowed to change this setting.")
        }
        XCTAssertFalse(service.doNotDisturb(accountID: "acct-b"))
    }

    func testForwardingSendsACleanNumberAndKeepsTheSavedOneWhenOmitted() async throws {
        var sent: [[String: Any]] = []
        StubURLProtocol.handler = { request in
            if request.httpMethod == "GET" { return (200, StubURLProtocol.json(Self.body(dnd: false, all: (false, "101")))) }
            let body = try! JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            sent.append(body)
            let all = (body["forwarding"] as! [String: [String: Any]])["all"]!
            return (200, StubURLProtocol.json(Self.body(dnd: false, all: (all["enabled"] as! Bool, all["destination"] as? String))))
        }
        await service.refresh()
        try await service.setForwarding(.all, enabled: true, destination: "+1 (404) 555-0001", accountID: "acct-a")
        XCTAssertEqual(service.settings["acct-a"]?.forwardingAllTo, "+14045550001")
        try await service.setForwarding(.all, enabled: false, destination: nil, accountID: "acct-a")
        let last = (sent.last?["forwarding"] as? [String: [String: Any]])?["all"]
        XCTAssertEqual(last?["destination"] as? String, "+14045550001")
        XCTAssertEqual(last?["enabled"] as? Bool, false)
    }

    func testDestinationsAreCheckedBeforeSending() {
        XCTAssertEqual(APIClient.dialableDestination(" 101 "), "101")
        XCTAssertEqual(APIClient.dialableDestination("(404) 555-0001"), "4045550001")
        XCTAssertEqual(APIClient.dialableDestination("+44 20 7946 0000"), "+442079460000")
        for bad in ["", "1", "*99101", "101@example.com", "sip:101", "1234567890123456", "١٠١"] {
            XCTAssertNil(APIClient.dialableDestination(bad), bad)
        }
    }
}
