import XCTest
@testable import SoftphoneCore

final class APIClientTests: XCTestCase {
    func testEnrollSendsTheCodeAndPlatformWithoutABearerToken() async throws {
        StubURLProtocol.handler = { _ in (201, StubURLProtocol.json(Fixtures.enrollment())) }
        let api = APIClient(session: StubURLProtocol.session())
        let result = try await api.enroll(EnrollmentCode(server: Fixtures.server, token: Fixtures.enrollToken), platform: .ios, deviceName: "Test iPhone")

        XCTAssertEqual(result.sip.username, "2010")
        XCTAssertEqual(result.gateway.port, 5061)
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "https://pbx.example.com/api/softphone/v1/enroll")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        XCTAssertEqual(body, ["token": Fixtures.enrollToken, "platform": "ios", "name": "Test iPhone"])
    }

    func testEnrollErrorsCarryTheServerMessage() async {
        let api = APIClient(session: StubURLProtocol.session())
        let code = EnrollmentCode(server: Fixtures.server, token: Fixtures.enrollToken)
        for (status, expected) in [(422, APIClient.APIError.invalidCode("expired")), (409, .conflict("expired"))] {
            StubURLProtocol.handler = { _ in (status, StubURLProtocol.json(["message": "expired"])) }
            do { _ = try await api.enroll(code, platform: .macos, deviceName: nil); XCTFail("no error for \(status)") }
            catch { XCTAssertEqual(error as? APIClient.APIError, expected) }
        }
    }

    func testAccountUsesTheBearerTokenAndMaps401ToUnauthorized() async throws {
        StubURLProtocol.handler = { _ in (200, StubURLProtocol.json(["account": ["domain": "d", "extension": "2010", "display_name": "Desk", "numbers": ["+12125550100"]]])) }
        let api = APIClient(session: StubURLProtocol.session())
        let info = try await api.account(server: Fixtures.server, token: "spa_tok")
        XCTAssertEqual(info.numbers, ["+12125550100"])
        XCTAssertEqual(StubURLProtocol.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer spa_tok")

        StubURLProtocol.handler = { _ in (401, StubURLProtocol.json(["message": "Unauthenticated."])) }
        do { _ = try await api.account(server: Fixtures.server, token: "spa_tok"); XCTFail() }
        catch { XCTAssertEqual(error as? APIClient.APIError, .unauthorized) }
    }

    func testSignOutIsADeleteAndTreats401AsDone() async throws {
        StubURLProtocol.handler = { _ in (204, Data()) }
        let api = APIClient(session: StubURLProtocol.session())
        try await api.signOut(server: Fixtures.server, token: "spa_tok")
        XCTAssertEqual(StubURLProtocol.requests.first?.httpMethod, "DELETE")
        XCTAssertEqual(StubURLProtocol.requests.first?.url?.path, "/api/softphone/v1/device")
        StubURLProtocol.handler = { _ in (401, Data()) }
        try await api.signOut(server: Fixtures.server, token: "spa_tok")
    }
}
