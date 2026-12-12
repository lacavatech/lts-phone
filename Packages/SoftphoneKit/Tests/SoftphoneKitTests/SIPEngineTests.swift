import XCTest
@testable import SoftphoneKit
import SoftphoneCore

@MainActor
final class SIPEngineTests: XCTestCase {
    static let instance = UUID(uuidString: "6F1D2C3B-0000-4000-8000-00000000ABCD")!

    func testTheInstanceIDIsStableSoRelaunchesReplaceTheRegistration() throws {
        let engine = try engine(platform: .macos)
        defer { engine.stop() }
        XCTAssertEqual(engine.instanceSetting, "6f1d2c3b-0000-4000-8000-00000000abcd")
        let defaults = UserDefaults(suiteName: "instance-\(UUID())")!
        XCTAssertEqual(SIPEngineConfiguration.storedInstanceID(defaults: defaults), SIPEngineConfiguration.storedInstanceID(defaults: defaults))
    }

    private func account(_ id: String, domain: String) -> SoftphoneAccount {
        SoftphoneAccount(id: id, server: URL(string: "https://pbx.invalid")!, domain: domain, extension: "2010",
                         displayName: "Front Desk", sipUsername: "2010", transport: "tls",
                         gatewayHost: "gateway.invalid", gatewayPort: 5061)
    }

    /// Registration stays off, so nothing is sent anywhere.
    private func engine(platform: Platform) throws -> SIPEngine {
        let engine = SIPEngine(configuration: SIPEngineConfiguration(platform: platform, userAgent: "Test", userAgentVersion: "1",
                                                                      registrationExpiry: platform == .ios ? 604_800 : 3600,
                                                                      usesCallKit: false, instanceID: Self.instance))
        engine.setRegistrationEnabled(false)
        try engine.start()
        return engine
    }

    func testAccountsRegisterThroughTheGatewayWithTheirOwnDomain() throws {
        let engine = try engine(platform: .ios)
        defer { engine.stop() }
        let secrets = MemorySecretStore()
        try secrets.save(AccountSecrets(sipPassword: "p1", accountToken: "spa_1"), for: "a")
        try secrets.save(AccountSecrets(sipPassword: "p2", accountToken: "spa_2"), for: "b")
        engine.setPushParameters(PushContactParameters(voipToken: Data([0xAB]), sandbox: true, teamID: "TEAM", bundleID: "com.example.app"))
        engine.apply(accounts: [account("a", domain: "one.example.com"), account("b", domain: "two.example.com")], secrets: secrets)

        let a = try XCTUnwrap(engine.summary(ofAccount: "a"))
        XCTAssertEqual(a.identity, "sip:2010@one.example.com")
        XCTAssertEqual(a.server, "sips:gateway.invalid:5061;transport=tls")
        XCTAssertEqual(a.routes, ["sips:gateway.invalid:5061;transport=tls"])
        XCTAssertEqual(a.expires, 604_800)
        XCTAssertFalse(a.registerEnabled)
        XCTAssertEqual(a.contactParameters, "pn-provider=apns.dev;pn-prid=ab:voip;pn-param=TEAM.com.example.app.voip")
        XCTAssertEqual(a.authUsername, "2010")
        XCTAssertEqual(a.authDomain, "one.example.com")
        XCTAssertEqual(engine.summary(ofAccount: "b")?.identity, "sip:2010@two.example.com")

        let media = engine.mediaSettings
        XCTAssertEqual(media.encryption, .SRTP)
        XCTAssertEqual(media.mandatory, true)
        XCTAssertTrue(media.tlsOnly)
    }

    func testRemovedAccountsLeaveLinphoneAndPushTokenChangesReachEveryAccount() throws {
        let engine = try engine(platform: .ios)
        defer { engine.stop() }
        let secrets = MemorySecretStore()
        try secrets.save(AccountSecrets(sipPassword: "p1", accountToken: "spa_1"), for: "a")
        try secrets.save(AccountSecrets(sipPassword: "p2", accountToken: "spa_2"), for: "b")
        engine.apply(accounts: [account("a", domain: "one.example.com"), account("b", domain: "two.example.com")], secrets: secrets)
        XCTAssertNil(engine.summary(ofAccount: "a")?.contactParameters)

        engine.setPushParameters(PushContactParameters(voipToken: Data([0x01]), sandbox: false, teamID: "T", bundleID: "b"))
        XCTAssertEqual(engine.summary(ofAccount: "a")?.contactParameters, "pn-provider=apns;pn-prid=01:voip;pn-param=T.b.voip")
        XCTAssertEqual(engine.summary(ofAccount: "b")?.contactParameters, "pn-provider=apns;pn-prid=01:voip;pn-param=T.b.voip")

        engine.apply(accounts: [account("b", domain: "two.example.com")], secrets: secrets)
        XCTAssertNil(engine.summary(ofAccount: "a"))
        XCTAssertNotNil(engine.summary(ofAccount: "b"))
    }

    func testEachRegistrationNamesItsDeviceForGatewayRemoval() throws {
        let engine = try engine(platform: .ios)
        defer { engine.stop() }
        let secrets = MemorySecretStore()
        for id in ["8f14ba8b-01fd-4b52-a859-3ac215948cf9", "0ecc03ec-85f0-40c3-9fd3-ae428de3c91d"] {
            try secrets.save(AccountSecrets(sipPassword: "p", accountToken: "t"), for: id)
        }
        engine.apply(accounts: [account("8f14ba8b-01fd-4b52-a859-3ac215948cf9", domain: "one.example.com"),
                                account("0ecc03ec-85f0-40c3-9fd3-ae428de3c91d", domain: "two.example.com")], secrets: secrets)
        XCTAssertEqual(engine.contactParameter("lts-dev", ofAccount: "8f14ba8b-01fd-4b52-a859-3ac215948cf9"), "8f14ba8b-01fd-4b52-a859-3ac215948cf9")
        XCTAssertEqual(engine.contactParameter("lts-dev", ofAccount: "0ecc03ec-85f0-40c3-9fd3-ae428de3c91d"), "0ecc03ec-85f0-40c3-9fd3-ae428de3c91d")
    }

    func testMacAccountsCarryNoPushParameters() throws {
        let engine = try engine(platform: .macos)
        defer { engine.stop() }
        let secrets = MemorySecretStore()
        try secrets.save(AccountSecrets(sipPassword: "p", accountToken: "spa"), for: "a")
        engine.apply(accounts: [account("a", domain: "one.example.com")], secrets: secrets)
        XCTAssertNil(engine.summary(ofAccount: "a")?.contactParameters)
        XCTAssertEqual(engine.summary(ofAccount: "a")?.expires, 3600)
    }

    func testAccountsWithoutSecretsAreSkipped() throws {
        let engine = try engine(platform: .macos)
        defer { engine.stop() }
        engine.apply(accounts: [account("a", domain: "one.example.com")], secrets: MemorySecretStore())
        XCTAssertNil(engine.summary(ofAccount: "a"))
    }

    func testDialableNumbers() {
        XCTAssertEqual(SIPEngine.dialableNumber(" +1 (212) 555-0100 "), "+12125550100")
        XCTAssertEqual(SIPEngine.dialableNumber("*9196"), "*9196")
        XCTAssertEqual(SIPEngine.dialableNumber("2010#"), "2010#")
        XCTAssertNil(SIPEngine.dialableNumber("abc"))
        XCTAssertNil(SIPEngine.dialableNumber("1+2"))
        XCTAssertNil(SIPEngine.dialableNumber("١٢٣")) // non-ASCII digits
    }
}
