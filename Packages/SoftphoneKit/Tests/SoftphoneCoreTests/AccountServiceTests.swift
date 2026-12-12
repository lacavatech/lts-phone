import XCTest
@testable import SoftphoneCore

@MainActor
final class AccountServiceTests: XCTestCase {
    var defaults: UserDefaults!
    var secrets: MemorySecretStore!
    var service: AccountService!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "AccountServiceTests-\(UUID().uuidString)")
        secrets = MemorySecretStore()
        service = AccountService(store: AccountStore(defaults: defaults), secrets: secrets,
                                 api: APIClient(session: StubURLProtocol.session()), platform: .ios, deviceName: nil)
    }

    private func enroll(device: String, domain: String = "test.pbx.example.com") async throws -> SoftphoneAccount {
        StubURLProtocol.handler = { _ in (201, StubURLProtocol.json(Fixtures.enrollment(device: device, domain: domain))) }
        return try await service.enroll(EnrollmentCode(server: Fixtures.server, token: Fixtures.enrollToken))
    }

    func testEnrollKeepsSecretsInTheSecretStoreOnly() async throws {
        let account = try await enroll(device: "dev-1")
        XCTAssertEqual(account.label, "2010 · test")
        XCTAssertEqual(secrets.secrets(for: "dev-1"), AccountSecrets(sipPassword: "sip-pass-dev-1", accountToken: "spa_secret-dev-1"))

        let saved = defaults.dictionaryRepresentation().values.compactMap { $0 as? Data }.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertTrue(saved.contains("dev-1"))
        XCTAssertFalse(saved.contains("sip-pass"), "SIP password written to UserDefaults")
        XCTAssertFalse(saved.contains("spa_"), "account token written to UserDefaults")
    }

    func testSameExtensionInAnotherDomainIsASeparateAccount() async throws {
        _ = try await enroll(device: "dev-1", domain: "test.pbx.example.com")
        _ = try await enroll(device: "dev-2", domain: "test2.pbx.example.com")
        XCTAssertEqual(service.store.accounts.map(\.id), ["dev-1", "dev-2"])
        XCTAssertEqual(service.store.account(aor: "2010@TEST2.pbx.example.com")?.id, "dev-2")
    }

    func testReenrollingTheSameExtensionSignsOutTheOldDevice() async throws {
        _ = try await enroll(device: "dev-1")
        StubURLProtocol.requests = []
        StubURLProtocol.handler = { request in
            request.httpMethod == "DELETE" ? (204, Data()) : (201, StubURLProtocol.json(Fixtures.enrollment(device: "dev-2")))
        }
        _ = try await service.enroll(EnrollmentCode(server: Fixtures.server, token: Fixtures.enrollToken))

        XCTAssertEqual(service.store.accounts.map(\.id), ["dev-2"])
        XCTAssertNil(secrets.secrets(for: "dev-1"))
        let delete = StubURLProtocol.requests.first { $0.httpMethod == "DELETE" }
        XCTAssertEqual(delete?.value(forHTTPHeaderField: "Authorization"), "Bearer spa_secret-dev-1")
    }

    func testCheckRemovesRevokedAccountsAndKeepsOthersOnNetworkErrors() async throws {
        let revoked = try await enroll(device: "dev-1", domain: "a.example.com")
        _ = try await enroll(device: "dev-2", domain: "b.example.com")
        var reported: [String] = []
        service.onRevoked = { reported.append($0.id) }

        StubURLProtocol.handler = { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer spa_secret-dev-1" ? (401, Data()) : (503, Data())
        }
        await service.checkAccounts()

        XCTAssertEqual(reported, [revoked.id])
        XCTAssertEqual(service.store.accounts.map(\.id), ["dev-2"])
        XCTAssertNil(secrets.secrets(for: "dev-1"))
        XCTAssertNotNil(secrets.secrets(for: "dev-2"))
    }

    func testSignOutRemovesLocallyEvenWhenTheServerIsUnreachable() async throws {
        let account = try await enroll(device: "dev-1")
        StubURLProtocol.handler = { _ in (500, Data()) }
        let reached = await service.signOut(account)
        XCTAssertFalse(reached)
        XCTAssertTrue(service.store.accounts.isEmpty)
        XCTAssertNil(secrets.secrets(for: "dev-1"))
    }

    func testFailingToStoreSecretsReleasesTheNewDeviceOnTheServer() async throws {
        final class BrokenStore: SecretStore, @unchecked Sendable {
            struct Failure: Error {}
            func secrets(for accountID: String) -> AccountSecrets? { nil }
            func save(_ secrets: AccountSecrets, for accountID: String) throws { throw Failure() }
            func delete(accountID: String) {}
        }
        service = AccountService(store: AccountStore(defaults: defaults), secrets: BrokenStore(),
                                 api: APIClient(session: StubURLProtocol.session()), platform: .macos, deviceName: nil)
        StubURLProtocol.handler = { request in
            request.httpMethod == "DELETE" ? (204, Data()) : (201, StubURLProtocol.json(Fixtures.enrollment(device: "dev-9")))
        }
        do {
            _ = try await service.enroll(EnrollmentCode(server: Fixtures.server, token: Fixtures.enrollToken))
            XCTFail("enroll succeeded without storing secrets")
        } catch {
            XCTAssertTrue(error is EnrollError)
        }
        XCTAssertTrue(service.store.accounts.isEmpty)
        let delete = StubURLProtocol.requests.first { $0.httpMethod == "DELETE" }
        XCTAssertEqual(delete?.value(forHTTPHeaderField: "Authorization"), "Bearer spa_secret-dev-9")
    }
}
