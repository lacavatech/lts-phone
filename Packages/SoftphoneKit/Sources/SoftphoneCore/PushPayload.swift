import Foundation
import CryptoKit

/// The VoIP push Flexisip sends for an incoming call. Field names follow Flexisip's Apple payload: the
/// Call-ID, caller URI and display name appear at the top level (and some again under "aps").
public struct IncomingCallPush: Equatable, Sendable {
    public let callID: String?
    public let fromURI: String?
    public let displayName: String?

    public init(callID: String?, fromURI: String?, displayName: String?) {
        self.callID = callID
        self.fromURI = fromURI
        self.displayName = displayName
    }

    public init(payload: [AnyHashable: Any]) {
        let aps = payload["aps"] as? [String: Any] ?? [:]
        func field(_ key: String) -> String? {
            let value = (payload[key] as? String) ?? (aps[key] as? String)
            return value?.isEmpty == false ? value : nil
        }
        callID = field("call-id")
        fromURI = field("from-uri")
        displayName = field("display-name")
    }

    /// What to show before the INVITE arrives.
    public var callerTitle: String {
        if let displayName { return displayName }
        if let fromURI { return CallerID.number(fromSIPURI: fromURI) }
        return "Incoming call"
    }
}

public enum CallUUID {
    /// The same Call-ID always gives the same UUID, so the push and the INVITE that follows it (or a
    /// second push for the same call) land on one CallKit call.
    public static func from(callID: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(callID.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

public enum CallerID {
    /// "sip:+12125550100@domain;user=phone" -> "+12125550100".
    public static func number(fromSIPURI uri: String) -> String {
        var s = Substring(uri)
        if let colon = s.firstIndex(of: ":"), ["sip", "sips", "tel"].contains(s[..<colon].lowercased()) {
            s = s[s.index(after: colon)...]
        }
        if let at = s.firstIndex(of: "@") { s = s[..<at] }
        if let semi = s.firstIndex(of: ";") { s = s[..<semi] }
        return String(s).removingPercentEncoding ?? String(s)
    }

    /// The CallKit title: the caller, then which account is ringing (Phase 0 finding T3).
    public static func title(caller: String, accountLabel: String?) -> String {
        guard let accountLabel, !accountLabel.isEmpty else { return caller }
        return "\(caller) → \(accountLabel)"
    }
}

/// RFC 8599 push parameters for the SIP Contact, in the form Flexisip expects for Apple VoIP push.
public struct PushContactParameters: Equatable, Sendable {
    public let voipToken: Data
    public let sandbox: Bool
    public let teamID: String
    public let bundleID: String

    public init(voipToken: Data, sandbox: Bool, teamID: String, bundleID: String) {
        self.voipToken = voipToken
        self.sandbox = sandbox
        self.teamID = teamID
        self.bundleID = bundleID
    }

    public var tokenHex: String { voipToken.map { String(format: "%02x", $0) }.joined() }

    /// Flexisip picks the certificate `<bundle>.voip.<prod|dev>.pem` from pn-param and pn-provider.
    public var pairs: [(key: String, value: String)] {
        [("pn-provider", sandbox ? "apns.dev" : "apns"), ("pn-prid", "\(tokenHex):voip"), ("pn-param", "\(teamID).\(bundleID).voip")]
    }

    public var contactParameters: String { pairs.map { "\($0.key)=\($0.value)" }.joined(separator: ";") }
}
