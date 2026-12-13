import XCTest
@testable import SoftphoneCore

@MainActor
final class VoicemailServiceTests: XCTestCase {
    var accounts: AccountService!
    var voicemail: VoicemailService!

    override func setUp() async throws {
        let defaults = UserDefaults(suiteName: "VoicemailServiceTests-\(UUID().uuidString)")!
        accounts = AccountService(store: AccountStore(defaults: defaults), secrets: MemorySecretStore(),
                                  api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
        voicemail = VoicemailService(accounts: accounts)
        for (id, domain) in [("acct-a", "test.example.com"), ("acct-b", "test2.example.com")] {
            accounts.store.add(SoftphoneAccount(id: id, server: Fixtures.server, domain: domain, extension: "2010",
                                                displayName: "2010", sipUsername: "2010", transport: "tls",
                                                gatewayHost: "gw.example.com", gatewayPort: 5061))
            try accounts.secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa_\(id)"), for: id)
        }
    }

    private static func vm(_ id: String, at date: String, heard: Bool = false) -> [String: Any] {
        ["id": id, "caller_name": "", "caller_number": "+14045550001", "received_at": date, "duration": 12,
         "heard": heard, "transcription": NSNull()]
    }

    func testMailboxesMergeNewestFirstAndCountUnheard() async {
        StubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/voicemails")
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_acct-a" {
                return (200, StubURLProtocol.json(["mailbox": "2010", "messages": [Self.vm("a1", at: "2026-12-12T10:00:00Z", heard: true)]]))
            }
            return (200, StubURLProtocol.json(["mailbox": "2010", "messages": [Self.vm("b1", at: "2026-12-12T11:00:00Z")]]))
        }
        await voicemail.refresh()
        XCTAssertEqual(voicemail.entries.map(\.message.id), ["b1", "a1"])
        XCTAssertEqual(voicemail.entries.map(\.accountID), ["acct-b", "acct-a"])
        XCTAssertEqual(voicemail.totalUnheard, 1)
        XCTAssertEqual(voicemail.entries[0].message.caller, "+14045550001")
    }

    func testMarkingHeardPostsToThatAccountOnlyAndRollsBackOnFailure() async {
        StubURLProtocol.handler = { request in
            if request.url?.path == "/api/softphone/v1/voicemails" {
                return (200, StubURLProtocol.json(["mailbox": "2010", "messages":
                    request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_acct-a" ? [Self.vm("a1", at: "2026-12-12T10:00:00Z")] : []]))
            }
            XCTAssertEqual(request.url?.path, "/api/softphone/v1/voicemails/heard")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer spa_acct-a")
            return (500, Data())
        }
        await voicemail.refresh()
        await voicemail.setHeard(voicemail.entries[0], true)
        XCTAssertFalse(voicemail.entries[0].message.heard)
    }

    func testNotificationPayloadIsReadOnlyForVoicemail() {
        XCTAssertNil(VoicemailService.voicemail(fromNotification: ["softphone": ["type": "message", "device_uuid": "a"]]))
        let parsed = VoicemailService.voicemail(fromNotification: ["softphone": ["type": "voicemail", "device_uuid": "acct-a", "voicemail_uuid": "v1"]])
        XCTAssertEqual(parsed?.accountID, "acct-a")
        XCTAssertEqual(parsed?.voicemailID, "v1")
    }
}
