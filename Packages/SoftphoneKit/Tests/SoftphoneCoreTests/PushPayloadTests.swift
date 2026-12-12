import XCTest
@testable import SoftphoneCore

final class PushPayloadTests: XCTestCase {
    func testReadsFlexisipTopLevelFieldsAndFallsBackToAps() {
        let top = IncomingCallPush(payload: ["aps": ["call-id": "ignored"], "call-id": "abc@host", "from-uri": "sip:+12125550100@d", "display-name": "Caller-A"])
        XCTAssertEqual(top, IncomingCallPush(callID: "abc@host", fromURI: "sip:+12125550100@d", displayName: "Caller-A"))
        XCTAssertEqual(top.callerTitle, "Caller-A")

        let apsOnly = IncomingCallPush(payload: ["aps": ["call-id": "x1", "from-uri": "sips:2001@d;transport=tls"], "display-name": ""])
        XCTAssertEqual(apsOnly.callID, "x1")
        XCTAssertNil(apsOnly.displayName)
        XCTAssertEqual(apsOnly.callerTitle, "2001")

        XCTAssertEqual(IncomingCallPush(payload: [:]).callerTitle, "Incoming call")
    }

    func testCallUUIDIsStablePerCallID() {
        XCTAssertEqual(CallUUID.from(callID: "abc"), CallUUID.from(callID: "abc"))
        XCTAssertNotEqual(CallUUID.from(callID: "abc"), CallUUID.from(callID: "abd"))
    }

    func testCallerIDAndTitle() {
        XCTAssertEqual(CallerID.number(fromSIPURI: "sip:%2B12125550100@d;user=phone"), "+12125550100")
        XCTAssertEqual(CallerID.number(fromSIPURI: "tel:+15550001"), "+15550001")
        XCTAssertEqual(CallerID.title(caller: "Caller-A", accountLabel: "2010 · test"), "Caller-A → 2010 · test")
        XCTAssertEqual(CallerID.title(caller: "Caller-A", accountLabel: nil), "Caller-A")
    }

    func testPushContactParametersMatchWhatFlexisipReads() {
        let params = PushContactParameters(voipToken: Data([0xAB, 0x01]), sandbox: true, teamID: "VQN46DU8K4", bundleID: "com.lacavatech.softphone")
        XCTAssertEqual(params.contactParameters, "pn-provider=apns.dev;pn-prid=ab01:voip;pn-param=VQN46DU8K4.com.lacavatech.softphone.voip")
        XCTAssertTrue(PushContactParameters(voipToken: Data([1]), sandbox: false, teamID: "T", bundleID: "b").contactParameters.hasPrefix("pn-provider=apns;"))
    }
}
