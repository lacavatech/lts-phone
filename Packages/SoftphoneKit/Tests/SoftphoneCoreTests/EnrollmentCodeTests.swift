import XCTest
@testable import SoftphoneCore

final class EnrollmentCodeTests: XCTestCase {
    let token = Fixtures.enrollToken

    func testParsesTheQRPayloadFromTheServer() throws {
        let code = try EnrollmentCode.parse(#"{"v":1,"url":"https://pbx.example.com","token":"\#(token)"}"#)
        XCTAssertEqual(code, EnrollmentCode(server: URL(string: "https://pbx.example.com")!, token: token))
    }

    func testParsesTheLinkFormAndRoundTrips() throws {
        let code = EnrollmentCode(server: URL(string: "https://pbx.example.com/sub")!, token: token)
        XCTAssertEqual(try EnrollmentCode.parse(code.link.absoluteString), code)
        XCTAssertEqual(try EnrollmentCode.parse("  \n\(code.link.absoluteString)\n"), code)
    }

    func testRejectsPlainHTTPServers() {
        XCTAssertThrowsError(try EnrollmentCode.parse(#"{"v":1,"url":"http://pbx.example.com","token":"\#(token)"}"#)) {
            XCTAssertEqual($0 as? EnrollmentCode.ParseError, .insecureServer)
        }
    }

    func testRejectsAccountTokensAndJunk() {
        for bad in [#"{"v":1,"url":"https://pbx.example.com","token":"spa_\#(String(repeating: "a", count: 43))"}"#,
                    #"{"v":1,"url":"https://pbx.example.com","token":"spe_short"}"#,
                    #"{"v":1,"url":"https://pbx.example.com","token":"spe_aaaaaaaaaaaaaaaaaaaaa'; DROP"}"#,
                    #"{"v":1,"url":"https://pbx.example.com"}"#] {
            XCTAssertThrowsError(try EnrollmentCode.parse(bad)) { XCTAssertEqual($0 as? EnrollmentCode.ParseError, .badToken, bad) }
        }
        for junk in ["", "hello", "https://pbx.example.com", #"{"v":2,"url":"https://a.b","token":"\#(token)"}"#, "ltsphone://other?url=https://a.b"] {
            XCTAssertThrowsError(try EnrollmentCode.parse(junk), junk)
        }
    }
}
